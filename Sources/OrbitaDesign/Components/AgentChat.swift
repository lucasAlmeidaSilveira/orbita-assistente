import SwiftUI
import OrbitaCore

// MARK: Chat de cada agente

/// A fala de um planeta no chat dele: a esfera, o nome em caixa alta na cor da órbita e o texto.
/// Embaixo vêm o cartão de mudança e o link para a decisão.
public struct AgentMessageView<Accessory: View>: View {
    private let planet: String
    private let orbit: Orbit
    private let text: String
    private let accessory: Accessory

    public init(planet: String, orbit: Orbit, text: String, @ViewBuilder accessory: () -> Accessory) {
        self.planet = planet
        self.orbit = orbit
        self.text = text
        self.accessory = accessory()
    }

    public var body: some View {
        HStack(alignment: .top, spacing: Tokens.Space.s12) {
            PlanetSphere(orbit: orbit, size: Tokens.Size.lumeAvatar)
                .frame(width: Tokens.Size.lumeAvatar, height: Tokens.Size.lumeAvatar)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: Tokens.Space.s12) {
                HUDLabel(planet, color: orbit.color)
                if !text.isEmpty {
                    Text(text)
                        .font(Tokens.Fonts.bodyLarge)
                        .lineSpacing(Tokens.chatLineSpacing)
                        .foregroundStyle(Tokens.Colors.textSecondary)
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityLabel("\(planet): \(text)")
                }
                accessory
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

extension AgentMessageView where Accessory == EmptyView {
    public init(planet: String, orbit: Orbit, text: String) {
        self.init(planet: planet, orbit: orbit, text: text) { EmptyView() }
    }
}

/// O que o Órbita escreve no chat de um agente (o cartão resolvido, a falha): alinhado com o
/// texto das falas; a falha em `danger`.
public struct AgentChatNote: View {
    private let text: String
    private let isError: Bool

    public init(_ text: String, isError: Bool = false) {
        self.text = text
        self.isError = isError
    }

    public var body: some View {
        Text(isError ? "✕ \(text)" : text)
            .font(Tokens.Fonts.caption)
            .foregroundStyle(isError ? Tokens.Colors.danger : Tokens.Colors.textTertiary)
            .fixedSize(horizontal: false, vertical: true)
            .textSelection(.enabled)
            .padding(.leading, Tokens.Size.lumeAvatar + Tokens.Space.s12)
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// A mudança na inteligência que o agente propõe no chat: o texto é escrito em código, e nada
/// muda sem o Confirmar. As cores e os estados seguem o `LumeActionCardView`.
public struct AgentChatCardView: View {
    private let card: AgentChatCard
    private let isBusy: Bool
    private let resolve: (Bool) -> Void

    public init(_ card: AgentChatCard, isBusy: Bool = false, resolve: @escaping (Bool) -> Void) {
        self.card = card
        self.isBusy = isBusy
        self.resolve = resolve
    }

    /// O estado em texto, para a etiqueta e o VoiceOver.
    public static func stateLabel(_ state: AgentChatCard.State) -> String {
        switch state {
        case .pending: "◐ ESPERA VOCÊ"
        case .confirmed: "● FEITO"
        case .declined: "○ RECUSADO"
        case .failed: "✕ NÃO DEU"
        case .expired: "○ NÃO VALE MAIS"
        }
    }

    private var stateColor: Color {
        switch card.state {
        case .pending: Tokens.Colors.attention
        case .confirmed: Tokens.Colors.success
        case .declined, .expired: Tokens.Colors.textMuted
        case .failed: Tokens.Colors.danger
        }
    }

    private var borderColor: Color {
        switch card.state {
        case .pending: card.isDestructive ? Tokens.Colors.dangerBorder : Tokens.Colors.cardBorder
        case .failed: Tokens.Colors.dangerBorder
        default: Tokens.Colors.borderSubtle
        }
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: Tokens.Space.s6) {
            HUDLabel(Self.stateLabel(card.state), color: stateColor, tracking: Tokens.Tracking.legend)
            Text(card.title)
                .font(Tokens.Fonts.bodyMedium)
                .foregroundStyle(card.state == .pending || card.state == .confirmed ? Tokens.Colors.textPrimary : Tokens.Colors.textTertiary)
            if !card.detail.isEmpty {
                Text(card.detail)
                    .font(Tokens.Fonts.caption)
                    .foregroundStyle(card.isDestructive && card.state == .pending ? Tokens.Colors.danger : Tokens.Colors.textTertiary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let note = card.note, card.state == .failed || card.state == .expired {
                Text(note)
                    .font(Tokens.Fonts.caption)
                    .foregroundStyle(card.state == .failed ? Tokens.Colors.danger : Tokens.Colors.textTertiary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if card.state == .pending {
                HStack(spacing: Tokens.Space.s8) {
                    Button("Confirmar") { resolve(true) }
                        .buttonStyle(.orbita(card.isDestructive ? .danger : .primary, height: Tokens.Size.reply))
                        .accessibilityLabel("Confirmar: \(card.title)")
                    Button("Recusar") { resolve(false) }
                        .buttonStyle(.orbita(.secondary, height: Tokens.Size.reply))
                        .accessibilityLabel("Recusar: \(card.title)")
                    if isBusy {
                        Text("◌ gravando…").font(Tokens.Fonts.caption).foregroundStyle(Tokens.Colors.textTertiary)
                    }
                }
                .disabled(isBusy)
                .padding(.top, Tokens.Space.s4)
            }
        }
        .padding(.vertical, Tokens.Space.s12)
        .padding(.horizontal, Tokens.Space.s16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Tokens.Colors.surfaceRaised, in: RoundedRectangle(cornerRadius: Tokens.Radius.panel))
        .overlay(RoundedRectangle(cornerRadius: Tokens.Radius.panel).strokeBorder(borderColor, lineWidth: Tokens.Stroke.hairline))
        .accessibilityElement(children: .contain)
        .accessibilityLabel("\(Self.stateLabel(card.state).dropFirst(2).lowercased()): \(card.title)")
    }
}

#if DEBUG
struct AgentChatComponents_Previews: PreviewProvider {
    static var previews: some View {
        VStack(alignment: .leading, spacing: Tokens.Space.s16) {
            AgentMessageView(planet: "Vega", orbit: .maquina, text: "Posso ignorar figurinhas daqui em diante.") {
                AgentChatCardView(AgentChatCard(title: "Editar Vega", detail: "Muda regras. Regras ativas: 1 → 2.", isDestructive: false)) { _ in }
            }
            AgentChatCardView(AgentChatCard(
                title: "Editar Vega", detail: "Muda autonomia. Autonomia: Sugerir → Agir. Agindo, ele faz sem pedir você.", isDestructive: true
            )) { _ in }
            AgentChatCardView(AgentChatCard(title: "Editar Vega", detail: "Muda regras.", isDestructive: false, state: .confirmed)) { _ in }
            AgentChatCardView(AgentChatCard(title: "Editar Vega", detail: "", isDestructive: false, state: .failed, note: "Nada muda em Vega.")) { _ in }
            AgentChatNote("Confirmei: Editar Vega. Feito.")
            AgentChatNote("Limite do plano do Claude Code até 19:07.", isError: true)
        }
        .padding(Tokens.Space.s24)
        .frame(width: Tokens.Size.lumePanel.width)
        .background(Tokens.Colors.bg)
        .preferredColorScheme(.dark)
        .previewDisplayName("Chat do agente · componentes")
    }
}
#endif
