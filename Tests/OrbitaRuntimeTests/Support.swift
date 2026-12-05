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
        /// O plano esgotado (fase 8): a parada começa nesta chamada, que já dá o erro dela.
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

    /// Resultado da busca na web; `nil` deixa a busca indisponível, como num provedor sem ela.
    private let search: WebSearchResult?
    /// A parada em curso: enquanto houver, toda chamada dá o erro dela sem sair (como o plano esgotado).
    private var currentPause: ProviderPause?

    init(
        id: ProviderID = .anthropic, _ replies: [Reply], latch: Latch? = nil,
        route: (@Sendable (CompletionRequest) -> Reply?)? = nil, search: WebSearchResult? = nil,
        uses: [ToolUse] = []
    ) {
        self.id = id
        self.uses = uses
        self.search = search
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

    var pause: ProviderPause? { lock.withLock { currentPause } }

    func setPause(_ pause: ProviderPause?) {
        lock.withLock { currentPause = pause }
    }

    func complete<Output: Decodable & Sendable>(_ request: CompletionRequest, returning: Output.Type) async throws -> Completion<Output> {
        if let pause { throw pause.error }
        let reply: Reply = lock.withLock {
            recorded.append(request)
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

    func stream(_ request: CompletionRequest) -> AsyncThrowingStream<String, any Error> {
        AsyncThrowingStream { $0.finish() }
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

    func searchWeb(_ request: WebSearchRequest) async throws -> WebSearchResult {
        guard let search else { throw ProviderError.network("The Internet connection appears to be offline.") }
        return search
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

enum Outputs {
    static func task(
        verdict: String = "task", confidence: String = "high", title: String = "Enviar orçamento revisado",
        rule: UUID? = nil
    ) -> String {
        """
        {
          "verdict": "\(verdict)", "confidence": "\(confidence)", "summary": "Tarefa criada: \(title)",
          "steps": [
            { "kind": "ok", "text": "Pedido dirigido ao usuário" },
            { "kind": "warning", "text": "Prazo implícito em “até amanhã”" }
          ],
          "rulesApplied": [\(rule.map { "\"\($0.uuidString)\"" } ?? "")],
          "outputs": [
            { "kind": "task", "task": { "title": "\(title)", "projectHint": "Loja", "due": "2026-12-03T18:00:00-03:00", "needsCode": false, "urgency": null, "sourceMessageIDs": ["MSG1"] } }
          ]
        }
        """
    }

    static let taskAndAlert = """
        {
          "verdict": "task", "confidence": "high", "summary": "Tarefa e alerta",
          "steps": [{ "kind": "ok", "text": "Cliente cobrando" }],
          "rulesApplied": [],
          "outputs": [
            { "kind": "task", "task": { "title": "Responder a Ana", "projectHint": null, "due": null, "needsCode": false, "urgency": "urgent", "sourceMessageIDs": ["MSG1"] } },
            { "kind": "alert", "alert": { "title": "Cliente cobrando", "body": "Ana pediu hoje", "level": "urgent", "relatedMessageID": "MSG1" } }
          ]
        }
        """

    static let ignored = """
        { "verdict": "ignored", "confidence": "high", "summary": "Conversa casual", "steps": [{ "kind": "ok", "text": "Sem pedido" }], "rulesApplied": [], "outputs": [] }
        """

    static let needsApproval = """
        { "verdict": "needsApproval", "confidence": "high", "summary": "Mover 2 tarefas para “Loja”", "steps": [{ "kind": "info", "text": "Ação com impacto" }], "rulesApplied": [], "outputs": [] }
        """
}

func makeManifest(
    _ id: String = "proxima",
    trigger: Trigger = .event(.message),
    autonomy: Autonomy = .suggest,
    sensitivity: Sensitivity = .balanced,
    permissions: Set<Permission> = [.readMessages, .createTasks],
    outputs: Set<PayloadKind> = [.task],
    rules: [Rule] = [Rule(kind: .create, text: "Crie tarefa quando houver um pedido.")],
    model: ModelRef = sonnet,
    isEnabled: Bool = true,
    // Os testes usam os ids dos nativos como se viessem da carga inicial (com o prompt nativo).
    isNative: Bool = true
) -> AgentManifest {
    AgentManifest(
        id: AgentID(id), planet: id.capitalized, planetMeaning: "sentido", role: "Agente de teste",
        summary: "Decide sobre eventos de teste.", orbit: .comunicacao, trigger: trigger,
        sources: [SourceRef(source: .whatsapp)], filters: [.chat("5511900000001@s.whatsapp.net")],
        rules: rules, sensitivity: sensitivity, model: model, autonomy: autonomy,
        permissions: permissions, outputs: outputs, isEnabled: isEnabled, isNative: isNative,
        createdAt: testDate, updatedAt: testDate
    )
}

private let defaultMessageText = "Consegue me mandar o orçamento até amanhã?"

/// Cada texto é uma mensagem diferente (o banco não grava duas vezes a mesma mensagem da mesma conversa).
func makeMessageEvent(_ text: String = defaultMessageText) -> OrbitEvent {
    OrbitEvent(
        emitter: .source(.whatsapp),
        payload: .message(IncomingMessage(
            id: text == defaultMessageText ? "MSG1" : "MSG:\(text)", chat: "5511900000001@s.whatsapp.net", chatName: "Ana", isGroup: false,
            sender: "5511900000001@s.whatsapp.net", senderName: "Ana", text: text, sentAt: testDate
        )),
        createdAt: testDate
    )
}

let testAssembler = PromptAssembler(userName: "Lucas", timeZone: TimeZone(identifier: "America/Sao_Paulo")!)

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

struct RunnerHarness {
    let database: OrbitaDatabase
    let bus = EventBus()
    let provider: FixtureProvider?
    let decisions = Collector<Decision>()
    let approvals = Collector<ApprovalRequest>()

    init(_ replies: [FixtureProvider.Reply], hasProvider: Bool = true) throws {
        database = try OrbitaDatabase.inMemory()
        provider = hasProvider ? FixtureProvider(replies) : nil
    }

    func runner(_ manifest: AgentManifest) -> AgentRunner {
        AgentRunner(
            manifest: manifest, provider: provider, bus: bus,
            events: database.events, decisions: database.decisions,
            gate: AutonomyGate(now: { testDate }),
            assembler: testAssembler, now: { testDate },
            onDecision: { [decisions, approvals] decision, approval in
                await decisions.add(decision)
                if let approval { await approvals.add(approval) }
            }
        )
    }

    /// Sobe o agente e espera a caixa de entrada abrir.
    func start(_ manifest: AgentManifest) async throws -> Task<Void, Never> {
        let runner = runner(manifest)
        let task = Task { await runner.run() }
        try await eventually { await bus.isSubscribed(manifest.id) }
        return task
    }
}
