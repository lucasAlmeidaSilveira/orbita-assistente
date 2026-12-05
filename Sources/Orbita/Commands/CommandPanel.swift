import AppKit
import Carbon.HIToolbox
import SwiftUI
import OrbitaDesign

/// Atalho global registrado com `RegisterEventHotKey` (Carbon): vale com qualquer app na frente
/// e não pede permissão de Acessibilidade.
@MainActor
final class GlobalHotKey {
    private var hotKey: EventHotKeyRef?
    private var handler: EventHandlerRef?
    private let action: @MainActor () -> Void
    /// `false`: o sistema recusou o registro (o atalho já tem dono) ou ele ainda não foi pedido.
    private(set) var isRegistered = false

    init(action: @escaping @MainActor () -> Void) {
        self.action = action
    }

    /// Registra o atalho; ⌥Espaço se nada for dito. Devolve se o sistema aceitou.
    @discardableResult
    func register(keyCode: Int = kVK_Space, modifiers: Int = optionKey) -> Bool {
        guard hotKey == nil else { return isRegistered }
        var pressed = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        let me = Unmanaged.passUnretained(self).toOpaque()
        let installed = InstallEventHandler(GetApplicationEventTarget(), { _, _, context in
            guard let context else { return noErr }
            let hotKey = Unmanaged<GlobalHotKey>.fromOpaque(context).takeUnretainedValue()
            // Os eventos do Carbon chegam pelo laço principal do app.
            MainActor.assumeIsolated { hotKey.action() }
            return noErr
        }, 1, &pressed, me, &handler)
        guard installed == noErr else { return false }

        // "ORBT": a assinatura só distingue os atalhos deste app entre si.
        let id = EventHotKeyID(signature: 0x4F52_4254, id: 1)
        let status = RegisterEventHotKey(UInt32(keyCode), UInt32(modifiers), id, GetApplicationEventTarget(), 0, &hotKey)
        isRegistered = status == noErr
        if !isRegistered { removeHandler() }
        return isRegistered
    }

    func unregister() {
        if let hotKey { UnregisterEventHotKey(hotKey) }
        hotKey = nil
        isRegistered = false
        removeHandler()
    }

    private func removeHandler() {
        if let handler { RemoveEventHandler(handler) }
        handler = nil
    }
}

/// Janela sem borda que aceita o teclado: uma `NSPanel` sem barra de título não vira janela-chave sozinha.
private final class KeyPanel: NSPanel {
    var onCancel: (@MainActor () -> Void)?

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    /// Esc que o campo não tratou chega aqui pela cadeia de resposta.
    override func cancelOperation(_ sender: Any?) {
        onCancel?()
    }
}

/// O painel ⌥Espaço: flutua sobre o app que estiver na frente, sem tirar o app dele da frente.
/// Fecha com Esc, ao executar um comando e ao perder o foco (clicar fora).
@MainActor
final class CommandPanelController: NSObject, NSWindowDelegate {
    let model: any CommandPalette
    /// Monta a view do painel para o modelo, avisando a altura que ela ocupa.
    private let makeContent: @MainActor (@escaping (CGFloat) -> Void) -> NSView
    private var panel: KeyPanel?

    init<Model: CommandPalette>(model: Model) {
        self.model = model
        makeContent = { onHeight in NSHostingView(rootView: CommandPanelContent(model: model, onHeight: onHeight)) }
        super.init()
        model.close = { [weak self] in self?.hide() }
    }

    var isVisible: Bool { panel?.isVisible ?? false }
    /// A janela do painel, para a captura de tela.
    var window: NSWindow? { panel }

    func toggle() {
        if isVisible { hide() } else { show() }
    }

    func show() {
        let panel = self.panel ?? makePanel()
        self.panel = panel
        place(panel, height: panel.frame.height)
        panel.makeKeyAndOrderFront(nil)
        Task { await model.opened() }
    }

    func hide() {
        // O painel some, mas a view dele continua montada: o microfone desliga aqui.
        Dictation.shared.stop()
        panel?.orderOut(nil)
    }

    private func makePanel() -> KeyPanel {
        let panel = KeyPanel(
            contentRect: NSRect(x: 0, y: 0, width: Tokens.Size.commandPalette, height: Tokens.Size.commandBar),
            styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false
        )
        panel.isFloatingPanel = true
        panel.level = .floating
        // Aparece no espaço e sobre o app em tela cheia que estiverem na frente.
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
        panel.hidesOnDeactivate = false
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.isReleasedWhenClosed = false
        panel.animationBehavior = .utilityWindow
        panel.delegate = self
        panel.onCancel = { [weak self] in self?.hide() }
        panel.setAccessibilityTitle("Painel de comando do Órbita")
        panel.contentView = makeContent { [weak self] height in self?.resize(to: height) }
        return panel
    }

    /// No terço de cima da tela em que o cursor está, centralizado.
    private func place(_ panel: NSPanel, height: CGFloat) {
        let mouse = NSEvent.mouseLocation
        let screen = NSScreen.screens.first { NSMouseInRect(mouse, $0.frame, false) } ?? NSScreen.main
        guard let visible = screen?.visibleFrame else { return }
        let top = visible.maxY - visible.height * Tokens.Size.commandPanelDrop
        let origin = NSPoint(x: visible.midX - Tokens.Size.commandPalette / 2, y: top - height)
        panel.setFrame(NSRect(origin: origin, size: NSSize(width: Tokens.Size.commandPalette, height: height)), display: true)
    }

    /// A lista cresceu ou encolheu: a janela acompanha, com o topo parado.
    private func resize(to height: CGFloat) {
        guard let panel, height > 0, abs(panel.frame.height - height) > 0.5 else { return }
        var frame = panel.frame
        frame.origin.y = frame.maxY - height
        frame.size.height = height
        panel.setFrame(frame, display: true)
        panel.invalidateShadow()
    }

    func windowDidResignKey(_ notification: Notification) {
        hide()
    }
}

/// A view do painel dentro da janela flutuante: fica no topo e avisa a altura que ocupa.
private struct CommandPanelContent<Model: CommandPalette>: View {
    let model: Model
    let onHeight: (CGFloat) -> Void

    var body: some View {
        CommandPaletteView(model: model)
            .fixedSize(horizontal: false, vertical: true)
            .background {
                GeometryReader { proxy in
                    Color.clear.onChange(of: proxy.size.height, initial: true) { _, height in onHeight(height) }
                }
            }
            .frame(maxHeight: .infinity, alignment: .top)
    }
}
