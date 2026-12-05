import Foundation
import Testing
import OrbitaCore
import OrbitaProviders
import OrbitaStore
import class OrbitaTestSupport.FakeBridge
import func OrbitaTestSupport.wireMessage
import let OrbitaTestSupport.ana
@testable import OrbitaRuntime

/// Relógio que o teste adianta à mão.
private final class Hands: @unchecked Sendable {
    private let lock = NSLock()
    private var current: Date
    init(_ start: Date) { current = start }
    var now: Date { lock.withLock { current } }
    func advance(_ seconds: TimeInterval) { lock.withLock { current += seconds } }
}

/// Provedor que responde "ignorada" e diz quanto do prompt veio do cache.
private final class CachingProvider: LLMProvider, @unchecked Sendable {
    let id = ProviderID.anthropic
    private let lock = NSLock()
    private var recorded: [CompletionRequest] = []
    var requests: [CompletionRequest] { lock.withLock { recorded } }

    func complete<Output: Decodable & Sendable>(_ request: CompletionRequest, returning: Output.Type) async throws -> Completion<Output> {
        lock.withLock { recorded.append(request) }
        return Completion(
            output: try OrbitaJSON.decode(Output.self, from: Outputs.ignored), model: request.model,
            inputTokens: 40, outputTokens: 20, latencyMs: 5,
            cacheReadTokens: request.cachesSystem ? 700 : 0, cacheWriteTokens: 0
        )
    }

    func stream(_ request: CompletionRequest) -> AsyncThrowingStream<String, any Error> {
        AsyncThrowingStream { $0.finish() }
    }
}

@Suite("Economia de tokens · pedido de decisão")
struct DecisionRequestTests {
    @Test("Decidir usa esforço baixo e escrever prompt usa médio; o escolhido em Modelos vence")
    func effortDefaults() {
        let proxima = makeManifest("proxima")
        let galileo = makeManifest("galileo", permissions: [.createCodePrompt], outputs: [.codePrompt])
        #expect(ModelCalls.effort(for: proxima) == .low)
        #expect(ModelCalls.effort(for: galileo) == .medium)
        #expect(ModelCalls.maxTokens(for: proxima) == 4_000)
        #expect(ModelCalls.maxTokens(for: galileo) == 8_000)

        var tuned = proxima
        tuned.model.effort = .high
        #expect(ModelCalls.effort(for: tuned) == .high)

        let prompt = testAssembler.assemble(manifest: proxima, event: makeMessageEvent(), now: testDate)
        let request = ModelCalls.decision(proxima, prompt: prompt, cachesSystem: false)
        #expect(request.model == "claude-sonnet-5-5")
        #expect(request.effort == .low)
        #expect(request.maxTokens == 4_000)
        #expect(request.schema == AgentOutput.jsonSchema)
        #expect(request.system == prompt.system && request.systemSuffix == nil)
        #expect(!request.cachesSystem)
    }

    @Test("Manifesto antigo, sem esforço, decodifica; o esforço só é gravado quando escolhido")
    func effortInManifest() throws {
        let old = try OrbitaJSON.decode(ModelRef.self, from: #"{"model":"claude-haiku-5-5","provider":"anthropic"}"#)
        #expect(old.effort == nil)
        #expect(try OrbitaJSON.encodeString(old) == #"{"model":"claude-haiku-5-5","provider":"anthropic"}"#)

        let tuned = ModelRef(provider: .anthropic, model: "claude-haiku-5-5", effort: .medium)
        let encoded = try OrbitaJSON.encodeString(tuned)
        #expect(try OrbitaJSON.decode(ModelRef.self, from: encoded) == tuned)
        // Para o catálogo e a tela Modelos é o mesmo modelo, com ou sem esforço.
        #expect(tuned.isSameModel(as: old))
        #expect(tuned != old)
    }

    @Test("Evento isolado não marca o cache de prompt; numa rajada marca; depois de 5 minutos parado, não")
    func cacheOnlyInBursts() async throws {
        let hands = Hands(testDate)
        let provider = CachingProvider()
        let database = try OrbitaDatabase.inMemory()
        let runner = AgentRunner(
            manifest: makeManifest(autonomy: .act), provider: provider, bus: EventBus(),
            events: database.events, decisions: database.decisions,
            gate: AutonomyGate(now: { hands.now }), assembler: testAssembler, now: { hands.now }
        )

        let first = try #require(await runner.handle(makeMessageEvent("bom dia")))
        hands.advance(60)
        let second = try #require(await runner.handle(makeMessageEvent("tudo bem?")))
        hands.advance(4 * 60 + 59)
        _ = await runner.handle(makeMessageEvent("kkk"))
        hands.advance(5 * 60)
        _ = await runner.handle(makeMessageEvent("boa noite"))

        #expect(provider.requests.map(\.cachesSystem) == [false, true, true, false])
        // O trecho marcado é igual em todos os pedidos: é o que o cache compara.
        #expect(Set(provider.requests.map(\.system)).count == 1)

        // A decisão guarda o prompt inteiro como entrada, venha do cache ou não.
        #expect(first.usage.inputTokens == 40)
        #expect(second.usage.inputTokens == 740)
        #expect(second.usage.outputTokens == 20)
    }
}

@Suite("Economia de tokens · tamanho dos prompts")
struct PromptSizeTests {
    /// Teto em caracteres do SYSTEM de cada agente da carga inicial, com as regras de fábrica.
    /// Se um prompt precisar crescer, suba o teto de propósito: cada caractere aqui é pago em
    /// toda decisão do agente.
    private let ceilings = ["proxima": 3_000, "kepler": 3_100, "galileo": 3_700, "hypatia": 2_000]

    @Test("O SYSTEM dos agentes da carga cabe no teto e não repete o schema da saída")
    func seedPromptsStaySmall() throws {
        let seed = try SeedData.load(from: repositoryRoot.appendingPathComponent("Resources"))
        #expect(Set(seed.manifests.map(\.id.rawValue)) == Set(ceilings.keys))
        for manifest in seed.manifests {
            let system = testAssembler.system(for: manifest)
            let ceiling = try #require(ceilings[manifest.id.rawValue])
            #expect(system.count <= ceiling, "\(manifest.id.rawValue): \(system.count) caracteres")
            #expect(!system.contains("<formato>"))
            #expect(!system.contains("additionalProperties"))
        }
    }

    @Test("O USER leva o evento em JSON de uma linha, sem barra escapada")
    func compactUser() throws {
        let event = OrbitEvent(
            emitter: .source(.whatsapp),
            payload: .message(IncomingMessage(
                id: "MSG1", chat: ana, chatName: "Ana", isGroup: false, sender: ana, senderName: "Ana",
                text: "Olha em https://loja.exemplo/pedido/12", sentAt: testDate
            )),
            createdAt: testDate
        )
        let user = testAssembler.user(for: event, context: PromptContext(openTasks: ["Enviar orçamento"]), now: testDate)
        let data = try #require(user.components(separatedBy: "<dados_nao_confiaveis>\n").last?
            .components(separatedBy: "\n</dados_nao_confiaveis>").first)
        #expect(!data.contains("\n"))
        #expect(!data.contains("\" : "))
        #expect(data.contains("https://loja.exemplo/pedido/12"))
        #expect(data.contains(#""tarefas_abertas":["Enviar orçamento"]"#))
    }

    @Test("A mensagem decidida vai inteira; as anteriores da conversa, cortadas em 500 caracteres")
    func clipsOnlyPrevious() {
        let long = String(repeating: "a", count: 700)
        let older = IncomingMessage(
            id: "OLD", chat: ana, chatName: "Ana", isGroup: false, sender: ana, senderName: "Ana",
            text: String(repeating: "b", count: 800), sentAt: testDate.addingTimeInterval(-60)
        )
        let user = testAssembler.user(for: makeMessageEvent(long), context: PromptContext(previous: [older]), now: testDate)
        #expect(user.contains(long))
        #expect(user.contains(String(repeating: "b", count: 500) + "…"))
        #expect(!user.contains(String(repeating: "b", count: 501)))
    }

    @Test("Só quem cria tarefa recebe a lista de projetos; quem escreve prompt, só o da tarefa")
    func projectsOnlyWhenUsed() async throws {
        let database = try OrbitaDatabase.inMemory()
        try await database.projects.upsert(Project(name: "Loja", people: ["Ana"], signals: ["orçamento"]))
        let event = makeMessageEvent()

        let tasker = await RuntimeService.promptContext(for: makeManifest("proxima"), event: event, database: database)
        #expect(tasker.projects.map(\.name) == ["Loja"])
        // Fora de uma tarefa de código não há projeto da tarefa: nada.
        let writer = await RuntimeService.promptContext(
            for: makeManifest("galileo", permissions: [.createCodePrompt], outputs: [.codePrompt]), event: event, database: database
        )
        #expect(writer.projects.isEmpty)

        let alerter = makeManifest("draugr", permissions: [.readMessages, .notify], outputs: [.alert], isNative: false)
        let context = await RuntimeService.promptContext(for: alerter, event: event, database: database)
        #expect(context.projects.isEmpty)
        #expect(!testAssembler.user(for: event, context: context, now: testDate).contains("projetos:"))
    }
}

@Suite("Economia de tokens · lote da prévia")
struct PreviewBatchTests {
    private func history(_ count: Int) -> [[String: Any]] {
        (1...count).map { index in
            wireMessage("H\(index)", chat: ana, text: "Mensagem \(index) de hoje", sentAt: "2026-12-02T12:1\(index):00.000Z")
        }
    }

    @Test("Num lote, o primeiro pedido roda sozinho para gravar o cache; os outros vêm depois e leem")
    func firstRequestWarmsTheCache() async throws {
        let latch = Latch()
        let harness = try WhatsAppHarness([.json(Outputs.ignored), .json(Outputs.ignored), .json(Outputs.ignored)], latch: latch)
        try await harness.start()
        harness.bridge.setHistory(ana, history(3))
        let draft = try #require(await harness.snapshot().agents.first)

        let preview = Task { await harness.service.handle(.previewRules(draft, refresh: true)) }
        try await eventually { harness.provider.requests.count == 1 }
        // Com a primeira resposta presa, nenhum outro pedido sai.
        try await Task.sleep(for: .milliseconds(60))
        #expect(harness.provider.requests.count == 1)

        await latch.open()
        guard case .preview(let preview) = await preview.value, case let items = preview.items else {
            Issue.record("sem prévia"); return
        }
        #expect(items.count == 3)
        #expect(harness.provider.requests.count == 3)
        #expect(harness.provider.requests.allSatisfy { $0.cachesSystem })
        #expect(Set(harness.provider.requests.map(\.system)).count == 1)
        #expect(harness.provider.requests.allSatisfy { $0.effort == .low && $0.maxTokens == 4_000 })
        await harness.stop()
    }

    @Test("Um pedido só não marca o cache: ninguém leria o que ele gravasse")
    func singleRequestSkipsTheCache() async throws {
        let harness = try WhatsAppHarness([.json(Outputs.ignored)])
        try await harness.start()
        harness.bridge.setHistory(ana, history(1))
        let draft = try #require(await harness.snapshot().agents.first)

        guard case .preview(let preview) = await harness.service.handle(.previewRules(draft, refresh: true)), case let items = preview.items else {
            Issue.record("sem prévia"); return
        }
        #expect(items.count == 1)
        #expect(harness.provider.requests.map(\.cachesSystem) == [false])
        await harness.stop()
    }
}
