import SwiftUI
import OrbitaCore

// MARK: Painel do Lume

/// Uma mudança que o Lume propõe na conversa: o que muda e, em uma frase, o que acontece. Nada
/// muda sem o clique em Confirmar. O estado vai em texto além da cor ("◐ ESPERA VOCÊ", "● FEITO").
public struct LumeActionCardView: View {
    private let card: LumeActionCard
    private let isBusy: Bool
    private let resolve: (Bool) -> Void

    public init(_ card: LumeActionCard, isBusy: Bool = false, resolve: @escaping (Bool) -> Void) {
        self.card = card
        self.isBusy = isBusy
        self.resolve = resolve
    }

    private var isOpen: Bool { card.kind == .open }

    /// O estado em texto, para a etiqueta e o VoiceOver.
    public static func stateLabel(_ card: LumeActionCard) -> String {
        switch card.state {
        case .pending: card.kind == .open ? "↗ IR PARA" : "◐ ESPERA VOCÊ"
        case .done: card.kind == .open ? "● ABERTO" : "● FEITO"
        case .declined: "○ RECUSADO"
        case .failed: "✕ NÃO DEU"
        }
    }

    private var stateColor: Color {
        switch card.state {
        case .pending: isOpen ? Tokens.Colors.accent : Tokens.Colors.attention
        case .done: Tokens.Colors.success
        case .declined: Tokens.Colors.textMuted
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
            HUDLabel(Self.stateLabel(card), color: stateColor, tracking: Tokens.Tracking.legend)
            Text(card.title)
                .font(Tokens.Fonts.bodyMedium)
                .foregroundStyle(card.state == .declined ? Tokens.Colors.textTertiary : Tokens.Colors.textPrimary)
                .fixedSize(horizontal: false, vertical: true)
            if !card.detail.isEmpty, card.state != .failed {
                Text(card.detail)
                    .font(Tokens.Fonts.caption)
                    .foregroundStyle(card.isDestructive && card.state == .pending ? Tokens.Colors.danger : Tokens.Colors.textTertiary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if card.state == .failed, let error = card.error {
                Text(error)
                    .font(Tokens.Fonts.caption)
                    .foregroundStyle(Tokens.Colors.danger)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if card.state == .pending {
                HStack(spacing: Tokens.Space.s8) {
                    if isOpen {
                        Button(card.title) { resolve(true) }
                            .buttonStyle(.orbita(.secondary, height: Tokens.Size.reply))
                    } else {
                        Button("Confirmar") { resolve(true) }
                            .buttonStyle(.orbita(card.isDestructive ? .danger : .primary, height: Tokens.Size.reply))
                            .accessibilityLabel("Confirmar: \(card.title)")
                        Button("Recusar") { resolve(false) }
                            .buttonStyle(.orbita(.secondary, height: Tokens.Size.reply))
                            .accessibilityLabel("Recusar: \(card.title)")
                    }
                    if isBusy {
                        Text("◌ fazendo…").font(Tokens.Fonts.caption).foregroundStyle(Tokens.Colors.textTertiary)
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
        .accessibilityLabel("\(Self.stateLabel(card).dropFirst(2).lowercased()): \(card.title)")
    }
}

/// O que o app escreve na conversa, sem ser fala do Lume ("✓ Draugr entrou em órbita."):
/// alinhado com o texto das falas, depois do avatar.
public struct LumeNote: View {
    private let text: String

    public init(_ text: String) {
        self.text = text
    }

    public var body: some View {
        Text(text)
            .font(Tokens.Fonts.caption)
            .foregroundStyle(Tokens.Colors.textTertiary)
            .padding(.leading, Tokens.Size.lumeAvatar + Tokens.Space.s12)
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}

#if DEBUG
struct LumeActionsComponents_Previews: PreviewProvider {
    static let pause = LumeActionCard(
        kind: .pauseAgent, title: "Pausar Kepler", detail: "Termina o que está fazendo e fica em eclipse até você retomar."
    )

    static var previews: some View {
        VStack(alignment: .leading, spacing: Tokens.Space.s12) {
            LumeActionCardView(pause) { _ in }
            LumeActionCardView(LumeActionCard(
                kind: .deleteAgent, title: "Excluir Draugr",
                detail: "Sai do sistema com as ligações dele. O log de decisões fica. Não dá para desfazer.", isDestructive: true
            )) { _ in }
            LumeActionCardView(pause, isBusy: true) { _ in }
            LumeActionCardView(LumeActionCard(kind: .pauseAgent, title: "Pausar Kepler", detail: "", state: .done)) { _ in }
            LumeActionCardView(LumeActionCard(kind: .deleteAgent, title: "Excluir Draugr", detail: "", state: .declined)) { _ in }
            LumeActionCardView(LumeActionCard(
                kind: .connect, title: "Ligar Kepler → Proxima", detail: "", state: .failed,
                error: "Kepler não manda tarefas que Proxima receba."
            )) { _ in }
            LumeActionCardView(LumeActionCard(kind: .open, title: "Abrir o log de Kepler", detail: "", destination: .log(AgentID("kepler")))) { _ in }
            LumeNote("✓ Draugr entrou em órbita.")
        }
        .padding(Tokens.Space.s24)
        .frame(width: Tokens.Size.modelsColumn)
        .background(Tokens.Colors.bg)
        .preferredColorScheme(.dark)
        .previewDisplayName("Cartões do Lume · todos os estados")
    }
}
#endif
