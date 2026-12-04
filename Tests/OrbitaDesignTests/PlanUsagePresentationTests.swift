import AppKit
import Foundation
import Testing
import OrbitaCore
@testable import OrbitaDesign

@Suite("Limites do Claude Code: textos, severidade e ícone")
struct PlanUsagePresentationTests {
    /// Sexta, 04/12/2026, 14:26 em São Paulo: a leitura do desenho.
    static let now = ISO8601DateFormatter().date(from: "2026-12-04T14:26:00-03:00")!
    static let calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "America/Sao_Paulo")!
        return calendar
    }()

    static func at(_ text: String) -> Date { ISO8601DateFormatter().date(from: text)! }

    static let session = PlanLimit(id: "session", kind: .session, usedPercent: 42, resetsAt: at("2026-12-04T16:40:00-03:00"))
    static let weekly = PlanLimit(id: "weekly", kind: .weekly, usedPercent: 74.4, resetsAt: at("2026-12-07T01:00:00-03:00"))
    static let fable = PlanLimit(id: "weekly:fable", kind: .weeklyModel("Fable"), usedPercent: 93, resetsAt: at("2026-12-07T01:00:00-03:00"))

    static func row(_ limit: PlanLimit, now: Date = now) -> PlanLimitPresentation {
        PlanLimitPresentation(limit: limit, now: now, calendar: calendar)
    }

    @Test("A linha da sessão: nome, detalhe, porcentagem, tempo até reiniciar, hora, ritmo e o rótulo falado")
    func sessionRow() {
        let row = Self.row(Self.session)
        #expect(row.title == "SESSÃO")
        #expect(row.detail == "Janela de 5 horas")
        #expect(row.percent == 42)
        #expect(row.severity == .normal)
        #expect(row.severityLabel == nil)
        #expect(row.countdown == "Reinicia em 2 h 14 min")
        #expect(row.resetTime == "16:40")
        #expect(abs((row.pace ?? 0) - 0.5533) < 0.001)
        #expect(row.spoken == "Sessão, Janela de 5 horas, 42 por cento usado, Reinicia em 2 h 14 min, às 16:40")
    }

    @Test("A semana e a semana de um modelo: severidade com símbolo e texto, dia da semana na hora")
    func weeklyRows() {
        let weekly = Self.row(Self.weekly)
        #expect(weekly.title == "SEMANA")
        #expect(weekly.detail == "Todos os modelos")
        #expect(weekly.percent == 74)
        #expect(weekly.severityLabel == "△ ELEVADO")
        #expect(weekly.countdown == "Reinicia em 2 d 10 h")
        #expect(weekly.resetTime == "seg. 01:00")
        #expect(abs((weekly.pace ?? 0) - 0.6514) < 0.001)
        #expect(weekly.spoken.contains("elevado"))

        let fable = Self.row(Self.fable)
        #expect(fable.title == "SEMANA")
        #expect(fable.detail == "Somente Fable")
        #expect(fable.severityLabel == "▲ CRÍTICO")
        #expect(fable.spoken.contains("crítico"))

        let other = Self.row(PlanLimit(id: "x", kind: .other("seven_day_oauth_apps"), usedPercent: 3, resetsAt: Self.at("2026-12-05T10:00:00-03:00")))
        #expect(other.title == "SEVEN DAY OAUTH APPS")
        #expect(other.detail == "Limite da conta")
        #expect(other.pace == nil, "sem janela conhecida, sem marcador de ritmo")
        #expect(other.resetTime == "sáb. 10:00")
    }

    @Test("Critério de aceite: o limite que passou da hora de reiniciar aparece vazio até a próxima leitura")
    func expiredLimitIsEmpty() {
        let later = Self.at("2026-12-04T16:41:00-03:00")
        let row = Self.row(PlanLimit(id: "session", kind: .session, usedPercent: 97, resetsAt: Self.at("2026-12-04T16:40:00-03:00")), now: later)
        #expect(row.percent == 0)
        #expect(row.fraction == 0)
        #expect(row.severityLabel == nil)
        #expect(row.countdown == "Sem janela aberta")
        #expect(row.resetTime == nil)
        #expect(row.pace == nil)
    }

    @Test("Tempo até reiniciar: no máximo duas unidades, contadas para baixo")
    func countdown() {
        #expect(PlanUsagePresentation.countdown(59) == "Reinicia em menos de 1 min")
        #expect(PlanUsagePresentation.countdown(60) == "Reinicia em 1 min")
        #expect(PlanUsagePresentation.countdown(3600) == "Reinicia em 1 h")
        #expect(PlanUsagePresentation.countdown(3600 + 59) == "Reinicia em 1 h")
        #expect(PlanUsagePresentation.countdown(2 * 3600 + 14 * 60 + 59) == "Reinicia em 2 h 14 min")
        #expect(PlanUsagePresentation.countdown(3 * 86_400 + 1800) == "Reinicia em 3 d")
        #expect(PlanUsagePresentation.countdown(6 * 86_400 + 23 * 3600) == "Reinicia em 6 d 23 h")
    }

    @Test("A hora: no mesmo dia, em menos de 6 dias e mais longe")
    func clock() {
        let calendar = Self.calendar
        #expect(PlanUsagePresentation.clock(Self.at("2026-12-04T23:59:00-03:00"), now: Self.now, calendar: calendar) == "23:59")
        #expect(PlanUsagePresentation.clock(Self.at("2026-12-05T00:10:00-03:00"), now: Self.now, calendar: calendar) == "sáb. 00:10")
        #expect(PlanUsagePresentation.clock(Self.at("2026-12-11T02:26:00-03:00"), now: Self.now, calendar: calendar) == "11 dez. 02:26")
        // O fuso vem do calendário, não do Mac que roda o teste.
        var tokyo = calendar
        tokyo.timeZone = TimeZone(identifier: "Asia/Tokyo")!
        #expect(PlanUsagePresentation.clock(Self.at("2026-12-04T16:40:00-03:00"), now: Self.now, calendar: tokyo) == "04:40")
    }

    @Test("“Atualizado há”: agora, minutos, horas e dias")
    func updated() {
        let now = Self.now
        #expect(PlanUsagePresentation.updated(now.addingTimeInterval(-30), now: now) == "Atualizado agora")
        #expect(PlanUsagePresentation.updated(now.addingTimeInterval(5), now: now) == "Atualizado agora")
        #expect(PlanUsagePresentation.updated(now.addingTimeInterval(-90), now: now) == "Atualizado há 1 min")
        #expect(PlanUsagePresentation.updated(now.addingTimeInterval(-59 * 60), now: now) == "Atualizado há 59 min")
        #expect(PlanUsagePresentation.updated(now.addingTimeInterval(-2 * 3600), now: now) == "Atualizado há 2 h")
        #expect(PlanUsagePresentation.updated(now.addingTimeInterval(-30 * 3600), now: now) == "Atualizado há 1 d")
    }

    @Test("O que a seção mostra: desconectada, lendo, leitura com e sem erro, erro sem números")
    func content() {
        let usage = PlanUsage(limits: [Self.session], plan: "max", fetchedAt: Self.now)
        #expect(PlanUsagePresentation.content(of: .disconnected) == .disconnected)
        #expect(PlanUsagePresentation.content(of: PlanUsageState(isConnected: true)) == .loading)
        #expect(PlanUsagePresentation.content(of: PlanUsageState(isConnected: true, usage: usage)) == .reading(usage, error: nil))
        #expect(PlanUsagePresentation.content(of: PlanUsageState(isConnected: true, usage: usage, error: .network)) == .reading(usage, error: .network))
        #expect(PlanUsagePresentation.content(of: PlanUsageState(isConnected: true, error: .sessionExpired)) == .failure(.sessionExpired))
        // "Tentar de novo" pedido: volta a "lendo" até a resposta.
        #expect(PlanUsagePresentation.content(of: PlanUsageState(isConnected: true, error: .sessionExpired), isRequesting: true) == .loading)
        #expect(PlanUsagePresentation.content(of: PlanUsageState(isConnected: true, error: .network, isRefreshing: true)) == .loading)
    }

    @Test("Erro com números: o motivo e de quando é a leitura que continua na tela")
    func staleDetail() {
        let calendar = Self.calendar
        let fetched = Self.at("2026-12-04T14:02:00-03:00")
        #expect(PlanUsagePresentation.errorTitle(.network) == "✕ Sem conexão com a Anthropic")
        #expect(PlanUsagePresentation.staleDetail(.network, fetchedAt: fetched, now: Self.now, calendar: calendar)
            == "Mostrando a leitura das 14:02. Verifique sua internet. O Órbita continua tentando em segundo plano.")
        let yesterday = Self.at("2026-12-03T22:10:00-03:00")
        #expect(PlanUsagePresentation.staleDetail(.sessionExpired, fetchedAt: yesterday, now: Self.now, calendar: calendar)
            .hasPrefix("Mostrando a leitura de qui. 22:10. Abra o Claude Code"))
    }

    @Test("O plano, a porcentagem do anel e o que o VoiceOver diz dele")
    func ring() {
        #expect(PlanUsagePresentation.planTag("max") == "MAX")
        #expect(PlanUsagePresentation.planTag(" pro ") == "PRO")
        #expect(PlanUsagePresentation.planTag(nil) == nil)
        #expect(PlanUsagePresentation.planTag("") == nil)
        #expect(PlanUsagePresentation.ringText(Self.session) == "42%")
        #expect(PlanUsagePresentation.ringText(PlanLimit(id: "s", kind: .session, usedPercent: 99.6, resetsAt: nil)) == "100%")
        #expect(PlanUsagePresentation.spokenRing(Self.session) == "sessão do Claude Code 42 por cento usada")
        #expect(PlanUsagePresentation.spokenRing(Self.weekly) == "semana do Claude Code 74 por cento usada")
        #expect(PlanUsagePresentation.spokenRing(Self.fable) == "semana do Claude Code, somente Fable, 93 por cento usada")
    }

    @Test("A cor da severidade é a dos tokens")
    func tint() {
        #expect(PlanLimit.Severity.normal.tint == Tokens.Colors.accent)
        #expect(PlanLimit.Severity.elevated.tint == Tokens.Colors.attention)
        #expect(PlanLimit.Severity.critical.tint == Tokens.Colors.danger)
    }

    /// A opacidade de um ponto do ícone, desenhado a 2x. `x` e `y` em pontos, com a origem no
    /// canto de cima à esquerda.
    @MainActor
    static func alpha(of image: NSImage, x: CGFloat, y: CGFloat) -> CGFloat {
        let scale: CGFloat = 2
        let side = Int(Tokens.Size.menuBarIcon * scale)
        let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: side, pixelsHigh: side, bitsPerSample: 8, samplesPerPixel: 4,
            hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
        )!
        rep.size = image.size
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        image.draw(in: NSRect(origin: .zero, size: image.size))
        NSGraphicsContext.restoreGraphicsState()
        return rep.colorAt(x: Int(x * scale), y: Int(y * scale))?.alphaComponent ?? 0
    }

    @Test("O ícone: o anel enche do topo no sentido horário sobre o trilho fraco; sem leitura, a estrela de sempre")
    @MainActor
    func glyph() {
        let side = Tokens.Size.menuBarIcon
        let radius = side * Tokens.Size.menuBarRingRatio
        let center = side / 2
        let half = MenuBarGlyph.ring(0.5)
        #expect(half.isTemplate)
        // Metade: o topo e a direita acesos, a esquerda só com o trilho.
        #expect(Self.alpha(of: half, x: center, y: center - radius) > 0.9)
        #expect(Self.alpha(of: half, x: center + radius, y: center) > 0.9)
        let left = Self.alpha(of: half, x: center - radius, y: center)
        #expect(left > 0.15 && left < 0.45)
        // Vazio: só o trilho, também à direita.
        let empty = Self.alpha(of: MenuBarGlyph.ring(0), x: center + radius, y: center)
        #expect(empty > 0.15 && empty < 0.45)
        // Cheio: a esquerda acesa.
        #expect(Self.alpha(of: MenuBarGlyph.ring(1), x: center - radius, y: center) > 0.9)
        // O disco do meio, nos dois.
        #expect(Self.alpha(of: half, x: center, y: center) > 0.9)
        #expect(Self.alpha(of: MenuBarGlyph.star, x: center, y: center) > 0.9)
        #expect(MenuBarGlyph.star.isTemplate)
        // A estrela tem a coroa fina mais longe do centro que o anel e nenhum arco aceso.
        let corona = side * Tokens.Size.menuBarCoronaRatio
        let ring = Self.alpha(of: MenuBarGlyph.star, x: center + corona, y: center)
        #expect(ring > 0.3 && ring < 0.7)
    }
}
