import Darwin
import Foundation
import OrbitaCore

/// Os modelos da Anthropic pelo Claude Code instalado no Mac (fase 8): um processo `claude -p` por
/// chamada, e quem fala com a Anthropic é o próprio Claude Code, com o login dele. O Órbita entrega o
/// pedido e lê o resultado; nunca lê, copia ou repassa a credencial do Claude Code.
///
/// Não repete chamadas: o Claude Code já repete sozinho os erros da API. `stream` não tem uso e
/// responde `unavailable`, e não há busca na web (a de `LLMProvider`, que responde `unavailable`).
public final class ClaudeCodeProvider: LLMProvider {
    public let id = ProviderID.anthropic
    /// Chamadas de modelo ao mesmo tempo; as outras esperam na fila, por ordem de chegada.
    public static let concurrency = 2

    let workspace: ClaudeCodeWorkspace
    let processes: ClaudeCodeProcesses
    let slots: ClaudeCodeSlots
    private let executable: @Sendable () async throws -> URL
    private let user: @Sendable () -> ClaudeCodeUser
    private let timeout: TimeInterval

    /// `executable` devolve o caminho do `claude` pronto para chamar, ou o erro de acesso (não
    /// instalado, sem login, outra credencial ainda não aceita). É perguntado a cada chamada.
    public convenience init(
        workspace: ClaudeCodeWorkspace = ClaudeCodeWorkspace(),
        executable: @escaping @Sendable () async throws -> URL
    ) {
        self.init(workspace: workspace, executable: executable, user: { .current })
    }

    init(
        workspace: ClaudeCodeWorkspace,
        executable: @escaping @Sendable () async throws -> URL,
        user: @escaping @Sendable () -> ClaudeCodeUser,
        concurrency: Int = ClaudeCodeProvider.concurrency,
        timeout: TimeInterval = ClaudeCodeTimeouts.call,
        terminateGrace: TimeInterval = ClaudeCodeTimeouts.terminateGrace,
        outputLimit: Int = ClaudeCodeProcesses.outputLimit,
        didSpawn: @escaping @Sendable (pid_t) -> Void = { _ in }
    ) {
        self.workspace = workspace
        self.executable = executable
        self.user = user
        self.timeout = timeout
        slots = ClaudeCodeSlots(capacity: concurrency)
        processes = ClaudeCodeProcesses(outputLimit: outputLimit, terminateGrace: terminateGrace, didSpawn: didSpawn)
    }

    // MARK: Chamadas

    public func complete<Output: Decodable & Sendable>(
        _ request: CompletionRequest,
        returning: Output.Type
    ) async throws -> Completion<Output> {
        // O acesso antes da fila: sem login, ninguém espera vaga para ouvir isso.
        let executable = try await executable()
        try await slots.acquire()
        defer { slots.release() }
        try Task.checkCancellation()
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
        return try Self.result(of: exit).completion(model: request.model, latencyMs: latencyMs, returning: Output.self)
    }

    public func stream(_ request: CompletionRequest) -> AsyncThrowingStream<String, any Error> {
        AsyncThrowingStream { $0.finish(throwing: ProviderError.unavailable(.anthropic)) }
    }

    /// O Helper está parando: ninguém mais entra na fila, e os processos que rodam são encerrados
    /// pelo PID (SIGTERM e, depois do prazo, SIGKILL). Volta quando todos saíram.
    public func shutdown() async {
        slots.close()
        await processes.shutdown()
    }

    /// Tira as sobras com mais de um dia da pasta de passagem. O Helper chama ao subir.
    public func removeLeftovers(now: Date = Date()) {
        workspace.removeStale(now: now)
    }

    // MARK: Processo e resultado

    private func run(_ invocation: ClaudeCodeInvocation, timeout: TimeInterval) async throws -> ClaudeCodeExit {
        do {
            return try await processes.run(invocation, timeout: timeout)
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
