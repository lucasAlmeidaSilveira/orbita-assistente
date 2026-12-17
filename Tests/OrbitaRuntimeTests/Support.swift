import Foundation
import Testing
import OrbitaCore
import OrbitaProviders
import OrbitaStore
@testable import OrbitaRuntime

let testDate = Date(timeIntervalSince1970: 1_796_212_800) // 2026-12-02T12:00:00Z
let sonnet = ModelRef(provider: .anthropic, model: "claude-sonnet-5-5")

/// Segura as respostas do provedor de fixture até o teste liberar, para montar corridas de propósito.
actor Latch {
    private var isOpen = false
    private var waiters: [CheckedContinuation<Void, Never>] = []

    func wait() async {
        guard !isOpen else { return }
        await withCheckedContinuation { waiters.append($0) }
    }

    func open() {
        isOpen = true
        waiters.forEach { $0.resume() }
        waiters.removeAll()
    }
}

/// Provedor de fixture: devolve respostas prontas (JSON da saída estruturada) e guarda os pedidos. Sem rede.
final class FixtureProvider: LLMProvider, @unchecked Sendable {
    enum Reply {
        case json(String)
        case failure(ProviderError)
        /// A resposta chegou e foi cobrada (512 de entrada, 64 de saída), mas terminou em erro.
        case billedFailure(ProviderError)
        /// O plano esgotado: a parada começa nesta chamada, que já dá o erro dela.
        case exhausted(ProviderPause)
    }

    let id: ProviderID
    private let lock = NSLock()
    private var replies: [Reply]
    private var recorded: [CompletionRequest] = []
    private var recordedTools: [ToolRunRequest] = []
    private var folderContents: [[String: String]] = []
    /// As ferramentas que cada execução com ferramentas diz ter usado.
    private let uses: [ToolUse]

    private let latch: Latch?
    /// Resposta escolhida pelo pedido, para agentes que rodam ao mesmo tempo; `nil` usa a fila.
    private let route: (@Sendable (CompletionRequest) -> Reply?)?

    /// A parada em curso: enquanto houver, toda chamada dá o erro dela sem sair (como o plano esgotado).
    private var currentPause: ProviderPause?

    /// Filas por agente: a chamada cujo SYSTEM tem a chave tira a resposta da fila dela antes da comum.
    private var keyed: [(key: String, replies: [Reply])] = []

    init(
        id: ProviderID = .anthropic, _ replies: [Reply], latch: Latch? = nil,
        route: (@Sendable (CompletionRequest) -> Reply?)? = nil, uses: [ToolUse] = []
    ) {
        self.id = id
        self.uses = uses
        self.replies = replies
        self.latch = latch
        self.route = route
    }

    var requests: [CompletionRequest] { lock.withLock { recorded } }
    var toolRequests: [ToolRunRequest] { lock.withLock { recordedTools } }
    /// O que havia na pasta de cada execução com ferramentas durante a chamada: caminho relativo → texto.
    var toolFolders: [[String: String]] { lock.withLock { folderContents } }

    /// Respostas a mais no fim da fila, para quando a resposta depende do que o teste leu antes.
    func enqueue(_ more: [Reply]) {
        lock.withLock { replies += more }
    }

    /// Respostas só para a chamada cujo SYSTEM tem `key` (o contexto de um agente), para turnos que
    /// rodam ao mesmo tempo em ordem que o teste não escolhe.
    func enqueue(_ more: [Reply], when key: String) {
        lock.withLock {
            if let index = keyed.firstIndex(where: { $0.key == key }) {
                keyed[index].replies += more
            } else {
                keyed.append((key, more))
            }
        }
    }

    /// Chamado com o lock tomado.
    private func keyedReply(for system: String) -> Reply? {
        guard let index = keyed.firstIndex(where: { system.contains($0.key) && !$0.replies.isEmpty }) else { return nil }
        return keyed[index].replies.removeFirst()
    }

    var pause: ProviderPause? { lock.withLock { currentPause } }

    func setPause(_ pause: ProviderPause?) {
        lock.withLock { currentPause = pause }
    }

    /// Quem responde ao turno que vai começar, como o provedor de verdade diz.
    private var currentEngine = ModelEngine.claude
    func engine() async -> ModelEngine { lock.withLock { currentEngine } }
    func setEngine(_ engine: ModelEngine) { lock.withLock { currentEngine = engine } }

    /// Como o Claude Code: só a parada sem hora de volta acaba com a leitura dos limites.
    func liftGuessedPause(readAt: Date) -> Bool {
        lock.withLock {
            guard case .planExhausted(resetsAt: nil)? = currentPause?.error else { return false }
            currentPause = nil
            return true
        }
    }

    func complete<Output: Decodable & Sendable>(_ request: CompletionRequest, returning: Output.Type) async throws -> Completion<Output> {
        if let pause { throw pause.error }
        let reply: Reply = lock.withLock {
            recorded.append(request)
            if let reply = keyedReply(for: request.system) { return reply }
            if let routed = route?(request) { return routed }
            return replies.isEmpty ? .failure(.network("sem resposta de fixture")) : replies.removeFirst()
        }
        await latch?.wait()
        switch reply {
        case .exhausted(let pause):
            setPause(pause)
            throw pause.error
        case .failure(let error):
            throw error
        case .billedFailure(let error):
            BilledUsage.current?.add(UsageTotals(calls: 1, inputTokens: 512, outputTokens: 64))
            throw error
        case .json(let text):
            do {
                let output = try OrbitaJSON.decode(Output.self, from: text)
                return Completion(output: output, model: request.model, inputTokens: 512, outputTokens: 64, latencyMs: 840)
            } catch {
                throw ProviderError.invalidOutput("fixture fora do schema")
            }
        }
    }

    func runTools<Output: Decodable & Sendable>(_ request: ToolRunRequest, returning: Output.Type) async throws -> ToolRun<Output> {
        if let pause { throw pause.error }
        var files: [String: String] = [:]
        let root = request.workingDirectory
        for path in (try? FileManager.default.subpathsOfDirectory(atPath: root.path)) ?? [] {
            let url = root.appendingPathComponent(path)
            if let text = try? String(contentsOf: url, encoding: .utf8) { files[path] = text }
        }
        let reply: Reply = lock.withLock {
            recordedTools.append(request)
            folderContents.append(files)
            if let reply = keyedReply(for: request.system) { return reply }
            return replies.isEmpty ? .failure(.network("sem resposta de fixture")) : replies.removeFirst()
        }
        await latch?.wait()
        switch reply {
        case .exhausted(let pause):
            setPause(pause)
            throw pause.error
        case .failure(let error), .billedFailure(let error):
            throw error
        case .json(let text):
            do {
                let output = try OrbitaJSON.decode(Output.self, from: text)
                let completion = Completion(output: output, model: request.model, inputTokens: 2_048, outputTokens: 256, latencyMs: 9_000)
                return ToolRun(completion: completion, uses: uses, turns: 4)
            } catch {
                throw ProviderError.invalidOutput("fixture fora do schema")
            }
        }
    }
}

/// Um `git` de mentira que aceita tudo: toda pasta é a raiz de um repositório, e nada roda de verdade.
struct AcceptingRunner: CommandRunning {
    func run(_ executable: String, _ arguments: [String], in directory: String?, timeout: TimeInterval) async throws -> CommandResult {
        if arguments.contains("--show-toplevel"), arguments.count > 1 { return CommandResult(output: arguments[1]) }
        return CommandResult()
    }
}

extension CodeTools {
    static let accepting = CodeTools(runner: AcceptingRunner(), gh: nil)
}

/// Junta o que os callbacks assíncronos entregam, para os testes esperarem sem `sleep`.
actor Collector<Value: Sendable> {
    private var values: [Value] = []
    private var waiters: [(count: Int, continuation: CheckedContinuation<[Value], Never>)] = []

    func add(_ value: Value) {
        values.append(value)
        let ready = waiters.filter { values.count >= $0.count }
        waiters.removeAll { values.count >= $0.count }
        ready.forEach { $0.continuation.resume(returning: values) }
    }

    /// Espera até haver pelo menos `count` valores.
    func wait(for count: Int) async -> [Value] {
        if values.count >= count { return values }
        return await withCheckedContinuation { waiters.append((count, $0)) }
    }

    var all: [Value] { values }
}

/// Espera uma condição assíncrona ficar verdadeira, com limite de tempo.
func eventually(
    timeout: Duration = .seconds(5),
    _ condition: @Sendable () async throws -> Bool
) async throws {
    let deadline = ContinuousClock.now + timeout
    while ContinuousClock.now < deadline {
        if try await condition() { return }
        try await Task.sleep(for: .milliseconds(5))
    }
    Issue.record("a condição não ficou verdadeira em \(timeout)")
}

extension ClaudeCodeStatus {
    static let connectedMax = ClaudeCodeStatus(state: .connected, version: "2.1.336", authMethod: "claude.ai", plan: "max")
    static let signedOutNow = ClaudeCodeStatus(state: .signedOut, version: "2.1.336")
    static let withAPIKey = ClaudeCodeStatus(state: .otherCredential, version: "2.1.336", authMethod: "api_key")
}

/// O Claude Code do Mac de mentira: a próxima leitura acha o estado que o teste puser.
final class FakeClaudeCodeAccess: ClaudeCodeAccessing, @unchecked Sendable {
    struct Configuration: Equatable {
        let path: String?
        let method: String?
    }

    private let lock = NSLock()
    private var current: ClaudeCodeStatus?
    private var found: ClaudeCodeStatus
    private var accepted: String?
    /// O caminho que uma leitura acha, com o `claude` instalado.
    private let foundPath: String
    /// O caminho que a conexão conhece: o gravado, depois o que uma leitura achou.
    private var known: String?
    private var configurations: [Configuration] = []
    private var reserveProfiles: [String?] = []
    private var reserve: ClaudeCodeReserve?
    private var readCount = 0
    private var cleanupCount = 0
    private var handler: (@Sendable () async -> Void)?
    /// O que `writeLoginScript` dá; `nil` grava o script.
    var loginFailure: ProviderError?
    let folder = FileManager.default.temporaryDirectory
        .appendingPathComponent("orbita-acesso-\(UUID().uuidString)", isDirectory: true)

    init(_ found: ClaudeCodeStatus = .connectedMax, path: String = "/opt/homebrew/bin/claude") {
        self.found = found
        foundPath = path
    }

    deinit {
        try? FileManager.default.removeItem(at: folder)
    }

    var reads: Int { lock.withLock { readCount } }
    var cleanups: Int { lock.withLock { cleanupCount } }
    var configured: [Configuration] { lock.withLock { configurations } }
    /// Cada perfil da reserva que o runtime configurou, na ordem (`nil`: desligada).
    var configuredReserves: [String?] { lock.withLock { reserveProfiles } }

    /// O que a próxima leitura acha.
    func set(_ status: ClaudeCodeStatus) {
        lock.withLock { found = status }
    }

    /// O estado muda sem leitura, como depois de uma chamada, e o runtime é avisado.
    func change(to status: ClaudeCodeStatus) async {
        let handler = lock.withLock { () -> (@Sendable () async -> Void)? in
            current = status
            return self.handler
        }
        await handler?()
    }

    var status: ClaudeCodeStatus? {
        lock.withLock {
            guard var status = current else { return nil }
            status.reserve = reserve
            return status
        }
    }

    func configureReserve(profile: String?) {
        lock.withLock {
            reserveProfiles.append(profile)
            reserve = profile.map { ClaudeCodeReserve(profile: $0) }
        }
    }

    var path: String? { lock.withLock { known } }

    /// Uma leitura que a própria conexão faz (depois de um erro de login, no login, antes da primeira
    /// chamada), que avisa o runtime como a de verdade.
    func readOnItsOwn() async {
        await refresh()
        let handler = lock.withLock { self.handler }
        await handler?()
    }

    func configure(savedPath: String?, acceptedAuthMethod: String?) {
        lock.withLock {
            configurations.append(Configuration(path: savedPath, method: acceptedAuthMethod))
            accepted = acceptedAuthMethod
            known = savedPath
        }
    }

    func refresh() async -> ClaudeCodeReading {
        lock.withLock {
            readCount += 1
            var status = found
            if status.state == .otherCredential { status.isOtherCredentialAccepted = status.authMethod == accepted }
            current = status
            if status.isInstalled { known = foundPath }
            return ClaudeCodeReading(status: status, path: status.isInstalled ? foundPath : nil)
        }
    }

    func acceptCurrentMethod() -> String? {
        lock.withLock {
            guard var status = current, status.state == .otherCredential, let method = status.authMethod else { return nil }
            status.isOtherCredentialAccepted = true
            current = status
            accepted = method
            return method
        }
    }

    func writeLoginScript() async throws -> URL {
        if let loginFailure { throw loginFailure }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let script = folder.appendingPathComponent("entrar.command")
        try Data("#!/bin/sh\nexec '\(foundPath)' auth login\n".utf8).write(to: script)
        return script
    }

    func setOnChange(_ handler: @escaping @Sendable () async -> Void) {
        lock.withLock { self.handler = handler }
    }

    func removeLeftovers(now: Date) {
        lock.withLock { cleanupCount += 1 }
    }
}

/// O notebook do Kaggle de mentira: o teste diz se ele responde.
final class FakeKaggle: KaggleAccessing, @unchecked Sendable {
    private let lock = NSLock()
    private var current = KaggleStatus()
    private var found = KaggleStatus.Health.online
    private var stored: String?
    private var checkCount = 0
    private var handler: (@Sendable () async -> Void)?

    var status: KaggleStatus { lock.withLock { current } }
    var checks: Int { lock.withLock { checkCount } }
    var token: String? { lock.withLock { stored } }

    /// O que o próximo teste acha.
    func set(_ health: KaggleStatus.Health) { lock.withLock { found = health } }

    func configure(address: String, model: String, isSelected: Bool) {
        lock.withLock { current = KaggleStatus(isSelected: isSelected, address: address, model: model, hasToken: stored != nil) }
    }

    func select(_ isSelected: Bool) { lock.withLock { current.isSelected = isSelected } }

    func setToken(_ token: String?) throws {
        lock.withLock {
            stored = token
            current.hasToken = token != nil
        }
    }

    func check() async -> KaggleStatus {
        lock.withLock {
            checkCount += 1
            current.health = found
            current.problem = found == .offline ? "o túnel não está no ar" : nil
            return current
        }
    }

    func setOnChange(_ handler: @escaping @Sendable () async -> Void) { lock.withLock { self.handler = handler } }

    /// O estado muda sem a tela pedir, como no meio de um turno.
    func change(to health: KaggleStatus.Health) async {
        set(health)
        _ = await check()
        await lock.withLock { handler }?()
    }
}

/// Guarda os scripts que seriam abertos no Terminal.
final class FakeTerminal: TerminalLauncher, @unchecked Sendable {
    private let lock = NSLock()
    private var opened: [URL] = []
    var failure: (any Error)?

    var scripts: [URL] { lock.withLock { opened } }

    func open(script: URL) throws {
        if let failure { throw failure }
        lock.withLock { opened.append(script) }
    }
}
