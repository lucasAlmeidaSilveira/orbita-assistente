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
                    .foregroundStyle(orbit.color.opacity(Tokens.Opacity.ringLabel))
                context.draw(label, at: layout.ringLabelAnchor(for: orbit), anchor: .bottom)
            }

            for link in links {
                var path = Path()
                path.move(to: link.start)
                path.addQuadCurve(to: link.end, control: link.control)
                let color: Color = switch link.kind {
                case .source(let orbit): orbit.color.opacity(Tokens.Opacity.sourceLine)
                case .paused: Tokens.Colors.pausedLine.opacity(Tokens.Opacity.pausedSourceLine)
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
                    colors: [Tokens.Colors.lumeGlow.opacity(Tokens.Opacity.halo), Tokens.Colors.lumeGlow.opacity(0)],
                    center: UnitPoint(x: 0.5, y: 0.47), startRadiusFraction: 0, endRadiusFraction: Tokens.Glow.lumeHalo
                )
                EllipticalGradient(
                    colors: [Tokens.Colors.nebula.opacity(Tokens.Opacity.halo), Tokens.Colors.nebula.opacity(0)],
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
    private let isNew: Bool
    private let isSelected: Bool

    /// - Parameters:
    ///   - isFlowing: `false` deixa o feixe parado e cinza (trajetória pausada).
    ///   - isNew: trajetória de entrada de um agente recém-lançado, em âmbar.
    ///   - isSelected: a ligação aberta no inspetor: mais grossa, com halo.
    public init(start: CGPoint, end: CGPoint, control: CGPoint, isFlowing: Bool = true, isNew: Bool = false, isSelected: Bool = false) {
        self.start = start
        self.end = end
        self.control = control
        self.isFlowing = isFlowing
        self.isNew = isNew
        self.isSelected = isSelected
    }

    public var body: some View {
        ZStack {
            if isSelected { LinkHalo(start: start, end: end, control: control) }
            if isFlowing {
                SkyLayer(animation: .beam(start: start, end: end, control: control, isNew: isNew, isSelected: isSelected))
            } else {
                BeamShape(start: start, end: end, control: control)
                    .fill(Tokens.Colors.pausedLine.opacity(Tokens.Opacity.pausedBeam))
                    .accessibilityHidden(true)
            }
        }
        .allowsHitTesting(false)
    }
}

/// A curva de uma ligação no céu (feixe ou linha de fonte), em coordenadas da área toda.
public struct SkyCurve: Shape {
    private let start: CGPoint
    private let end: CGPoint
    private let control: CGPoint

    public init(start: CGPoint, end: CGPoint, control: CGPoint) {
        self.start = start
        self.end = end
        self.control = control
    }

    public func path(in rect: CGRect) -> Path {
        var path = Path()
        path.move(to: start)
        path.addQuadCurve(to: end, control: control)
        return path
    }
}

/// Halo largo na cor de destaque por baixo da ligação selecionada.
public struct LinkHalo: View {
    private let start: CGPoint
    private let end: CGPoint
    private let control: CGPoint

    public init(start: CGPoint, end: CGPoint, control: CGPoint) {
        self.start = start
        self.end = end
        self.control = control
    }

    public var body: some View {
        SkyCurve(start: start, end: end, control: control)
            .stroke(Tokens.Colors.accent.opacity(Tokens.Opacity.beamHalo), style: StrokeStyle(lineWidth: Tokens.Stroke.beamHalo, lineCap: .round))
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }
}

/// A linha de uma fonte quando a ligação dela está selecionada: o halo e o pontilhado na cor de
/// destaque, por cima da linha parada do céu.
public struct SelectedSourceLink: View {
    private let link: SkyLink

    public init(_ link: SkyLink) {
        self.link = link
    }

    public var body: some View {
        ZStack {
            LinkHalo(start: link.start, end: link.end, control: link.control)
            SkyCurve(start: link.start, end: link.end, control: link.control)
                .stroke(Tokens.Colors.accent, style: StrokeStyle(lineWidth: Tokens.Stroke.beam, dash: Tokens.Stroke.sourceDash))
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

/// O arraste de ligar: a linha tracejada do planeta de origem até o cursor (ou até o planeta que
/// aceita a ligação, quando o cursor está nele).
public struct LinkDragLine: View {
    private let start: CGPoint
    private let end: CGPoint
    private let control: CGPoint

    public init(start: CGPoint, end: CGPoint, control: CGPoint) {
        self.start = start
        self.end = end
        self.control = control
    }

    public var body: some View {
        SkyCurve(start: start, end: end, control: control)
            .stroke(Tokens.Colors.accent, style: StrokeStyle(lineWidth: Tokens.Stroke.beam, lineCap: .round, dash: Tokens.Stroke.linkDragDash))
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }
}

/// A curva do feixe, tracejada e parada (trajetória pausada).
struct BeamShape: Shape {
    let start: CGPoint
    let end: CGPoint
    let control: CGPoint

    func path(in rect: CGRect) -> Path {
        var path = Path()
        path.move(to: start)
        path.addQuadCurve(to: end, control: control)
        return path.strokedPath(StrokeStyle(lineWidth: Tokens.Stroke.beam, dash: Tokens.Stroke.beamDash))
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

        ZStack {
            OrbitSky(layout: layout, links: [
                SkyLink(start: whatsapp, end: proxima, control: layout.control(from: whatsapp, to: proxima, bend: 0.12), kind: .source(.comunicacao)),
            ])
            SelectedSourceLink(SkyLink(start: whatsapp, end: proxima, control: layout.control(from: whatsapp, to: proxima, bend: 0.12), kind: .source(.comunicacao)))
            Beam(start: proxima, end: kepler, control: layout.control(from: proxima, to: kepler, bend: 0.3), isSelected: true)
            LinkDragLine(start: kepler, end: CGPoint(x: 700, y: 640), control: layout.control(from: kepler, to: CGPoint(x: 700, y: 640), bend: 0.3))
            ZStack { Corona(); LumeStar() }.position(layout.center)
        }
        .frame(width: OrbitLayout.designSize.width, height: OrbitLayout.designSize.height)
        .environment(\.orbitaMotionDisabled, true)
        .previewDisplayName("Ligações selecionadas e arraste de ligar")
    }
}
#endif
