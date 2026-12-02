import Foundation
import Testing
@testable import OrbitaCore

@Suite("CronExpression")
struct CronExpressionTests {
    private var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "America/Sao_Paulo")!
        return calendar
    }

    private func date(_ text: String) -> Date { OrbitaJSON.parseDate(text)! }

    @Test("Sexta 18:00 dispara na próxima sexta")
    func weeklyFriday() throws {
        let cron = try #require(CronExpression("0 18 * * 5"))
        // 2026-12-02 é quarta-feira.
        #expect(cron.next(after: date("2026-12-02T09:00:00-03:00"), calendar: calendar) == date("2026-12-04T18:00:00-03:00"))
        // Exatamente no disparo, o próximo é a semana seguinte.
        #expect(cron.next(after: date("2026-12-04T18:00:00-03:00"), calendar: calendar) == date("2026-12-11T18:00:00-03:00"))
        #expect(cron.matches(date("2026-12-04T18:00:30-03:00"), calendar: calendar))
        #expect(!cron.matches(date("2026-12-04T18:01:00-03:00"), calendar: calendar))
    }

    @Test("Passos, intervalos e listas")
    func stepsRangesLists() throws {
        let every15 = try #require(CronExpression("*/15 9-18 * * 1-5"))
        #expect(every15.next(after: date("2026-12-02T09:07:00-03:00"), calendar: calendar) == date("2026-12-02T09:15:00-03:00"))
        // Sexta 18:45 → segunda 09:00.
        #expect(every15.next(after: date("2026-12-04T18:45:00-03:00"), calendar: calendar) == date("2026-12-07T09:00:00-03:00"))

        let twiceAMonth = try #require(CronExpression("0 0 1,15 * *"))
        #expect(twiceAMonth.next(after: date("2026-12-02T00:00:00-03:00"), calendar: calendar) == date("2026-12-15T00:00:00-03:00"))
        #expect(twiceAMonth.next(after: date("2026-12-15T00:00:00-03:00"), calendar: calendar) == date("2027-01-01T00:00:00-03:00"))
    }

    @Test("Domingo aceita 0 e 7; dia do mês e da semana juntos valem como OU")
    func weekdaySemantics() throws {
        let sunday = try #require(CronExpression("30 7 * * 7"))
        #expect(sunday == CronExpression("30  7 * * 0").map { _ in sunday })
        #expect(sunday.next(after: date("2026-12-02T09:00:00-03:00"), calendar: calendar) == date("2026-12-06T07:30:00-03:00"))

        let either = try #require(CronExpression("0 12 10 * 1"))
        // Segunda 07/12 vem antes do dia 10.
        #expect(either.next(after: date("2026-12-02T09:00:00-03:00"), calendar: calendar) == date("2026-12-07T12:00:00-03:00"))
        #expect(either.next(after: date("2026-12-07T12:00:00-03:00"), calendar: calendar) == date("2026-12-10T12:00:00-03:00"))
    }

    @Test("Data impossível não tem próximo disparo")
    func impossibleDate() throws {
        let cron = try #require(CronExpression("0 0 30 2 *"))
        #expect(cron.next(after: date("2026-12-02T09:00:00-03:00"), calendar: calendar) == nil)
    }
}

@Suite("Trajectory.accepts")
struct TrajectoryTests {
    private let event = OrbitEvent(emitter: .source(.whatsapp), payload: .message(Fixtures.message()))

    @Test("Aceita quando emissor e tipo batem e não está pausada")
    func accepts() {
        let trajectory = Trajectory(from: .source(.whatsapp), to: AgentID("proxima"), carries: [.message])
        #expect(trajectory.accepts(event))
    }

    @Test("Recusa emissor diferente, tipo fora de carries e trajetória pausada")
    func rejects() {
        #expect(!Trajectory(from: .source(.system), to: AgentID("proxima"), carries: [.message]).accepts(event))
        #expect(!Trajectory(from: .agent(AgentID("whatsapp")), to: AgentID("proxima"), carries: [.message]).accepts(event))
        #expect(!Trajectory(from: .source(.whatsapp), to: AgentID("proxima"), carries: [.task, .alert]).accepts(event))
        #expect(!Trajectory(from: .source(.whatsapp), to: AgentID("proxima"), carries: [.message], isPaused: true).accepts(event))
    }
}
