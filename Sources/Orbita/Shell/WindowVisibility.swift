import AppKit
import SwiftUI

/// Diz quando a view está numa janela visível: no painel da barra (o `MenuBarExtra` cria a janela
/// uma vez e só a esconde, e o `onAppear` do SwiftUI não acompanha cada abertura) e numa tela da
/// janela, que também some ao fechar, minimizar ou trocar de tela. Quem usa liga e desliga o relógio
/// dos limites com isso: nada anda com a tela escondida.
struct WindowVisibility: NSViewRepresentable {
    let onChange: @MainActor (Bool) -> Void

    func makeNSView(context: Context) -> Probe {
        Probe(onChange: onChange)
    }

    func updateNSView(_ probe: Probe, context: Context) {
        probe.onChange = onChange
    }

    final class Probe: NSView {
        var onChange: @MainActor (Bool) -> Void
        private var isOpen = false
        private var observers: [NSObjectProtocol] = []

        init(onChange: @escaping @MainActor (Bool) -> Void) {
            self.onChange = onChange
            super.init(frame: .zero)
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) { nil }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            observers.forEach(NotificationCenter.default.removeObserver)
            observers = []
            guard let window else {
                report(false)
                return
            }
            let names: [Notification.Name] = [NSWindow.didChangeOcclusionStateNotification, NSWindow.didBecomeKeyNotification]
            observers = names.map { name in
                NotificationCenter.default.addObserver(forName: name, object: window, queue: .main) { [weak self] _ in
                    MainActor.assumeIsolated { self?.update() }
                }
            }
            update()
        }

        private func update() {
            guard let window else { return report(false) }
            report(window.isVisible && window.occlusionState.contains(.visible))
        }

        private func report(_ open: Bool) {
            guard open != isOpen else { return }
            isOpen = open
            onChange(open)
        }
    }
}
