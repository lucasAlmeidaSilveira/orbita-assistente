import Darwin
import Foundation
import OrbitaCore

/// Os modelos da Anthropic pelo Claude Code instalado no Mac: um processo `claude -p` por
/// chamada, e quem fala com a Anthropic é o próprio Claude Code, com o login dele. O Órbita entrega o
/// pedido e lê o resultado; nunca lê, copia ou repassa a credencial do Claude Code.
///
/// Não repete chamadas: o Claude Code já repete sozinho os erros da API. `stream` não tem uso e
/// responde `unavailable`, e não há busca na web (a de `LLMProvider`, que responde `unavailable`).
///
/// Com o plano esgotado, nenhuma chamada sai pelo plano antes da hora de volta: sem a reserva, todas
/// respondem `planExhausted` sem subir processo (`pause`). Sem a hora, o bloqueio dura 15 minutos, ou
/// até uma leitura dos limites do plano mostrar que nenhum acabou (`liftGuessedPause`).
///
/// Com a reserva ligada nos Ajustes (o login do `ant` num perfil), o bloqueio não para nada: as
/// chamadas saem pelo perfil, cobradas no crédito do Console, e a que bateu no limite sai de novo por
/// ele na hora. Quando o bloqueio acaba, tudo volta ao plano. A reserva que não serve (o login do
/// perfil, o crédito) fica de lado até o plano voltar, e as chamadas esperam o plano, como sem ela.
///
/// Com o Kaggle escolhido, as chamadas com o modelo do notebook não passam por nada disso: o `claude`
/// roda apontado para a portaria do turno neste Mac (`ClaudeCodeProvider+Kaggle.swift`).
public final class ClaudeCodeProvider: LLMProvider {
    public let id = ProviderID.anthropic
    /// Chamadas de modelo ao mesmo tempo; as outras esperam na fila, por ordem de chegada.
    public static let concurrency = 2
    /// Execuções com ferramentas ao mesmo tempo, somando todas as órbitas. Com uma só, a equipe passava
    /// mais tempo na fila do que trabalhando; acima de quatro quase ninguém mais espera vaga, e cada
    /// execução pode estar compilando e testando neste Mac.
    public static let toolConcurrency = 4
    /// A saída de uma execução com ferramentas traz o que elas leram: o limite é maior.
    static let toolOutputLimit = 64 * 1024 * 1024
    /// Quanto o bloqueio dura quando o Claude Code não diz a hora de volta.
    public static let unknownReturnBlock: TimeInterval = 15 * 60

    let workspace: ClaudeCodeWorkspace
    let processes: ClaudeCodeProcesses
    let slots: ClaudeCodeSlots
    /// A fila dos planetas com ferramentas, separada das chamadas comuns: uma execução longa não
    /// segura as decisões dos outros agentes.
    let toolSlots = ClaudeCodeSlots(capacity: ClaudeCodeProvider.toolConcurrency)
    /// As execuções com ferramentas pelo Kaggle: uma por vez. O notebook responde um pedido de cada
    /// vez, e execuções juntas gastariam o prazo uma da outra esperando por ele.
    let kaggleToolSlots = ClaudeCodeSlots(capacity: 1)
    private let executable: @Sendable () async throws -> URL
    /// O `claude` instalado, com ou sem login: pelo Kaggle ele não usa o do plano.
    let installed: @Sendable () async throws -> URL
    let user: @Sendable () -> ClaudeCodeUser
    /// O notebook do Kaggle; `nil` sem ele.
    let kaggle: KaggleConnection?
    private let timeout: TimeInterval
    private let now: @Sendable () -> Date
    private let block = PlanBlock()
    /// Quem guarda o estado do Claude Code e ouve o resultado de cada chamada; `nil` nos testes que
    /// dão o caminho direto.
    private let connection: ClaudeCodeConnection?
    /// O perfil do `ant` por onde as chamadas saem com o plano esgotado; `nil` sem reserva.
    private let reserve: @Sendable () -> String?

    /// Pelo Claude Code do Mac: a conexão diz a cada chamada se ela pode sair e por qual caminho, e
    /// os processos são os mesmos da leitura do estado (parar o Helper encerra todos).
    public convenience init(
        connection: ClaudeCodeConnection, kaggle: KaggleConnection? = nil, now: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.init(
            workspace: connection.workspace, executable: { try await connection.readyExecutable() },
            user: { .current }, processes: connection.processes, connection: connection,
            reserve: { connection.reserveProfile() }, installed: { try await connection.installedExecutable() }, kaggle: kaggle, now: now
        )
    }

    /// `executable` devolve o caminho do `claude` pronto para chamar, ou o erro de acesso (não
    /// instalado, sem login, outra credencial ainda não aceita). É perguntado a cada chamada.
    public convenience init(
        workspace: ClaudeCodeWorkspace = ClaudeCodeWorkspace(),
        now: @escaping @Sendable () -> Date = { Date() },
        executable: @escaping @Sendable () async throws -> URL
    ) {
        self.init(workspace: workspace, executable: executable, user: { .current }, now: now)
    }

    init(
        workspace: ClaudeCodeWorkspace,
        executable: @escaping @Sendable () async throws -> URL,
        user: @escaping @Sendable () -> ClaudeCodeUser,
        concurrency: Int = ClaudeCodeProvider.concurrency,
        timeout: TimeInterval = ClaudeCodeTimeouts.call,
        terminateGrace: TimeInterval = ClaudeCodeTimeouts.terminateGrace,
        outputLimit: Int = ClaudeCodeProcesses.outputLimit,
        processes: ClaudeCodeProcesses? = nil,
        connection: ClaudeCodeConnection? = nil,
        reserve: @escaping @Sendable () -> String? = { nil },
        installed: (@Sendable () async throws -> URL)? = nil,
        kaggle: KaggleConnection? = nil,
        now: @escaping @Sendable () -> Date = { Date() },
        didSpawn: @escaping @Sendable (pid_t) -> Void = { _ in }
    ) {
        self.connection = connection
        self.reserve = reserve
        self.workspace = workspace
        self.executable = executable
        self.installed = installed ?? executable
        self.kaggle = kaggle
        self.user = user
        self.timeout = timeout
        self.now = now
        slots = ClaudeCodeSlots(capacity: concurrency)
        self.processes = processes
            ?? ClaudeCodeProcesses(outputLimit: outputLimit, terminateGrace: terminateGrace, didSpawn: didSpawn)
    }

    // MARK: Chamadas

    public func complete<Output: Decodable & Sendable>(
        _ request: CompletionRequest,
        returning: Output.Type
    ) async throws -> Completion<Output> {
        if let name = KaggleStatus.modelName(of: request.model) {
            return try await kaggleComplete(request, model: name, returning: Output.self)
        }
        // O plano e o acesso antes da fila: ninguém espera vaga para ouvir que não vai rodar.
        _ = try route()
        let executable = try await executable()
        try await slots.acquire()
        defer { slots.release() }
        try Task.checkCancellation()
        // Outra chamada pode ter batido no limite enquanto esta esperava a vez.
        let profile = try route()
        return try await routed(from: profile) { profile in
            try await call(request, executable: executable, profile: profile, returning: Output.self)
        }
    }

    private func call<Output: Decodable & Sendable>(
        _ request: CompletionRequest, executable: URL, profile: String?, returning: Output.Type
    ) async throws -> Completion<Output> {
        // O caminho é conferido de novo na hora: o Claude Code pode ter saído do Mac.
        guard FileManager.default.isExecutableFile(atPath: executable.path) else {
            throw ProviderError.claudeCodeMissing
        }
        let systemFile: URL
        do {
            systemFile = try workspace.writeSystemPrompt(request.fullSystem)
        } catch {
            throw ProviderError.claudeCodeFailed("a pasta do Claude Code não aceitou o arquivo do pedido")
        }
        defer { workspace.remove(systemFile) }
        let invocation = try ClaudeCodeInvocation.completion(
            request, executable: executable, systemPromptFile: systemFile, workingDirectory: workspace.folder, user: user(),
            reserveProfile: profile
        )
        let clock = ContinuousClock()
        let started = clock.now
        let exit = try await run(invocation, timeout: request.timeout ?? timeout)
        let latencyMs = Int((clock.now - started) / .milliseconds(1))
        do {
            let result = invocation.streamsOutput ? try Self.streamResult(of: exit) : try Self.result(of: exit)
            return try result.completion(model: request.model, latencyMs: latencyMs, returning: Output.self, viaReserve: profile != nil)
        } catch ProviderError.planExhausted(let resetsAt) {
            // O erro sai como o bloqueio ficou: uma hora de volta que já passou não vai para o texto.
            let moment = now()
            block.start(resetsAt: resetsAt, now: moment)
            throw block.current(now: moment).pause?.error ?? ProviderError.planExhausted(resetsAt: nil)
        }
    }

    // MARK: Planeta com ferramentas

    public func runTools<Output: Decodable & Sendable>(
        _ request: ToolRunRequest, returning: Output.Type
    ) async throws -> ToolRun<Output> {
        if let name = KaggleStatus.modelName(of: request.model) {
            return try await kaggleTools(request, model: name, returning: Output.self)
        }
        _ = try route()
        let executable = try await executable()
        try await toolSlots.acquire()
        defer { toolSlots.release() }
        try Task.checkCancellation()
        let profile = try route()
        return try await routed(from: profile) { profile in
            try await toolRun(request, executable: executable, profile: profile, returning: Output.self)
        }
    }

    private func toolRun<Output: Decodable & Sendable>(
        _ request: ToolRunRequest, executable: URL, profile: String?, returning: Output.Type
    ) async throws -> ToolRun<Output> {
        guard FileManager.default.isExecutableFile(atPath: executable.path) else {
            throw ProviderError.claudeCodeMissing
        }
        let systemFile: URL
        do {
            systemFile = try workspace.writeSystemPrompt(request.system)
        } catch {
            throw ProviderError.claudeCodeFailed("a pasta do Claude Code não aceitou o arquivo do pedido")
        }
        defer { workspace.remove(systemFile) }
        let invocation = try ClaudeCodeInvocation.toolRun(
            request, executable: executable, systemPromptFile: systemFile, user: user(), reserveProfile: profile
        )
        let clock = ContinuousClock()
        let started = clock.now
        let exit = try await run(invocation, timeout: request.timeout, outputLimit: Self.toolOutputLimit)
        let latencyMs = Int((clock.now - started) / .milliseconds(1))
        let stream = try Self.toolStream(of: exit)
        do {
            // Com ferramentas, as rodadas acabam porque o trabalho não terminou, não pelo schema.
            if stream.result.subtype == "error_max_turns", stream.result.apiError == nil, stream.result.apiErrorStatus == nil {
                if let usage = stream.result.usage, usage.tokens > 0 { BilledUsage.current?.add(usage) }
                throw ProviderError.claudeCodeFailed("a execução usou as \(request.maxTurns) rodadas sem terminar")
            }
            let completion = try stream.result.completion(
                model: request.model, latencyMs: latencyMs, returning: Output.self, viaReserve: profile != nil
            )
            return ToolRun(completion: completion, uses: stream.uses, turns: stream.turns)
        } catch ProviderError.planExhausted(let resetsAt) {
            let moment = now()
            block.start(resetsAt: resetsAt, now: moment)
            throw block.current(now: moment).pause?.error ?? ProviderError.planExhausted(resetsAt: nil)
        }
    }

    /// A saída em fluxo. Sem a linha do resultado: a versão que não conhece um argumento fixo pede
    /// atualização, e um processo que caiu ou saiu com erro diz só isso (o sandbox que não sobe faz o
    /// `claude` sair logo, com erro).
    static func toolStream(of exit: ClaudeCodeExit) throws -> ClaudeCodeToolStream {
        do {
            return try ClaudeCodeToolStream(stdout: exit.stdout)
        } catch {
            if exit.rejectedOption { throw ProviderError.claudeCodeOutdated }
            switch exit.status {
            case .signaled(let signal):
                throw ProviderError.claudeCodeFailed("o processo parou com o sinal \(signal), sem resposta")
            case .exited(let code) where code != 0:
                throw ProviderError.claudeCodeFailed("o processo saiu com o código \(code), sem resposta (o sandbox do macOS pode não ter subido)")
            case .exited:
                throw error
            }
        }
    }

    /// O plano esgotado e sem reserva que sirva: até a hora de volta (ou 15 minutos, sem ela), toda
    /// chamada dá o erro sem subir processo. Passada a hora, a próxima chamada sai, e o erro do plano
    /// sai dos Ajustes. Com a reserva, `nil`: as chamadas saem por ela. Com o Kaggle em uso, também: o
    /// plano esgotado não para quem não sai por ele.
    public var pause: ProviderPause? {
        guard let pause = planPause, kaggle?.status.isInUse != true else { return nil }
        return reserve() == nil ? pause : nil
    }

    /// O bloqueio do plano, com ou sem reserva.
    private var planPause: ProviderPause? {
        let (pause, ended) = block.current(now: now())
        if ended { connection?.planReturned() }
        return pause
    }

    /// Por onde uma chamada sai agora: pelo plano (`nil`) ou, com ele esgotado, pelo perfil da
    /// reserva. Sem reserva, o erro do plano, sem subir processo.
    private func route() throws -> String? {
        guard let pause = planPause else { return nil }
        guard let profile = reserve() else { throw pause.error }
        return profile
    }

    /// Roda a chamada pelo caminho dado e conta o resultado à conexão. A que sai pelo plano e bate no
    /// limite sai de novo pela reserva, se houver. Pela reserva, o sucesso marca a reserva em uso até o
    /// fim do bloqueio (o erro do plano fica nos Ajustes), e a recusa (o login do perfil, o crédito)
    /// tira a reserva deste bloqueio e devolve o erro do plano: quem chama espera o plano voltar.
    private func routed<Value>(from first: String?, _ body: (String?) async throws -> Value) async throws -> Value {
        var profile = first
        while true {
            if profile != nil { BilledUsage.current?.markReserve() }
            do {
                let value = try await body(profile)
                if profile == nil {
                    connection?.callSucceeded()
                } else if let pause = planPause {
                    connection?.reserveUsed(until: pause.until, returnsAt: Self.returnsAt(of: pause))
                }
                return value
            } catch ProviderError.planExhausted(let resetsAt) where profile == nil {
                // O plano acabou nesta chamada (o bloqueio já começou): ela sai de novo pela reserva.
                connection?.callFailed(.planExhausted(resetsAt: resetsAt))
                guard let reserved = reserve() else { throw ProviderError.planExhausted(resetsAt: resetsAt) }
                profile = reserved
            } catch ProviderError.reserveRefused(let reason) where profile != nil {
                connection?.reserveRefused(reason)
                let error = planPause?.error ?? ProviderError.planExhausted(resetsAt: nil)
                connection?.callFailed(error)
                throw error
            } catch let error as ProviderError {
                // Daqui em diante o erro é desta chamada, não do estado já sabido: a conexão ouve cada
                // um (o login recusado faz ler de novo; o plano e o modelo ficam como o último erro).
                connection?.callFailed(error)
                throw error
            }
        }
    }

    /// A hora de volta que o Claude Code disse, guardada no erro do bloqueio.
    private static func returnsAt(of pause: ProviderPause) -> Date? {
        if case .planExhausted(let resetsAt) = pause.error { return resetsAt }
        return nil
    }

    /// Uma leitura dos limites do plano, feita depois do erro, mostra que nenhum acabou: o bloqueio
    /// sem hora de volta era palpite (um 429 que não disse ser o plano, ou sem a hora) e acaba já. O
    /// bloqueio com a hora que o Claude Code disse fica até ela.
    public func liftGuessedPause(readAt: Date) -> Bool {
        guard block.lift(readAt: readAt) else { return false }
        connection?.planReturned()
        return true
    }

    /// Com o Kaggle escolhido e respondendo, o modelo do notebook; senão, o Claude.
    public func engine() async -> ModelEngine {
        await kaggle?.engine() ?? .claude
    }

    /// O Helper está parando: ninguém mais entra na fila, e os processos que rodam são encerrados
    /// pelo PID (SIGTERM e, depois do prazo, SIGKILL). Volta quando todos saíram.
    public func shutdown() async {
        slots.close()
        toolSlots.close()
        kaggleToolSlots.close()
        kaggle?.close()
        await processes.shutdown()
    }

    /// Tira as sobras com mais de um dia da pasta de passagem. O Helper chama ao subir.
    public func removeLeftovers(now: Date = Date()) {
        workspace.removeStale(now: now)
    }

    // MARK: Processo e resultado

    func run(_ invocation: ClaudeCodeInvocation, timeout: TimeInterval, outputLimit: Int? = nil) async throws -> ClaudeCodeExit {
        do {
            return try await processes.run(invocation, timeout: timeout, outputLimit: outputLimit)
        } catch let failure as ClaudeCodeRunFailure {
            switch failure {
            case .launch(let code): throw Self.launchError(code)
            case .timedOut: throw ProviderError.claudeCodeTimeout(seconds: Int(timeout.rounded(.up)))
            case .outputTooLarge: throw ProviderError.invalidOutput("a resposta do Claude Code passou do tamanho máximo")
            }
        }
    }

    /// O executável que não existe ou não roda é "não instalado"; outra falha ao abrir, só o motivo.
    static func launchError(_ code: Int32) -> ProviderError {
        switch code {
        case ENOENT, ENOTDIR, EACCES, EPERM, ENOEXEC, ELOOP, EBADARCH, EBADEXEC, EBADMACHO:
            .claudeCodeMissing
        default:
            .claudeCodeFailed("o processo não abriu (\(String(cString: strerror(code))))")
        }
    }

    /// O resultado de uma chamada com a saída em fluxo (a do pedido com imagens): a última linha
    /// `result`. Sem ela, como em `result(of:)`.
    static func streamResult(of exit: ClaudeCodeExit) throws -> ClaudeCodeResult {
        do {
            return try ClaudeCodeToolStream(stdout: exit.stdout).result
        } catch {
            if exit.rejectedOption { throw ProviderError.claudeCodeOutdated }
            switch exit.status {
            case .signaled(let signal):
                throw ProviderError.claudeCodeFailed("o processo parou com o sinal \(signal), sem resposta")
            case .exited(let code) where code != 0:
                throw ProviderError.claudeCodeFailed("o processo saiu com o código \(code), sem resposta")
            case .exited:
                throw error
            }
        }
    }

    /// Vale o JSON da saída padrão. Sem ele: a versão que não conhece um argumento fixo pede
    /// atualização, e um processo que caiu ou saiu com erro sem dizer nada diz só isso.
    static func result(of exit: ClaudeCodeExit) throws -> ClaudeCodeResult {
        do {
            return try ClaudeCodeResult(stdout: exit.stdout)
        } catch {
            if exit.rejectedOption { throw ProviderError.claudeCodeOutdated }
            guard exit.stdout.isEmpty else { throw error }
            switch exit.status {
            case .signaled(let signal):
                throw ProviderError.claudeCodeFailed("o processo parou com o sinal \(signal), sem resposta")
            case .exited(let code) where code != 0:
                throw ProviderError.claudeCodeFailed("o processo saiu com o código \(code), sem resposta")
            case .exited:
                throw error
            }
        }
    }
}

/// O bloqueio do plano esgotado, com a hora de volta que o Claude Code disse (se disse).
private final class PlanBlock: @unchecked Sendable {
    private let lock = NSLock()
    private var until: Date?
    private var resetsAt: Date?
    /// O último erro de plano esgotado: uma leitura dos limites só vale se for de depois dele.
    private var lastHit: Date?

    func start(resetsAt: Date?, now: Date) {
        lock.withLock {
            lastHit = now
            // Uma hora de volta que já passou não diz nada: vale como sem hora.
            let known = resetsAt.flatMap { $0 > now ? $0 : nil }
            let end = known ?? now.addingTimeInterval(ClaudeCodeProvider.unknownReturnBlock)
            if let until, until >= end { return }
            until = end
            self.resetsAt = known
        }
    }

    /// O bloqueio em `now`. `ended`: a hora de volta passou e o bloqueio acabou nesta consulta.
    func current(now: Date) -> (pause: ProviderPause?, ended: Bool) {
        lock.withLock {
            guard let until else { return (nil, false) }
            guard now < until else {
                clear()
                return (nil, true)
            }
            return (ProviderPause(error: .planExhausted(resetsAt: resetsAt), until: until), false)
        }
    }

    /// Acaba com o bloqueio sem hora de volta, se a leitura (`readAt`) é de depois do último erro.
    func lift(readAt: Date) -> Bool {
        lock.withLock {
            guard until != nil, resetsAt == nil, let lastHit, readAt > lastHit else { return false }
            clear()
            return true
        }
    }

    /// Chamado com o lock tomado.
    private func clear() {
        until = nil
        resetsAt = nil
        lastHit = nil
    }
}

