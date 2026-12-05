import Foundation
import Testing
import OrbitaCore
@testable import OrbitaStore

/// As tabelas da empresa: agentes, conversas e mensagens, propostas, pendências e turnos.
@Suite("Empresa: banco")
struct CompanyStoreTests {
    private static let date = Date(timeIntervalSince1970: 1_796_212_800)

    private static func agent(_ planet: String, at offset: TimeInterval = 0) -> Agent {
        Agent(id: AgentID(planet: planet), planet: planet, role: "Cargo", context: "Contexto.", createdAt: date.addingTimeInterval(offset))
    }

    @Test("Agentes voltam na ordem de criação, e gravar de novo troca a ficha")
    func agents() async throws {
        let database = try OrbitaDatabase.inMemory()
        try await database.agents.upsert(Self.agent("Titã", at: 10))
        try await database.agents.upsert(Self.agent("Ceres"))
        var tita = Self.agent("Titã", at: 10)
        tita.context = "Outro."
        tita.version = 2
        try await database.agents.upsert(tita)
        let all = try await database.agents.all()
        #expect(all.map(\.planet) == ["Ceres", "Titã"])
        #expect(all.last == tita)
    }

    @Test("A conversa do Lume é uma só, a direta é uma por agente, e os números seguem")
    func conversations() async throws {
        let database = try OrbitaDatabase.inMemory()
        let lume = try await database.conversations.open(.lume, now: Self.date)
        let again = try await database.conversations.open(.lume, now: Self.date.addingTimeInterval(60))
        #expect(again == lume)
        let tita = try await database.conversations.open(.direct(AgentID("tita")), now: Self.date)
        let io = try await database.conversations.open(.direct(AgentID("io")), now: Self.date)
        let numbers: [Int] = [lume.number, tita.number, io.number]
        #expect(numbers == [1, 2, 3])
        #expect(try await database.conversations.open(.direct(AgentID("tita")), now: Self.date) == tita)
        #expect(try await database.conversations.get(io.id) == io)
        #expect(try await database.conversations.get(UUID()) == nil)
    }

    @Test("Mensagens ficam na ordem em que entram, e a conversa sobe na lista")
    func messages() async throws {
        let database = try OrbitaDatabase.inMemory()
        let lume = try await database.conversations.open(.lume, now: Self.date)
        let tita = try await database.conversations.open(.direct(AgentID("tita")), now: Self.date)
        // As três com a mesma hora: a ordem é a de inserção.
        for text in ["um", "dois", "três"] {
            try await database.conversations.append(ConversationMessage(conversationID: tita.id, author: .user, text: text, createdAt: Self.date))
        }
        let later = Self.date.addingTimeInterval(30)
        try await database.conversations.append(
            ConversationMessage(conversationID: lume.id, author: .lume, text: "Oi.", mentions: [AgentID("tita")], createdAt: later)
        )
        #expect(try await database.conversations.messages(of: tita.id, limit: 10).map(\.text) == ["um", "dois", "três"])
        #expect(try await database.conversations.messages(of: tita.id, limit: 2).map(\.text) == ["dois", "três"])
        let all = try await database.conversations.all()
        #expect(all.map(\.id) == [lume.id, tita.id])
        #expect(all.first?.updatedAt == later)
        let last = try await database.conversations.lastMessages()
        #expect(last[tita.id]?.text == "três")
        #expect(last[lume.id]?.mentions == [AgentID("tita")])

        try await database.conversations.setState(.paused, of: tita.id)
        #expect(try await database.conversations.get(tita.id)?.state == .paused)

        try await database.conversations.clear(lume.id)
        #expect(try await database.conversations.messages(of: lume.id, limit: 10).isEmpty)
        #expect(try await database.conversations.get(lume.id) != nil)
    }

    @Test("Nada altera uma mensagem nem um turno gravados")
    func appendOnly() async throws {
        let database = try OrbitaDatabase.inMemory()
        let lume = try await database.conversations.open(.lume, now: Self.date)
        try await database.conversations.append(ConversationMessage(conversationID: lume.id, author: .user, text: "Oi.", createdAt: Self.date))
        try await database.turns.insert(AgentTurn(agent: AgentID("tita"), pendings: [], model: "m", startedAt: Self.date, endedAt: Self.date, outcome: .ok))
        await #expect(throws: (any Error).self) {
            try await database.queue.write { try $0.execute(sql: "UPDATE conversation_messages SET json = '{}'") }
        }
        await #expect(throws: (any Error).self) {
            try await database.queue.write { try $0.execute(sql: "UPDATE turns SET json = '{}'") }
        }
    }

    @Test("Uma proposta só é respondida uma vez")
    func proposals() async throws {
        let database = try OrbitaDatabase.inMemory()
        let lume = try await database.conversations.open(.lume, now: Self.date)
        let first = Proposal(
            conversationID: lume.id, author: .lume, kind: .editManual("Somos três."),
            title: "Editar o manual", detail: "Troca o texto.", createdAt: Self.date
        )
        let second = Proposal(
            conversationID: lume.id, author: .lume,
            kind: .createAgent(AgentDraft(planet: "Io", role: "Dev", context: "Desenvolve.")),
            title: "Criar Io", detail: "Dev.", createdAt: Self.date.addingTimeInterval(1)
        )
        try await database.proposals.insert(first)
        try await database.proposals.insert(second)
        #expect(try await database.proposals.pending().map(\.id) == [first.id, second.id])

        let answered = Self.date.addingTimeInterval(90)
        let closed = try await database.proposals.resolve(first.id, as: .failed, note: "Não deu.", at: answered)
        #expect(closed?.state == .failed)
        #expect(closed?.note == "Não deu.")
        #expect(closed?.resolvedAt == answered)
        #expect(try await database.proposals.resolve(first.id, as: .approved, at: answered) == nil)
        #expect(try await database.proposals.get(first.id)?.state == .failed)
        #expect(try await database.proposals.pending().map(\.id) == [second.id])
        #expect(try await database.proposals.all(of: lume.id).map(\.state) == [.failed, .pending])
    }

    @Test("Pendências esperam até um turno consumi-las, e o turno fica registrado")
    func pendingsAndTurns() async throws {
        let database = try OrbitaDatabase.inMemory()
        let tita = AgentID("tita")
        let conversation = UUID()
        let first = Pending(agent: tita, reason: .directMessage(conversation: conversation, message: UUID()), createdAt: Self.date)
        let second = Pending(agent: tita, reason: .directMessage(conversation: conversation, message: UUID()), createdAt: Self.date.addingTimeInterval(5))
        let other = Pending(agent: AgentID("io"), reason: .directMessage(conversation: UUID(), message: UUID()), createdAt: Self.date)
        for pending in [second, first, other] { try await database.pendings.insert(pending) }
        #expect(try await database.pendings.waiting(for: tita).map(\.id) == [first.id, second.id])
        #expect(try await database.pendings.waiting().count == 3)

        let turn = AgentTurn(
            agent: tita, pendings: [first.id], model: "claude-sonnet-5-5", startedAt: Self.date, endedAt: Self.date.addingTimeInterval(8),
            outcome: .failed("Sem resposta."), rejections: ["c9 não existe"], usage: UsageTotals(calls: 1, inputTokens: 10, outputTokens: 2)
        )
        try await database.pendings.consume([first.id], by: turn.id)
        try await database.turns.insert(turn)
        #expect(try await database.pendings.waiting(for: tita).map(\.id) == [second.id])
        #expect(try await database.turns.recent(of: tita, limit: 5) == [turn])

        // A consumida sai na limpeza; a que espera fica, mesmo antiga.
        try await database.pendings.prune(before: Self.date.addingTimeInterval(3600))
        #expect(try await database.pendings.waiting().count == 2)
        try await database.turns.prune(before: Self.date.addingTimeInterval(3600))
        #expect(try await database.turns.recent(of: tita, limit: 5).isEmpty)
    }

    @Test("Apagar um agente leva a conversa direta, as propostas dela e as pendências")
    func deleteAgent() async throws {
        let database = try OrbitaDatabase.inMemory()
        let tita = Self.agent("Titã")
        try await database.agents.upsert(tita)
        try await database.agents.upsert(Self.agent("Io", at: 1))
        let direct = try await database.conversations.open(.direct(tita.id), now: Self.date)
        let kept = try await database.conversations.open(.direct(AgentID("io")), now: Self.date)
        try await database.conversations.append(ConversationMessage(conversationID: direct.id, author: .user, text: "Oi.", createdAt: Self.date))
        try await database.proposals.insert(Proposal(
            conversationID: direct.id, author: .agent(tita.id), kind: .editManual("x"), title: "t", detail: "d", createdAt: Self.date
        ))
        try await database.pendings.insert(Pending(agent: tita.id, reason: .directMessage(conversation: direct.id, message: UUID()), createdAt: Self.date))

        #expect(try await database.agents.delete(tita.id))
        #expect(try await database.agents.all().map(\.planet) == ["Io"])
        #expect(try await database.conversations.get(direct.id) == nil)
        #expect(try await database.conversations.messages(of: direct.id, limit: 10).isEmpty)
        #expect(try await database.proposals.pending().isEmpty)
        #expect(try await database.pendings.waiting().isEmpty)
        #expect(try await database.conversations.get(kept.id) != nil)
        #expect(try await database.agents.delete(tita.id) == false)
    }
}
