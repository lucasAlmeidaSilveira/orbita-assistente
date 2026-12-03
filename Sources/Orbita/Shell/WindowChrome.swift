import AppKit
import SwiftUI
import OrbitaDesign

/// Ajusta a janela ao desenho: conteúdo até o topo, sem título, fundo do app e os botões
/// de janela centralizados na altura do cabeçalho de 52 pt.
struct WindowChrome: NSViewRepresentable {
    /// Recebe a janela quando ela é montada: é como o `AppRouter` fica sabendo dela.
    var onWindow: (@MainActor (NSWindow) -> Void)?

    func makeNSView(context: Context) -> ChromeView {
        let view = ChromeView()
        view.onWindow = onWindow
        return view
    }

    func updateNSView(_ view: ChromeView, context: Context) {}

    final class ChromeView: NSView {
        private var observers: [NSObjectProtocol] = []
        var onWindow: (@MainActor (NSWindow) -> Void)?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            observers.forEach(NotificationCenter.default.removeObserver)
            observers = []
            guard let window else { return }
            onWindow?(window)

            window.titleVisibility = .hidden
            window.titlebarAppearsTransparent = true
            window.styleMask.insert(.fullSizeContentView)
            window.backgroundColor = NSColor(Tokens.Colors.bg)
            window.minSize = Tokens.Size.windowMin
            window.isMovableByWindowBackground = false

            // O AppKit reposiciona os botões sozinho nestes momentos; refazemos o ajuste depois dele.
            let moments: [Notification.Name] = [
                NSWindow.didResizeNotification, NSWindow.didBecomeKeyNotification,
                NSWindow.didExitFullScreenNotification, NSWindow.didEndLiveResizeNotification,
            ]
            observers = moments.map { name in
                NotificationCenter.default.addObserver(forName: name, object: window, queue: .main) { [weak self] _ in
                    MainActor.assumeIsolated { self?.placeTrafficLights() }
                }
            }
            placeTrafficLights()
        }

        override func layout() {
            super.layout()
            placeTrafficLights()
        }

        private func placeTrafficLights() {
            guard let window, !window.styleMask.contains(.fullScreen),
                  let close = window.standardWindowButton(.closeButton),
                  let container = close.superview?.superview
            else { return }

            let height = Tokens.Size.header
            var frame = container.frame
            guard let host = container.superview else { return }
            frame.size.height = height
            frame.origin.y = host.bounds.height - height
            if container.frame != frame { container.frame = frame }

            let buttons: [NSWindow.ButtonType] = [.closeButton, .miniaturizeButton, .zoomButton]
            for (index, type) in buttons.enumerated() {
                guard let button = window.standardWindowButton(type) else { continue }
                let origin = NSPoint(
                    x: Tokens.Size.trafficLightsLeading + CGFloat(index) * Tokens.Size.trafficLightsPitch,
                    y: (height - button.frame.height) / 2
                )
                if button.frame.origin != origin { button.setFrameOrigin(origin) }
            }
        }
    }
}
