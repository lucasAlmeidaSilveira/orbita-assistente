import SwiftUI
import OrbitaCore

/// Esfera de um planeta, na cor da ficha do agente. Falhando, ganha o contorno de erro. O texto
/// do estado fica ao lado: a esfera sozinha nunca é a única pista.
public struct PlanetSphere: View {
    /// Luz, cor e sombra da esfera, e a cor do brilho em volta.
    private let colors: [Color]
    private let tint: Color
    private let isFailing: Bool
    private let size: CGFloat
    private let isSelected: Bool

    public init(color: PlanetColor, isFailing: Bool = false, size: CGFloat = Tokens.Size.planetGraph, isSelected: Bool = false) {
        self.colors = color.sphereColors
        self.tint = color.tint
        self.isFailing = isFailing
        self.size = size
        self.isSelected = isSelected
    }

    public var body: some View {
        sphere
            .frame(width: size, height: size)
            .accessibilityHidden(true)
    }

    @ViewBuilder
    private var sphere: some View {
        if isFailing {
            lit.overlay(Circle().strokeBorder(Tokens.Colors.danger, lineWidth: Tokens.Stroke.beam))
        } else {
            lit
        }
    }

    private var lit: some View {
        let glow = isSelected ? Tokens.Glow.planetSelected : Tokens.Glow.planet
        return Circle()
            .fill(RadialGradient(
                stops: [
                    .init(color: colors[0], location: 0), .init(color: colors[1], location: 0.45),
                    .init(color: colors[2], location: 1),
                ],
                center: UnitPoint(x: 0.35, y: 0.30), startRadius: 0, endRadius: size * 0.955
            ))
            .shadow(color: tint.opacity(glow.opacity), radius: glow.radius * size / Tokens.Size.planetGraph)
    }
}

/// A estrela do Lume, com o brilho quente em volta.
public struct LumeStar: View {
    private let size: CGFloat

    public init(size: CGFloat = Tokens.Size.lumeGraph) {
        self.size = size
    }

    public var body: some View {
        let isLarge = size >= Tokens.Size.lumeGraph
        Circle()
            .fill(RadialGradient(
                stops: [
                    .init(color: Tokens.Spheres.star[0], location: 0), .init(color: Tokens.Spheres.star[1], location: 0.38),
                    .init(color: Tokens.Spheres.star[2], location: 1),
                ],
                center: UnitPoint(x: 0.40, y: 0.35), startRadius: 0, endRadius: size * 0.885
            ))
            .frame(width: size, height: size)
            .shadow(
                color: Tokens.Colors.lumeGlow.opacity(isLarge ? Tokens.Glow.lumeNear.opacity : Tokens.Glow.lumeSmall.opacity),
                radius: isLarge ? Tokens.Glow.lumeNear.radius : Tokens.Glow.lumeSmall.radius * size / Tokens.Size.lumeAvatar
            )
            .shadow(
                color: Tokens.Colors.lumeGlowFar.opacity(isLarge ? Tokens.Glow.lumeFar.opacity : 0),
                radius: isLarge ? Tokens.Glow.lumeFar.radius : 0
            )
            .accessibilityHidden(true)
    }
}

/// Marca do Órbita: uma órbita inclinada, a estrela no centro e um planeta.
public struct OrbitaGlyph: View {
    private let size: CGFloat
    private let star: Color

    public init(size: CGFloat = 22, star: Color = Tokens.Spheres.star[1]) {
        self.size = size
        self.star = star
    }

    public var body: some View {
        Canvas { context, canvas in
            let unit = canvas.width / 22
            let center = CGPoint(x: canvas.width / 2, y: canvas.height / 2)
            var ring = context
            ring.translateBy(x: center.x, y: center.y)
            ring.rotate(by: .degrees(-20))
            ring.stroke(
                Path(ellipseIn: CGRect(x: -10 * unit, y: -4.5 * unit, width: 20 * unit, height: 9 * unit)),
                with: .color(Tokens.Colors.accent), lineWidth: 1.2 * unit
            )
            context.fill(Path(ellipseIn: CGRect(x: center.x - 4 * unit, y: center.y - 4 * unit, width: 8 * unit, height: 8 * unit)), with: .color(star))
            context.fill(Path(ellipseIn: CGRect(x: 17.9 * unit, y: 6 * unit, width: 3.2 * unit, height: 3.2 * unit)), with: .color(Tokens.Colors.accent))
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }
}

#if DEBUG
struct Spheres_Previews: PreviewProvider {
    static var previews: some View {
        HStack(spacing: Tokens.Space.s32) {
            PlanetSphere(color: .cyan, size: Tokens.Size.planetGraphSelected, isSelected: true)
            ForEach(PlanetColor.allCases, id: \.self) { PlanetSphere(color: $0) }
            PlanetSphere(color: .green, isFailing: true)
            LumeStar()
            LumeStar(size: Tokens.Size.lumeAvatar)
            OrbitaGlyph()
        }
        .padding(Tokens.Space.s32)
        .background(Tokens.Colors.bg)
        .previewDisplayName("Esferas")
    }
}
#endif
