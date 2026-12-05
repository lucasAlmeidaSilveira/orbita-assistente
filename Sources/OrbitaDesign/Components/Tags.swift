import CoreImage
import CoreImage.CIFilterBuiltins
import SwiftUI
import OrbitaCore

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
            HStack(spacing: Tokens.Space.s8) {
                ChoiceChip("Todos os agentes", isSelected: true) {}
                ChoiceChip("Io", isSelected: false) {}
                ChoiceChip("Virar tarefa", isSelected: true, showsCheck: true, height: Tokens.Size.choiceChip) {}
            }
            QRCodeView("2@exemplo-de-codigo-de-pareamento,chave,identidade")
        }
        .padding(Tokens.Space.s20)
        .background(Tokens.Colors.bgChrome)
        .previewDisplayName("Escolhas e QR")
    }
}
#endif
