import SwiftUI

/// Roda uma animação em ciclo enquanto a janela está ativa e o Reduce Motion desligado.
/// Fora disso o conteúdo fica parado no repouso (`phase == false`), sem custo de CPU.
public struct Repeating<Content: View>: View {
    private let animation: Animation
    private let content: (Bool) -> Content

    @State private var phase = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.controlActiveState) private var activeState
    @Environment(\.orbitaMotionDisabled) private var motionDisabled

    /// - Parameters:
    ///   - duration: duração de um ciclo, em segundos.
    ///   - autoreverses: vai e volta (pulsar) em vez de recomeçar (girar).
    ///   - content: recebe `false` no repouso e `true` no fim do ciclo.
    public init(duration: Double, autoreverses: Bool = false, @ViewBuilder content: @escaping (Bool) -> Content) {
        let curve: Animation = autoreverses ? .easeInOut(duration: duration / 2) : .linear(duration: duration)
        self.animation = curve.repeatForever(autoreverses: autoreverses)
        self.content = content
    }

    private var isActive: Bool {
        !reduceMotion && !motionDisabled && activeState != .inactive
    }

    public var body: some View {
        content(phase)
            .onChange(of: isActive, initial: true) { _, active in
                if active {
                    withAnimation(animation) { phase = true }
                } else {
                    var transaction = Transaction(animation: nil)
                    transaction.disablesAnimations = true
                    withTransaction(transaction) { phase = false }
                }
            }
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
