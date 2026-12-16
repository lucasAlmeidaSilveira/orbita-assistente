import Foundation
import OrbitaCore

/// O que uma leitura do Claude Code achou.
public struct ClaudeCodeReading: Sendable, Equatable {
    public let status: ClaudeCodeStatus
    /// O caminho do `claude`, para gravar em `settings` (`claudeCode.path`); `nil` sem executável.
    public let path: String?

    public init(status: ClaudeCodeStatus, path: String?) {
        self.status = status
        self.path = path
    }
}

/// O que o runtime usa do Claude Code do Mac. A `ClaudeCodeConnection` é a de verdade; os
/// testes do runtime usam uma de mentira.
public protocol ClaudeCodeAccessing: AnyObject, Sendable {
    /// O estado lido por último; `nil` antes da primeira leitura.
    var status: ClaudeCodeStatus? { get }
    /// O caminho do `claude` que a conexão conhece agora: o gravado em `settings` ou o que uma leitura
    /// achou depois. O runtime grava em `settings` quando muda.
    var path: String? { get }
    /// O que está gravado em `settings`, antes da primeira leitura.
    func configure(savedPath: String?, acceptedAuthMethod: String?)
    /// A reserva para quando o plano acaba: o perfil do `ant`, ou `nil` com ela desligada. O runtime
    /// chama ao subir, com o que está em `settings`, e quando o usuário muda a reserva.
    func configureReserve(profile: String?)
    /// Acha o `claude` e lê a versão e o login.
    @discardableResult func refresh() async -> ClaudeCodeReading
    /// "Usar assim mesmo": o método aceito, para gravar; `nil` se não há o que aceitar.
    func acceptCurrentMethod() -> String?
    /// O `.command` que o Terminal abre em "Entrar no Claude Code".
    func writeLoginScript() async throws -> URL
    /// Chamado quando o estado muda sem a tela pedir: o resultado de uma chamada, ou uma leitura que a
    /// própria conexão fez (depois de um erro de login, no login, antes da primeira chamada).
    func setOnChange(_ handler: @escaping @Sendable () async -> Void)
    /// Tira as sobras com mais de um dia da pasta de passagem.
    func removeLeftovers(now: Date)
}

/// O Claude Code deste Mac: onde ele está, a versão e o login, e o método de login aceito.
/// O estado vem só do que o `claude` responde (`--version` e `auth status`); o Órbita nunca lê a
/// credencial dele. Fica em memória e é lido a pedido (decisão 6): o runtime chama `refresh` ao subir
/// com o Claude Code escolhido, ao trocar para ele, em "Verificar de novo" e depois de um erro de
/// login. O caminho e o método aceito vêm de `settings`, que o runtime lê e grava. Uma leitura que a
/// própria conexão faz avisa por `onChange`, e o runtime grava o caminho achado.
///
/// É ela que diz ao `ClaudeCodeProvider` se uma chamada pode sair (`readyExecutable`). A leitura usa
/// os mesmos processos do provedor: parar o Helper encerra também uma leitura em andamento.
public final class ClaudeCodeConnection: ClaudeCodeAccessing, @unchecked Sendable {
    public typealias Reading = ClaudeCodeReading

    let workspace: ClaudeCodeWorkspace
    let processes: ClaudeCodeProcesses
    private let locator: ClaudeCodeLocator
    private let user: @Sendable () -> ClaudeCodeUser
    private let probeTimeout: TimeInterval
    private let now: @Sendable () -> Date
    /// Uma leitura por vez. A que chega durante outra espera e lê de novo: pode vir depois de um login.
    /// Só a primeira leitura de uma chamada (`readyExecutable`) aproveita a que estava em andamento.
    private let reads = ClaudeCodeSlots(capacity: 1)
    private let lock = NSLock()
    private var current: ClaudeCodeStatus?
    private var executablePath: String?
    private var acceptedMethod: String?
    private var refusedLogin: ClaudeCodeProbe.LoginMark?
    /// O erro guardado é o do plano esgotado: sai quando o plano volta, sem esperar uma chamada.
    private var lastErrorIsPlan = false
    /// A reserva: o perfil do `ant` (`nil`, desligada) e o que se sabe dela agora.
    private var reserve: ClaudeCodeReserve?
    private var onChange: (@Sendable () async -> Void)?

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
            executablePath = savedPath
            acceptedMethod = acceptedAuthMethod
        }
    }

    /// O estado lido por último, com a reserva; `nil` antes da primeira leitura.
    public var status: ClaudeCodeStatus? {
        lock.withLock {
            guard var status = current else { return nil }
            status.reserve = reserve
            return status
        }
    }

    // MARK: Reserva

    /// Liga a reserva no perfil do `ant` dado, ou desliga (`nil`). O que se sabia da anterior (o login
    /// lido, o uso, a recusa) sai: o perfil é lido de novo na próxima leitura.
    public func configureReserve(profile: String?) {
        lock.withLock {
            reserve = profile.flatMap { ClaudeCodeReserve.isValidProfile($0) ? ClaudeCodeReserve(profile: $0) : nil }
        }
    }

    /// Para o `ClaudeCodeProvider`: o perfil por onde uma chamada sai com o plano esgotado; `nil` com a
    /// reserva desligada ou recusada neste bloqueio do plano. A leitura que não achou o login não
    /// impede: o usuário pode ter entrado no `ant` depois dela, e a chamada diz.
    func reserveProfile() -> String? {
        lock.withLock {
            guard let reserve, reserve.refusal == nil else { return nil }
            return reserve.profile
        }
    }

    /// Uma chamada saiu pela reserva e deu certo: as chamadas vão por ela até `until`, o fim do
    /// bloqueio do plano. `returnsAt`: a hora de volta, se o Claude Code disse.
    func reserveUsed(until: Date, returnsAt: Date?) {
        let changed = lock.withLock { () -> Bool in
            guard var updated = reserve, updated.refusal == nil else { return false }
            updated.inUseUntil = until
            updated.planReturnsAt = returnsAt
            updated.isLoggedIn = true
            guard updated != reserve else { return false }
            reserve = updated
            return true
        }
        if changed { self.changed() }
    }

    /// A reserva não serve neste bloqueio do plano (o login do perfil, o crédito): até o plano voltar,
    /// ou até Verificar de novo, as chamadas esperam o plano, como sem ela.
    func reserveRefused(_ reason: String) {
        let changed = lock.withLock { () -> Bool in
            guard var updated = reserve else { return false }
            updated.refusal = reason
            updated.inUseUntil = nil
            guard updated != reserve else { return false }
            reserve = updated
            return true
        }
        if changed { self.changed() }
    }

    /// O plano voltou, ou o usuário pediu para ler de novo: a reserva deixa de estar em uso e a recusa
    /// sai (no próximo bloqueio, ela é tentada de novo). Chamado com o lock tomado; `true` se mudou.
    private func resetReserveUse() -> Bool {
        guard var updated = reserve else { return false }
        updated.inUseUntil = nil
        updated.planReturnsAt = nil
        updated.refusal = nil
        guard updated != reserve else { return false }
        reserve = updated
        return true
    }

    /// O caminho do `claude` que a conexão conhece: o gravado ou o que uma leitura achou depois.
    public var path: String? {
        lock.withLock { executablePath }
    }

    /// Acha o `claude` e lê a versão e o login. Com o Helper parando, não lê e devolve o que já sabia.
    @discardableResult
    public func refresh() async -> Reading {
        do {
            try await reads.acquire()
        } catch {
            return lock.withLock { Reading(status: current ?? ClaudeCodeStatus(state: .notInstalled), path: executablePath) }
        }
        defer { reads.release() }
        do {
            return try await read()
        } catch {
            return lock.withLock { Reading(status: current ?? ClaudeCodeStatus(state: .notInstalled), path: executablePath) }
        }
    }

    private func read() async throws -> Reading {
        let (saved, user) = (lock.withLock { executablePath }, user())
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
        // Com a reserva ligada, o mesmo `auth status` com o perfil dela: diz se o `claude` acha o login.
        if let profile = lock.withLock({ reserve?.profile }) {
            let reserveExit = try await probe(ClaudeCodeProbe.authStatusInvocation(
                executable: executable, workingDirectory: folder, user: user, reserveProfile: profile
            ))
            let loggedIn = reserveExit.flatMap { ClaudeCodeProbe.reserveLoggedIn(from: $0.stdout) }
            lock.withLock {
                guard reserve?.profile == profile else { return }
                reserve?.isLoggedIn = loggedIn
                // Ler de novo é tentar de novo: a recusa deste bloqueio sai.
                reserve?.refusal = nil
            }
        }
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
            if let found { executablePath = found }
            status.reserve = reserve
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
        lock.withLock {
            current?.lastError = text
            lastErrorIsPlan = false
        }
    }

    public func setOnChange(_ handler: @escaping @Sendable () async -> Void) {
        lock.withLock { onChange = handler }
    }

    /// Uma chamada pelo `claude` deu certo: o erro de acesso guardado sai.
    func callSucceeded() {
        let cleared = lock.withLock { () -> Bool in
            lastErrorIsPlan = false
            guard current?.lastError != nil else { return false }
            current?.lastError = nil
            return true
        }
        if cleared { changed() }
    }

    /// O plano voltou (passou a hora de volta, ou uma leitura dos limites desmentiu o palpite): o
    /// erro do plano esgotado sai. Outro erro guardado (modelo fora do plano, versão velha) fica.
    func planReturned() {
        let cleared = lock.withLock { () -> Bool in
            let reserveChanged = resetReserveUse()
            guard lastErrorIsPlan else { return reserveChanged }
            lastErrorIsPlan = false
            guard current?.lastError != nil else { return reserveChanged }
            current?.lastError = nil
            return true
        }
        if cleared { changed() }
    }

    /// Uma chamada pelo `claude` falhou. O login recusado marca o login e lê de novo; sem login ou
    /// sem o executável, só lê de novo; o plano esgotado, o modelo fora do plano e a versão velha
    /// ficam como o último erro, que o estado não diz (o do plano sai quando ele volta).
    func callFailed(_ error: ProviderError) {
        switch error {
        case .claudeCodeLoginExpired:
            loginRefused()
            changed()
            readAgain()
        case .claudeCodeSignedOut, .claudeCodeMissing:
            readAgain()
        case .planExhausted, .modelNotInPlan, .claudeCodeOutdated:
            let text = error.errorDescription
            let isPlan = if case .planExhausted = error { true } else { false }
            let updated = lock.withLock { () -> Bool in
                guard current != nil else { return false }
                lastErrorIsPlan = isPlan
                guard current?.lastError != text else { return false }
                current?.lastError = text
                return true
            }
            if updated { changed() }
        default:
            break
        }
    }

    private func readAgain() {
        Task { [weak self] in
            guard let self else { return }
            await self.refresh()
            self.changed()
        }
    }

    private func changed() {
        guard let handler = lock.withLock({ onChange }) else { return }
        Task { await handler() }
    }

    /// "Entrar no Claude Code": um `.command` de texto fixo na pasta de passagem (`0700`, só o
    /// usuário), que se apaga ao rodar e faz só `exec '<caminho do claude>' auth login`. O login
    /// acontece no próprio Claude Code; o Órbita só lê o estado depois.
    public func writeLoginScript() async throws -> URL {
        // O caminho gravado pode ter saído do Mac: sem um que rode, procura de novo e avisa (o runtime
        // grava o que achou, e a tela vê o estado novo).
        if !(lock.withLock({ executablePath }).map(ClaudeCodeLocator.isExecutable) ?? false) {
            await refresh()
            changed()
        }
        guard let executable = lock.withLock({ executablePath }), ClaudeCodeLocator.isExecutable(executable) else {
            throw ProviderError.claudeCodeMissing
        }
        try workspace.prepare()
        let script = Self.loginScript(executable: executable)
        return try workspace.write(Data(script.utf8), named: "entrar-\(UUID().uuidString).command", mode: 0o700)
    }

    static func loginScript(executable: String) -> String {
        let quoted = "'" + executable.replacingOccurrences(of: "'", with: "'\\''") + "'"
        return """
            #!/bin/sh
            # Gerado pelo Órbita: entra no Claude Code. Depois, toque em Verificar de novo, em Ajustes.
            rm -f -- "$0"
            exec \(quoted) auth login

            """
    }

    public func removeLeftovers(now: Date = Date()) {
        workspace.removeStale(now: now)
    }

    /// Para o `ClaudeCodeProvider`: o caminho do `claude`, se as chamadas podem sair por ele agora;
    /// senão, o erro do estado, sem subir processo. Antes da primeira leitura, lê.
    public func readyExecutable() async throws -> URL {
        if self.status == nil { await firstReading() }
        let (known, executable) = lock.withLock { (current, executablePath) }
        guard let known else { throw ProviderError.claudeCodeMissing }
        if known.isReady, let executable { return URL(fileURLWithPath: executable) }
        throw Self.error(for: known)
    }

    /// Para uma chamada pelo Kaggle: o `claude` instalado, com ou sem login. O plano não é usado nela.
    func installedExecutable() async throws -> URL {
        if self.status == nil { await firstReading() }
        let (known, executable) = lock.withLock { (current, executablePath) }
        guard known?.isInstalled == true, let executable else { throw ProviderError.claudeCodeMissing }
        return URL(fileURLWithPath: executable)
    }

    /// A leitura de uma chamada que chegou antes de haver estado: espera a que está em andamento (a do
    /// Helper subindo, a da troca para o Claude Code) e só lê se ela não deixou estado. Chamadas que
    /// chegam juntas fazem uma leitura só, e quem leu avisa.
    private func firstReading() async {
        do { try await reads.acquire() } catch { return }
        guard status == nil else {
            reads.release()
            return
        }
        let reading = try? await read()
        reads.release()
        if reading != nil { changed() }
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
