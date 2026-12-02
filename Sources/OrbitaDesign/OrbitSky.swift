import SwiftUI
import OrbitaCore

/// Uma linha do grafo: de uma fonte ou agente até um agente.
public struct SkyLink: Hashable, Sendable {
    public enum Kind: Hashable, Sendable {
        /// Fonte alimentando um agente: pontilhado fino na cor da órbita de destino.
        case source(Orbit)
        /// Trajetória pausada ou agente em eclipse: pontilhado cinza.
        case paused
    }

    public let start: CGPoint
    public let end: CGPoint
    public let control: CGPoint
    public let kind: Kind

    public init(start: CGPoint, end: CGPoint, control: CGPoint, kind: Kind) {
        self.start = start
        self.end = end
        self.control = control
        self.kind = kind
    }
}

/// Fundo parado da visão de Órbitas: poeira de estrelas, anéis, nomes das órbitas e linhas das fontes.
/// É um `Canvas` só, redesenhado apenas quando o tamanho ou as linhas mudam. O que anima
/// (coroa, mira, feixes) fica em camadas pequenas por cima.
public struct OrbitSky: View {
    private let layout: OrbitLayout
    private let links: [SkyLink]

    public init(layout: OrbitLayout, links: [SkyLink] = []) {
        self.layout = layout
        self.links = links
    }

    public var body: some View {
        Canvas { context, _ in
            for star in layout.dust {
                let rect = CGRect(x: star.center.x - star.radius, y: star.center.y - star.radius, width: star.radius * 2, height: star.radius * 2)
                context.fill(Path(ellipseIn: rect), with: .color(Tokens.Colors.starDust))
            }

            for orbit in Orbit.allCases {
                context.stroke(
                    Path(ellipseIn: layout.ringRect(for: orbit)),
                    with: .color(orbit.color.opacity(orbit.ringOpacity)), lineWidth: Tokens.Stroke.hairline
                )
                let label = Text(orbit.displayName.uppercased())
                    .font(Tokens.Fonts.ringLabel)
                    .tracking(Tokens.Tracking.ring)
                    .foregroundStyle(orbit.color.opacity(0.8))
                context.draw(label, at: layout.ringLabelAnchor(for: orbit), anchor: .bottom)
            }

            for link in links {
                var path = Path()
                path.move(to: link.start)
                path.addQuadCurve(to: link.end, control: link.control)
                let color: Color = switch link.kind {
                case .source(let orbit): orbit.color.opacity(0.45)
                case .paused: Tokens.Colors.pausedLine.opacity(0.5)
                }
                context.stroke(path, with: .color(color), style: StrokeStyle(lineWidth: Tokens.Stroke.hairline, dash: Tokens.Stroke.sourceDash))
            }
        }
        .background(SkyBackdrop())
        .accessibilityHidden(true)
    }
}

/// Fundo da área principal: o brilho quente do Lume e uma nebulosa violeta no canto.
public struct SkyBackdrop: View {
    public init() {}

    public var body: some View {
        GeometryReader { proxy in
            let size = proxy.size
            ZStack {
                Tokens.Colors.bg
                EllipticalGradient(
                    colors: [Tokens.Colors.lumeGlow.opacity(0.10), Tokens.Colors.lumeGlow.opacity(0)],
                    center: UnitPoint(x: 0.5, y: 0.47), startRadiusFraction: 0, endRadiusFraction: Tokens.Glow.lumeHalo
                )
                EllipticalGradient(
                    colors: [Tokens.Colors.nebula.opacity(0.10), Tokens.Colors.nebula.opacity(0)],
                    center: UnitPoint(x: 0.85, y: 0.15), startRadiusFraction: 0, endRadiusFraction: Tokens.Glow.nebulaHalo
                )
            }
            .frame(width: size.width, height: size.height)
        }
        .accessibilityHidden(true)
    }
}

/// Feixe de dados entre dois agentes: tracejado na cor de destaque que corre no sentido do fluxo.
public struct Beam: View {
    private let start: CGPoint
    private let end: CGPoint
    private let control: CGPoint
    private let isFlowing: Bool

    /// - Parameter isFlowing: `false` deixa o feixe parado e cinza (trajetória pausada).
    public init(start: CGPoint, end: CGPoint, control: CGPoint, isFlowing: Bool = true) {
        self.start = start
        self.end = end
        self.control = control
        self.isFlowing = isFlowing
    }

    public var body: some View {
        if isFlowing {
            Repeating(duration: Tokens.Motion.beam) { phase in
                BeamShape(start: start, end: end, control: control, phase: phase ? -Tokens.Stroke.beamTravel : 0)
                    .fill(Tokens.Colors.accent)
            }
            .accessibilityHidden(true)
        } else {
            BeamShape(start: start, end: end, control: control, phase: 0)
                .fill(Tokens.Colors.pausedLine.opacity(0.6))
                .accessibilityHidden(true)
        }
    }
}

/// A curva do feixe já tracejada, com a fase do tracejado animável.
struct BeamShape: Shape {
    let start: CGPoint
    let end: CGPoint
    let control: CGPoint
    var phase: CGFloat

    var animatableData: CGFloat {
        get { phase }
        set { phase = newValue }
    }

    func path(in rect: CGRect) -> Path {
        var path = Path()
        path.move(to: start)
        path.addQuadCurve(to: end, control: control)
        return path.strokedPath(StrokeStyle(lineWidth: Tokens.Stroke.beam, dash: Tokens.Stroke.beamDash, dashPhase: phase))
    }
}

#if DEBUG
struct OrbitSky_Previews: PreviewProvider {
    static var previews: some View {
        let layout = OrbitLayout(size: OrbitLayout.designSize)
        let proxima = layout.position(orbit: .comunicacao, index: 0, count: 2)
        let kepler = layout.position(orbit: .projetos, index: 0, count: 1)
        let whatsapp = layout.sourceAnchor(.whatsapp)
        ZStack {
            OrbitSky(layout: layout, links: [
                SkyLink(start: whatsapp, end: proxima, control: layout.control(from: whatsapp, to: proxima, bend: 0.12), kind: .source(.comunicacao)),
            ])
            Beam(start: proxima, end: kepler, control: layout.control(from: proxima, to: kepler, bend: 0.3))
            ZStack { Corona(); LumeStar() }.position(layout.center)
        }
        .frame(width: OrbitLayout.designSize.width, height: OrbitLayout.designSize.height)
        .previewDisplayName("Céu com anéis e feixe")
    }
}
#endif
