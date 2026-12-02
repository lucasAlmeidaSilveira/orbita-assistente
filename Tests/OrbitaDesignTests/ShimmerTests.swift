import AppKit
import SwiftUI
import Testing
@testable import OrbitaDesign

/// Herança da fase 3: o "◌ gerando prompt…" para com Reduzir movimento.
@MainActor
@Suite("Shimmer")
struct ShimmerTests {
    @Test("Só anima com movimento permitido, sem --still e com a janela ativa")
    func gate() {
        #expect(MotionGate.allows(reduceMotion: false, motionDisabled: false, activeState: .key))
        #expect(MotionGate.allows(reduceMotion: false, motionDisabled: false, activeState: .active))
        #expect(!MotionGate.allows(reduceMotion: true, motionDisabled: false, activeState: .key))
        #expect(!MotionGate.allows(reduceMotion: false, motionDisabled: true, activeState: .key))
        #expect(!MotionGate.allows(reduceMotion: false, motionDisabled: false, activeState: .inactive))
    }

    @Test("Ligado, pulsa de 0.25 a 0.7 em 1.4 s, sem fim")
    func pulses() throws {
        let view = ShimmerView(rootView: Text("◌ gerando prompt…"))
        view.setAnimating(true)
        let pulse = try #require(view.layer?.animation(forKey: "pulso") as? CABasicAnimation)
        #expect(pulse.repeatCount == .infinity)
        #expect(pulse.autoreverses)
        #expect(pulse.duration * 2 == Tokens.Motion.shimmer)
        #expect(pulse.fromValue as? Double == Tokens.Motion.shimmerLow)
        #expect(pulse.toValue as? Double == Tokens.Motion.shimmerHigh)
    }

    @Test("Com Reduzir movimento fica parado na opacidade alta, e desligar tira o pulso")
    func stillWithReduceMotion() throws {
        let view = ShimmerView(rootView: Text("◌ gerando prompt…"))
        view.setAnimating(false)
        #expect(view.layer?.animationKeys() == nil)
        #expect(view.layer?.opacity == Float(Tokens.Motion.shimmerHigh))

        view.setAnimating(true)
        #expect(view.layer?.animationKeys() == ["pulso"])
        view.setAnimating(false)
        #expect(view.layer?.animationKeys() == nil)
        #expect(view.layer?.opacity == Float(Tokens.Motion.shimmerHigh))
    }
}
