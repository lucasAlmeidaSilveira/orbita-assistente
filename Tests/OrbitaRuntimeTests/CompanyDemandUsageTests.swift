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
