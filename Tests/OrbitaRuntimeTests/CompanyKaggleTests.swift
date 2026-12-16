import Foundation
import Testing
import OrbitaConnectors
import OrbitaCore
import OrbitaProviders
import OrbitaStore
@testable import OrbitaRuntime

private let qwen = ModelEngine.kaggle(model: "qwen2.5-coder:14b")
private let draft = KaggleDraft(address: " https://Um-Dois.trycloudflare.com/v1/ ", model: "qwen2.5-coder:14b", token: " segredo ")

private extension CompanyResponse {
    var kaggle: KaggleStatus? { if case .kaggle(let status) = self { status } else { nil } }
    var failureText: String? { if case .failure(let text) = self { text } else { nil } }
}

/// O modelo do notebook do Kaggle na empresa: o seletor, o turno enxuto e a volta ao Claude.
@Suite("Empresa: Kaggle")
struct CompanyKaggleTests {
    private struct Timeout: Error {}

    private static func agent(_ planet: String = "Titã", skills: Set<Skill> = []) -> Agent {
        Agent(id: AgentID(planet: planet), planet: planet, role: "Engenharia", context: "Você é \(planet). Cuida dos prompts.", skills: skills, createdAt: testDate)
    }

    private static func company(
        _ replies: [FixtureProvider.Reply] = [], agents: [Agent] = [agent()], engine: ModelEngine = qwen
    ) async throws -> (Company, FixtureProvider, OrbitaDatabase) {
        let database = try OrbitaDatabase.inMemory()
        for agent in agents { try await database.agents.upsert(agent) }
        let provider = FixtureProvider(replies)
        provider.setEngine(engine)
        let company = Company(database: database, provider: provider, codeTools: .accepting, now: { testDate })
        try await company.start()
        return (company, provider, database)
    }

    private static func settled(_ company: Company, _ id: UUID, after count: Int) async throws -> ConversationDetail {
        for _ in 0..<1_000 {
            guard case .conversation(let detail) = await company.handle(.conversation(id)) else { throw Timeout() }
            if !detail.isThinking, detail.messages.count > count { return detail }
            try await Task.sleep(for: .milliseconds(5))
        }
        throw Timeout()
    }

    private static func talk(_ company: Company, _ request: CompanyRequest, _ text: String) async throws -> ConversationDetail {
        guard case .conversation(let detail) = await company.handle(request) else { throw Timeout() }
        _ = await company.handle(.send(conversation: detail.conversation.id, text: text))
        return try await settled(company, detail.conversation.id, after: detail.messages.count + 1)
    }

    private static func turn(_ text: String) -> FixtureProvider.Reply {
        .json(#"{"messages":[{"conversation":"c1","text":"\#(text)","mentions":[]}],"memory":{"update":false,"text":""}}"#)
    }

    // MARK: Turnos

    @Test("Com o Kaggle, o turno sai pelo modelo de lá, com o prompt enxuto e o schema preso ao que existe")
    func leanTurn() async throws {
        let (company, provider, _) = try await Self.company([Self.turn("Oi.")])
        let detail = try await Self.talk(company, .directConversation(AgentID("tita")), "Bom dia.")
        #expect(detail.messages.map(\.text) == ["Bom dia.", "Oi."])
        let request = try #require(provider.requests.first)
        let schema = try #require(request.schema)
        #expect(request.model == "kaggle:qwen2.5-coder:14b")
        #expect(request.effort == nil)
        #expect(request.timeout == Company.turnTimeout * KaggleTimeouts.factor)
        #expect(request.system.contains("Você não vê imagens") && !request.system.contains("[["))
        #expect(!request.system.contains("Banco de dados") && !request.system.contains("\nCódigo\n"))
        #expect(schema != TurnOutput.jsonSchema)
        #expect(schema.contains(#""conversation":{"type":"string","enum":["c1"]}"#))
        // O turno inteiro cabe folgado na janela.
        #expect(request.system.utf8.count + request.user.utf8.count + schema.utf8.count < 20_000)
        await company.stop()
    }

    @Test("Com o Claude, nada muda: o prompt, o schema e o modelo são os da ficha")
    func fullTurn() async throws {
        let (company, provider, _) = try await Self.company([Self.turn("Oi.")], engine: .claude)
        _ = try await Self.talk(company, .directConversation(AgentID("tita")), "Bom dia.")
        let request = try #require(provider.requests.first)
        let schema = try #require(request.schema)
        #expect(request.model == ModelCatalog.agentDefault.model)
        #expect(schema == TurnOutput.jsonSchema)
        #expect(request.timeout == Company.turnTimeout)
        await company.stop()
    }

    @Test("Quem tem Código também trabalha pelo Kaggle, com as ferramentas e menos passos")
    func tools() async throws {
        var io = Self.agent("Io", skills: [.code, .web])
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("orbita-kaggle-projeto-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        io.repositories = [AgentRepository(name: "projeto", path: folder.path)]
        let (company, provider, _) = try await Self.company([Self.turn("Li.")], agents: [io])
        _ = try await Self.talk(company, .directConversation(AgentID("io")), "O que o projeto faz?")
        let request = try #require(provider.toolRequests.first)
        #expect(provider.requests.isEmpty)
        #expect(request.model == "kaggle:qwen2.5-coder:14b")
        #expect(request.maxTurns == Company.kaggleMaxTurns)
        #expect(request.system.contains("\nCódigo\n") && request.system.contains("WebFetch") && !request.system.contains("WebSearch"))
        #expect(request.schema.contains(#"{"const":"code"}"#))
        await company.stop()
    }

    @Test("Quem tem Prompts só reescreve o contexto que viu inteiro: o cortado não entra na escolha")
    func rewrites() async throws {
        var long = Self.agent("Ceres")
        long.context = "Você é Ceres. " + String(repeating: "Cuida do quadro. ", count: 200)
        let (company, provider, _) = try await Self.company([Self.turn("Li.")], agents: [Self.agent(skills: [.prompts]), Self.agent("Io"), long])
        _ = try await Self.talk(company, .directConversation(AgentID("tita")), "Melhore os contextos.")
        let request = try #require(provider.requests.first)
        #expect(request.schema?.contains(#""kind":{"const":"editContext"},"conversation":{"type":"string","enum":["c1"]},"agent":{"type":"string","enum":["Io"]}"#) == true)
        #expect(request.user.contains("[… cortado]"))
        await company.stop()
    }

    @Test("O notebook que cai no meio não perde o turno: o Claude refaz a rodada, e a conversa diz por quê")
    func fallsBack() async throws {
        let (company, provider, _) = try await Self.company([.failure(.kaggleUnavailable("o túnel não está no ar")), Self.turn("Oi.")])
        let detail = try await Self.talk(company, .directConversation(AgentID("tita")), "Bom dia.")
        #expect(provider.requests.map(\.model) == ["kaggle:qwen2.5-coder:14b", ModelCatalog.agentDefault.model])
        #expect(provider.requests.last?.schema == TurnOutput.jsonSchema)
        #expect(detail.messages.contains { $0.text == "Oi." })
        #expect(detail.messages.contains { $0.text == "O Kaggle não terminou este turno: o túnel não está no ar. Quem respondeu foi o Claude." })
        await company.stop()
    }

    @Test("Uma resposta errada do modelo é falha do turno: ela não vai ao Claude nem é consertada")
    func invalid() async throws {
        let (company, provider, _) = try await Self.company([.failure(.invalidOutput("no Kaggle, o passo não é um JSON com a ação"))])
        guard case .conversation(let detail) = await company.handle(.directConversation(AgentID("tita"))) else { throw Timeout() }
        _ = await company.handle(.send(conversation: detail.conversation.id, text: "Bom dia."))
        try await eventually {
            guard case .snapshot(let snapshot) = await company.handle(.snapshot) else { return false }
            if case .failing = snapshot.activity[AgentID("tita")] { return true }
            return false
        }
        #expect(provider.requests.count == 1)
        await company.stop()
    }

    @Test("O Lume responde pelo Kaggle com o prompt dele, e também volta ao Claude se o notebook cair")
    func lume() async throws {
        let reply = FixtureProvider.Reply.json(#"{"read":{"kind":"none"},"reply":"Olá.","actions":[]}"#)
        let (company, provider, _) = try await Self.company([reply, .failure(.kaggleUnavailable("o notebook não respondeu a tempo")), reply])
        var detail = try await Self.talk(company, .lumeConversation, "Oi, Lume.")
        #expect(detail.messages.last?.text == "Olá.")
        let request = try #require(provider.requests.first)
        let schema = try #require(request.schema)
        #expect(request.model == "kaggle:qwen2.5-coder:14b")
        #expect(request.timeout == ClaudeCodeTimeouts.lume * KaggleTimeouts.factor)
        #expect(schema.contains(#""agent":{"type":"string","enum":["Titã"]}"#))
        #expect(request.system.utf8.count + request.user.utf8.count + schema.utf8.count < 24_000)

        detail = try await Self.talk(company, .lumeConversation, "E agora?")
        #expect(provider.requests.map(\.model).suffix(2) == ["kaggle:qwen2.5-coder:14b", ModelCatalog.lume.model])
        #expect(detail.messages.contains { $0.text == Company.kaggleNotice("o notebook não respondeu a tempo") })
        #expect(detail.messages.contains { $0.text == "Olá." })
        await company.stop()
    }

    // MARK: Seletor

    @Test("Guardar o notebook grava o endereço e o modelo em settings e o token no Keychain; escolher vale até no próximo início")
    func settings() async throws {
        let database = try OrbitaDatabase.inMemory()
        let kaggle = FakeKaggle()
        let company = Company(database: database, provider: FixtureProvider([]), kaggle: kaggle, now: { testDate })
        try await company.start()
        #expect(await company.handle(.kaggleStatus).kaggle == KaggleStatus())
        #expect(await company.handle(.selectEngine(usesKaggle: true)).failureText == Company.kaggleNotReady)
        #expect(await company.handle(.setKaggle(KaggleDraft(address: "http://exemplo.com", model: "m", token: "x"))).failureText?.contains("https") == true)
        #expect(await company.handle(.setKaggle(KaggleDraft(address: "a.com", model: "m"))).failureText?.contains("token") == true)

        let saved = try #require(await company.handle(.setKaggle(draft)).kaggle)
        #expect(saved.address == "https://um-dois.trycloudflare.com" && saved.hasToken && saved.health == .online)
        #expect(!saved.isSelected)
        #expect(kaggle.token == "segredo")
        // Sem token novo, o guardado fica.
        _ = await company.handle(.setKaggle(KaggleDraft(address: "tres.trycloudflare.com", model: "qwen2.5-coder:14b")))
        #expect(kaggle.token == "segredo")
        #expect(await company.handle(.selectEngine(usesKaggle: true)).kaggle?.isInUse == true)
        #expect(try await database.settings.value(for: KaggleSettings.addressKey) == "https://tres.trycloudflare.com")
        #expect(try await database.settings.value(for: KaggleSettings.selectedKey) == "1")
        for key in ["kaggle.token", "token", KaggleSettings.modelKey] {
            #expect(try await database.settings.value(for: key)?.contains("segredo") != true)
        }
        await company.stop()

        let again = FakeKaggle()
        try again.setToken("segredo")
        let restarted = Company(database: database, provider: FixtureProvider([]), kaggle: again, now: { testDate })
        try await restarted.start()
        #expect(again.status.address == "https://tres.trycloudflare.com" && again.status.isSelected)
        try await eventually { again.checks == 1 }

        // Esquecer tira tudo, e os turnos voltam para o Claude.
        #expect(await restarted.handle(.removeKaggle).kaggle == KaggleStatus())
        #expect(again.token == nil)
        #expect(try await database.settings.value(for: KaggleSettings.selectedKey) == "0")
        await restarted.stop()
    }

    @Test("O notebook que cai avisa as telas, e a escolha fica: quando ele volta, os turnos voltam para ele")
    func offline() async throws {
        let kaggle = FakeKaggle()
        let company = Company(database: try OrbitaDatabase.inMemory(), provider: FixtureProvider([]), kaggle: kaggle, now: { testDate })
        let updates = await company.updates()
        try await company.start()
        _ = await company.handle(.setKaggle(draft))
        _ = await company.handle(.selectEngine(usesKaggle: true))
        await kaggle.change(to: .offline)
        await kaggle.change(to: .online)
        await company.stop()
        var seen: [KaggleStatus] = []
        for await update in updates { if case .kaggle(let status) = update { seen.append(status) } }
        #expect(seen.suffix(3).map(\.isInUse) == [true, false, true])
        #expect(seen.suffix(3).map(\.isSelected) == [true, true, true])
    }

    @Test("A cópia sem o Kaggle diz isso")
    func missing() async throws {
        let company = Company(database: try OrbitaDatabase.inMemory(), provider: FixtureProvider([]), now: { testDate })
        #expect(await company.handle(.kaggleStatus).failureText == Company.kaggleUnavailable)
    }

    @Test("A escolha é do Mac: feita em qualquer órbita, vale em todas e fica no banco da original")
    func orbits() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("orbita-kaggle-hub-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let origin = try OrbitaDatabase.inMemory()
        let kaggle = FakeKaggle()
        let hub = OrbitHub(
            origin: origin, folder: root.appendingPathComponent("orbitas"), secrets: InMemorySecretStore(), trash: { _ in }, now: { testDate }
        ) { seat in
            Company(database: seat.database, provider: FixtureProvider([]), kaggle: kaggle, codeTools: .accepting, secrets: seat.secrets, share: seat.share, now: { testDate })
        }
        try await hub.start()
        guard case .created(let home, _) = await hub.handle(.createOrbit(OrbitDraft(name: "Casa"))) else { throw Timeout() }
        guard case .company(.kaggle(let saved)) = await hub.handle(.company(home, .setKaggle(draft))) else { throw Timeout() }
        #expect(saved.isConfigured)
        _ = await hub.handle(.company(home, .selectEngine(usesKaggle: true)))
        #expect(try await origin.settings.value(for: KaggleSettings.selectedKey) == "1")
        guard case .company(.kaggle(let status)) = await hub.handle(.company(.origin, .kaggleStatus)) else { throw Timeout() }
        #expect(status.isInUse)
        await hub.stop()
    }
}

@Suite("Turno enxuto: o prompt por partes")
struct LeanPromptTests {
    @Test("Todas as partes do prompt existem no código, abrem e fecham")
    func parts() {
        let text = CompanyPrompts.bundled.leanAgent
        let named = text.split(separator: "\n").filter { $0.hasPrefix("[[se ") }.map { String($0.dropFirst(5).dropLast(2)) }
        #expect(Set(named) == Set(LeanPart.allCases.map(\.rawValue)))
        #expect(named.count == text.split(separator: "\n").count { $0 == "[[fim]]" })
        let whole = TurnAssembler.sections(text, for: Set(LeanPart.allCases))
        let least = TurnAssembler.sections(text, for: [])
        #expect(!whole.contains("[[") && !least.contains("[["))
        #expect(least.utf8.count < 6_000 && whole.utf8.count < 12_000)
        #expect(!CompanyPrompts.bundled.leanLume.contains("[["))
        // O modelo não é o Claude, e o prompt não diz que é.
        #expect(!whole.contains("Claude") && !whole.contains("WebSearch"))
    }
}
