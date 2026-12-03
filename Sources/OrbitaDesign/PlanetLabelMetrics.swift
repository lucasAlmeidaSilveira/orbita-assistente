import AppKit
import OrbitaCore

/// Tamanho do texto de um planeta no Órbitas (nome e linha de estado), medido com as fontes do
/// design, para o `OrbitLayout` escolher o lado do texto sem a View existir ainda.
public enum PlanetLabelMetrics {
    public static func size(
        of manifest: AgentManifest, status: AgentStatus, isSelected: Bool, isNew: Bool = false, isCompact: Bool = false
    ) -> CGSize {
        let isProminent = isSelected || status == .waitingForYou
        return size(
            name: manifest.planet,
            state: StateLabel.text(manifest: manifest, status: status, isNew: isNew, isCompact: isCompact),
            isProminent: isProminent
        )
    }

    /// Os dois tamanhos que o `OrbitLayout.planetLabels` compara: linha inteira e curta.
    public static func sizes(of manifest: AgentManifest, status: AgentStatus, isSelected: Bool, isNew: Bool = false) -> OrbitLayout.LabelSizes {
        OrbitLayout.LabelSizes(
            full: size(of: manifest, status: status, isSelected: isSelected, isNew: isNew),
            compact: size(of: manifest, status: status, isSelected: isSelected, isNew: isNew, isCompact: true)
        )
    }

    /// O nome de cada anel ("PROJETOS"), medido uma vez: o texto de um planeta não o cobre.
    static let ringLabelSizes: [Orbit: CGSize] = {
        FontRegistry.registerBundledFonts()
        let ringFont = font(Tokens.Fonts.mono, size: 9, weight: .regular)
        return Orbit.allCases.reduce(into: [:]) { sizes, orbit in
            let text = orbit.displayName.uppercased() as NSString
            let size = text.size(withAttributes: [.font: ringFont, .kern: Tokens.Tracking.ring])
            sizes[orbit] = CGSize(width: size.width.rounded(.up), height: lineHeight(ringFont).rounded(.up))
        }
    }()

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
