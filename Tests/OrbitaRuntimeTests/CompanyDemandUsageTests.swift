import Foundation
import Testing
import OrbitaCore
import OrbitaProviders
import OrbitaStore
@testable import OrbitaRuntime

/// O consumo por demanda: cada turno registra as demandas de que tratou, e o relatório soma.
/// É medida: nada segura um turno por causa dela.
@Suite("Empresa: consumo por demanda")
struct CompanyDemandUsageTests {
    private struct Timeout: Error {}

    private static var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "America/Sao_Paulo")!
        return calendar
    }

    private static let io = AgentID(planet: "Io")

    private static func quiet(_ company: Company) async throws {
        for _ in 0..<2_000 {
            guard case .snapshot(let snapshot) = await company.handle(.snapshot) else { throw Timeout() }
            if !snapshot.lumeIsThinking, !snapshot.activity.values.contains(where: \.isBusy) {
                _ = await company.handle(.setShift(snapshot.shiftIsOn))
                return
            }
            try await Task.sleep(for: .milliseconds(3))
        }
        throw Timeout()
    }

    private static func report(_ company: Company) async throws -> UsageReport {
        guard case .usage(let report) = await company.handle(.usage) else { throw Timeout() }
        return report
    }

    @Test("O turno registra as demandas das conversas dele, e o relatório soma por demanda, da que mais gastou para a que menos; a conversa direta sem demanda não entra")
    func spendingByDemand() async throws {
        let database = try OrbitaDatabase.inMemory()
        try await database.agents.upsert(Agent(id: Self.io, planet: "Io", role: "Cargo de Io", context: "Você é Io.", createdAt: testDate))
        let provider = FixtureProvider([], route: { request in
            let reference = request.user.contains("<conversa ref=\"c2\"") ? "c2" : request.user.contains("<conversa ref=\"c3\"") ? "c3" : "c1"
            return .json(#"{"messages":[{"conversation":"\#(reference)","text":"Feito.","mentions":[]}],"memory":{"update":false,"text":""}}"#)
        })
        let company = Company(database: database, provider: provider, calendar: Self.calendar, codeTools: .accepting, now: { testDate })
        try await company.start()
        _ = await company.handle(.setShift(true))

        // Uma conversa direta, sem demanda: o turno dela não entra na conta de nenhuma.
        guard case .conversation(let direct) = await company.handle(.directConversation(Self.io)) else { throw Timeout() }
        _ = await company.handle(.send(conversation: direct.conversation.id, text: "Oi."))
        try await Self.quiet(company)
        #expect(try await Self.report(company).demands.isEmpty)

        guard case .conversation(let first) = await company.handle(.createDemand(DemandDraft(title: "Página de ajuda", assignee: Self.io))),
              case .conversation(let second) = await company.handle(.createDemand(DemandDraft(title: "Relatório", assignee: Self.io)))
        else { throw Timeout() }
        try await Self.quiet(company)
        // Mais um turno só na primeira.
        _ = await company.handle(.send(conversation: first.conversation.id, text: "@Io e o rodapé?"))
        try await Self.quiet(company)

        let turns = try await database.turns.recent(of: Self.io, limit: 10)
        let firstID = try #require(first.demand?.id), secondID = try #require(second.demand?.id)
        #expect(turns.last?.demands == [])
        #expect(turns.first?.demands == [firstID])
        #expect(Set(turns.flatMap(\.demands)) == [firstID, secondID])

        let spent = try await database.turns.spending()
        let total = turns.filter { !$0.demands.isEmpty }.reduce(0) { $0 + $1.usage.tokens }
        #expect(total > 0 && (spent[firstID]?.tokens ?? 0) + (spent[secondID]?.tokens ?? 0) <= total)
        #expect((spent[firstID]?.tokens ?? 0) + (spent[secondID]?.tokens ?? 0) > total - turns.count)

        let report = try await Self.report(company)
        #expect(report.demands.map(\.demand) == [firstID, secondID])
        #expect(report.demands.first?.title == "Página de ajuda" && report.demands.first?.number == first.demand?.number)
        #expect(report.demands.first?.turns == spent[firstID]?.turns && (report.demands.first?.tokens ?? 0) > (report.demands.last?.tokens ?? 0))
        // O relatório atravessa o XPC como JSON, e o de antes das demandas abre sem elas.
        #expect(try OrbitaJSON.decode(UsageReport.self, from: try OrbitaJSON.encodeString(report)) == report)
        #expect(try OrbitaJSON.decode(UsageReport.self, from: #"{"lines":[]}"#).demands.isEmpty)
        await company.stop()
    }

    @Test("O relatório soma os turnos de cada agente nos últimos 7 dias e conta as revisões com veredito, e quantas voltaram a quem fez")
    func spendingByAgent() async throws {
        let database = try OrbitaDatabase.inMemory()
        let europa = AgentID(planet: "Europa"), titan = AgentID(planet: "Titã")
        try await database.agents.upsert(Agent(id: Self.io, planet: "Io", role: "Cargo de Io", context: "Você é Io.", createdAt: testDate))
        try await database.agents.upsert(Agent(
            id: europa, planet: "Europa", role: "Revisão", context: "Você é Europa.", skills: [.review], createdAt: testDate.addingTimeInterval(1)
        ))
        try await database.agents.upsert(Agent(
            id: titan, planet: "Titã", role: "Cargo de Titã", context: "Você é Titã.", createdAt: testDate.addingTimeInterval(2)
        ))

        func turn(_ agent: AgentID, daysAgo: Double, tokens: Int, calls: Int = 1) -> AgentTurn {
            let start = testDate.addingTimeInterval(-daysAgo * 86_400)
            return AgentTurn(
                agent: agent, pendings: [], model: "m", startedAt: start, endedAt: start, outcome: .ok,
                usage: UsageTotals(calls: calls, inputTokens: tokens)
            )
        }
        // Do Io: dois turnos na semana e um de antes dela. De quem saiu da equipe: fora da lista.
        for stored in [
            turn(Self.io, daysAgo: 0.5, tokens: 1_000, calls: 2), turn(Self.io, daysAgo: 6.9, tokens: 500),
            turn(Self.io, daysAgo: 7.5, tokens: 90_000), turn(europa, daysAgo: 1, tokens: 300),
            turn(AgentID(planet: "Mercúrio"), daysAgo: 1, tokens: 70_000),
        ] {
            try await database.turns.insert(stored)
        }

        func review(_ state: DemandReview.State, rounds: Int = 1, daysAgo: Double = 1, by reviewer: AgentID = europa) -> DemandReview {
            DemandReview(reviewer: reviewer, state: state, rounds: rounds, updatedAt: testDate.addingTimeInterval(-daysAgo * 86_400))
        }
        // Da Europa, na semana: uma aprovada de primeira, uma aprovada na segunda rodada (voltou uma
        // vez) e uma com mudança pedida. Ficam de fora a que ainda espera, a que não saiu e a antiga.
        let reviews: [DemandReview?] = [
            review(.approved), review(.approved, rounds: 2), review(.changes), review(.waiting), review(.skipped),
            review(.changes, daysAgo: 9), nil,
        ]
        for (index, review) in reviews.enumerated() {
            let conversation = Conversation(kind: .team(topic: "Demanda \(index)"))
            _ = try await database.demands.create(
                Demand(title: "Demanda \(index)", origin: .user, assignee: Self.io, conversationID: conversation.id, createdAt: testDate, review: review),
                conversation: conversation
            )
        }
        #expect(try await database.demands.reviewed().count == reviews.count - 1)

        let company = Company(database: database, provider: FixtureProvider([]), calendar: Self.calendar, codeTools: .accepting, now: { testDate })
        try await company.start()
        let report = try await Self.report(company)
        // Na ordem da equipe, com quem não teve turno.
        #expect(report.week == [
            UsageReport.AgentLine(account: Self.io, tokens: 1_500, calls: 3, turns: 2),
            UsageReport.AgentLine(account: europa, tokens: 300, calls: 1, turns: 1, reviews: 3, changes: 2),
            UsageReport.AgentLine(account: titan, tokens: 0, calls: 0, turns: 0),
        ])
        // O relatório atravessa o XPC como JSON, e o de antes do consumo por agente abre sem ele.
        #expect(try OrbitaJSON.decode(UsageReport.self, from: try OrbitaJSON.encodeString(report)) == report)
        #expect(try OrbitaJSON.decode(UsageReport.self, from: #"{"lines":[],"demands":[]}"#).week.isEmpty)
        await company.stop()
    }

    @Test("O turno gravado antes do consumo por demanda abre sem demandas")
    func oldTurnDecodes() throws {
        let turn = AgentTurn(agent: Self.io, pendings: [], model: "m", startedAt: testDate, endedAt: testDate, outcome: .ok)
        var json = try OrbitaJSON.encodeString(turn)
        #expect(json.contains(#""demands":[]"#))
        json = json.replacingOccurrences(of: #""demands":[],"#, with: "").replacingOccurrences(of: #","demands":[]"#, with: "")
        #expect(!json.contains("demands"))
        #expect(try OrbitaJSON.decode(AgentTurn.self, from: json) == turn)
    }
}
