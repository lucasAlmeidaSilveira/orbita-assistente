import Foundation
import Testing
@testable import OrbitaCore

/// Regras dos limites do plano. Os seis primeiros vieram de `UsageLimitTests` do Orbita antigo.
@Suite("Limites do plano do Claude Code")
struct PlanUsageTests {
    private let now = OrbitaJSON.parseDate("2026-12-01T18:00:00Z")!

    private func limit(_ kind: PlanLimit.Kind = .session, percent: Double, resetsIn seconds: TimeInterval?) -> PlanLimit {
        PlanLimit(id: "t", kind: kind, usedPercent: percent, resetsAt: seconds.map { now.addingTimeInterval($0) })
    }

    @Test("A porcentagem fica entre 0 e 100")
    func clampsPercent() {
        #expect(limit(percent: 140, resetsIn: nil).usedPercent == 100)
        #expect(limit(percent: -3, resetsIn: nil).usedPercent == 0)
    }

    @Test("Severidade em 70 e 90", arguments: [
        (0.0, PlanLimit.Severity.normal), (69.9, .normal), (70.0, .elevated),
        (89.9, .elevated), (90.0, .critical), (100.0, .critical),
    ])
    func severity(percent: Double, expected: PlanLimit.Severity) {
        #expect(limit(percent: percent, resetsIn: nil).severity == expected)
    }

    @Test("O tempo passado segue a janela de cada limite")
    func elapsedFraction() throws {
        // Falta uma hora da sessão de cinco: 80% da janela já passou.
        let session = limit(.session, percent: 10, resetsIn: 3600)
        #expect(abs(try #require(session.elapsedFraction(at: now)) - 0.8) < 0.0001)
        // Falta meia semana.
        let weekly = limit(.weeklyModel("Fable"), percent: 10, resetsIn: 3.5 * 86_400)
        #expect(abs(try #require(weekly.elapsedFraction(at: now)) - 0.5) < 0.0001)

        #expect(limit(.other("x"), percent: 10, resetsIn: 3600).elapsedFraction(at: now) == nil)
        #expect(limit(.session, percent: 10, resetsIn: nil).elapsedFraction(at: now) == nil)
    }

    @Test("Limite que passou da hora de reiniciar aparece vazio")
    func staleLimitReadsEmpty() {
        let stale = limit(percent: 80, resetsIn: -60).resolved(at: now)
        #expect(stale.usedPercent == 0)
        #expect(stale.resetsAt == nil)

        let live = limit(percent: 80, resetsIn: 60)
        #expect(live.resolved(at: now) == live)
    }

    @Test("O tempo até reiniciar nunca é negativo")
    func timeRemaining() {
        #expect(limit(percent: 1, resetsIn: -500).timeRemaining(at: now) == 0)
        #expect(limit(percent: 1, resetsIn: 90).timeRemaining(at: now) == 90)
    }

    @Test("A leitura acha o limite mais alto e o próximo reinício")
    func highestAndNextReset() {
        let usage = PlanUsage(
            limits: [limit(.session, percent: 9, resetsIn: 600), limit(.weekly, percent: 46, resetsIn: 3600), limit(.other("x"), percent: 1, resetsIn: -5)],
            plan: "max", fetchedAt: now
        )
        #expect(usage.highest?.kind == .weekly)
        #expect(usage.nextReset(after: now) == now.addingTimeInterval(600))
    }

    @Test("Critério de aceite: limite vencido aparece vazio no anel até a próxima leitura")
    func ringShowsStaleLimitAsEmpty() {
        let usage = PlanUsage(limits: [limit(.session, percent: 93, resetsIn: 60), limit(.weekly, percent: 40, resetsIn: 86_400)], plan: nil, fetchedAt: now)
        let state = PlanUsageState(isConnected: true, usage: usage)
        #expect(state.ringLimit(at: now)?.usedPercent == 93)
        // Dois minutos depois a sessão reiniciou; sem leitura nova, ela aparece vazia.
        let later = now.addingTimeInterval(120)
        #expect(state.ringLimit(at: later)?.kind == .session)
        #expect(state.ringLimit(at: later)?.usedPercent == 0)
    }

    @Test("O anel segue o limite escolhido e, sem ele, o mais alto")
    func ringFollowsPreference() {
        let usage = PlanUsage(limits: [limit(.session, percent: 12, resetsIn: 60), limit(.weekly, percent: 40, resetsIn: 60), limit(.weeklyModel("Fable"), percent: 71, resetsIn: 60)], plan: nil, fetchedAt: now)
        var state = PlanUsageState(isConnected: true, usage: usage)
        #expect(state.ringLimit(at: now)?.kind == .session)
        state.preferences.ringMetric = .weekly
        #expect(state.ringLimit(at: now)?.kind == .weekly)
        state.preferences.ringMetric = .highest
        #expect(state.ringLimit(at: now)?.kind == .weeklyModel("Fable"))

        // Sem a sessão na leitura, o anel da sessão segue o mais alto.
        state.preferences.ringMetric = .session
        state.usage = PlanUsage(limits: [limit(.weekly, percent: 40, resetsIn: 60)], plan: nil, fetchedAt: now)
        #expect(state.ringLimit(at: now)?.kind == .weekly)

        // Desconectado ou sem leitura, não há anel.
        #expect(PlanUsageState(isConnected: false, usage: usage).ringLimit(at: now) == nil)
        #expect(PlanUsageState(isConnected: true).ringLimit(at: now) == nil)
    }

    @Test("Nome de cada limite no barramento", arguments: [
        (PlanLimit.Kind.session, "plan.session"),
        (.weekly, "plan.weekly"),
        (.weeklyModel("Fable"), "plan.weekly.fable"),
        (.weeklyModel("Ópus 5"), "plan.weekly.opus-5"),
        (.other("weekly_oauth_apps"), "plan.weekly_oauth_apps"),
        (.other("!!"), "plan.outro"),
    ])
    func metricNames(kind: PlanLimit.Kind, expected: String) {
        #expect(kind.metricName == expected)
    }

    @Test("Preferências do app antigo: iguais quando reconhecidas, o padrão quando não")
    func legacySettings() {
        let old = LegacyPlanSettings(isConnected: true, refreshIntervalSeconds: 900, menuBarMetric: "highest", showsPercentInMenuBar: false)
        #expect(old.connectsHere)
        #expect(old.preferences == PlanUsagePreferences(refreshSeconds: 900, ringMetric: .highest, showsPercent: false))
        let odd = LegacyPlanSettings(refreshIntervalSeconds: 30, menuBarMetric: "Weekly")
        #expect(!odd.connectsHere)
        #expect(odd.preferences == .standard)
        #expect(LegacyPlanSettings().preferences == PlanUsagePreferences(refreshSeconds: 120, ringMetric: .session, showsPercent: true))
        #expect(LegacyPlanSettings.Key.all == ["isConnected", "refreshIntervalSeconds", "menuBarMetric", "showsPercentInMenuBar"])
    }

    @Test("Preferências: padrão, intervalo fora da lista e forma em JSON")
    func preferences() throws {
        #expect(PlanUsagePreferences.standard == PlanUsagePreferences(refreshSeconds: 120, ringMetric: .session, showsPercent: true))
        #expect(PlanUsagePreferences(refreshSeconds: 45).normalized().refreshSeconds == 120)
        #expect(PlanUsagePreferences(refreshSeconds: 900).normalized().refreshSeconds == 900)
        let json = try OrbitaJSON.encodeString(PlanUsagePreferences(refreshSeconds: 300, ringMetric: .highest, showsPercent: false))
        #expect(json == #"{"refreshSeconds":300,"ringMetric":"highest","showsPercent":false}"#)
    }

    @Test("O estado vai e volta em JSON, com a leitura e o erro")
    func stateRoundTrip() throws {
        let usage = PlanUsage(
            limits: [limit(.session, percent: 42, resetsIn: 3600), limit(.weeklyModel("Fable"), percent: 46, resetsIn: 86_400), limit(.other("novo"), percent: 3, resetsIn: nil)],
            plan: "max", fetchedAt: now
        )
        for error in [PlanUsageError.network, .rateLimited(retryAfter: 120), .rateLimited(retryAfter: nil), .server(status: 503), .sessionExpired] {
            let state = PlanUsageState(isConnected: true, preferences: PlanUsagePreferences(refreshSeconds: 60), usage: usage, error: error, isRefreshing: true, nextReadAt: now.addingTimeInterval(60))
            let back = try OrbitaJSON.decode(PlanUsageState.self, from: OrbitaJSON.encode(state))
            #expect(back == state)
        }
        #expect(try OrbitaJSON.decode(PlanUsageState.self, from: OrbitaJSON.encode(PlanUsageState.disconnected)) == .disconnected)
    }

    @Test("Todo erro tem título e o que fazer, em português")
    func errorTexts() {
        let all: [PlanUsageError] = [.credentialsNotFound, .credentialsUnreadable, .sessionExpired, .unauthorized, .rateLimited(retryAfter: nil), .network, .server(status: 500), .invalidResponse]
        for error in all {
            #expect(!error.title.isEmpty)
            #expect(!error.message.isEmpty)
            #expect(!error.message.contains("Orbita "), "o texto fala do Órbita, com acento")
        }
        #expect(Set(all.map(\.title)).count == 7)
    }

    @Test("A primeira falha mantém o intervalo; depois a espera dobra a cada falha, até 15 minutos, e respeita o Retry-After")
    func backoff() {
        #expect(PlanUsageBackoff.delay(base: 120, failures: 0, retryAfter: nil) == 120)
        #expect(PlanUsageBackoff.delay(base: 120, failures: 1, retryAfter: nil) == 120)
        #expect(PlanUsageBackoff.delay(base: 120, failures: 2, retryAfter: nil) == 240)
        #expect(PlanUsageBackoff.delay(base: 120, failures: 3, retryAfter: nil) == 480)
        #expect(PlanUsageBackoff.delay(base: 120, failures: 4, retryAfter: nil) == 900)
        #expect(PlanUsageBackoff.delay(base: 120, failures: 9, retryAfter: nil) == 900)
        #expect(PlanUsageBackoff.delay(base: 120, failures: 1, retryAfter: 1200) == 1200)
        #expect(PlanUsageBackoff.delay(base: 900, failures: 3, retryAfter: nil) == 900)
        #expect(PlanUsageBackoff.delay(base: 60, failures: 0, retryAfter: 600) == 60, "sem falha, o Retry-After não conta")
    }

    @Test("Decodificar um limite passa pelo mesmo limite de 0 a 100 do init, e a ida e volta não muda nada")
    func decodingClamps() throws {
        func decode(_ percent: String) throws -> PlanLimit {
            try OrbitaJSON.decode(PlanLimit.self, from: Data(#"{"id":"session","kind":{"session":{}},"usedPercent":\#(percent)}"#.utf8))
        }
        #expect(try decode("140").usedPercent == 100)
        #expect(try decode("-5").usedPercent == 0)
        #expect(try decode("42.5").usedPercent == 42.5)
        #expect(try decode("42.5").resetsAt == nil)

        let limit = PlanLimit(id: "weekly:fable", kind: .weeklyModel("Fable"), usedPercent: 46, resetsAt: Date(timeIntervalSince1970: 1_796_000_000))
        #expect(try OrbitaJSON.decode(PlanLimit.self, from: OrbitaJSON.encode(limit)) == limit)
    }

    @Test("A fonte Claude Code tem o id do contrato")
    func sourceID() throws {
        #expect(SourceID.claudeCode.rawValue == "claude-code")
        #expect(EmitterID.source(.claudeCode).wireValue == "source:claude-code")
        #expect(EmitterID(wireValue: "source:claude-code") == .source(.claudeCode))
    }
}
