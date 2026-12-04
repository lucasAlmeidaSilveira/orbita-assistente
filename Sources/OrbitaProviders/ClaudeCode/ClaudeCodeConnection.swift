import Foundation
import OrbitaCore

/// O Claude Code deste Mac (fase 8): onde ele está, a versão e o login, e o método de login aceito.
/// O estado vem só do que o `claude` responde (`--version` e `auth status`); o Órbita nunca lê a
/// credencial dele. Fica em memória e é lido a pedido (decisão 6): o runtime chama `refresh` ao subir
/// com o Claude Code escolhido, ao trocar para ele, em "Verificar de novo" e depois de um erro de
/// login. O caminho e o método aceito vêm de `settings`, que o runtime lê e grava.
///
/// É ela que diz ao `ClaudeCodeProvider` se uma chamada pode sair (`readyExecutable`). A leitura usa
/// os mesmos processos do provedor: parar o Helper encerra também uma leitura em andamento.
public final class ClaudeCodeConnection: @unchecked Sendable {
    /// O que uma leitura achou.
    public struct Reading: Sendable, Equatable {
        public let status: ClaudeCodeStatus
        /// O caminho do `claude`, para gravar em `settings` (`claudeCode.path`); `nil` sem executável.
        public let path: String?
    }

    let workspace: ClaudeCodeWorkspace
    let processes: ClaudeCodeProcesses
    private let locator: ClaudeCodeLocator
    private let user: @Sendable () -> ClaudeCodeUser
    private let probeTimeout: TimeInterval
    private let now: @Sendable () -> Date
    /// Uma leitura por vez. A que chega durante outra espera e lê de novo: pode vir depois de um login.
    private let reads = ClaudeCodeSlots(capacity: 1)
    private let lock = NSLock()
    private var current: ClaudeCodeStatus?
    private var path: String?
    private var acceptedMethod: String?
    private var refusedLogin: ClaudeCodeProbe.LoginMark?

    public convenience init(workspace: ClaudeCodeWorkspace = ClaudeCodeWorkspace(), now: @escaping @Sendable () -> Date = { Date() }) {
        let environment = ProcessInfo.processInfo.environment
        let user = ClaudeCodeUser(helperEnvironment: environment)
        self.init(
            workspace: workspace, processes: ClaudeCodeProcesses(),
            locator: ClaudeCodeLocator(user: user, helperEnvironment: environment), user: { user }, now: now
        )
    }

    init(
        workspace: ClaudeCodeWorkspace,
        processes: ClaudeCodeProcesses,
        locator: ClaudeCodeLocator,
        user: @escaping @Sendable () -> ClaudeCodeUser,
        probeTimeout: TimeInterval = ClaudeCodeTimeouts.probe,
        now: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.workspace = workspace
        self.processes = processes
        self.locator = locator
        self.user = user
        self.probeTimeout = probeTimeout
        self.now = now
    }

    /// O que está gravado em `settings`. O runtime chama ao subir, antes da primeira leitura.
    public func configure(savedPath: String?, acceptedAuthMethod: String?) {
        lock.withLock {
            path = savedPath
            acceptedMethod = acceptedAuthMethod
        }
    }

    /// O estado lido por último; `nil` antes da primeira leitura.
    public var status: ClaudeCodeStatus? {
        lock.withLock { current }
    }

    /// Acha o `claude` e lê a versão e o login. Com o Helper parando, não lê e devolve o que já sabia.
    @discardableResult
    public func refresh() async -> Reading {
        do {
            try await reads.acquire()
        } catch {
            return lock.withLock { Reading(status: current ?? ClaudeCodeStatus(state: .notInstalled), path: path) }
        }
        defer { reads.release() }
        do {
            return try await read()
        } catch {
            return lock.withLock { Reading(status: current ?? ClaudeCodeStatus(state: .notInstalled), path: path) }
        }
    }

    private func read() async throws -> Reading {
        let (saved, user) = (lock.withLock { path }, user())
        let folder = workspace.folder
        try? workspace.prepare()
        guard let executable = try await locator.locate(
            saved: saved, processes: processes, workingDirectory: folder, user: user
        ) else {
            return install(version: nil, auth: nil, path: nil)
        }
        let versionExit = try await probe(ClaudeCodeProbe.versionInvocation(executable: executable, workingDirectory: folder, user: user))
        let version = versionExit.flatMap { exit -> String? in
            guard case .exited(0) = exit.status else { return nil }
            return ClaudeCodeProbe.version(from: exit.stdout)
        }
        guard version != nil else { return install(version: nil, auth: nil, path: executable.path) }
        // Com e sem login a saída é o JSON (o código de saída é 0 com login e 1 sem): vale o JSON.
        let authExit = try await probe(ClaudeCodeProbe.authStatusInvocation(executable: executable, workingDirectory: folder, user: user))
        let auth = authExit.flatMap { ClaudeCodeProbe.authStatus(from: $0.stdout) }
        return install(version: version, auth: auth, path: executable.path)
    }

    /// Um comando da leitura, com 10 s. Falhar ao abrir, passar do prazo ou da saída máxima dá `nil`;
    /// o Helper parando joga `CancellationError`, e a leitura não muda nada.
    private func probe(_ invocation: ClaudeCodeInvocation) async throws -> ClaudeCodeExit? {
        do {
            return try await processes.run(invocation, timeout: probeTimeout)
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            return nil
        }
    }

    private func install(version: String?, auth: ClaudeCodeProbe.AuthStatus?, path found: String?) -> Reading {
        let moment = now()
        return lock.withLock {
            // Um login lido e diferente (outro método, outra validade, ou nenhum) tira a marca da
            // recusa. Uma leitura que não leu o login não mexe nela.
            if let refused = refusedLogin, let auth {
                let seen = auth.loggedIn
                    ? auth.authMethod.map { ClaudeCodeProbe.LoginMark(method: $0, expiresAt: auth.loginExpiresAt) }
                    : nil
                if seen != refused { refusedLogin = nil }
            }
            var status = ClaudeCodeProbe.status(
                version: version, auth: auth, acceptedMethod: acceptedMethod, refusedLogin: refusedLogin, now: moment
            )
            // O erro da última chamada (plano esgotado, modelo fora do plano) não sai com a leitura.
            status.lastError = current?.lastError
            current = status
            if let found { path = found }
            return Reading(status: status, path: found)
        }
    }

    /// "Usar assim mesmo": aceita o método de login de agora, que não é o do plano. Devolve o método,
    /// para o runtime gravar em `settings` (`claudeCode.acceptedAuthMethod`); `nil` se não há outro
    /// método esperando confirmação.
    public func acceptCurrentMethod() -> String? {
        lock.withLock {
            guard var status = current, status.state == .otherCredential, let method = status.authMethod else { return nil }
            acceptedMethod = method
            status.isOtherCredentialAccepted = true
            current = status
            return method
        }
    }

    /// Uma chamada foi recusada pelo login (`claudeCodeLoginExpired`). O `auth status` pode continuar
    /// mostrando o mesmo login com a data no futuro (o Claude Code avisa que ele pode terminar até três
    /// dias antes dela): enquanto mostrar, o estado fica em login vencido e nenhuma chamada sai. Entrar
    /// de novo muda o login e tira a marca.
    public func loginRefused() {
        lock.withLock {
            guard var status = current, let method = status.authMethod else { return }
            refusedLogin = ClaudeCodeProbe.LoginMark(method: method, expiresAt: status.loginExpiresAt)
            status.state = .loginExpired
            status.isOtherCredentialAccepted = false
            current = status
        }
    }

    /// O erro de acesso da última chamada, em uma frase; `nil` depois de uma que deu certo.
    public func setLastError(_ text: String?) {
        lock.withLock { current?.lastError = text }
    }

    /// Para o `ClaudeCodeProvider`: o caminho do `claude`, se as chamadas podem sair por ele agora;
    /// senão, o erro do estado, sem subir processo. Antes da primeira leitura, lê.
    public func readyExecutable() async throws -> URL {
        if self.status == nil { await refresh() }
        let (known, executable) = lock.withLock { (current, path) }
        guard let known else { throw ProviderError.claudeCodeMissing }
        if known.isReady, let executable { return URL(fileURLWithPath: executable) }
        throw Self.error(for: known)
    }

    /// O erro de uma chamada que não pode sair, pelo estado.
    public static func error(for status: ClaudeCodeStatus) -> ProviderError {
        switch status.state {
        case .notInstalled, .connected: .claudeCodeMissing
        case .signedOut: .claudeCodeSignedOut
        case .loginExpired: .claudeCodeLoginExpired
        case .otherCredential: .claudeCodeOtherCredential
        }
    }
}
