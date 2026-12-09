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
/// Com o plano esgotado, nenhuma chamada sai antes da hora de volta (`pause`): todas respondem
/// `planExhausted` sem subir processo. Sem a hora, o bloqueio dura 15 minutos, ou até uma leitura
/// dos limites do plano mostrar que nenhum acabou (`liftGuessedPause`).
public final class ClaudeCodeProvider: LLMProvider {
    public let id = ProviderID.anthropic
    /// Chamadas de modelo ao mesmo tempo; as outras esperam na fila, por ordem de chegada.
    public static let concurrency = 2
    /// Execuções de planeta com ferramentas ao mesmo tempo.
    public static let toolConcurrency = 1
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
    private let executable: @Sendable () async throws -> URL
    private let user: @Sendable () -> ClaudeCodeUser
    private let timeout: TimeInterval
    private let now: @Sendable () -> Date
    private let block = PlanBlock()
    /// Quem guarda o estado do Claude Code e ouve o resultado de cada chamada; `nil` nos testes que
    /// dão o caminho direto.
    private let connection: ClaudeCodeConnection?

    /// Pelo Claude Code do Mac: a conexão diz a cada chamada se ela pode sair e por qual caminho, e
    /// os processos são os mesmos da leitura do estado (parar o Helper encerra todos).
    public convenience init(connection: ClaudeCodeConnection, now: @escaping @Sendable () -> Date = { Date() }) {
        self.init(
            workspace: connection.workspace, executable: { try await connection.readyExecutable() },
            user: { .current }, processes: connection.processes, connection: connection, now: now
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
        now: @escaping @Sendable () -> Date = { Date() },
        didSpawn: @escaping @Sendable (pid_t) -> Void = { _ in }
    ) {
        self.connection = connection
        self.workspace = workspace
        self.executable = executable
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
        // O plano e o acesso antes da fila: ninguém espera vaga para ouvir que não vai rodar.
        if let pause { throw pause.error }
        let executable = try await executable()
        try await slots.acquire()
        defer { slots.release() }
        try Task.checkCancellation()
        // Outra chamada pode ter batido no limite enquanto esta esperava a vez.
        if let pause { throw pause.error }
        // Daqui em diante o erro é desta chamada, não do estado já sabido: a conexão ouve cada um
        // (o login recusado faz ler de novo; o plano e o modelo ficam como o último erro).
        do {
            let completion = try await call(request, executable: executable, returning: Output.self)
            connection?.callSucceeded()
            return completion
        } catch let error as ProviderError {
            connection?.callFailed(error)
            throw error
        }
    }

    private func call<Output: Decodable & Sendable>(
        _ request: CompletionRequest, executable: URL, returning: Output.Type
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
            request, executable: executable, systemPromptFile: systemFile, workingDirectory: workspace.folder, user: user()
        )
        let clock = ContinuousClock()
        let started = clock.now
        let exit = try await run(invocation, timeout: request.timeout ?? timeout)
        let latencyMs = Int((clock.now - started) / .milliseconds(1))
        do {
            let result = invocation.streamsOutput ? try Self.streamResult(of: exit) : try Self.result(of: exit)
            return try result.completion(model: request.model, latencyMs: latencyMs, returning: Output.self)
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
        if let pause { throw pause.error }
        let executable = try await executable()
        try await toolSlots.acquire()
        defer { toolSlots.release() }
        try Task.checkCancellation()
        if let pause { throw pause.error }
        do {
            let run = try await toolRun(request, executable: executable, returning: Output.self)
            connection?.callSucceeded()
            return run
        } catch let error as ProviderError {
            connection?.callFailed(error)
            throw error
        }
    }

    private func toolRun<Output: Decodable & Sendable>(
        _ request: ToolRunRequest, executable: URL, returning: Output.Type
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
            request, executable: executable, systemPromptFile: systemFile, user: user()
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
            let completion = try stream.result.completion(model: request.model, latencyMs: latencyMs, returning: Output.self)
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

    /// O plano esgotado: até a hora de volta (ou 15 minutos, sem ela), toda chamada dá o erro sem
    /// subir processo. Passada a hora, a próxima chamada sai, e o erro do plano sai dos Ajustes.
    public var pause: ProviderPause? {
        let (pause, ended) = block.current(now: now())
        if ended { connection?.planReturned() }
        return pause
    }

    /// Uma leitura dos limites do plano, feita depois do erro, mostra que nenhum acabou: o bloqueio
    /// sem hora de volta era palpite (um 429 que não disse ser o plano, ou sem a hora) e acaba já. O
    /// bloqueio com a hora que o Claude Code disse fica até ela.
    public func liftGuessedPause(readAt: Date) -> Bool {
        guard block.lift(readAt: readAt) else { return false }
        connection?.planReturned()
        return true
    }

    /// O Helper está parando: ninguém mais entra na fila, e os processos que rodam são encerrados
    /// pelo PID (SIGTERM e, depois do prazo, SIGKILL). Volta quando todos saíram.
    public func shutdown() async {
        slots.close()
        toolSlots.close()
        await processes.shutdown()
    }

    /// Tira as sobras com mais de um dia da pasta de passagem. O Helper chama ao subir.
    public func removeLeftovers(now: Date = Date()) {
        workspace.removeStale(now: now)
    }

    // MARK: Processo e resultado

    private func run(_ invocation: ClaudeCodeInvocation, timeout: TimeInterval, outputLimit: Int? = nil) async throws -> ClaudeCodeExit {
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

