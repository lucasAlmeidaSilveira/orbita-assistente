import AppKit
import QuartzCore
import SwiftUI

/// O que anima em ciclo na visão de Órbitas.
enum SkyAnimation: Equatable, Sendable {
    /// Mira girando em volta do planeta selecionado.
    case reticle
    /// Coroa do Lume respirando.
    case corona
    /// Arco âmbar pulsando ("pede você").
    case flare(scale: CGFloat)
    /// Tracejado correndo pela trajetória entre dois agentes, em coordenadas da própria view.
    /// `isNew`: trajetória de um agente recém-lançado, em âmbar (Lançar · 3).
    case beam(start: CGPoint, end: CGPoint, control: CGPoint, isNew: Bool = false)
    /// Disco de poeira do protoplaneta girando devagar (Lançar · 1).
    case disk
    /// Tracejado correndo por uma linha do Fluxo (curva cúbica), na cor de quem a alimenta.
    /// Selecionada: mais grossa, na cor de destaque.
    case flowBeam(FlowGraphLayout.Curve, color: Color, isSelected: Bool)
}

/// Quando uma animação em ciclo pode rodar: com movimento permitido no sistema, sem `--still` e
/// com a janela ativa. Vale para o céu, o feixe e o `Shimmer`.
enum MotionGate {
    static func allows(reduceMotion: Bool, motionDisabled: Bool, activeState: ControlActiveState) -> Bool {
        !reduceMotion && !motionDisabled && activeState != .inactive
    }
}

/// Uma camada animada. O ciclo roda no Core Animation (servidor de renderização), então o app
/// não gasta CPU por quadro. Para de verdade com Reduce Motion, com a janela inativa ou quando
/// `orbitaMotionDisabled` está ligado: aí sobra só o desenho parado.
struct SkyLayer: View {
    let animation: SkyAnimation

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.controlActiveState) private var activeState
    @Environment(\.orbitaMotionDisabled) private var motionDisabled

    var body: some View {
        SkyLayerRepresentable(
            animation: animation,
            isAnimating: MotionGate.allows(reduceMotion: reduceMotion, motionDisabled: motionDisabled, activeState: activeState)
        )
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

private struct SkyLayerRepresentable: NSViewRepresentable {
    let animation: SkyAnimation
    let isAnimating: Bool

    func makeNSView(context: Context) -> SkyLayerView {
        SkyLayerView()
    }

    func updateNSView(_ view: SkyLayerView, context: Context) {
        view.show(animation, isAnimating: isAnimating)
    }
}

final class SkyLayerView: NSView {
    private var animation: SkyAnimation?
    private var isAnimating = false
    private var drawnSize = CGSize.zero
    private static let cycleKey = "ciclo"

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("SkyLayerView só é criada por código")
    }

    // Mesmas coordenadas do SwiftUI: origem em cima, à esquerda.
    override var isFlipped: Bool { true }

    // Os cliques passam direto para o botão que está embaixo.
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    func show(_ animation: SkyAnimation, isAnimating: Bool) {
        guard animation != self.animation || isAnimating != self.isAnimating else { return }
        self.animation = animation
        self.isAnimating = isAnimating
        rebuild()
    }

    override func layout() {
        super.layout()
        if bounds.size != drawnSize { rebuild() }
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        // O Core Animation descarta as animações quando a view sai da janela.
        if window != nil { rebuild() }
    }

    private func rebuild() {
        guard let layer, let animation, bounds.width > 0, bounds.height > 0 else { return }
        drawnSize = bounds.size
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layer.sublayers?.forEach { $0.removeFromSuperlayer() }
        let content = Self.makeLayer(animation, in: bounds, isAnimating: isAnimating)
        layer.addSublayer(content)
        CATransaction.commit()
    }

    // MARK: Camadas

    private static func makeLayer(_ animation: SkyAnimation, in bounds: CGRect, isAnimating: Bool) -> CALayer {
        switch animation {
        case .reticle:
            let shape = CAShapeLayer()
            shape.frame = bounds
            shape.path = ReticleShape().path(in: CGRect(origin: .zero, size: bounds.size)).cgPath
            shape.fillColor = nil
            shape.strokeColor = NSColor(Tokens.Colors.accent).cgColor
            shape.lineWidth = Tokens.Stroke.reticle
            if isAnimating {
                shape.add(cycle("transform.rotation.z", from: 0, to: 2 * Double.pi, duration: Tokens.Motion.reticle), forKey: cycleKey)
            }
            return shape

        case .corona:
            let group = CALayer()
            group.frame = bounds
            for (diameter, opacity) in [(Tokens.Size.coronaOuter, Tokens.Opacity.coronaOuter), (Tokens.Size.coronaInner, Tokens.Opacity.coronaInner)] {
                let disc = CAShapeLayer()
                disc.frame = CGRect(origin: .zero, size: bounds.size)
                disc.path = CGPath(ellipseIn: centered(CGSize(width: diameter, height: diameter), in: bounds), transform: nil)
                disc.fillColor = NSColor(Tokens.Colors.corona).withAlphaComponent(opacity).cgColor
                group.addSublayer(disc)
            }
            group.opacity = Float(Tokens.Motion.coronaRest)
            if isAnimating {
                let breath = CAAnimationGroup()
                breath.animations = [
                    pulse("opacity", from: Tokens.Motion.coronaRest, to: Tokens.Motion.coronaPeak),
                    pulse("transform.scale", from: 1, to: Double(Tokens.Motion.coronaSwell)),
                ]
                group.add(looping(breath, duration: Tokens.Motion.corona / 2, autoreverses: true), forKey: cycleKey)
            }
            return group

        case .flare(let scale):
            let shape = CAShapeLayer()
            shape.frame = bounds
            let size = CGSize(width: Tokens.Size.flare.width * scale, height: Tokens.Size.flare.height * scale)
            shape.path = CGPath(ellipseIn: centered(size, in: bounds), transform: nil)
            shape.fillColor = nil
            shape.strokeColor = NSColor(Tokens.Colors.attention).cgColor
            shape.lineWidth = Tokens.Stroke.beam
            shape.setAffineTransform(CGAffineTransform(rotationAngle: Tokens.Motion.flareTilt * .pi / 180))
            // Parado, o arco fica inteiro em vez de apagado.
            if isAnimating {
                let glow = pulse("opacity", from: Tokens.Motion.flareRest, to: 1)
                shape.add(looping(glow, duration: Tokens.Motion.flare / 2, autoreverses: true), forKey: cycleKey)
            }
            return shape

        case .beam(let start, let end, let control, let isNew):
            let shape = CAShapeLayer()
            shape.frame = bounds
            let path = CGMutablePath()
            path.move(to: start)
            path.addQuadCurve(to: end, control: control)
            shape.path = path
            shape.fillColor = nil
            shape.strokeColor = NSColor(isNew ? Tokens.Colors.attention : Tokens.Colors.accent).cgColor
            shape.lineWidth = Tokens.Stroke.beam
            shape.lineDashPattern = Tokens.Stroke.beamDash.map { NSNumber(value: Double($0)) }
            if isAnimating {
                shape.add(cycle("lineDashPhase", from: 0, to: -Double(Tokens.Stroke.beamTravel), duration: Tokens.Motion.beam), forKey: cycleKey)
            }
            return shape

        case .flowBeam(let curve, let color, let isSelected):
            let shape = CAShapeLayer()
            shape.frame = bounds
            let path = CGMutablePath()
            path.move(to: curve.start)
            path.addCurve(to: curve.end, control1: curve.control1, control2: curve.control2)
            shape.path = path
            shape.fillColor = nil
            shape.strokeColor = NSColor(isSelected ? Tokens.Colors.accent : color.opacity(Tokens.Opacity.flowBeam)).cgColor
            shape.lineWidth = isSelected ? Tokens.Stroke.flowSelected : Tokens.Stroke.beam
            let dash = isSelected ? Tokens.Stroke.flowSelectedDash : Tokens.Stroke.flowBeamDash
            shape.lineDashPattern = dash.map { NSNumber(value: Double($0)) }
            if isAnimating {
                // Dois períodos do tracejado por ciclo: o recomeço não dá salto.
                let travel = 2 * dash.reduce(0, +)
                shape.add(cycle("lineDashPhase", from: 0, to: -Double(travel), duration: Tokens.Motion.beam), forKey: cycleKey)
            }
            return shape

        case .disk:
            // Desenho do `Lancar1` (caixa de 220 × 120), escalado para a view.
            let group = CALayer()
            group.frame = bounds
            let scale = CGPoint(x: bounds.width / Tokens.Size.protoplanet.width, y: bounds.height / Tokens.Size.protoplanet.height)
            let point = { (x: CGFloat, y: CGFloat) in CGPoint(x: x * scale.x, y: y * scale.y) }
            let accent = NSColor(Tokens.Colors.accent)
            for (radii, opacity, dash) in [(CGSize(width: 96, height: 26), 0.35, [1.0, 5.0]), (CGSize(width: 70, height: 18), 0.5, [2.0, 6.0])] {
                let ring = CAShapeLayer()
                ring.frame = group.bounds
                let center = point(110, 60)
                ring.path = CGPath(ellipseIn: CGRect(
                    x: center.x - radii.width * scale.x, y: center.y - radii.height * scale.y,
                    width: radii.width * 2 * scale.x, height: radii.height * 2 * scale.y
                ), transform: nil)
                ring.fillColor = nil
                ring.strokeColor = accent.withAlphaComponent(opacity).cgColor
                ring.lineWidth = Tokens.Stroke.hairline
                ring.lineDashPattern = dash.map { NSNumber(value: $0) }
                group.addSublayer(ring)
            }
            for (x, y, radius) in [(42.0, 52.0, 1.6), (180.0, 70.0, 1.2), (150.0, 44.0, 1.0), (70.0, 74.0, 1.2)] {
                let dust = CAShapeLayer()
                dust.frame = group.bounds
                let center = point(x, y)
                dust.path = CGPath(ellipseIn: CGRect(x: center.x - radius, y: center.y - radius, width: radius * 2, height: radius * 2), transform: nil)
                dust.fillColor = NSColor(Tokens.Colors.moon).cgColor
                group.addSublayer(dust)
            }
            if isAnimating {
                group.add(cycle("transform.rotation.z", from: 0, to: -2 * Double.pi, duration: Tokens.Motion.disk), forKey: cycleKey)
            }
            return group
        }
    }

    private static func centered(_ size: CGSize, in bounds: CGRect) -> CGRect {
        CGRect(x: (bounds.width - size.width) / 2, y: (bounds.height - size.height) / 2, width: size.width, height: size.height)
    }

    /// Animação linear que recomeça (girar, correr).
    private static func cycle(_ keyPath: String, from: Double, to: Double, duration: Double) -> CAAnimation {
        let animation = CABasicAnimation(keyPath: keyPath)
        animation.fromValue = from
        animation.toValue = to
        return looping(animation, duration: duration, autoreverses: false)
    }

    /// Metade de um vai e volta suave (pulsar).
    private static func pulse(_ keyPath: String, from: Double, to: Double) -> CABasicAnimation {
        let animation = CABasicAnimation(keyPath: keyPath)
        animation.fromValue = from
        animation.toValue = to
        return animation
    }

    private static func looping(_ animation: CAAnimation, duration: Double, autoreverses: Bool) -> CAAnimation {
        animation.duration = duration
        animation.autoreverses = autoreverses
        animation.repeatCount = .infinity
        animation.timingFunction = CAMediaTimingFunction(name: autoreverses ? .easeInEaseOut : .linear)
        animation.isRemovedOnCompletion = false
        return animation
    }
}

private struct OrbitaMotionDisabledKey: EnvironmentKey {
    static let defaultValue = false
}

extension EnvironmentValues {
    /// Desliga as animações em ciclo (capturas de tela e prévias estáticas).
    public var orbitaMotionDisabled: Bool {
        get { self[OrbitaMotionDisabledKey.self] }
        set { self[OrbitaMotionDisabledKey.self] = newValue }
    }
}

/// Conteúdo que pulsa de opacidade ("◌ gerando prompt…"). O pulso roda numa camada do Core
/// Animation, sem redesenhar o SwiftUI a cada quadro; parado com Reduce Motion, com a janela
/// inativa ou com `orbitaMotionDisabled`, o conteúdo fica na opacidade alta.
/// O conteúdo é desenhado num `NSHostingView` próprio e não herda o ambiente: dê fonte e cor a ele.
public struct Shimmer<Content: View>: View {
    private let content: Content

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.controlActiveState) private var activeState
    @Environment(\.orbitaMotionDisabled) private var motionDisabled

    public init(@ViewBuilder content: () -> Content) {
        self.content = content()
    }

    public var body: some View {
        let isAnimating = MotionGate.allows(reduceMotion: reduceMotion, motionDisabled: motionDisabled, activeState: activeState)
        content
            .hidden()
            .overlay { ShimmerRepresentable(content: content, isAnimating: isAnimating) }
            // O que está na camada não é lido pelo VoiceOver: ele lê o conteúdo de verdade.
            .accessibilityRepresentation { content }
    }
}

private struct ShimmerRepresentable<Content: View>: NSViewRepresentable {
    let content: Content
    let isAnimating: Bool

    func makeNSView(context: Context) -> ShimmerView<Content> {
        ShimmerView(rootView: content)
    }

    func updateNSView(_ view: ShimmerView<Content>, context: Context) {
        view.hosting.rootView = content
        view.setAnimating(isAnimating)
    }
}

final class ShimmerView<Content: View>: NSView {
    let hosting: NSHostingView<Content>
    private var isAnimating = false
    private static var key: String { "pulso" }

    init(rootView: Content) {
        hosting = NSHostingView(rootView: rootView)
        super.init(frame: .zero)
        wantsLayer = true
        // Nasce parado na opacidade alta: com Reduzir movimento, `setAnimating(false)` não muda nada.
        layer?.opacity = Float(Tokens.Motion.shimmerHigh)
        hosting.translatesAutoresizingMaskIntoConstraints = false
        addSubview(hosting)
        NSLayoutConstraint.activate([
            hosting.leadingAnchor.constraint(equalTo: leadingAnchor),
            hosting.trailingAnchor.constraint(equalTo: trailingAnchor),
            hosting.topAnchor.constraint(equalTo: topAnchor),
            hosting.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("ShimmerView só é criada por código")
    }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        // O Core Animation descarta as animações quando a view sai da janela.
        if window != nil { apply() }
    }

    func setAnimating(_ value: Bool) {
        guard value != isAnimating else { return }
        isAnimating = value
        apply()
    }

    private func apply() {
        guard let layer else { return }
        layer.removeAnimation(forKey: Self.key)
        layer.opacity = Float(Tokens.Motion.shimmerHigh)
        guard isAnimating else { return }
        let pulse = CABasicAnimation(keyPath: "opacity")
        pulse.fromValue = Tokens.Motion.shimmerLow
        pulse.toValue = Tokens.Motion.shimmerHigh
        pulse.duration = Tokens.Motion.shimmer / 2
        pulse.autoreverses = true
        pulse.repeatCount = .infinity
        pulse.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
        pulse.isRemovedOnCompletion = false
        layer.add(pulse, forKey: Self.key)
    }
}

#if DEBUG
struct Shimmer_Previews: PreviewProvider {
    static var previews: some View {
        let label = Shimmer { Text("◌ gerando prompt…").font(Tokens.Fonts.small).foregroundStyle(Tokens.Colors.textTertiary) }
        label.padding().background(Tokens.Colors.bg).previewDisplayName("Pulsando")
        label.environment(\.orbitaMotionDisabled, true).padding().background(Tokens.Colors.bg).previewDisplayName("Parado (Reduce Motion)")
    }
}
#endif
