import Foundation
import Testing
import OrbitaCore
import OrbitaProviders
import OrbitaStore
@testable import OrbitaRuntime

/// O horário em que o expediente liga sozinho: na hora, com o Mac de volta no mesmo dia, e nunca por
/// cima do que o usuário desligou depois.
@Suite("Empresa: expediente no horário")
struct CompanyShiftStartTests {
    private struct Timeout: Error {}

    /// Um relógio que só anda quando o teste manda: cada espera termina quando ele passa da hora dela.
    private final class Clock: @unchecked Sendable {
        private let lock = NSLock()
        private var date: Date
        private var asked = 0

        init(_ date: Date) { self.date = date }

        var now: Date { lock.withLock { date } }
        /// Quantas esperas já foram pedidas: diz ao teste que a tarefa voltou a dormir.
        var waits: Int { lock.withLock { asked } }
        func set(_ date: Date) { lock.withLock { self.date = date } }

        func sleep(_ duration: Duration) async throws {
            let until = lock.withLock {
                asked += 1
                return date.addingTimeInterval(Double(duration.components.seconds) + Double(duration.components.attoseconds) / 1e18)
            }
            while now < until { try await Task.sleep(for: .milliseconds(1)) }
        }
    }

    private static let calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "America/Sao_Paulo")!
        return calendar
    }()

    /// Dezembro de 2026: o dia 2 é quarta, o 4 é sexta, o 5 é sábado e o 7 é segunda.
    private static func at(_ day: Int, _ hour: Int, _ minute: Int = 0) -> Date {
        calendar.date(from: DateComponents(year: 2026, month: 12, day: day, hour: hour, minute: minute))!
    }

    private static let tita = Agent(id: AgentID("tita"), planet: "Titã", role: "Prompts", context: "Você é a Titã.", createdAt: testDate)
    private static let weekdaysAt8 = "0 8 * * 1-5"

    private static func company(_ clock: Clock, database: OrbitaDatabase) async throws -> Company {
        let provider = FixtureProvider([], route: { _ in
            .json(#"{"messages":[],"newConversations":[],"demandUpdates":[],"newDemands":[],"proposals":[],"memory":{"update":false,"text":""}}"#)
        })
        let company = Company(
            database: database, provider: provider, calendar: calendar, codeTools: .accepting,
            now: { clock.now }, schedulerSleep: { try await clock.sleep($0) }
        )
        try await company.start()
        return company
    }

    private static func snapshot(_ response: CompanyResponse) throws -> CompanySnapshot {
        guard case .snapshot(let snapshot) = response else { throw Timeout() }
        return snapshot
    }

    private static func isOn(_ company: Company) async throws -> Bool {
        try snapshot(await company.handle(.snapshot)).shiftIsOn
    }

    /// Avança o relógio e espera a tarefa refazer a conta e voltar a dormir.
    private static func move(_ clock: Clock, to date: Date) async throws {
        let before = clock.waits
        clock.set(date)
        try await eventually { clock.waits > before }
    }

    @Test("Na hora marcada o expediente liga e quem tem pendência guardada trabalha; desligado depois, só religa no próximo dia do horário")
    func startsOnTime() async throws {
        let database = try OrbitaDatabase.inMemory()
        try await database.agents.upsert(Self.tita)
        let conversation = try await database.conversations.open(.direct(Self.tita.id), now: testDate)
        try await database.pendings.insert(
            Pending(agent: Self.tita.id, reason: .routine(conversation: conversation.id, at: testDate), createdAt: testDate)
        )
        let clock = Clock(Self.at(2, 7))
        let company = try await Self.company(clock, database: database)
        let marked = try Self.snapshot(await company.handle(.setShiftStart(Self.weekdaysAt8)))
        #expect(marked.shiftStart == Self.weekdaysAt8)
        #expect(marked.shiftIsOn == false)
        try await eventually { clock.waits == 1 }

        try await Self.move(clock, to: Self.at(2, 7, 59))
        #expect(try await Self.isOn(company) == false)
        #expect(try await database.pendings.waiting().count == 1)

        try await Self.move(clock, to: Self.at(2, 8, 1))
        #expect(try await Self.isOn(company))
        try await eventually { try await database.pendings.waiting().isEmpty }

        // O usuário desligou: nem a tarefa nem o Helper reiniciado religam no mesmo dia.
        _ = await company.handle(.setShift(false))
        try await Self.move(clock, to: Self.at(2, 12))
        #expect(try await Self.isOn(company) == false)
        await company.stop()
        let waits = clock.waits
        let again = try await Self.company(clock, database: database)
        try await eventually { clock.waits > waits }
        #expect(try Self.snapshot(await again.handle(.snapshot)).shiftStart == Self.weekdaysAt8)
        #expect(try await Self.isOn(again) == false)

        try await Self.move(clock, to: Self.at(3, 8, 1))
        #expect(try await Self.isOn(again))
        await again.stop()
    }

    @Test("Com o Mac desligado ou dormindo na hora, liga na volta se ainda for o mesmo dia; a hora de um dia anterior não liga")
    func catchesUpOnTheSameDay() async throws {
        let database = try OrbitaDatabase.inMemory()
        let clock = Clock(Self.at(3, 20))
        let company = try await Self.company(clock, database: database)
        _ = await company.handle(.setShiftStart(Self.weekdaysAt8))
        await company.stop()

        // O Mac ligou na sexta às 10h: a hora das 8h de hoje ainda vale.
        clock.set(Self.at(4, 10))
        let friday = try await Self.company(clock, database: database)
        try await eventually { try await Self.isOn(friday) }
        _ = await friday.handle(.setShift(false))
        await friday.stop()

        // Marcado na quinta e o Mac só voltou no sábado: a hora de sexta passou.
        try await database.settings.set(
            try OrbitaJSON.encodeString(ShiftStart(cron: Self.weekdaysAt8, since: Self.at(3, 20))), for: Company.shiftStartKey
        )
        clock.set(Self.at(5, 10))
        let waits = clock.waits
        let saturday = try await Self.company(clock, database: database)
        try await eventually { clock.waits > waits }
        #expect(try await Self.isOn(saturday) == false)

        // Dormindo desde o sábado, acorda na segunda depois da hora.
        try await Self.move(clock, to: Self.at(7, 9, 30))
        #expect(try await Self.isOn(saturday))
        await saturday.stop()
    }

    @Test("A hora que já passou no dia em que foi marcada espera a próxima; tirar o horário cancela, e um que não cabe na tela é recusado")
    func settingIt() async throws {
        let database = try OrbitaDatabase.inMemory()
        let clock = Clock(Self.at(2, 9))
        let company = try await Self.company(clock, database: database)
        _ = await company.handle(.setShiftStart(Self.weekdaysAt8))
        try await eventually { clock.waits == 1 }
        #expect(try await Self.isOn(company) == false)

        // Trocar a hora para uma que ainda vem vale hoje.
        _ = await company.handle(.setShiftStart("30 9 * * *"))
        try await eventually { clock.waits == 2 }
        guard case .failure = await company.handle(.setShiftStart("0 9,18 * * *")) else { throw Timeout() }
        #expect(try Self.snapshot(await company.handle(.snapshot)).shiftStart == "30 9 * * *")
        try await Self.move(clock, to: Self.at(2, 9, 31))
        #expect(try await Self.isOn(company))

        _ = await company.handle(.setShift(false))
        #expect(try Self.snapshot(await company.handle(.setShiftStart(nil))).shiftStart == nil)
        #expect(await company.shiftStartTask == nil)
        clock.set(Self.at(3, 12))
        await company.stop()
        let again = try await Self.company(clock, database: database)
        #expect(try Self.snapshot(await again.handle(.snapshot)).shiftStart == nil)
        #expect(await again.shiftStartTask == nil)
        #expect(try await Self.isOn(again) == false)
        await again.stop()
    }

    @Test("A próxima hora: estritamente depois da última atendida, a partir de hoje, e sem ficar presa num relógio que estava adiantado")
    func next() {
        func next(_ since: Date, _ now: Date) -> Date? {
            ShiftStart(cron: Self.weekdaysAt8, since: since).next(now: now, calendar: Self.calendar)
        }
        #expect(next(Self.at(2, 7), Self.at(2, 7, 30)) == Self.at(2, 8))
        #expect(next(Self.at(2, 8), Self.at(2, 8)) == Self.at(3, 8))
        #expect(next(Self.at(1, 8), Self.at(2, 10)) == Self.at(2, 8))
        #expect(next(Self.at(3, 20), Self.at(5, 10)) == Self.at(7, 8))
        #expect(next(Self.at(30, 8), Self.at(2, 7)) == Self.at(2, 8))
        #expect(ShiftStart(cron: "0 0 * * *", since: Self.at(1, 12)).next(now: Self.at(2, 1), calendar: Self.calendar) == Self.at(2, 0))
    }
}
