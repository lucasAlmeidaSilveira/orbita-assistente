import Foundation
import Testing
import OrbitaCore
import OrbitaProviders
import OrbitaStore
@testable import OrbitaRuntime

/// O Parar de uma conversa: o usuário interrompe quem pensa ou escreve nela.
@Suite("Empresa: parar a resposta")
struct CompanyStopTests {
    private struct Timeout: Error {}

    /// O provedor de fixture, com as chamadas que o teste escolhe presas até ele soltar: a resposta
    /// já saiu da fila, e chega tarde.
    private final class HeldProvider: LLMProvider, @unchecked Sendable {
        let base: FixtureProvider
        let gate = Latch()
        private let holds: @Sendable (CompletionRequest) -> Bool

        init(_ base: FixtureProvider, holding holds: @escaping @Sendable (CompletionRequest) -> Bool) {
            self.base = base
            self.holds = holds
        }

        var id: ProviderID { base.id }

        func complete<Output: Decodable & Sendable>(_ request: CompletionRequest, returning: Output.Type) async throws -> Completion<Output> {
            let completion = try await base.complete(request, returning: Output.self)
            if holds(request) { await gate.wait() }
            return completion
        }
    }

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
        _ replies: [FixtureProvider.Reply] = [], shift: Bool = false,
        route: (@Sendable (CompletionRequest) -> FixtureProvider.Reply?)? = nil,
        holding holds: @escaping @Sendable (CompletionRequest) -> Bool
    ) async throws -> (Company, HeldProvider, OrbitaDatabase) {
        let database = try OrbitaDatabase.inMemory()
        for agent in [agent("Titã"), agent("Io")] { try await database.agents.upsert(agent) }
        let provider = HeldProvider(FixtureProvider(replies, route: route), holding: holds)
        let company = Company(database: database, provider: provider, calendar: calendar, now: { testDate })
        try await company.start()
        if shift { _ = await company.handle(.setShift(true)) }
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

    private static func detail(_ company: Company, _ id: UUID) async throws -> ConversationDetail {
        try conversation(await company.handle(.conversation(id)))
    }

    /// Espera a empresa parar: ninguém num turno e o Lume calado.
    private static func quiet(_ company: Company) async throws {
        for _ in 0..<2_000 {
            let snapshot = try await snapshot(company)
            if !snapshot.lumeIsThinking, !snapshot.activity.values.contains(where: \.isBusy) {
                _ = await company.handle(.setShift(snapshot.shiftIsOn))
                return
            }
            try await Task.sleep(for: .milliseconds(3))
        }
        throw Timeout()
    }

    /// Espera o provedor receber `count` chamadas que casam.
    private static func calls(_ provider: HeldProvider, _ count: Int, where matches: (CompletionRequest) -> Bool = { _ in true }) async throws {
        for _ in 0..<2_000 {
            if provider.base.requests.filter(matches).count >= count { return }
            try await Task.sleep(for: .milliseconds(3))
        }
        throw Timeout()
    }

    private static func isTurn(of planet: String, _ request: CompletionRequest) -> Bool {
        request.system.contains("<voce>\nNome: \(planet)\n")
    }

    private static func isLume(_ request: CompletionRequest) -> Bool { request.system.hasPrefix("Você é o Lume") }

    private static func turn(_ text: String, in ref: String = "c1") -> FixtureProvider.Reply {
        .json(#"{"messages":[{"conversation":"\#(ref)","text":"\#(text)","mentions":[]}],"memory":{"update":false,"text":""}}"#)
    }

    private static func lume(_ reply: String, asking agent: String? = nil) -> FixtureProvider.Reply {
        let actions = agent.map {
            #"{"kind":"askAgent","agent":"\#($0)","planet":"","role":"","context":"","skills":[],"model":"","manual":"","routine":"","demand":"","title":"","details":"","priority":"","state":"","request":"Diga oi."}"#
        } ?? ""
        return .json(#"{"reply":"\#(reply)","read":{"kind":"none","agent":"","demand":""},"actions":[\#(actions)]}"#)
    }

    @Test("Parar na conversa direta tira o agente do turno, descarta o que esperava resposta e deixa o aviso; a resposta que chega depois não vale, e a mensagem seguinte é respondida")
    func stopsDirect() async throws {
        let (company, provider, database) = try await Self.company(
            [Self.turn("Atrasada."), Self.turn("Agora sim.")], holding: { _ in true }
        )
        let general = try Self.conversation(await company.handle(.directConversation(Self.tita))).conversation.id
        // Sem ninguém respondendo, o Parar não faz nada.
        #expect(try Self.conversation(await company.handle(.stopConversation(general))).messages.isEmpty)

        _ = await company.handle(.send(conversation: general, text: "Primeira."))
        try await Self.calls(provider, 1)
        #expect(try await Self.detail(company, general).working == [Self.tita])

        let stopped = try Self.conversation(await company.handle(.stopConversation(general)))
        #expect(!stopped.isThinking && stopped.working.isEmpty)
        #expect(stopped.messages.map(\.text) == ["Primeira.", "Você parou Titã."])
        #expect(stopped.messages.last?.author == .system && stopped.messages.last?.isError == false)
        #expect(try await Self.snapshot(company).activity[Self.tita] == .idle)
        #expect(try await database.pendings.waiting().isEmpty)

        // A resposta do turno parado chega tarde: não entra na conversa nem vira turno.
        await provider.gate.open()
        try await Task.sleep(for: .milliseconds(40))
        #expect(try await Self.detail(company, general).messages.count == 2)
        #expect(provider.base.requests.count == 1)

        // A mensagem seguinte roda um turno novo, que vê a primeira e o aviso.
        _ = await company.handle(.send(conversation: general, text: "Segunda."))
        try await Self.quiet(company)
        #expect(try await Self.detail(company, general).messages.last?.text == "Agora sim.")
        let user = try #require(provider.base.requests.last?.user)
        #expect(user.contains("Primeira.") && user.contains("Você parou Titã."))
        guard case .failure(let message) = await company.handle(.stopConversation(UUID())) else {
            Issue.record("parar uma conversa que não existe devia falhar")
            return
        }
        #expect(message == Company.unknownConversation)
    }

    @Test("Parar na conversa com o Lume cancela a resposta dele e deixa o aviso")
    func stopsLume() async throws {
        let (company, provider, _) = try await Self.company([Self.lume("Atrasada.")], holding: { _ in true })
        let lume = try Self.conversation(await company.handle(.lumeConversation)).conversation.id
        _ = await company.handle(.send(conversation: lume, text: "Oi."))
        try await Self.calls(provider, 1)
        #expect(try await Self.snapshot(company).lumeIsThinking)

        let stopped = try Self.conversation(await company.handle(.stopConversation(lume)))
        #expect(!stopped.isThinking)
        #expect(stopped.messages.map(\.text) == ["Oi.", "Você parou a resposta do Lume."])
        #expect(try await !Self.snapshot(company).lumeIsThinking)
        await provider.gate.open()
        try await Task.sleep(for: .milliseconds(40))
        #expect(try await Self.detail(company, lume).messages.count == 2)
    }

    @Test("Parar na conversa com o Lume para também o agente que ele acionou: o pedido é descartado, a Geral do agente fica avisada, e o Lume não conclui")
    func stopsLumeAndAsked() async throws {
        let (company, provider, database) = try await Self.company(
            route: { Self.isLume($0) ? Self.lume("Vou pedir à Titã.", asking: "Titã") : Self.turn("Oi.", in: "c2") },
            holding: { Self.isTurn(of: "Titã", $0) }
        )
        let lume = try Self.conversation(await company.handle(.lumeConversation)).conversation.id
        _ = await company.handle(.send(conversation: lume, text: "Peça um oi à Titã."))
        try await Self.calls(provider, 1) { Self.isTurn(of: "Titã", $0) }
        let before = try await Self.detail(company, lume)
        #expect(before.isThinking && before.working == [Self.tita])

        let stopped = try Self.conversation(await company.handle(.stopConversation(lume)))
        #expect(!stopped.isThinking && stopped.working.isEmpty)
        #expect(stopped.messages.last?.text == "Você parou o Lume: o pedido a Titã ficou sem resposta.")
        let general = try Self.conversation(await company.handle(.directConversation(Self.tita)))
        #expect(general.messages.last?.text == "Você parou o Lume: este pedido dele ficou sem resposta.")
        #expect(!general.isThinking)
        #expect(try await database.pendings.waiting().isEmpty)
        #expect(try await Self.snapshot(company).activity[Self.tita] == .idle)

        await provider.gate.open()
        try await Task.sleep(for: .milliseconds(40))
        #expect(provider.base.requests.filter(Self.isLume).count == 1)
        #expect(try await Self.detail(company, lume).messages.last?.text == "Você parou o Lume: o pedido a Titã ficou sem resposta.")
        #expect(try await !Self.detail(company, general.conversation.id).messages.contains { $0.author == .agent(Self.tita) })
    }

    @Test("Parar na Geral o agente que atendia o Lume avisa a conversa com o Lume, que não conclui sozinho")
    func stopInGeneralTellsLume() async throws {
        let (company, provider, database) = try await Self.company(
            route: { Self.isLume($0) ? Self.lume("Vou pedir à Titã.", asking: "Titã") : Self.turn("Oi.", in: "c2") },
            holding: { Self.isTurn(of: "Titã", $0) }
        )
        let lume = try Self.conversation(await company.handle(.lumeConversation)).conversation.id
        _ = await company.handle(.send(conversation: lume, text: "Peça um oi à Titã."))
        try await Self.calls(provider, 1) { Self.isTurn(of: "Titã", $0) }
        let general = try Self.conversation(await company.handle(.directConversation(Self.tita))).conversation.id

        let stopped = try Self.conversation(await company.handle(.stopConversation(general)))
        #expect(!stopped.isThinking)
        #expect(stopped.messages.last?.text == "Você parou Titã.")
        let talk = try await Self.detail(company, lume)
        #expect(talk.messages.last?.text == "Você parou Titã antes da resposta ao pedido do Lume.")
        #expect(!talk.isThinking)
        #expect(try await database.pendings.waiting().isEmpty)

        await provider.gate.open()
        try await Task.sleep(for: .milliseconds(40))
        #expect(provider.base.requests.filter(Self.isLume).count == 1)
        #expect(try await !Self.snapshot(company).lumeIsThinking)
    }

    @Test("Parar na conversa de equipe tira do turno quem respondia ali; o que o agente tinha para outra conversa roda num turno novo")
    func stopRestartsOtherWork() async throws {
        let (company, provider, _) = try await Self.company(
            [Self.turn("Do tema."), Self.turn("Da direta.", in: "c2")], shift: true, holding: { _ in true }
        )
        let team = try Self.conversation(await company.handle(.openConversation(topic: "Tema", text: "@Titã, veja isto."))).conversation.id
        try await Self.calls(provider, 1)
        // A fala na direta chega com o turno da equipe em andamento: espera por ele.
        let general = try Self.conversation(await company.handle(.directConversation(Self.tita))).conversation.id
        _ = await company.handle(.send(conversation: general, text: "E isto?"))

        let stopped = try Self.conversation(await company.handle(.stopConversation(team)))
        #expect(!stopped.isThinking)
        #expect(stopped.messages.last?.text == "Você parou Titã.")
        // O turno novo é só da conversa direta.
        try await Self.calls(provider, 2)
        #expect(try await Self.detail(company, general).working == [Self.tita])
        await provider.gate.open()
        try await Self.quiet(company)
        #expect(try await Self.detail(company, general).messages.last?.text == "Da direta.")
        #expect(try await !Self.detail(company, team).messages.contains { $0.author == .agent(Self.tita) })
        #expect(provider.base.requests.count == 2)
    }

    @Test("Parar numa conversa cuja fala chegou depois de o turno começar descarta só ela: o turno em andamento, que é de outra conversa, vai até o fim")
    func stopKeepsOtherWork() async throws {
        let (company, provider, database) = try await Self.company([Self.turn("Do tema.")], shift: true, holding: { _ in true })
        let team = try Self.conversation(await company.handle(.openConversation(topic: "Tema", text: "@Titã, veja isto."))).conversation.id
        try await Self.calls(provider, 1)
        let general = try Self.conversation(await company.handle(.directConversation(Self.tita))).conversation.id
        _ = await company.handle(.send(conversation: general, text: "E isto?"))

        let stopped = try Self.conversation(await company.handle(.stopConversation(general)))
        #expect(!stopped.isThinking)
        #expect(stopped.messages.map(\.text) == ["E isto?", "Você parou Titã."])
        #expect(try await Self.detail(company, team).working == [Self.tita])
        #expect(try await database.pendings.waiting().count == 1)

        await provider.gate.open()
        try await Self.quiet(company)
        #expect(try await Self.detail(company, team).messages.last?.text == "Do tema.")
        #expect(provider.base.requests.count == 1)
    }
}
