import AppKit
import OrbitaCore

/// Tamanho do texto de um planeta no Órbitas (nome e linha de estado), medido com as fontes do
/// design, para o `OrbitLayout` escolher o lado do texto sem a View existir ainda.
public enum PlanetLabelMetrics {
    public static func size(of manifest: AgentManifest, status: AgentStatus, isSelected: Bool, isNew: Bool = false) -> CGSize {
        let isProminent = isSelected || status == .waitingForYou
        return size(
            name: manifest.planet, state: StateLabel.text(manifest: manifest, status: status, isNew: isNew),
            isProminent: isProminent
        )
    }

    static func size(name: String, state: String, isProminent: Bool) -> CGSize {
        FontRegistry.registerBundledFonts()
        let nameFont = font(Tokens.Fonts.grotesk, size: isProminent ? 14 : 13, weight: .semibold)
        let stateFont = font(Tokens.Fonts.mono, size: 10, weight: .regular)
        let nameWidth = (name as NSString).size(withAttributes: [.font: nameFont]).width
        let stateWidth = (state as NSString).size(withAttributes: [.font: stateFont, .kern: Tokens.Tracking.planet]).width
        let height = lineHeight(nameFont) + Tokens.Space.s2 + lineHeight(stateFont)
        return CGSize(width: max(nameWidth, stateWidth).rounded(.up), height: height.rounded(.up))
    }

    private static func font(_ family: String, size: CGFloat, weight: NSFont.Weight) -> NSFont {
        let descriptor = NSFontDescriptor(fontAttributes: [
            .family: family,
            .traits: [NSFontDescriptor.TraitKey.weight: weight],
        ])
        return NSFont(descriptor: descriptor, size: size) ?? .systemFont(ofSize: size, weight: weight)
    }

    private static func lineHeight(_ font: NSFont) -> CGFloat {
        font.ascender - font.descender + font.leading
    }
}
