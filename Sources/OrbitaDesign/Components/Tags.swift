import CoreImage
import CoreImage.CIFilterBuiltins
import SwiftUI
import OrbitaCore

/// Etiqueta do veredito de uma decisão: mono 10, raio 4, largura mínima 84.
/// O texto diz o estado; a cor só reforça.
public struct VerdictTag: View {
    public enum Style: String, Sendable, CaseIterable {
        case task, ignored, urgent, attention, asksYou, alert, corrected, failed, neutral

        public var title: String {
            switch self {
            case .task: "TAREFA"
            case .ignored: "IGNORADA"
            case .urgent: "URGENTE"
            case .attention: "ATENÇÃO"
            case .asksYou: "PEDE VOCÊ"
            case .alert: "ALERTA"
            case .corrected: "CORRIGIDA"
            case .failed: "FALHOU"
            case .neutral: "DECISÃO"
            }
        }

        var colors: (background: Color, text: Color) {
            switch self {
            case .task: (Tokens.Colors.accent, Tokens.Colors.onAccent)
            case .ignored, .neutral: (Tokens.Colors.tagQuiet, Tokens.Colors.textTertiary)
            case .urgent: (Tokens.Colors.attention, Tokens.Colors.onAttention)
            case .attention: (Tokens.Colors.tagNotice, Tokens.Colors.onAccent)
            case .asksYou: (Tokens.Colors.tagAskBg, Tokens.Colors.attention)
            case .alert: (Tokens.Colors.success, Tokens.Colors.onSuccess)
            case .corrected: (Tokens.Colors.tagCorrectedBg, Tokens.Colors.projectChipText)
            case .failed: (Tokens.Colors.tagQuiet, Tokens.Colors.danger)
            }
        }
    }

    private let style: Style
    private let title: String
    private let fixedWidth: Bool

    /// - Parameter fixedWidth: largura mínima de 84 pt, para alinhar em coluna (log). Na prévia a etiqueta abraça o texto.
    public init(_ style: Style, title: String? = nil, fixedWidth: Bool = true) {
        self.style = style
        self.title = title ?? style.title
        self.fixedWidth = fixedWidth
    }

    public var body: some View {
        Text(title)
            .font(Tokens.Fonts.hudLabel)
            .tracking(Tokens.Tracking.tag)
            .foregroundStyle(style.colors.text)
            .lineLimit(1)
            .padding(.horizontal, Tokens.Space.s8)
            .frame(minWidth: fixedWidth ? Tokens.Size.verdictTag.width : nil)
            .frame(height: Tokens.Size.verdictTag.height)
            .background(style.colors.background, in: RoundedRectangle(cornerRadius: Tokens.Radius.tag))
            .fixedSize()
            .accessibilityLabel(title.capitalized)
    }
}

extension Verdict {
    /// A etiqueta deste veredito. `urgency` distingue URGENTE de ATENÇÃO nos alertas de mensagem.
    public func tagStyle(urgency: Urgency? = nil, isCorrected: Bool = false) -> VerdictTag.Style {
        if isCorrected { return .corrected }
        switch self {
        case .task, .reclassified, .promptGenerated, .acted: return .task
        case .ignored: return .ignored
        case .alert:
            switch urgency {
            case .urgent: return .urgent
            case .attention: return .attention
            case nil: return .alert
            }
        case .needsApproval: return .asksYou
        case .failed: return .failed
        case .summary, .metric: return .neutral
        }
    }
}

extension Rule {
    /// A regra por extenso: "Ignorar quando o pedido é para outra pessoa".
    public var sentence: String {
        let lead = switch kind {
        case .create: "Criar tarefa quando"
        case .ignore: "Ignorar quando"
        case .condition: "Pedir confirmação quando"
        }
        let body = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let first = body.first else { return lead }
        // Sigla ou nome próprio no começo ("RAM…") fica como está.
        let second = body.dropFirst().first
        let lowered = second.map { $0.isUppercase } == true ? body : first.lowercased() + body.dropFirst()
        return "\(lead) \(lowered.hasSuffix(".") ? String(lowered.dropLast()) : lowered)"
    }
}

extension Confidence {
    public var displayName: String {
        switch self {
        case .high: "Alta"
        case .medium: "Média"
        case .low: "Baixa"
        }
    }
}

extension Sensitivity {
    public var displayName: String {
        switch self {
        case .conservative: "Conservador"
        case .balanced: "Equilibrado"
        case .attentive: "Atento"
        }
    }

    /// O que a sensibilidade muda, em uma frase.
    public var hint: String {
        switch self {
        case .conservative: "Só cria com pedido explícito."
        case .balanced: "Na dúvida, pergunta antes de criar."
        case .attentive: "Cria em qualquer sinal de pedido."
        }
    }

    /// A mesma frase para um planeta que não cria tarefa de mensagem (fase 9).
    public var actionHint: String {
        switch self {
        case .conservative: "Só age com sinal claro."
        case .balanced: "Na dúvida, pede você antes de agir."
        case .attentive: "Age em qualquer sinal."
        }
    }
}

/// Pílula de escolha: selecionada tem borda de destaque, fundo a 12% e um check.
public struct ChoiceChip: View {
    private let title: String
    private let isSelected: Bool
    private let showsCheck: Bool
    private let height: CGFloat
    private let action: () -> Void

    public init(_ title: String, isSelected: Bool, showsCheck: Bool = false, height: CGFloat = Tokens.Size.chip, action: @escaping () -> Void) {
        self.title = title
        self.isSelected = isSelected
        self.showsCheck = showsCheck
        self.height = height
        self.action = action
    }

    public var body: some View {
        Button(action: action) {
            HStack(spacing: Tokens.Space.s6) {
                if isSelected, showsCheck {
                    Image(systemName: "checkmark").font(Tokens.Fonts.iconClose).foregroundStyle(Tokens.Colors.accent)
                }
                Text(title).font(isSelected ? Tokens.Fonts.captionMedium : Tokens.Fonts.caption)
            }
            .foregroundStyle(isSelected ? Tokens.Colors.textPrimary : Tokens.Colors.textTertiary)
            .padding(.horizontal, Tokens.Space.s12)
            .frame(height: height)
            // Cápsula circular: com 30 pt de altura, a contínua (o padrão) desenha a borda com uma
            // sobra vertical em cada ponta.
            .background(isSelected ? Tokens.Colors.accent.opacity(Tokens.Opacity.selectedFill) : .clear, in: Capsule(style: .circular))
            .overlay(Capsule(style: .circular).strokeBorder(isSelected ? Tokens.Colors.accent : Tokens.Colors.border, lineWidth: Tokens.Stroke.hairline))
            .contentShape(Capsule(style: .circular))
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

/// Pílula violeta com o nome de um projeto.
public struct ProjectPill: View {
    private let name: String

    public init(_ name: String) {
        self.name = name
    }

    public var body: some View {
        Text(name)
            .font(Tokens.Fonts.caption)
            .foregroundStyle(Tokens.Colors.projectChipText)
            .lineLimit(1)
            .padding(.horizontal, Tokens.Space.s10)
            .frame(height: Tokens.Size.pill)
            .overlay(Capsule().strokeBorder(Tokens.Colors.projectChipBorder, lineWidth: Tokens.Stroke.hairline))
            .accessibilityLabel("Projeto \(name)")
    }
}

/// Avatar de contato: círculo para pessoa, quadrado arredondado para grupo, com as iniciais.
public struct ContactAvatar: View {
    private let name: String
    private let isGroup: Bool
    private let color: Color
    private let size: CGFloat

    /// - Parameter seed: o que escolhe a cor (o id do contato), para ela não mudar entre aberturas.
    public init(name: String, isGroup: Bool, seed: String, isMuted: Bool = false, size: CGFloat = Tokens.Size.avatar) {
        self.name = name
        self.isGroup = isGroup
        self.size = size
        let palette = Tokens.Colors.avatars
        let index = seed.unicodeScalars.reduce(0) { ($0 &+ Int($1.value)) % palette.count }
        self.color = isMuted ? Tokens.Colors.borderDashed : palette[index]
    }

    public var body: some View {
        let shape = RoundedRectangle(cornerRadius: isGroup ? Tokens.Radius.card : size / 2)
        Text(Self.initials(of: name, isGroup: isGroup))
            .font(size < Tokens.Size.avatar ? Tokens.Fonts.avatarSmall : Tokens.Fonts.avatar)
            .foregroundStyle(Tokens.Colors.bg)
            .frame(width: size, height: size)
            .background(color, in: shape)
            .accessibilityHidden(true)
    }

    /// "Ana" → "A"; "Grupo Produção" → "GP"; "Clientes VIP" → "VIP" (sigla já pronta no nome).
    public static func initials(of name: String, isGroup: Bool) -> String {
        let words = name.split(whereSeparator: { !$0.isLetter && !$0.isNumber }).map(String.init)
        guard let first = words.first else { return "?" }
        guard isGroup else { return String(first.prefix(1)).uppercased() }
        if let acronym = words.first(where: { $0.count >= 2 && $0.count <= 3 && $0 == $0.uppercased() && $0.contains(where: \.isLetter) }) {
            return acronym
        }
        return words.prefix(2).map { String($0.prefix(1)).uppercased() }.joined()
    }
}

/// Código QR do pareamento, desenhado no Mac (nada sai para serviço externo).
public struct QRCodeView: View {
    private let image: CGImage?
    private let size: CGFloat

    public init(_ code: String, size: CGFloat = Tokens.Size.qrCode) {
        self.size = size
        self.image = Self.render(code)
    }

    public var body: some View {
        Group {
            if let image {
                Image(decorative: image, scale: 1)
                    .interpolation(.none)
                    .resizable()
            } else {
                Text("Não deu para desenhar o código.")
                    .font(Tokens.Fonts.caption)
                    .foregroundStyle(Tokens.Colors.bg)
            }
        }
        .frame(width: size, height: size)
        .padding(Tokens.Space.s12)
        // O leitor do celular precisa de fundo claro e margem: é o único branco do app.
        .background(Tokens.Colors.textPrimary, in: RoundedRectangle(cornerRadius: Tokens.Radius.card))
        .accessibilityElement()
        .accessibilityLabel("Código QR para vincular o WhatsApp")
    }

    /// A imagem do código, um ponto por módulo. `nil` se o texto não couber num QR.
    public static func render(_ code: String) -> CGImage? {
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(code.utf8)
        filter.correctionLevel = "M"
        guard let output = filter.outputImage else { return nil }
        return CIContext(options: [.useSoftwareRenderer: true]).createCGImage(output, from: output.extent)
    }
}

#if DEBUG
struct Tags_Previews: PreviewProvider {
    static var previews: some View {
        VStack(alignment: .leading, spacing: Tokens.Space.s16) {
            FlowLayout(spacing: Tokens.Space.s8) {
                ForEach(VerdictTag.Style.allCases, id: \.self) { VerdictTag($0) }
                VerdictTag(.task, fixedWidth: false)
            }
            HStack(spacing: Tokens.Space.s8) {
                ChoiceChip("Todos os agentes", isSelected: true) {}
                ChoiceChip("Proxima", isSelected: false) {}
                ChoiceChip("Virar tarefa", isSelected: true, showsCheck: true, height: Tokens.Size.choiceChip) {}
            }
            HStack(spacing: Tokens.Space.s12) {
                ContactAvatar(name: "Ana", isGroup: false, seed: "ana")
                ContactAvatar(name: "Grupo Produção", isGroup: true, seed: "grupo")
                ContactAvatar(name: "Clientes VIP", isGroup: true, seed: "vip")
                ContactAvatar(name: "Família", isGroup: true, seed: "familia", isMuted: true)
                ProjectPill("Loja")
            }
            QRCodeView("2@exemplo-de-codigo-de-pareamento,chave,identidade")
        }
        .padding(Tokens.Space.s20)
        .background(Tokens.Colors.bgChrome)
        .previewDisplayName("Etiquetas, pílulas, avatares e QR")
    }
}
#endif
