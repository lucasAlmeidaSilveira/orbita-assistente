import AppKit
import SwiftUI

// O balão de ajuda (`OrbitaTip`) e o menu suspenso (`OrbitaMenu`) abrem numa janela própria, por
// cima da janela de onde vieram: cabem perto da borda da janela, passam por cima do painel da
// barra de menus e nunca são cortados por uma lista que rola. A janela não vira janela-chave, e a
// de baixo continua ativa (céu girando, foco do teclado onde estava).

/// Onde abre a janela flutuante em relação ao que a abriu. Coordenadas da tela do AppKit (origem
/// embaixo à esquerda); `screen` é a área útil da tela (sem a barra de menus e o Dock).
public enum FloatingPlacement {
    /// Menu: embaixo do gatilho, alinhado à esquerda dele. Se embaixo não couber e em cima houver
    /// mais espaço, abre para cima. A altura encolhe ao espaço que houver (a lista rola) e a
    /// largura nunca sai da tela.
    public static func menu(
        anchor: CGRect, size: CGSize, screen: CGRect,
        gap: CGFloat = Tokens.Space.s4, margin: CGFloat = Tokens.Space.s8
    ) -> CGRect {
        let below = anchor.minY - gap - (screen.minY + margin)
        let above = (screen.maxY - margin) - (anchor.maxY + gap)
        let opensUp = size.height > below && above > below
        let height = max(min(size.height, opensUp ? above : below), 0)
        let width = min(size.width, screen.width - 2 * margin)
        let x = clamp(anchor.minX, lower: screen.minX + margin, upper: screen.maxX - margin - width)
        let y = opensUp ? anchor.maxY + gap : anchor.minY - gap - height
        return CGRect(x: x, y: y, width: width, height: height)
    }

    /// Balão: embaixo do alvo, centrado no x do mouse (sem sair da largura do alvo); em cima se
    /// embaixo não couber. Nunca sai da tela.
    public static func tip(
        anchor: CGRect, cursorX: CGFloat, size: CGSize, screen: CGRect,
        gap: CGFloat = Tokens.Space.s6, margin: CGFloat = Tokens.Space.s8
    ) -> CGRect {
        let center = clamp(cursorX, lower: anchor.minX, upper: anchor.maxX)
        let x = clamp(center - size.width / 2, lower: screen.minX + margin, upper: screen.maxX - margin - size.width)
        let fitsBelow = anchor.minY - gap - size.height >= screen.minY + margin
        let y = fitsBelow ? anchor.minY - gap - size.height : min(anchor.maxY + gap, screen.maxY - margin - size.height)
        return CGRect(x: x, y: y, width: size.width, height: size.height)
    }

    private static func clamp(_ value: CGFloat, lower: CGFloat, upper: CGFloat) -> CGFloat {
        max(lower, min(value, upper))
    }
}

/// Janela sem borda do balão e do menu. Nunca vira janela-chave: as teclas do menu chegam por um
/// monitor do app, e o clique é tratado aqui antes de chegar ao SwiftUI, porque numa janela que
/// não é chave o primeiro clique nem sempre chegaria ao botão.
final class FloatingPanel: NSPanel {
    /// Clique na janela: devolve `true` quando tratou. A barra de rolagem fica com o AppKit.
    var mouseHandler: ((NSEvent) -> Bool)?

    init(level: NSWindow.Level, ignoresMouse: Bool) {
        super.init(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        isFloatingPanel = true
        self.level = level
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        isReleasedWhenClosed = false
        hidesOnDeactivate = true
        ignoresMouseEvents = ignoresMouse
        becomesKeyOnlyIfNeeded = true
        animationBehavior = .none
        collectionBehavior = [.transient, .ignoresCycle, .fullScreenAuxiliary]
    }

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }

    override func sendEvent(_ event: NSEvent) {
        let clicks: Set<NSEvent.EventType> = [.leftMouseDown, .leftMouseDragged, .leftMouseUp, .rightMouseDown, .rightMouseUp]
        if clicks.contains(event.type), !hitsScroller(event), let mouseHandler, mouseHandler(event) { return }
        super.sendEvent(event)
    }

    private func hitsScroller(_ event: NSEvent) -> Bool {
        var view = contentView?.hitTest(event.locationInWindow)
        while let current = view {
            if current is NSScroller { return true }
            view = current.superview
        }
        return false
    }

    /// Mostra no quadro dado, num esmaecer curto (nenhum com Reduzir movimento).
    func present(in frame: CGRect) {
        setFrame(frame, display: true)
        invalidateShadow()
        guard !isVisible else { return }
        if NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            alphaValue = 1
            orderFront(nil)
            return
        }
        alphaValue = 0
        orderFront(nil)
        NSAnimationContext.runAnimationGroup { context in
            context.duration = Tokens.Motion.floatingFade
            animator().alphaValue = 1
        }
    }
}

extension NSView {
    /// O quadro da view na tela, em coordenadas do AppKit.
    var screenFrame: CGRect? {
        guard let window else { return nil }
        return window.convertToScreen(convert(bounds, to: nil))
    }
}

/// O `NSHostingView` dentro da janela flutuante: sem restrições de tamanho próprias, porque quem
/// mede e dá o tamanho é quem abre a janela.
@MainActor
func makeFloatingHost<Content: View>(_ root: Content) -> NSHostingController<Content> {
    let controller = NSHostingController(rootView: root)
    controller.sizingOptions = []
    return controller
}

/// O que a captura de tela de `--snapshot` precisa saber das janelas flutuantes: ela fotografa a
/// janela do app, entrega cliques e teclas direto a ela (sem passar pela fila de eventos) e
/// precisa juntar o menu e o balão abertos por cima.
@MainActor
public enum OrbitaFloating {
    /// O menu e o balão visíveis, nessa ordem.
    public static var windows: [NSWindow] {
        [OrbitaMenuPresenter.shared.window, TipCenter.shared.window].compactMap { $0 }.filter(\.isVisible)
    }

    /// Uma tecla com o menu aberto: ele trata (setas, Enter, Esc) e ela não vai à janela.
    public static func handleKey(_ event: NSEvent) -> Bool {
        OrbitaMenuPresenter.shared.handleKey(event)
    }

    /// A janela do menu aberto, se o ponto da tela cair nela.
    public static func menuWindow(at screenPoint: CGPoint) -> NSWindow? {
        guard let window = OrbitaMenuPresenter.shared.window, window.isVisible, window.frame.contains(screenPoint) else { return nil }
        return window
    }

    public static var isMenuOpen: Bool { OrbitaMenuPresenter.shared.isOpen }

    /// Fecha o menu, como um clique fora dele.
    public static func closeMenu() {
        OrbitaMenuPresenter.shared.close()
    }

    /// Mostra já o balão do alvo que está nesse ponto da janela (origem em cima à esquerda), como
    /// se o mouse tivesse parado ali. Devolve se havia balão no ponto.
    @discardableResult
    public static func showTip(at point: CGPoint, in window: NSWindow) -> Bool {
        TipCenter.shared.show(at: point, in: window)
    }
}
