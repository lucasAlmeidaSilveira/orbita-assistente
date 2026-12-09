import Foundation
import Testing
import OrbitaCore
import OrbitaProviders
import OrbitaStore
@testable import OrbitaRuntime

/// As conversas diretas de assunto: cada agente tem a Geral (para onde vão o Lume, o WhatsApp e a
/// rotina) e as que o usuário abre, com o título que o agente dá na primeira resposta.
@Suite("Empresa: conversas diretas de assunto")
struct CompanyDirectTopicTests {
    private struct Timeout: Error {}

    private static var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "America/Sao_Paulo")!
        return calendar
    }

    private static let tita = AgentID(planet: "Titã")
    private static let io = AgentID(planet: "Io")

    private static func agent(_ planet: String) -> Agent {
        Agent(
            id: AgentID(planet: planet), planet: planet, role: "Cargo de \(planet)", context: "Você é \(planet). Contexto de \(planet).",
            createdAt: testDate
        )
    }

    private static func company(
        latch: Latch? = nil, route: (@Sendable (CompletionRequest) -> FixtureProvider.Reply?)? = nil
    ) async throws -> (Company, FixtureProvider, OrbitaDatabase) {
        let database = try OrbitaDatabase.inMemory()
        for agent in [agent("Titã"), agent("Io")] { try await database.agents.upsert(agent) }
        let provider = FixtureProvider([], latch: latch, route: route)
        let company = Company(database: database, provider: provider, calendar: calendar, now: { testDate })
        try await company.start()
        return (company, provider, database)
    }

    private static func conversation(_ response: CompanyResponse) throws -> ConversationDetail {
        guard case .conversation(let detail) = response else {
            Issue.record("esperava a conversa, veio \(response)")
            throw Timeout()
        }
        return detail
    }

    private static func snapshot(_ company: Company) async throws -> CompanySnapshot {
        guard case .snapshot(let snapshot) = await company.handle(.snapshot) else { throw Timeout() }
        return snapshot
    }

    /// Espera a empresa parar: ninguém num turno e o Lume calado.
    @discardableResult
    private static func quiet(_ company: Company) async throws -> CompanySnapshot {
        for _ in 0..<2_000 {
            let snapshot = try await snapshot(company)
            if !snapshot.lumeIsThinking, !snapshot.activity.values.contains(where: \.isBusy) {
                _ = await company.handle(.setShift(snapshot.shiftIsOn))
                return try await Self.snapshot(company)
            }
            try await Task.sleep(for: .milliseconds(3))
        }
        throw Timeout()
    }

    private static func detail(_ company: Company, _ id: UUID) async throws -> ConversationDetail {
        try conversation(await company.handle(.conversation(id)))
    }

    private static func isTurn(of planet: String, _ request: CompletionRequest) -> Bool {
        request.system.contains("<voce>\nNome: \(planet)\n")
    }

    private static func isLume(_ request: CompletionRequest) -> Bool { request.system.hasPrefix("Você é o Lume") }

    /// A saída de um turno no formato plano: as mensagens, os títulos e, se vier, uma decisão.
    private static func output(
        _ messages: [(ref: String, text: String)], titles: [(ref: String, title: String)] = [], decision: (ref: String, text: String)? = nil
    ) -> FixtureProvider.Reply {
        let said = messages.map { #"{"conversation":"\#($0.ref)","text":"\#($0.text)","mentions":[]}"# }.joined(separator: ",")
        let named = titles.map { #"{"conversation":"\#($0.ref)","title":"\#($0.title)"}"# }.joined(separator: ",")
        let asked = decision.map {
            #"{"kind":"decision","conversation":"\#($0.ref)","agent":"","planet":"","role":"","context":"","skills":[],"model":"","text":"\#($0.text)"}"#
        } ?? ""
        return .json(#"{"messages":[\#(said)],"proposals":[\#(asked)],"titles":[\#(named)],"memory":{"update":false,"text":""}}"#)
    }

    private static func lume(_ reply: String) -> FixtureProvider.Reply {
        .json(#"{"reply":"\#(reply)","read":{"kind":"none","agent":"","demand":""},"actions":[]}"#)
    }

    @Test("A conversa de assunto nasce com a primeira mensagem, acorda o agente nela com o expediente desligado, e o título da primeira resposta fica")
    func opensWithTitle() async throws {
        let (company, provider, database) = try await Self.company(route: { request in
            guard Self.isTurn(of: "Titã", request) else { return nil }
            // O agente tenta dar outro título na segunda resposta: não vale, o primeiro fica.
            let second = request.user.contains("titulo=\"Férias de janeiro\"")
            return Self.output(
                [(ref: "c1", text: second ? "Pode ser na segunda quinzena." : "Vamos lá: quantas pessoas?")],
                titles: [(ref: "c1", title: second ? "Outro título" : "  Férias\\n de janeiro  ")]
            )
        })
        #expect(await company.handle(.openDirectConversation(Self.tita, text: "   ")).failureMessage == "Escreva a mensagem.")
        #expect(await company.handle(.openDirectConversation(AgentID("ninguem"), text: "Oi.")).failureMessage == Company.unknownAgent)
        #expect(try await Self.snapshot(company).conversations.isEmpty)

        let opened = try Self.conversation(await company.handle(.openDirectConversation(Self.tita, text: "Quero planejar as férias.")))
        #expect(opened.conversation.ref == "c1")
        #expect(opened.conversation.kind == .direct(Self.tita))
        #expect(opened.conversation.isGeneral == false)
        #expect(opened.conversation.title == nil)
        #expect(opened.messages.map(\.text) == ["Quero planejar as férias."])
        try await Self.quiet(company)

        let first = try #require(provider.requests.first)
        #expect(first.user.contains("Expediente: desligado."))
        #expect(first.user.contains("- O usuário escreveu para você na conversa direta c1."))
        #expect(first.user.contains("<conversa ref=\"c1\" tipo=\"direta com o usuário\" sem_titulo=\"sim\">"))
        #expect(first.schema?.contains("\"titles\"") == true)
        var detail = try await Self.detail(company, opened.conversation.id)
        #expect(detail.conversation.title == "Férias de janeiro")
        #expect(detail.messages.last?.text == "Vamos lá: quantas pessoas?")
        #expect(try await Self.snapshot(company).conversations.first?.conversation.title == "Férias de janeiro")

        _ = await company.handle(.send(conversation: opened.conversation.id, text: "Cinco."))
        try await Self.quiet(company)
        #expect(provider.requests.last?.user.contains("<conversa ref=\"c1\" tipo=\"direta com o usuário\" titulo=\"Férias de janeiro\">") == true)
        detail = try await Self.detail(company, opened.conversation.id)
        #expect(detail.conversation.title == "Férias de janeiro")
        #expect(detail.messages.contains { $0.author == .system } == false)

        // A Geral é outra conversa, e é dela que o pedido de abrir a conversa direta fala.
        let general = try Self.conversation(await company.handle(.directConversation(Self.tita))).conversation
        #expect(general.isGeneral)
        #expect(general.id != opened.conversation.id)
        #expect(try await database.conversations.open(.direct(Self.tita), now: testDate).id == general.id)
    }

    @Test("Os pedidos do Lume vão para a Geral, mesmo com uma conversa de assunto mais recente; o título na Geral é recusado")
    func lumeGoesToGeneral() async throws {
        let counter = Counter()
        let (company, provider, _) = try await Self.company(route: { request in
            if Self.isLume(request) {
                guard counter.next() == 1 else { return Self.lume("Fechado.") }
                let ask = #"{"kind":"askAgent","agent":"Titã","planet":"","role":"","context":"","skills":[],"model":"","manual":"","routine":"","demand":"","title":"","details":"","priority":"","state":"","request":"Diga oi."}"#
                return .json(#"{"reply":"Vou pedir à Titã.","read":{"kind":"none","agent":"","demand":""},"actions":[\#(ask)]}"#)
            }
            guard Self.isTurn(of: "Titã", request) else { return nil }
            if request.user.contains("sem_titulo=\"sim\"") {
                return Self.output([(ref: "c1", text: "Certo.")], titles: [(ref: "c1", title: "Assunto")])
            }
            // No turno do pedido, a Geral é a c3 (a c2 é a do Lume): o título nela não vale.
            return Self.output([(ref: "c3", text: "Oi.")], titles: [(ref: "c3", title: "Pedidos")])
        })
        let topic = try Self.conversation(await company.handle(.openDirectConversation(Self.tita, text: "Um assunto."))).conversation
        try await Self.quiet(company)
        let lume = try Self.conversation(await company.handle(.lumeConversation)).conversation.id
        _ = await company.handle(.send(conversation: lume, text: "Peça um oi à Titã."))
        try await Self.quiet(company)

        let general = try Self.conversation(await company.handle(.directConversation(Self.tita)))
        #expect(general.conversation.ref == "c3")
        #expect(general.conversation.title == nil)
        #expect(general.messages.map(\.author) == [.lume, .agent(Self.tita), .system])
        #expect(general.messages.last?.text == "O Órbita recusou neste turno de Titã:\n- Título em c3: só a sua conversa direta de assunto ganha título.")
        #expect(try await Self.detail(company, topic.id).messages.map(\.text) == ["Um assunto.", "Certo."])
        let turn = try #require(provider.requests.last { Self.isTurn(of: "Titã", $0) })
        #expect(turn.user.contains("<conversa ref=\"c3\" tipo=\"direta com o usuário\" geral=\"sim\">"))
        #expect(!turn.user.contains("Um assunto."))
    }

    @Test("O título que o usuário dá vale sobre o do agente, mesmo no meio do turno; renomear pede até 60 caracteres e conversa direta")
    func rename() async throws {
        let latch = Latch()
        let (company, _, _) = try await Self.company(latch: latch, route: { request in
            guard Self.isTurn(of: "Titã", request) else { return nil }
            return Self.output([(ref: "c1", text: "Certo.")], titles: [(ref: "c1", title: "Do agente")])
        })
        let topic = try Self.conversation(await company.handle(.openDirectConversation(Self.tita, text: "Um assunto."))).conversation
        // O turno está no modelo: o usuário dá o título antes da resposta.
        let renamed = try Self.conversation(await company.handle(.renameConversation(topic.id, title: " Meu\n  título ")))
        #expect(renamed.conversation.title == "Meu título")
        await latch.open()
        try await Self.quiet(company)
        #expect(try await Self.detail(company, topic.id).conversation.title == "Meu título")

        let long = String(repeating: "a", count: Conversation.maxTitle + 1)
        #expect(await company.handle(.renameConversation(topic.id, title: long)).failureMessage == "O título passa de 60 caracteres.")
        // Vazio tira o título.
        #expect(try Self.conversation(await company.handle(.renameConversation(topic.id, title: "  "))).conversation.title == nil)
        #expect(await company.handle(.renameConversation(UUID(), title: "x")).failureMessage == Company.unknownConversation)
        let lume = try Self.conversation(await company.handle(.lumeConversation)).conversation.id
        #expect(await company.handle(.renameConversation(lume, title: "x")).failureMessage == "Só a conversa direta com um agente tem título.")
        // A Geral também se renomeia.
        let general = try Self.conversation(await company.handle(.directConversation(Self.tita))).conversation
        #expect(try Self.conversation(await company.handle(.renameConversation(general.id, title: "Do dia a dia"))).conversation.title == "Do dia a dia")
        #expect(try await Self.snapshot(company).conversations.first { $0.id == general.id }?.conversation.isGeneral == true)
    }

    @Test("Excluir a conversa de assunto leva as mensagens e as propostas; a Geral só esvazia, e a rotina guardada continua; com o agente respondendo, espera")
    func delete() async throws {
        let latch = Latch()
        let (company, _, database) = try await Self.company(latch: latch, route: { request in
            guard Self.isTurn(of: "Titã", request) else { return nil }
            if request.user.contains("sem_titulo=\"sim\"") {
                return Self.output([(ref: "c1", text: "Posso?")], titles: [(ref: "c1", title: "Assunto")], decision: (ref: "c1", text: "Sigo?"))
            }
            return Self.output([(ref: "c2", text: "Oi.")])
        })
        let topic = try Self.conversation(await company.handle(.openDirectConversation(Self.tita, text: "Um assunto."))).conversation
        // Com a Titã respondendo ali, excluir espera a resposta.
        #expect(await company.handle(.deleteConversation(topic.id)).failureMessage == "Titã está respondendo nesta conversa: tente de novo quando a resposta chegar.")
        await latch.open()
        try await Self.quiet(company)
        #expect(try await Self.snapshot(company).proposals.count == 1)

        guard case .snapshot(let after) = await company.handle(.deleteConversation(topic.id)) else {
            Issue.record("excluir não devolveu o retrato")
            return
        }
        #expect(!after.conversations.contains { $0.id == topic.id })
        #expect(after.proposals.isEmpty)
        #expect(await company.handle(.conversation(topic.id)).failureMessage == Company.unknownConversation)
        #expect(try await database.conversations.messages(of: topic.id, limit: 10).isEmpty)

        // A Geral: a conversa fica, vazia, e a rotina guardada (expediente desligado) continua.
        let general = try Self.conversation(await company.handle(.directConversation(Self.tita))).conversation
        _ = await company.handle(.send(conversation: general.id, text: "Oi."))
        try await Self.quiet(company)
        let routine = Pending(agent: Self.tita, reason: .routine(conversation: general.id, at: testDate), createdAt: testDate)
        try await database.pendings.insert(routine)
        guard case .snapshot = await company.handle(.deleteConversation(general.id)) else {
            Issue.record("limpar não devolveu o retrato")
            return
        }
        let cleared = try await Self.detail(company, general.id)
        #expect(cleared.conversation.isGeneral)
        #expect(cleared.messages.isEmpty)
        #expect(try await database.pendings.waiting().map(\.id) == [routine.id])

        let lume = try Self.conversation(await company.handle(.lumeConversation)).conversation.id
        #expect(await company.handle(.deleteConversation(lume)).failureMessage == "Só a conversa direta com um agente sai por aqui.")
    }

    @Test("Limpar a Geral com um pedido do Lume esperando avisa o Lume, que conclui com o que tem")
    func clearingGeneralTellsLume() async throws {
        let (company, _, database) = try await Self.company(route: { request in
            Self.isLume(request) ? Self.lume("A Titã não respondeu; peça de novo se quiser.") : nil
        })
        let general = try Self.conversation(await company.handle(.directConversation(Self.tita))).conversation
        // Um pedido do Lume gravado e ainda sem turno (o plano esgotado, por exemplo).
        let asked = ConversationMessage(conversationID: general.id, author: .lume, text: "Diga oi.", createdAt: testDate)
        try await database.conversations.append(asked)
        try await database.pendings.insert(Pending(
            agent: Self.tita, reason: .lumeRequest(conversation: general.id, message: asked.id), createdAt: testDate
        ))
        let lume = try Self.conversation(await company.handle(.lumeConversation)).conversation.id
        _ = await company.handle(.deleteConversation(general.id))
        try await Self.quiet(company)
        let detail = try await Self.detail(company, lume)
        #expect(detail.messages.map(\.text) == [
            "A conversa Geral de Titã foi limpa antes da resposta ao pedido do Lume.",
            "A Titã não respondeu; peça de novo se quiser.",
        ])
        #expect(try await database.pendings.waiting().isEmpty)
    }
}

private final class Counter: @unchecked Sendable {
    private let lock = NSLock()
    private var value = 0
    func next() -> Int { lock.withLock { value += 1; return value } }
}

private extension CompanyResponse {
    var failureMessage: String? {
        if case .failure(let message) = self { return message }
        return nil
    }
}
