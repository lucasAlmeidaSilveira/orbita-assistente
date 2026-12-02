import SwiftUI
import OrbitaCore

/// Esfera de um planeta. A cor vem da órbita; o estado muda o desenho:
/// eclipse apaga a esfera e deixa só o contorno, "pede você" ganha um arco âmbar pulsando.
/// O texto do estado fica por conta de `StateLabel`: a esfera sozinha nunca é a única pista.
public struct PlanetSphere: View {
    private let orbit: Orbit
    private let status: AgentStatus
    private let size: CGFloat
    private let isSelected: Bool

    public init(orbit: Orbit, status: AgentStatus = .orbiting, size: CGFloat = Tokens.Size.planetGraph, isSelected: Bool = false) {
        self.orbit = orbit
        self.status = status
        self.size = size
        self.isSelected = isSelected
    }

    public var body: some View {
        ZStack {
            if status == .waitingForYou {
                Flare(scale: size / Tokens.Size.planetGraph)
            }
            sphere
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }

    @ViewBuilder
    private var sphere: some View {
        switch status {
        case .eclipse:
            Circle()
                .fill(RadialGradient(
                    stops: [.init(color: Tokens.Spheres.eclipse[0], location: 0), .init(color: Tokens.Spheres.eclipse[1], location: 0.7)],
                    center: UnitPoint(x: 0.7, y: 0.7), startRadius: 0, endRadius: size * 0.99
                ))
                .overlay(Circle().strokeBorder(Tokens.Colors.eclipseBorder, lineWidth: Tokens.Stroke.hairline))
        case .failing, .budgetExceeded:
            lit.overlay(Circle().strokeBorder(Tokens.Colors.danger, lineWidth: Tokens.Stroke.beam))
        case .orbiting, .waitingForYou:
            lit
        }
    }

    private var lit: some View {
        let glow = isSelected ? Tokens.Glow.planetSelected : Tokens.Glow.planet
        let colors = orbit.sphereColors
        return Circle()
            .fill(RadialGradient(
                stops: [
                    .init(color: colors[0], location: 0), .init(color: colors[1], location: 0.45),
                    .init(color: colors[2], location: 1),
                ],
                center: UnitPoint(x: 0.35, y: 0.30), startRadius: 0, endRadius: size * 0.955
            ))
            .shadow(color: orbit.color.opacity(glow.opacity), radius: glow.radius * size / Tokens.Size.planetGraph)
    }
}

/// Arco âmbar de "erupção": o agente pede você.
struct Flare: View {
    let scale: CGFloat

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.orbitaMotionDisabled) private var motionDisabled

    var body: some View {
        // Sem animação o arco fica inteiro, não apagado.
        let isStill = reduceMotion || motionDisabled
        Repeating(duration: Tokens.Motion.flare, autoreverses: true) { phase in
            Ellipse()
                .stroke(Tokens.Colors.attention, lineWidth: Tokens.Stroke.beam)
                .frame(width: Tokens.Size.flare.width * scale, height: Tokens.Size.flare.height * scale)
                .rotationEffect(.degrees(Tokens.Motion.flareTilt))
                .opacity(isStill || phase ? 1 : Tokens.Motion.flareRest)
        }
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

/// Coroa do Lume: dois discos que respiram devagar atrás da estrela.
public struct Corona: View {
    public init() {}

    public var body: some View {
        Repeating(duration: Tokens.Motion.corona, autoreverses: true) { phase in
            ZStack {
                Circle().fill(Tokens.Colors.corona.opacity(0.10)).frame(width: Tokens.Size.coronaOuter, height: Tokens.Size.coronaOuter)
                Circle().fill(Tokens.Colors.corona.opacity(0.16)).frame(width: Tokens.Size.coronaInner, height: Tokens.Size.coronaInner)
            }
            .scaleEffect(phase ? Tokens.Motion.coronaSwell : 1)
            .opacity(phase ? Tokens.Motion.coronaPeak : Tokens.Motion.coronaRest)
        }
        .accessibilityHidden(true)
    }
}

/// Mira em volta do planeta selecionado: quatro cantos que giram devagar.
public struct Reticle: View {
    public init() {}

    public var body: some View {
        Repeating(duration: Tokens.Motion.reticle) { phase in
            ReticleShape()
                .stroke(Tokens.Colors.accent, lineWidth: Tokens.Stroke.reticle)
                .frame(width: Tokens.Size.reticle, height: Tokens.Size.reticle)
                .rotationEffect(.degrees(phase ? 360 : 0))
        }
        .accessibilityHidden(true)
    }
}

/// Os quatro cantos da mira, no quadro de 92 pt do design.
struct ReticleShape: Shape {
    func path(in rect: CGRect) -> Path {
        let unit = rect.width / 92
        func point(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
            CGPoint(x: rect.minX + x * unit, y: rect.minY + y * unit)
        }
        var path = Path()
        for corner in [[(8, 26), (8, 8), (26, 8)], [(66, 8), (84, 8), (84, 26)], [(84, 66), (84, 84), (66, 84)], [(26, 84), (8, 84), (8, 66)]] {
            path.move(to: point(CGFloat(corner[0].0), CGFloat(corner[0].1)))
            path.addLine(to: point(CGFloat(corner[1].0), CGFloat(corner[1].1)))
            path.addLine(to: point(CGFloat(corner[2].0), CGFloat(corner[2].1)))
        }
        return path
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

/// Estrela de quatro pontas que marca uma fonte de eventos.
public struct SourceStar: Shape {
    public init() {}

    public func path(in rect: CGRect) -> Path {
        let unit = rect.width / 24
        let points: [(CGFloat, CGFloat)] = [(12, 2), (13.6, 10.4), (22, 12), (13.6, 13.6), (12, 22), (10.4, 13.6), (2, 12), (10.4, 10.4)]
        var path = Path()
        path.move(to: CGPoint(x: rect.minX + points[0].0 * unit, y: rect.minY + points[0].1 * unit))
        for point in points.dropFirst() {
            path.addLine(to: CGPoint(x: rect.minX + point.0 * unit, y: rect.minY + point.1 * unit))
        }
        path.closeSubpath()
        return path
    }
}

extension Orbit {
    /// Luz, cor e sombra da esfera desta órbita.
    public var sphereColors: [Color] {
        switch self {
        case .comunicacao: Tokens.Spheres.cyan
        case .projetos: Tokens.Spheres.violet
        case .maquina: Tokens.Spheres.green
        }
    }
}

#if DEBUG
struct Spheres_Previews: PreviewProvider {
    static var previews: some View {
        HStack(spacing: Tokens.Space.s32) {
            PlanetSphere(orbit: .comunicacao, size: Tokens.Size.planetGraphSelected, isSelected: true)
                .frame(width: Tokens.Size.reticle, height: Tokens.Size.reticle)
                .background(Reticle())
            PlanetSphere(orbit: .projetos, status: .waitingForYou)
            PlanetSphere(orbit: .comunicacao, status: .eclipse)
            PlanetSphere(orbit: .maquina)
            PlanetSphere(orbit: .maquina, status: .failing("Falta a chave de API"))
            ZStack { Corona(); LumeStar() }
            LumeStar(size: Tokens.Size.lumeAvatar)
            OrbitaGlyph()
        }
        .padding(Tokens.Space.s32)
        .background(Tokens.Colors.bg)
        .previewDisplayName("Esferas por estado")
    }
}
#endif
