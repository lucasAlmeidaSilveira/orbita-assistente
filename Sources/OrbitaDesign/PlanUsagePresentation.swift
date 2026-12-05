import Foundation
import OrbitaCore

// Textos dos limites do Claude Code (fase 7). Vieram do Orbita antigo (`../orbita`, commit 88f558e,
// licença MIT em `LICENSES/orbita-MIT.txt`): `LimitPresentation` e `L10n`, em pt-BR. Puros, para
// teste: a hora e o fuso vêm de fora.

/// O que a linha de um limite mostra. O limite já chega resolvido na hora: o que passou da hora
/// de reiniciar aparece vazio até a próxima leitura.
public struct PlanLimitPresentation: Hashable, Sendable, Identifiable {
    public let id: String
    /// "SESSÃO", "SEMANA".
    public let title: String
    /// "Janela de 5 horas", "Todos os modelos", "Somente Fable".
    public let detail: String
    /// De 0 a 100, arredondado.
    public let percent: Int
    /// De 0 a 1, para a barra.
    public let fraction: Double
    public let severity: PlanLimit.Severity
    /// "△ ELEVADO", "▲ CRÍTICO"; `nil` no normal. A cor nunca vem sozinha.
    public let severityLabel: String?
    /// "Reinicia em 2 h 14 min", "Sem janela aberta".
    public let countdown: String
    /// "16:40", "seg. 01:00"; `nil` sem janela.
    public let resetTime: String?
    /// Quanto da janela já passou, de 0 a 1: o marcador de ritmo. `nil` sem janela.
    public let pace: Double?
    /// O que o VoiceOver lê na linha.
    public let spoken: String

    public init(limit raw: PlanLimit, now: Date, calendar: Calendar = .current) {
        let limit = raw.resolved(at: now)
        id = limit.id
        title = PlanUsagePresentation.title(of: limit.kind)
        detail = PlanUsagePresentation.detail(of: limit.kind)
        percent = PlanUsagePresentation.percent(limit)
        fraction = min(max(limit.fraction, 0), 1)
        severity = limit.severity
        severityLabel = PlanUsagePresentation.severityLabel(limit.severity)
        if let resetsAt = limit.resetsAt, let remaining = limit.timeRemaining(at: now) {
            countdown = PlanUsagePresentation.countdown(remaining)
            resetTime = PlanUsagePresentation.clock(resetsAt, now: now, calendar: calendar)
        } else {
            countdown = "Sem janela aberta"
            resetTime = nil
        }
        pace = limit.elapsedFraction(at: now)
        var parts = [PlanUsagePresentation.spokenName(of: limit.kind), detail, "\(percent) por cento usado"]
        if let word = PlanUsagePresentation.spokenSeverity(limit.severity) { parts.append(word) }
        parts.append(countdown)
        if let resetTime { parts.append("às \(resetTime)") }
        spoken = parts.joined(separator: ", ")
    }
}

public enum PlanUsagePresentation {
    /// A leitura veio sem nenhum limite.
    public static let noLimitsTitle = "Nenhum limite para mostrar"
    public static let noLimitsMessage = "Esta conta não informou limites de uso agora."

    static let locale = Locale(identifier: "pt_BR")

    /// O que a seção mostra para um estado.
    public enum Content: Hashable, Sendable {
        /// A fonte está desligada: uma linha que leva a Fontes.
        case disconnected
        /// Conectada e sem leitura ainda (ou lendo de novo depois de um erro sem números).
        case loading
        /// A última leitura boa, com o erro da tentativa seguinte quando houve.
        case reading(PlanUsage, error: PlanUsageError?)
        /// Nenhuma leitura boa e um erro: o motivo e o que fazer.
        case failure(PlanUsageError)
    }

    /// `isRequesting`: o app pediu uma leitura e espera a resposta.
    public static func content(of state: PlanUsageState, isRequesting: Bool = false) -> Content {
        guard state.isConnected else { return .disconnected }
        if let usage = state.usage { return .reading(usage, error: state.error) }
        if let error = state.error, !state.isRefreshing, !isRequesting { return .failure(error) }
        return .loading
    }

    /// "SESSÃO", "SEMANA"; um tipo desconhecido pelo nome cru, em caixa alta.
    public static func title(of kind: PlanLimit.Kind) -> String {
        switch kind {
        case .session: "SESSÃO"
        case .weekly, .weeklyModel: "SEMANA"
        case .other(let name): name.replacingOccurrences(of: "_", with: " ").uppercased()
        }
    }

    public static func detail(of kind: PlanLimit.Kind) -> String {
        switch kind {
        case .session: "Janela de 5 horas"
        case .weekly: "Todos os modelos"
        case .weeklyModel(let model): "Somente \(model)"
        case .other: "Limite da conta"
        }
    }

    /// "Sessão", "Semana": como o VoiceOver diz o nome.
    static func spokenName(of kind: PlanLimit.Kind) -> String {
        switch kind {
        case .session: "Sessão"
        case .weekly, .weeklyModel: "Semana"
        case .other(let name): name.replacingOccurrences(of: "_", with: " ")
        }
    }

    /// A porcentagem arredondada, de 0 a 100.
    public static func percent(_ limit: PlanLimit) -> Int {
        Int(min(max(limit.usedPercent, 0), 100).rounded())
    }

    public static func severityLabel(_ severity: PlanLimit.Severity) -> String? {
        switch severity {
        case .normal: nil
        case .elevated: "△ ELEVADO"
        case .critical: "▲ CRÍTICO"
        }
    }

    static func spokenSeverity(_ severity: PlanLimit.Severity) -> String? {
        switch severity {
        case .normal: nil
        case .elevated: "elevado"
        case .critical: "crítico"
        }
    }

    /// "Reinicia em 2 d 10 h", "Reinicia em 2 h 14 min", "Reinicia em menos de 1 min". No máximo
    /// duas unidades, contadas para baixo.
    public static func countdown(_ remaining: TimeInterval) -> String {
        guard remaining >= 60 else { return "Reinicia em menos de 1 min" }
        return "Reinicia em \(duration(remaining))"
    }

    /// "2 d 10 h", "2 h 14 min", "14 min".
    static func duration(_ seconds: TimeInterval) -> String {
        let minutes = Int(seconds / 60)
        let days = minutes / 1440
        let hours = minutes % 1440 / 60
        let rest = minutes % 60
        if days > 0 { return hours > 0 ? "\(days) d \(hours) h" : "\(days) d" }
        if hours > 0 { return rest > 0 ? "\(hours) h \(rest) min" : "\(hours) h" }
        return "\(rest) min"
    }

    /// A hora de um momento perto de `now`: "16:40" no mesmo dia, "seg. 01:00" em menos de 6 dias
    /// (o dia da semana não se repete), "11 dez. 01:00" mais longe.
    public static func clock(_ date: Date, now: Date, calendar: Calendar = .current) -> String {
        let style = Date.FormatStyle(locale: locale, calendar: calendar, timeZone: calendar.timeZone)
        let time = date.formatted(style.hour(.twoDigits(amPM: .omitted)).minute(.twoDigits))
        if calendar.isDate(date, inSameDayAs: now) { return time }
        if abs(date.timeIntervalSince(now)) < 6 * 86_400 {
            return "\(date.formatted(style.weekday(.abbreviated))) \(time)"
        }
        return "\(date.formatted(style.day())) \(date.formatted(style.month(.abbreviated))) \(time)"
    }

    /// "Atualizado agora", "Atualizado há 3 min", "Atualizado há 2 h".
    public static func updated(_ fetchedAt: Date, now: Date) -> String {
        let age = now.timeIntervalSince(fetchedAt)
        guard age >= 60 else { return "Atualizado agora" }
        let minutes = Int(age / 60)
        if minutes < 60 { return "Atualizado há \(minutes) min" }
        let hours = minutes / 60
        if hours < 24 { return "Atualizado há \(hours) h" }
        return "Atualizado há \(hours / 24) d"
    }

    /// Erro com números: "✕ Sem conexão com a Anthropic".
    public static func errorTitle(_ error: PlanUsageError) -> String {
        "✕ \(error.title)"
    }

    /// Erro com números: de quando é a leitura que continua na tela e o que fazer.
    /// "Mostrando a leitura das 14:02. Verifique sua internet. …"
    public static func staleDetail(_ error: PlanUsageError, fetchedAt: Date, now: Date, calendar: Calendar = .current) -> String {
        let time = clock(fetchedAt, now: now, calendar: calendar)
        let when = calendar.isDate(fetchedAt, inSameDayAs: now) ? "das \(time)" : "de \(time)"
        return "Mostrando a leitura \(when). \(error.message)"
    }

    /// "MAX", "PRO"; `nil` sem plano no login.
    public static func planTag(_ plan: String?) -> String? {
        guard let plan = plan?.trimmingCharacters(in: .whitespacesAndNewlines), !plan.isEmpty else { return nil }
        return plan.uppercased()
    }

    /// A porcentagem ao lado do anel: "42%".
    // MARK: Ajustes

    public static let connectedText = "Os limites do seu plano, lidos com o login que o Claude Code já salvou neste Mac. A equipe e você gastam do mesmo limite."
    public static let disconnectedText =
        "Veja na barra de menus quanto da sessão e da semana do seu plano já foi usado. O Órbita usa o login que o Claude Code já salvou neste Mac para consultar o uso na Anthropic."
    public static let privacyText = "Só leitura. O token vai só para api.anthropic.com e nunca sai da memória do Helper."
    public static let ringHint = "Sem esse limite na leitura, o anel segue o mais alto."

    /// Os intervalos de "Atualizar a cada": "1 min", "2 min", "5 min", "15 min".
    public static func interval(_ seconds: Int) -> String {
        "\(seconds / 60) min"
    }

    public static func ringMetric(_ metric: PlanRingMetric) -> String {
        switch metric {
        case .session: "Sessão"
        case .weekly: "Semana"
        case .highest: "O mais alto"
        }
    }

    public static func ringText(_ limit: PlanLimit) -> String {
        "\(percent(limit))%"
    }

    /// O anel no VoiceOver: "sessão do Claude Code 42 por cento usada".
    public static func spokenRing(_ limit: PlanLimit) -> String {
        let percent = percent(limit)
        return switch limit.kind {
        case .session: "sessão do Claude Code \(percent) por cento usada"
        case .weekly: "semana do Claude Code \(percent) por cento usada"
        case .weeklyModel(let model): "semana do Claude Code, somente \(model), \(percent) por cento usada"
        case .other(let name): "limite \(name.replacingOccurrences(of: "_", with: " ")) do Claude Code \(percent) por cento usado"
        }
    }
}
