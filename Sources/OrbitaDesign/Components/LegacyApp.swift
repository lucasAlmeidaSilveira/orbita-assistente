import SwiftUI

/// A oferta de abrir ao iniciar sessão: o app diz o estado e o que cada clique faz.
public struct LoginOffer {
    public var state: LoginItemPresentation.State
    /// O motivo do último pedido que o macOS recusou.
    public var problem: String?
    public var toggle: () -> Void
    /// Ajustes do Sistema › Geral › Itens de Início, quando o macOS espera aprovação.
    public var approve: () -> Void

    public init(state: LoginItemPresentation.State, problem: String? = nil, toggle: @escaping () -> Void = {}, approve: @escaping () -> Void = {}) {
        self.state = state
        self.problem = problem
        self.toggle = toggle
        self.approve = approve
    }
}

/// Em que pé está a saída do Orbita antigo, para o aviso e para a linha.
public enum LegacyAppPhase: Equatable, Sendable {
    case idle
    /// Pediu ao antigo que encerre e espera até 5 s.
    case working
    /// O motivo, já com o "✕".
    case failed(String)
}

/// O aviso do Orbita antigo no alto de Fontes (`docs/design/fontes.png`): o que acontece, a oferta
/// de abrir ao iniciar sessão e os botões. Depois de "Agora não" fica a `LegacyAppLine` no fim da
/// tela; depois do Lixo, a `LegacyAppTrashedNote`.
public struct LegacyAppNotice: View {
    private let phase: LegacyAppPhase
    private let login: LoginOffer?
    private let retire: () -> Void
    private let dismiss: () -> Void

    public init(phase: LegacyAppPhase, login: LoginOffer?, retire: @escaping () -> Void, dismiss: @escaping () -> Void) {
        self.phase = phase
        self.login = login
        self.retire = retire
        self.dismiss = dismiss
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HUDLabel(LegacyAppPresentation.state, color: Tokens.Colors.attention, tracking: Tokens.Tracking.legend)
                .accessibilityLabel("Orbita antigo")
                .accessibilityAddTraits(.isHeader)
            Text(LegacyAppPresentation.message)
                .font(Tokens.Fonts.body)
                .lineSpacing(Tokens.Space.s3)
                .foregroundStyle(Tokens.Colors.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, Tokens.Space.s8)
            if let login {
                LegacyLoginRow(offer: login).padding(.top, Tokens.Space.s12)
            }
            HStack(spacing: Tokens.Space.s8) {
                LegacyRetireButton(phase: phase, action: retire)
                Button(action: dismiss) {
                    Text(LegacyAppPresentation.notNow)
                        .font(Tokens.Fonts.captionMedium)
                        .foregroundStyle(Tokens.Colors.textTertiary)
                        .padding(.horizontal, Tokens.Space.s6)
                        .frame(height: Tokens.Size.fieldSmall)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(phase == .working)
                .accessibilityHint("O aviso sai do alto e fica uma linha no fim de Fontes")
            }
            .padding(.top, Tokens.Space.s12)
            LegacyFailureText(phase: phase)
        }
        .padding(Tokens.Space.s16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Tokens.Colors.attentionBg, in: RoundedRectangle(cornerRadius: Tokens.Radius.panel))
        .overlay(RoundedRectangle(cornerRadius: Tokens.Radius.panel).strokeBorder(Tokens.Colors.attentionBorder, lineWidth: Tokens.Stroke.hairline))
        .accessibilityElement(children: .contain)
    }
}

/// Depois de "Agora não": uma linha no fim de Fontes com o mesmo botão. Não abre a janela.
public struct LegacyAppLine: View {
    private let phase: LegacyAppPhase
    private let retire: () -> Void

    public init(phase: LegacyAppPhase, retire: @escaping () -> Void) {
        self.phase = phase
        self.retire = retire
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: Tokens.Space.s12) {
                HUDLabel(LegacyAppPresentation.state, color: Tokens.Colors.attention, tracking: Tokens.Tracking.legend)
                    .fixedSize()
                    .accessibilityLabel("Orbita antigo")
                Text(LegacyAppPresentation.line)
                    .font(Tokens.Fonts.caption)
                    .foregroundStyle(Tokens.Colors.textTertiary)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: Tokens.Space.s12)
                LegacyRetireButton(phase: phase, action: retire)
            }
            LegacyFailureText(phase: phase)
        }
        .padding(.horizontal, Tokens.Space.s16)
        .padding(.vertical, Tokens.Space.s12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Tokens.Colors.attentionBg, in: RoundedRectangle(cornerRadius: Tokens.Radius.panel))
        .overlay(RoundedRectangle(cornerRadius: Tokens.Radius.panel).strokeBorder(Tokens.Colors.attentionBorder, lineWidth: Tokens.Stroke.hairline))
        .accessibilityElement(children: .contain)
    }
}

/// Depois do Lixo, no lugar do aviso, até o app fechar.
public struct LegacyAppTrashedNote: View {
    public init() {}

    public var body: some View {
        VStack(alignment: .leading, spacing: Tokens.Space.s8) {
            HUDLabel(LegacyAppPresentation.trashedState, color: Tokens.Colors.success, tracking: Tokens.Tracking.legend)
                .accessibilityLabel("Orbita antigo no Lixo")
            Text(LegacyAppPresentation.trashed)
                .font(Tokens.Fonts.body)
                .lineSpacing(Tokens.Space.s3)
                .foregroundStyle(Tokens.Colors.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(Tokens.Space.s16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Tokens.Colors.surface, in: RoundedRectangle(cornerRadius: Tokens.Radius.panel))
        .overlay(RoundedRectangle(cornerRadius: Tokens.Radius.panel).strokeBorder(Tokens.Colors.borderSubtle, lineWidth: Tokens.Stroke.hairline))
        .accessibilityElement(children: .combine)
    }
}

/// "Encerrar e mover para o Lixo…"; enquanto o antigo encerra, o texto diz isso e o botão apaga.
private struct LegacyRetireButton: View {
    let phase: LegacyAppPhase
    let action: () -> Void

    var body: some View {
        Button(phase == .working ? LegacyAppPresentation.retiring : LegacyAppPresentation.retire, action: action)
            .buttonStyle(OrbitaButtonStyle(.attention, height: Tokens.Size.fieldSmall, isCompact: true))
            .fixedSize()
            .disabled(phase == .working)
    }
}

/// O motivo de não ter ido para o Lixo, embaixo dos botões.
private struct LegacyFailureText: View {
    let phase: LegacyAppPhase

    var body: some View {
        if case .failed(let reason) = phase {
            Text(reason)
                .font(Tokens.Fonts.caption)
                .lineSpacing(Tokens.Space.s2)
                .foregroundStyle(Tokens.Colors.danger)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, Tokens.Space.s10)
                .accessibilityLabel(reason.trimmingCharacters(in: .symbols.union(.whitespaces)))
        }
    }
}

/// "Abrir o Órbita ao iniciar sessão", com o interruptor ou, esperando aprovação, o botão dos Ajustes.
private struct LegacyLoginRow: View {
    let offer: LoginOffer

    var body: some View {
        HStack(spacing: Tokens.Space.s12) {
            VStack(alignment: .leading, spacing: Tokens.Space.s2) {
                Text(LoginItemPresentation.offerTitle).font(Tokens.Fonts.body)
                Text(LoginItemPresentation.hint(offer.state, problem: offer.problem))
                    .font(Tokens.Fonts.small)
                    .foregroundStyle(offer.problem == nil ? Tokens.Colors.textMuted : Tokens.Colors.danger)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: Tokens.Space.s12)
            if offer.state == .needsApproval {
                Button(LoginItemPresentation.approve, action: offer.approve)
                    .buttonStyle(OrbitaButtonStyle(.secondary, height: Tokens.Size.fieldSmall, isCompact: true))
                    .fixedSize()
            } else {
                OrbitaToggle(isOn: Binding(get: { offer.state == .on }, set: { _ in offer.toggle() }), label: LoginItemPresentation.offerTitle)
                    .disabled(offer.state == .unsupported)
            }
        }
        .padding(.horizontal, Tokens.Space.s12)
        .padding(.vertical, Tokens.Space.s10)
        .overlay(RoundedRectangle(cornerRadius: Tokens.Radius.card).strokeBorder(Tokens.Colors.attentionBorder, lineWidth: Tokens.Stroke.hairline))
        .accessibilityElement(children: .contain)
    }
}

#if DEBUG
struct LegacyApp_Previews: PreviewProvider {
    private static func notice(_ phase: LegacyAppPhase = .idle, login: LoginItemPresentation.State? = .off, problem: String? = nil) -> some View {
        LegacyAppNotice(phase: phase, login: login.map { LoginOffer(state: $0, problem: problem) }, retire: {}, dismiss: {})
    }

    static var previews: some View {
        Group {
            notice().previewDisplayName("Aviso · oferta desligada")
            notice(login: .on).previewDisplayName("Aviso · oferta ligada")
            notice(login: .needsApproval).previewDisplayName("Aviso · espera aprovação")
            notice(login: .unsupported).previewDisplayName("Aviso · oferta indisponível (cópia fora de Aplicativos)")
            notice(login: nil).previewDisplayName("Aviso · sem a oferta")
            notice(login: .off, problem: "O macOS não deixou abrir o Órbita ao iniciar sessão: operação não permitida.")
                .previewDisplayName("Aviso · o macOS recusou")
            notice(.working).previewDisplayName("Aviso · encerrando")
            notice(.failed(LegacyAppPresentation.didNotQuit)).previewDisplayName("Aviso · não encerrou")
            notice(.failed(LegacyAppPresentation.trashFailed("Você não tem permissão."))).previewDisplayName("Aviso · Lixo recusado")
            LegacyAppLine(phase: .idle, retire: {}).previewDisplayName("Linha · depois de Agora não")
            LegacyAppLine(phase: .working, retire: {}).previewDisplayName("Linha · encerrando")
            LegacyAppLine(phase: .failed(LegacyAppPresentation.didNotQuit), retire: {}).previewDisplayName("Linha · não encerrou")
            LegacyAppTrashedNote().previewDisplayName("No Lixo")
        }
        .frame(width: 760)
        .padding(Tokens.Space.s24)
        .background(Tokens.Colors.bg)
        .preferredColorScheme(.dark)
    }
}
#endif
