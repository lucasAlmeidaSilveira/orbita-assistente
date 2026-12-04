import Foundation
import Testing
import OrbitaCore
@testable import OrbitaDesign

@Suite("Fontes: estado de cada fonte, próxima leitura e quem recebe os limites")
struct SourcesPresentationTests {
    /// Sexta, 04/12/2026, 14:26 em São Paulo: a leitura do desenho.
    static let now = ISO8601DateFormatter().date(from: "2026-12-04T14:26:00-03:00")!
    static let calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "America/Sao_Paulo")!
        return calendar
    }()

    static func usage(age: TimeInterval = 60) -> PlanUsage {
        PlanUsage(
            limits: [PlanLimit(id: "session", kind: .session, usedPercent: 42, resetsAt: now.addingTimeInterval(3600))],
            plan: "max", fetchedAt: now.addingTimeInterval(-age)
        )
    }

    @Test("O estado do Claude Code tem símbolo e texto: desconectado, sem leitura e conectado (com números, mesmo com erro)")
    func claudeCodeStatus() {
        typealias Status = SourcesPresentation.Status
        #expect(SourcesPresentation.claudeCodeStatus(.disconnected) == Status("○ Desconectado", .muted))
        #expect(SourcesPresentation.claudeCodeStatus(PlanUsageState(isConnected: true, error: .credentialsNotFound)) == Status("✕ Sem leitura", .danger))
        #expect(SourcesPresentation.claudeCodeStatus(PlanUsageState(isConnected: true, usage: Self.usage(), error: .network)) == Status("● Conectado", .success))
        #expect(SourcesPresentation.claudeCodeStatus(PlanUsageState(isConnected: true, usage: Self.usage())) == Status("● Conectado", .success))
        #expect(SourcesPresentation.claudeCodeStatus(PlanUsageState(isConnected: true, isRefreshing: true)) == Status("● Conectado", .success))
    }

    @Test("“Atualizado há 1 min · a próxima leitura é às 14:28”; sem a próxima, só a primeira parte; sem leitura, nada")
    func freshness() {
        let calendar = Self.calendar
        let next = Self.now.addingTimeInterval(2 * 60)
        let state = PlanUsageState(isConnected: true, usage: Self.usage(), nextReadAt: next)
        #expect(SourcesPresentation.freshness(state, now: Self.now, calendar: calendar) == "Atualizado há 1 min · a próxima leitura é às 14:28")
        #expect(SourcesPresentation.freshness(PlanUsageState(isConnected: true, usage: Self.usage()), now: Self.now, calendar: calendar) == "Atualizado há 1 min")
        #expect(SourcesPresentation.freshness(PlanUsageState(isConnected: true, nextReadAt: next), now: Self.now, calendar: calendar) == nil)
    }

    @Test("A próxima leitura: no mesmo dia, noutro dia e já na hora")
    func nextRead() {
        let calendar = Self.calendar
        #expect(SourcesPresentation.nextRead(Self.now.addingTimeInterval(120), now: Self.now, calendar: calendar) == "a próxima leitura é às 14:28")
        let tomorrow = ISO8601DateFormatter().date(from: "2026-12-05T00:10:00-03:00")!
        #expect(SourcesPresentation.nextRead(tomorrow, now: Self.now, calendar: calendar) == "a próxima leitura é sáb. 00:10")
        #expect(SourcesPresentation.nextRead(Self.now, now: Self.now, calendar: calendar) == "a próxima leitura sai agora")
        #expect(SourcesPresentation.nextRead(Self.now.addingTimeInterval(-5), now: Self.now, calendar: calendar) == "a próxima leitura sai agora")
    }

    @Test("As escolhas das preferências com os nomes do desenho")
    func preferences() {
        #expect(PlanUsagePreferences.refreshChoices.map(SourcesPresentation.interval) == ["1 min", "2 min", "5 min", "15 min"])
        #expect(PlanRingMetric.allCases.map(SourcesPresentation.ringMetric) == ["Sessão", "Semana", "O mais alto"])
    }

    @Test("Quem recebe os limites: ninguém, um agente, vários por limiar, sem repetir o planeta")
    func routes() {
        typealias Link = SourcesPresentation.Link
        #expect(SourcesPresentation.routes([]) == "Nenhum agente recebe os limites. Um agente ligado a esta fonte só recebe a leitura que passar de 70% ou de 90%.")
        #expect(SourcesPresentation.routes([Link(planet: "Cassini", threshold: .above90)]) == "Cassini recebe a leitura que passar de 90%.")
        #expect(SourcesPresentation.routes([
            Link(planet: "Cassini", threshold: .above90), Link(planet: "Kepler", threshold: .above70),
            Link(planet: "Galileo", threshold: .above70), Link(planet: "Kepler", threshold: .above70),
        ]) == "Cassini recebe a leitura que passar de 90%. Kepler e Galileo recebem a que passar de 70%.")
        // Ligação gravada sem limiar (o runtime recusa uma nova assim): a frase não inventa número.
        #expect(SourcesPresentation.routes([Link(planet: "Vesta", threshold: nil)]) == "Vesta recebe a leitura que a condição deixar passar.")
        #expect(SourcesPresentation.names(["A", "B", "C"]) == "A, B e C")
    }

    @Test("O WhatsApp: estado com símbolo e texto, nada enquanto não chegou, e o texto de quem escuta")
    func whatsapp() {
        typealias Status = SourcesPresentation.Status
        #expect(SourcesPresentation.whatsappStatus(WhatsAppStatus(state: .connected)) == Status("● Conectado", .success))
        #expect(SourcesPresentation.whatsappStatus(WhatsAppStatus(state: .connecting)) == Status("◐ Conectando", .attention))
        #expect(SourcesPresentation.whatsappStatus(WhatsAppStatus(state: .waitingForQR)) == Status("◐ Esperando o código", .attention))
        #expect(SourcesPresentation.whatsappStatus(WhatsAppStatus(state: .disconnected)) == Status("○ Desconectado", .muted))
        #expect(SourcesPresentation.whatsappStatus(nil) == nil)
        #expect(SourcesPresentation.whatsappDetail(listener: "Proxima")
            == "As mensagens das pessoas e dos grupos que o Proxima escuta. A conexão, o QR code e quem escutar ficam na configuração do Proxima.")
        #expect(SourcesPresentation.whatsappButton(listener: "Proxima") == "Abrir a conexão do Proxima")
        #expect(SourcesPresentation.whatsappDetail(listener: nil).hasPrefix("Nenhum agente escuta o WhatsApp."))
    }
}
