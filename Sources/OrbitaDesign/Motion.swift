import AppKit
import QuartzCore
import SwiftUI

/// Quando uma animação em ciclo pode rodar: com movimento permitido no sistema, sem `--still` e
/// com a janela ativa. Vale para o `Shimmer`.
enum MotionGate {
    static func allows(reduceMotion: Bool, motionDisabled: Bool, activeState: ControlActiveState) -> Bool {
        !reduceMotion && !motionDisabled && activeState != .inactive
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
