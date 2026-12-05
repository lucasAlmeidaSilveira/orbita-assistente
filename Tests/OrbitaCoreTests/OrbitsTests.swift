import Foundation
import Testing
@testable import OrbitaCore

/// O que a tela Órbitas tira do retrato: quem divide conversa com quem e quem responde a quem.
@Suite("Empresa: ligações e chamadas")
struct OrbitsTests {
    private static let date = Date(timeIntervalSince1970: 1_796_212_800)
    private static let ceres = AgentID("ceres"), tita = AgentID("tita"), io = AgentID("io"), europa = AgentID("europa")

    private static func agent(_ planet: String) -> Agent {
        Agent(id: AgentID(planet: planet), planet: planet, role: "Cargo", context: "Contexto.", createdAt: date)
    }

    private static func talk(_ number: Int, _ participants: [AgentID], at offset: TimeInterval) -> ConversationSummary {
        ConversationSummary(conversation: Conversation(
            number: number, kind: .team(topic: "Tema \(number)"), participants: participants,
            createdAt: date, updatedAt: date.addingTimeInterval(offset)
        ))
    }

    @Test("O par não tem ordem e diz quem é o outro lado")
    func pair() {
        #expect(AgentPair(Self.tita, Self.ceres) == AgentPair(Self.ceres, Self.tita))
        let pair = AgentPair(Self.tita, Self.ceres)
        #expect(pair.first == Self.ceres)
        #expect(pair.other(than: Self.ceres) == Self.tita)
        #expect(pair.other(than: Self.io) == nil)
        #expect(pair.contains(Self.tita) && !pair.contains(Self.io))
        #expect(AgentCall(from: Self.tita, to: Self.ceres, conversation: UUID()).pair == pair)
    }

    @Test("A ligação sai de quem está na mesma conversa de equipe, da mais recente para a mais antiga")
    func relations() {
        let direct = ConversationSummary(conversation: Conversation(number: 9, kind: .direct(Self.io), createdAt: Self.date))
        let snapshot = CompanySnapshot(
            agents: ["Ceres", "Titã", "Io"].map(Self.agent),
            // Como o Helper manda: da mais recente para a mais antiga.
            conversations: [
                Self.talk(3, [Self.ceres, Self.tita], at: 300), direct, Self.talk(2, [Self.ceres, Self.tita, Self.io], at: 200),
                // A Europa saiu da equipe, e uma conversa de um só não liga ninguém.
                Self.talk(1, [Self.io, Self.europa], at: 100), Self.talk(4, [Self.io], at: 50),
            ]
        )
        let relations = snapshot.relations
        #expect(relations.map(\.pair) == [AgentPair(Self.ceres, Self.tita), AgentPair(Self.ceres, Self.io), AgentPair(Self.tita, Self.io)])
        #expect(relations[0].conversations.map(\.number) == [3, 2])
        #expect(relations[0].lastAt == Self.date.addingTimeInterval(300))
        #expect(relations[1].conversations.map(\.number) == [2])
        #expect(CompanySnapshot(agents: [Self.agent("Io")]).relations.isEmpty)
    }

    @Test("As chamadas vão e voltam no JSON, e a de quem saiu da equipe não vale")
    func calls() throws {
        let conversation = UUID()
        let snapshot = CompanySnapshot(
            agents: ["Ceres", "Titã"].map(Self.agent),
            calls: [
                AgentCall(from: Self.ceres, to: Self.tita, conversation: conversation),
                AgentCall(from: Self.europa, to: Self.tita, conversation: conversation),
            ]
        )
        let back = try OrbitaJSON.decode(CompanySnapshot.self, from: try OrbitaJSON.encode(snapshot))
        #expect(back == snapshot)
        #expect(back.liveCalls == [AgentCall(from: Self.ceres, to: Self.tita, conversation: conversation)])
    }
}
