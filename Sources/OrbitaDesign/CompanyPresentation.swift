import SwiftUI
import OrbitaCore

extension PlanetColor {
    /// Luz, cor e sombra da esfera desta cor.
    public var sphereColors: [Color] {
        switch self {
        case .cyan: Tokens.Spheres.cyan
        case .violet: Tokens.Spheres.violet
        case .green: Tokens.Spheres.green
        case .amber: Tokens.Spheres.amber
        }
    }

    /// A cor do nome e do brilho.
    public var tint: Color { sphereColors[1] }

    /// O nome da cor, para o seletor da ficha e o VoiceOver.
    public var label: String {
        switch self {
        case .cyan: "Ciano"
        case .violet: "Violeta"
        case .green: "Verde"
        case .amber: "Âmbar"
        }
    }
}

/// Os textos da empresa que mais de uma tela usa. Todo estado tem texto além da cor.
public enum CompanyPresentation {
    public enum Tone: Sendable, Equatable {
        case quiet, active, attention, danger

        public var color: Color {
            switch self {
            case .quiet: Tokens.Colors.textMuted
            case .active: Tokens.Colors.accent
            case .attention: Tokens.Colors.attention
            case .danger: Tokens.Colors.danger
            }
        }
    }

    /// "● TRABALHANDO", "○ EM ESPERA", "◐ 3 GUARDADAS", "✕ FALHOU".
    public static func activity(_ activity: AgentActivity) -> (text: String, tone: Tone) {
        switch activity {
        case .idle: ("○ EM ESPERA", .quiet)
        case .working: ("● TRABALHANDO", .active)
        case .holding(let count): (count == 1 ? "◐ 1 GUARDADA" : "◐ \(count) GUARDADAS", .attention)
        case .failing: ("✕ FALHOU", .danger)
        }
    }

    /// O estado falado, sem o símbolo: "trabalhando".
    public static func spokenActivity(_ activity: AgentActivity) -> String {
        String(Self.activity(activity).text.dropFirst(2)).lowercased()
    }

    public static func proposalState(_ state: Proposal.State) -> (text: String, tone: Tone) {
        switch state {
        case .pending: ("◐ ESPERA VOCÊ", .attention)
        case .approved: ("● APROVADA", .active)
        case .rejected: ("○ RECUSADA", .quiet)
        case .expired: ("○ NÃO VALE MAIS", .quiet)
        case .failed: ("✕ NÃO DEU", .danger)
        case .commented: ("○ VOCÊ COMENTOU", .quiet)
        }
    }

    /// "PROPOSTA · NOVO AGENTE"
    public static func proposalKind(_ kind: Proposal.Kind) -> String {
        switch kind {
        case .createAgent: "PROPOSTA · NOVO AGENTE"
        case .editAgent: "PROPOSTA · MUDANÇA NA FICHA"
        case .editManual: "PROPOSTA · MANUAL DA EMPRESA"
        case .editContext: "PROPOSTA · CONTEXTO DE UM AGENTE"
        case .decision: "PROPOSTA · DECISÃO"
        }
    }

    /// O texto inteiro que a proposta põe no lugar do de agora: o contexto do agente ou o manual.
    /// `nil` quando a proposta não troca texto (uma decisão).
    public static func proposalText(_ kind: Proposal.Kind) -> (label: String, text: String)? {
        switch kind {
        case .createAgent(let draft), .editAgent(_, let draft): ("Contexto", draft.context)
        case .editManual(let text): ("Manual", text)
        case .editContext(_, _, let after): ("Contexto novo", after)
        case .decision: nil
        }
    }

    /// "Expediente ligado" e o que isso quer dizer, para o balão da chave.
    public static func shiftTip(isOn: Bool, held: Int) -> String {
        if isOn { return "A equipe trabalha sozinha no que chega. Desligue para ela só receber e guardar." }
        let waiting = held == 0 ? "" : held == 1 ? " Há 1 pendência guardada." : " Há \(held) pendências guardadas."
        return "A equipe só recebe e guarda. O Lume e as conversas diretas respondem do mesmo jeito.\(waiting)"
    }

    /// "EXPEDIENTE LIGADO", "EXPEDIENTE DESLIGADO · 12 GUARDADAS"
    public static func shiftLabel(isOn: Bool, held: Int) -> String {
        if isOn { return "EXPEDIENTE LIGADO" }
        return held == 0 ? "EXPEDIENTE DESLIGADO" : "EXPEDIENTE DESLIGADO · \(held) \(held == 1 ? "GUARDADA" : "GUARDADAS")"
    }

    /// "09:14" hoje, "03/12 09:14" em outro dia.
    public static func time(_ date: Date, now: Date = Date(), calendar: Calendar = .current) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "pt_BR")
        formatter.calendar = calendar
        formatter.timeZone = calendar.timeZone
        formatter.dateFormat = calendar.isDate(date, inSameDayAs: now) ? "HH:mm" : "dd/MM HH:mm"
        return formatter.string(from: date)
    }

    /// O texto de uma fala com `código` e **negrito** desenhados, mantendo as quebras de linha.
    /// O que não é Markdown válido sai como texto puro.
    public static func rich(_ text: String) -> AttributedString {
        let options = AttributedString.MarkdownParsingOptions(interpretedSyntax: .inlineOnlyPreservingWhitespace)
        return (try? AttributedString(markdown: text, options: options)) ?? AttributedString(text)
    }
}
