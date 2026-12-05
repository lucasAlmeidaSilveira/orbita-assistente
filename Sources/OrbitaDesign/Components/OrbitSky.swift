import AppKit
import QuartzCore
import SwiftUI
import OrbitaCore

/// A linha entre dois planetas que dividem uma conversa de equipe. Só `Equatable`: `CGPoint` não é
/// `Hashable` no macOS 14.
public struct SkyLink: Equatable, Sendable {
    public enum Emphasis: Equatable, Sendable {
        case normal
        /// Não toca o planeta escolhido: fica mais fraca.
        case dimmed
        /// A ligação escolhida, ou uma das do planeta escolhido.
        case highlighted
    }

    public let start: CGPoint
    public let end: CGPoint
    public let control: CGPoint
    public let emphasis: Emphasis

    public init(start: CGPoint, end: CGPoint, control: CGPoint, emphasis: Emphasis = .normal) {
        self.start = start
        self.end = end
        self.control = control
        self.emphasis = emphasis
    }

    var path: Path { SkyCurve(start: start, end: end, control: control).path(in: .zero) }
}

/// Um sinal em curso: quem chamou (`start`) e quem responde (`end`). O tracejado corre de um
/// para o outro, com a seta junto de quem responde.
public struct SkySignal: Equatable, Sendable {
    public let start: CGPoint
    public let end: CGPoint
    public let control: CGPoint

    public init(start: CGPoint, end: CGPoint, control: CGPoint) {
        self.start = start
        self.end = end
        self.control = control
    }
}

/// O fundo parado da tela Órbitas: a poeira de estrelas, os anéis, os discos em volta do Lume e
/// as linhas entre os planetas. É um `Canvas` só, redesenhado apenas quando o tamanho ou as
/// linhas mudam; o que se mexe (os sinais) fica numa camada do Core Animation por cima.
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
            for ring in 0..<OrbitLayout.ringCount {
                context.stroke(Path(ellipseIn: layout.ringRect(ring)), with: .color(Tokens.Colors.border), lineWidth: Tokens.Stroke.hairline)
            }
            for (diameter, opacity) in [(Tokens.Size.coronaOuter, Tokens.Opacity.coronaOuter), (Tokens.Size.coronaInner, Tokens.Opacity.coronaInner)] {
                let disc = CGRect(x: layout.center.x - diameter / 2, y: layout.center.y - diameter / 2, width: diameter, height: diameter)
                context.fill(Path(ellipseIn: disc), with: .color(Tokens.Colors.corona.opacity(opacity)))
            }
            // As escolhidas por último, por cima das outras.
            for link in links where link.emphasis != .highlighted {
                let opacity = link.emphasis == .dimmed ? Tokens.Opacity.linkDimmed : Tokens.Opacity.link
                context.stroke(link.path, with: .color(Tokens.Colors.link.opacity(opacity)), lineWidth: Tokens.Stroke.hairline)
            }
            for link in links where link.emphasis == .highlighted {
                context.stroke(
                    link.path, with: .color(Tokens.Colors.accent.opacity(Tokens.Opacity.beamHalo)),
                    style: StrokeStyle(lineWidth: Tokens.Stroke.beamHalo, lineCap: .round)
                )
                context.stroke(link.path, with: .color(Tokens.Colors.accent), lineWidth: Tokens.Stroke.hairline)
            }
        }
        .background(SkyBackdrop())
        .accessibilityHidden(true)
    }
}

/// O fundo do céu: o brilho quente do Lume e uma nebulosa violeta no canto.
public struct SkyBackdrop: View {
    public init() {}

    public var body: some View {
        ZStack {
            Tokens.Colors.bg
            EllipticalGradient(
                colors: [Tokens.Colors.lumeGlow.opacity(Tokens.Opacity.halo), Tokens.Colors.lumeGlow.opacity(0)],
                center: UnitPoint(x: 0.5, y: OrbitLayout.centerHeight), startRadiusFraction: 0, endRadiusFraction: Tokens.Glow.lumeHalo
            )
            EllipticalGradient(
                colors: [Tokens.Colors.nebula.opacity(Tokens.Opacity.halo), Tokens.Colors.nebula.opacity(0)],
                center: UnitPoint(x: 0.85, y: 0.15), startRadiusFraction: 0, endRadiusFraction: Tokens.Glow.nebulaHalo
            )
        }
        .accessibilityHidden(true)
    }
}

/// A curva de uma ligação no céu, em coordenadas da área toda.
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

    /// A faixa em volta da curva que aceita o clique.
    public var hitArea: Path {
        path(in: .zero).strokedPath(StrokeStyle(lineWidth: Tokens.Size.linkHit, lineCap: .round))
    }
}

/// Os sinais em curso: em cada um, um tracejado na cor de destaque que corre de quem chamou para
/// quem responde, com a seta na chegada. Corre numa camada do Core Animation, sem redesenhar o
/// SwiftUI a cada quadro; com Reduzir Movimento, com a janela inativa ou com
/// `orbitaMotionDisabled`, o tracejado fica parado (a seta e o texto do painel dizem o sentido).
public struct SkySignals: View {
    private let signals: [SkySignal]

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.controlActiveState) private var activeState
    @Environment(\.orbitaMotionDisabled) private var motionDisabled

    public init(_ signals: [SkySignal]) {
        self.signals = signals
    }

    public var body: some View {
        SkySignalsRepresentable(
            signals: signals,
            isAnimating: MotionGate.allows(reduceMotion: reduceMotion, motionDisabled: motionDisabled, activeState: activeState)
        )
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

private struct SkySignalsRepresentable: NSViewRepresentable {
    let signals: [SkySignal]
    let isAnimating: Bool

    func makeNSView(context: Context) -> SkySignalsView { SkySignalsView() }

    func updateNSView(_ view: SkySignalsView, context: Context) {
        view.show(signals, isAnimating: isAnimating)
    }
}

final class SkySignalsView: NSView {
    private(set) var signals: [SkySignal] = []
    private(set) var isAnimating = false
    private static let cycleKey = "ciclo"

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("SkySignalsView só é criada por código")
    }

    // Mesmas coordenadas do SwiftUI: origem em cima, à esquerda.
    override var isFlipped: Bool { true }

    // Os cliques passam direto para o que está embaixo.
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    func show(_ signals: [SkySignal], isAnimating: Bool) {
        guard signals != self.signals || isAnimating != self.isAnimating else { return }
        self.signals = signals
        self.isAnimating = isAnimating
        rebuild()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        // O Core Animation descarta as animações quando a view sai da janela.
        if window != nil { rebuild() }
    }

    /// Quantos tracejados estão correndo agora (para o teste).
    var runningCount: Int {
        (layer?.sublayers ?? []).filter { $0.animation(forKey: Self.cycleKey) != nil }.count
    }

    private func rebuild() {
        guard let layer else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layer.sublayers?.forEach { $0.removeFromSuperlayer() }
        for signal in signals {
            Self.layers(for: signal, isAnimating: isAnimating).forEach(layer.addSublayer)
        }
        CATransaction.commit()
    }

    /// O halo, o tracejado e a seta de um sinal. Os caminhos estão em coordenadas da área toda.
    private static func layers(for signal: SkySignal, isAnimating: Bool) -> [CALayer] {
        let accent = NSColor(Tokens.Colors.accent)
        let curve = CGMutablePath()
        curve.move(to: signal.start)
        curve.addQuadCurve(to: signal.end, control: signal.control)

        let halo = CAShapeLayer()
        halo.path = curve
        halo.fillColor = nil
        halo.strokeColor = accent.withAlphaComponent(Tokens.Opacity.beamHalo).cgColor
        halo.lineWidth = Tokens.Stroke.beamHalo
        halo.lineCap = .round

        let dashes = CAShapeLayer()
        dashes.path = curve
        dashes.fillColor = nil
        dashes.strokeColor = accent.cgColor
        dashes.lineWidth = Tokens.Stroke.beam
        dashes.lineCap = .round
        dashes.lineDashPattern = Tokens.Stroke.beamDash.map { NSNumber(value: Double($0)) }
        if isAnimating {
            let run = CABasicAnimation(keyPath: "lineDashPhase")
            run.fromValue = 0
            run.toValue = -Double(Tokens.Stroke.beamTravel)
            run.duration = Tokens.Motion.beam
            run.repeatCount = .infinity
            run.timingFunction = CAMediaTimingFunction(name: .linear)
            run.isRemovedOnCompletion = false
            dashes.add(run, forKey: cycleKey)
        }

        let arrow = CAShapeLayer()
        arrow.path = arrowPath(for: signal)
        arrow.fillColor = accent.cgColor
        return [halo, dashes, arrow]
    }

    /// A seta fica na curva, logo antes da esfera de quem responde, apontando para ela.
    static func arrowPath(for signal: SkySignal) -> CGPath {
        let length = max(hypot(signal.end.x - signal.start.x, signal.end.y - signal.start.y), 1)
        let reach = Tokens.Size.planetGraph / 2 + Tokens.Space.s6
        let progress = max(0.5, 1 - reach / length)
        let tip = OrbitLayout.point(from: signal.start, to: signal.end, control: signal.control, at: progress)
        let before = OrbitLayout.point(from: signal.start, to: signal.end, control: signal.control, at: progress - 0.02)
        let dx = tip.x - before.x, dy = tip.y - before.y
        let norm = max(hypot(dx, dy), 0.001)
        let along = CGPoint(x: dx / norm, y: dy / norm)
        let across = CGPoint(x: -along.y, y: along.x)
        let size = Tokens.Size.signalArrow
        let base = CGPoint(x: tip.x - along.x * size, y: tip.y - along.y * size)
        let path = CGMutablePath()
        path.move(to: tip)
        path.addLine(to: CGPoint(x: base.x + across.x * size / 2, y: base.y + across.y * size / 2))
        path.addLine(to: CGPoint(x: base.x - across.x * size / 2, y: base.y - across.y * size / 2))
        path.closeSubpath()
        return path
    }
}

/// A legenda do céu: o que é a linha fina e o que é o tracejado.
public struct OrbitLegend: View {
    public init() {}

    public var body: some View {
        HStack(spacing: Tokens.Space.s18) {
            item("Na mesma conversa") {
                Rectangle().fill(Tokens.Colors.link.opacity(Tokens.Opacity.link)).frame(height: Tokens.Stroke.hairline)
            }
            item("Chamando agora") {
                Line()
                    .stroke(Tokens.Colors.accent, style: StrokeStyle(lineWidth: Tokens.Stroke.beam, dash: [Tokens.Space.s6, Tokens.Space.s4]))
                    .frame(height: Tokens.Stroke.beam)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Legenda: a linha fina liga quem está na mesma conversa; o tracejado corre de quem chamou para quem responde")
    }

    private func item(_ text: String, @ViewBuilder sample: () -> some View) -> some View {
        HStack(spacing: Tokens.Space.s8) {
            sample().frame(width: Tokens.Size.legendSample)
            HUDLabel(text, tracking: Tokens.Tracking.legend)
        }
    }

    private struct Line: Shape {
        func path(in rect: CGRect) -> Path {
            var path = Path()
            path.move(to: CGPoint(x: rect.minX, y: rect.midY))
            path.addLine(to: CGPoint(x: rect.maxX, y: rect.midY))
            return path
        }
    }
}

#if DEBUG
struct OrbitSky_Previews: PreviewProvider {
    static var previews: some View {
        let layout = OrbitLayout(size: OrbitLayout.designSize)
        let ids = ["ceres", "tita", "io", "europa"].map { AgentID($0) }
        let at = layout.positions(for: ids)
        let link = { (a: Int, b: Int, emphasis: SkyLink.Emphasis) in
            SkyLink(start: at[ids[a]]!, end: at[ids[b]]!, control: layout.control(from: at[ids[a]]!, to: at[ids[b]]!), emphasis: emphasis)
        }
        let signal = SkySignal(start: at[ids[0]]!, end: at[ids[1]]!, control: layout.control(from: at[ids[0]]!, to: at[ids[1]]!))
        let sky = { (links: [SkyLink], signals: [SkySignal]) in
            ZStack(alignment: .topLeading) {
                OrbitSky(layout: layout, links: links)
                SkySignals(signals)
                LumeStar().position(layout.center)
                ForEach(ids, id: \.self) { id in PlanetSphere(color: .cyan).position(at[id]!) }
                OrbitLegend().padding(Tokens.Space.s20)
            }
            .frame(width: OrbitLayout.designSize.width, height: OrbitLayout.designSize.height)
        }
        sky([link(0, 1, .normal), link(1, 2, .normal), link(0, 2, .normal), link(1, 3, .normal)], [signal])
            .previewDisplayName("Céu com ligações e um sinal correndo")
        sky([link(0, 1, .highlighted), link(1, 2, .highlighted), link(0, 2, .dimmed), link(1, 3, .highlighted)], [signal])
            .environment(\.orbitaMotionDisabled, true)
            .previewDisplayName("Planeta escolhido, sinal parado (Reduce Motion)")
        sky([], []).previewDisplayName("Sem ligações")
    }
}
#endif
