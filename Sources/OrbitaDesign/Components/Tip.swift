import AppKit
import SwiftUI

// MARK: Balão de ajuda

/// O balão de ajuda do Órbita, no lugar da dica amarela do sistema: o balão do arraste de ligar (`LinkHint`)
/// em tom opaco (fundo `correctionBg`, borda `correctionBorder`, raio 8), com o texto em 12 pt e,
/// quando há, o atalho numa pílula mono em `accent`.
public struct OrbitaTipView: View {
    private let text: String
    private let shortcut: String?

    public init(_ text: String, shortcut: String? = nil) {
        self.text = text
        self.shortcut = shortcut
    }

    public var body: some View {
        HStack(alignment: .center, spacing: Tokens.Space.s8) {
            Text(text)
                .font(Tokens.Fonts.caption)
                .foregroundStyle(Tokens.Colors.textSecondary)
                .lineSpacing(Tokens.Space.s2)
                .fixedSize(horizontal: false, vertical: true)
            if let shortcut {
                Text(shortcut)
                    .font(Tokens.Fonts.mono11)
                    .foregroundStyle(Tokens.Colors.accent)
                    .padding(.horizontal, Tokens.Space.s6)
                    .frame(height: Tokens.Size.codeTag)
                    .overlay(RoundedRectangle(cornerRadius: Tokens.Radius.tag).strokeBorder(Tokens.Colors.codeTagBorder, lineWidth: Tokens.Stroke.hairline))
            }
        }
        .padding(.horizontal, Tokens.Space.s10)
        .padding(.vertical, Tokens.Space.s6)
        .background(Tokens.Colors.correctionBg, in: RoundedRectangle(cornerRadius: Tokens.Radius.control))
        .overlay(RoundedRectangle(cornerRadius: Tokens.Radius.control).strokeBorder(Tokens.Colors.correctionBorder, lineWidth: Tokens.Stroke.hairline))
        .preferredColorScheme(.dark)
    }
}

extension View {
    /// Balão de ajuda do Órbita: aparece com o mouse parado sobre a view, como a dica do sistema
    /// (`.help`), que ele substitui. O VoiceOver lê o texto como dica.
    /// - Parameter shortcut: o atalho da ação ("⌘K", "esc"), numa pílula ao lado do texto.
    public func orbitaTip(_ text: String, shortcut: String? = nil) -> some View {
        modifier(OrbitaTipModifier(text: text, shortcut: shortcut))
    }
}

private struct OrbitaTipModifier: ViewModifier {
    let text: String
    let shortcut: String?
    @Environment(\.orbitaTipsEnabled) private var isEnabled

    func body(content: Content) -> some View {
        content
            .background(TipAnchor(text: text, shortcut: shortcut, isActive: isEnabled).accessibilityHidden(true))
            .accessibilityHint(text)
    }
}

private struct OrbitaTipsEnabledKey: EnvironmentKey {
    static let defaultValue = true
}

extension EnvironmentValues {
    /// Desliga os balões de uma parte da tela: a janela coberta pelo véu do painel do Lume ou do
    /// ⌘K não mostra balão do que está por baixo.
    public var orbitaTipsEnabled: Bool {
        get { self[OrbitaTipsEnabledKey.self] }
        set { self[OrbitaTipsEnabledKey.self] = newValue }
    }
}

/// A view do AppKit atrás do alvo: só segue o mouse (não recebe clique) e avisa a central.
private struct TipAnchor: NSViewRepresentable {
    let text: String
    let shortcut: String?
    let isActive: Bool

    func makeNSView(context: Context) -> TipAnchorView {
        TipAnchorView()
    }

    func updateNSView(_ view: TipAnchorView, context: Context) {
        view.update(text: text, shortcut: shortcut, isActive: isActive)
    }

    static func dismantleNSView(_ view: TipAnchorView, coordinator: ()) {
        TipCenter.shared.exit(view)
    }
}

final class TipAnchorView: NSView {
    private(set) var text = ""
    private(set) var shortcut: String?
    private(set) var isActive = true

    override init(frame: NSRect) {
        super.init(frame: frame)
        // Com `.activeAlways` o balão também aparece no painel da barra de menus; a central só
        // mostra com o app ativo ou a janela do alvo como chave.
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self, userInfo: nil))
        TipCenter.shared.register(self)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("TipAnchorView só é criada por código")
    }

    /// Só segue o mouse: o clique vai para o que está na frente.
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func mouseEntered(with event: NSEvent) {
        TipCenter.shared.enter(self)
    }

    override func mouseExited(with event: NSEvent) {
        TipCenter.shared.exit(self)
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window == nil { TipCenter.shared.exit(self) }
    }

    func update(text: String, shortcut: String?, isActive: Bool) {
        guard text != self.text || shortcut != self.shortcut || isActive != self.isActive else { return }
        self.text = text
        self.shortcut = shortcut
        self.isActive = isActive
        TipCenter.shared.changed(self)
    }

    var canShow: Bool { isActive && !text.isEmpty && window?.isVisible == true }
}

/// Quem decide qual balão aparece: o do alvo mais de dentro sob o mouse, depois da espera; some
/// ao sair, ao clicar, ao teclar, ao rolar e quando o app sai da frente. Um clique cala o balão
/// daquele alvo até o mouse sair dele, como a dica do sistema.
@MainActor
final class TipCenter {
    static let shared = TipCenter()

    /// Os alvos sob o mouse, do de fora para o de dentro.
    private var hovered: [TipAnchorView] = []
    private var silenced: Set<ObjectIdentifier> = []
    private let anchors = NSHashTable<TipAnchorView>.weakObjects()
    private weak var shown: TipAnchorView?
    private var pending: Task<Void, Never>?
    private var lastHidden: ContinuousClock.Instant?
    private var monitor: Any?
    private var panel: FloatingPanel?
    private var host: NSHostingController<OrbitaTipView>?
    /// O que fecha o balão aberto: a janela do alvo deixar de ser a chave ou fechar, o app sair da frente.
    private var observers: [NSObjectProtocol] = []

    var window: NSWindow? { panel }

    func register(_ anchor: TipAnchorView) {
        anchors.add(anchor)
    }

    func enter(_ anchor: TipAnchorView) {
        hovered.removeAll { $0 === anchor }
        hovered.append(anchor)
        installMonitor()
        schedule()
    }

    func exit(_ anchor: TipAnchorView) {
        hovered.removeAll { $0 === anchor }
        silenced.remove(ObjectIdentifier(anchor))
        if hovered.isEmpty { removeMonitor() }
        schedule()
    }

    /// O texto mudou ou o alvo foi desligado: o balão aberto acompanha.
    func changed(_ anchor: TipAnchorView) {
        guard shown === anchor else { return }
        if anchor.canShow { show(anchor, cursorX: NSEvent.mouseLocation.x) } else { schedule() }
    }

    func hide() {
        pending?.cancel()
        pending = nil
        if panel?.isVisible == true { lastHidden = .now }
        panel?.orderOut(nil)
        shown = nil
        unwatch()
    }

    /// O alvo cujo balão vale agora: o mais de dentro, fora os calados por um clique.
    private var candidate: TipAnchorView? {
        hovered.last { $0.canShow && !silenced.contains(ObjectIdentifier($0)) }
    }

    private func schedule() {
        guard let anchor = candidate, !OrbitaMenuPresenter.shared.isOpen,
              NSApp.isActive || anchor.window?.isKeyWindow == true
        else {
            hide()
            return
        }
        guard shown !== anchor else { return }
        pending?.cancel()
        // Indo de um balão a outro, o próximo abre sem espera.
        let isGliding = panel?.isVisible == true || lastHidden.map { .now - $0 < .seconds(Tokens.Motion.tipGrace) } == true
        if isGliding {
            show(anchor, cursorX: NSEvent.mouseLocation.x)
            return
        }
        pending = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(Tokens.Motion.tipDelay))
            guard !Task.isCancelled, let self, let anchor = self.candidate else { return }
            self.show(anchor, cursorX: NSEvent.mouseLocation.x)
        }
    }

    private func show(_ anchor: TipAnchorView, cursorX: CGFloat) {
        guard let frame = anchor.screenFrame, let screen = (anchor.window?.screen ?? NSScreen.main)?.visibleFrame else { return }
        pending?.cancel()
        pending = nil
        let view = OrbitaTipView(anchor.text, shortcut: anchor.shortcut)
        let host = self.host ?? makeFloatingHost(view)
        self.host = host
        host.rootView = view
        let fitted = host.sizeThatFits(in: CGSize(width: Tokens.Size.tip, height: .greatestFiniteMagnitude))
        let size = CGSize(width: ceil(fitted.width), height: ceil(fitted.height))
        let panel = self.panel ?? makePanel(content: host.view)
        self.panel = panel
        let placed = FloatingPlacement.tip(anchor: frame, cursorX: cursorX, size: size, screen: screen)
        panel.present(in: placed)
        if shown !== anchor { watch(anchor.window) }
        shown = anchor
    }

    private func makePanel(content: NSView) -> FloatingPanel {
        // No nível das dicas do sistema: acima do painel da barra de menus e dos menus.
        let panel = FloatingPanel(level: NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.helpWindow))), ignoresMouse: true)
        // O painel da barra de menus abre sem pôr o app na frente: o balão não pode sumir só por
        // isso. Quem o fecha são os avisos de `watch`.
        panel.hidesOnDeactivate = false
        panel.contentView = content
        panel.setAccessibilityElement(false)
        return panel
    }

    private func watch(_ window: NSWindow?) {
        unwatch()
        let center = NotificationCenter.default
        var names: [(Notification.Name, AnyObject?)] = [(NSApplication.didResignActiveNotification, NSApp)]
        if let window {
            names += [(NSWindow.willCloseNotification, window), (NSWindow.didMiniaturizeNotification, window)]
            if window.isKeyWindow { names.append((NSWindow.didResignKeyNotification, window)) }
        }
        observers = names.map { name, object in
            center.addObserver(forName: name, object: object, queue: .main) { _ in
                MainActor.assumeIsolated { TipCenter.shared.hide() }
            }
        }
    }

    private func unwatch() {
        for observer in observers { NotificationCenter.default.removeObserver(observer) }
        observers = []
    }

    /// Clique, tecla ou rolagem: o balão some, e o alvo sob o mouse fica calado até o mouse sair.
    private func installMonitor() {
        guard monitor == nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown, .keyDown, .scrollWheel]) { event in
            MainActor.assumeIsolated { TipCenter.shared.interrupted() }
            return event
        }
    }

    private func removeMonitor() {
        guard let monitor else { return }
        NSEvent.removeMonitor(monitor)
        self.monitor = nil
    }

    private func interrupted() {
        for anchor in hovered { silenced.insert(ObjectIdentifier(anchor)) }
        hide()
        lastHidden = nil
    }

    /// Para a captura de tela: o balão do alvo mais de dentro no ponto (em pontos da janela, origem em cima).
    func show(at point: CGPoint, in window: NSWindow) -> Bool {
        let location = NSPoint(x: point.x, y: window.frame.height - point.y)
        let hits = anchors.allObjects.filter { anchor in
            anchor.window === window && anchor.canShow && anchor.convert(anchor.bounds, to: nil).contains(location)
        }
        guard let anchor = hits.min(by: { $0.bounds.width * $0.bounds.height < $1.bounds.width * $1.bounds.height }) else { return false }
        show(anchor, cursorX: window.convertPoint(toScreen: location).x)
        return true
    }
}

#if DEBUG
struct OrbitaTipView_Previews: PreviewProvider {
    static var previews: some View {
        VStack(alignment: .leading, spacing: Tokens.Space.s16) {
            OrbitaTipView("Conversar com o Lume")
            OrbitaTipView("Buscar telas, agentes, pedidos e tarefas, ou pedir ao Lume", shortcut: "⌘K")
            OrbitaTipView("Fechar. A conversa continua aqui na próxima vez.", shortcut: "esc")
            OrbitaTipView("Desvincula o dispositivo e apaga a sessão e as mensagens lidas. O WhatsApp do telefone continua como está.")
                .frame(width: Tokens.Size.tip)
        }
        .padding(Tokens.Space.s24)
        .background(Tokens.Colors.bg)
    }
}
#endif
