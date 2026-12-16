import AppKit
import Observation
import SwiftUI
import OrbitaCore

/// Para onde a janela vai quando algo de fora dela pede: a barra de menus, o painel de comando
/// e as notificações.
enum AppDestination: Equatable, Sendable {
    /// A conversa com o Lume (a estrela), com as mensagens que já vão a ele.
    case lume([String])
    /// A tela Propostas.
    case proposals
    /// Uma conversa, pelo id dela.
    case conversation(UUID)
    /// Qualquer tela da janela (Ajustes, Demandas, a ficha de um agente…).
    case company(CompanyRoute)
}

/// O app residente: fechar a janela não encerra o app. Ele sai do Dock e
/// fica na barra de menus; abrir a janela volta ao Dock. Este objeto abre a janela e leva o
/// pedido de navegação até a casca dela.
///
/// Um por processo: quem pede (barra de menus, notificação, atalho global) está fora da árvore
/// de views da janela, que pode nem existir naquele momento.
@Observable
@MainActor
final class AppRouter {
    static let shared = AppRouter()
    static let windowID = "main"
    /// O título da janela, que é também o do item dela no menu Janela.
    static let windowTitle = "Órbita"

    init() {}

    /// O pedido mais recente. A casca da janela aplica e limpa (`take`).
    private(set) var pending: AppDestination?
    /// A órbita do pedido; `nil`, a que estiver aberta.
    @ObservationIgnored private var pendingOrbit: OrbitID?

    /// Reabre a janela pelo SwiftUI. Preenchido por uma view (`WindowOpenerLink`).
    @ObservationIgnored var openWindow: (() -> Void)?
    @ObservationIgnored private(set) weak var window: NSWindow?
    @ObservationIgnored private var closeObserver: NSObjectProtocol?
    /// Aberto pelo login: a primeira janela que aparecer sozinha fecha.
    @ObservationIgnored private var hiding = LoginLaunch.Hiding()

    var isWindowVisible: Bool { window?.isVisible ?? false }

    /// A janela principal se apresenta ao ser montada (`WindowChrome`).
    func attach(_ window: NSWindow) {
        guard self.window !== window else { return }
        self.window = window
        if let closeObserver { NotificationCenter.default.removeObserver(closeObserver) }
        closeObserver = NotificationCenter.default.addObserver(
            forName: NSWindow.willCloseNotification, object: window, queue: .main
        ) { _ in
            // Fechou a janela: o app sai do Dock e continua na barra de menus. O microfone desliga
            // aqui: o app segue aberto, e a view do campo pode não avisar que saiu da tela.
            MainActor.assumeIsolated {
                Dictation.shared.stop()
                _ = NSApp.setActivationPolicy(.accessory)
            }
        }
        if hiding.shouldHide() { hideAtLaunch(window) }
    }

    /// Aberto pelo login: o app fica só na barra de menus. Sai do Dock já, sem
    /// esperar a janela: o SwiftUI nem a cria se ela estava fechada quando o app saiu. A que ele
    /// criar sozinho (agora ou depois) fecha pelo caminho de sempre.
    func startHidden() {
        hiding.arm()
        NSApp.setActivationPolicy(.accessory)
        if let window, hiding.shouldHide() { hideAtLaunch(window) }
    }

    /// Aberto sem ser pelo login (Finder, Dock, `open`, uma captura): a janela aparece. O SwiftUI
    /// restaura as janelas como estavam quando o app saiu; se a janela estava fechada, ele não a
    /// cria, e o app ficaria no Dock sem janela.
    func showAtLaunch() {
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(500))
            if !isWindowVisible { open() }
        }
    }

    /// Abre a janela pelo item dela no menu Janela, que o SwiftUI cria para a cena `Window` e que
    /// existe desde a abertura do app. A ação do `openWindow` só nasce dentro de uma view (a janela
    /// ou o painel da barra), e logo depois da abertura pode não haver nenhuma.
    private func openFromWindowMenu() {
        guard let menu = NSApp.windowsMenu,
              let index = menu.items.firstIndex(where: { $0.title == Self.windowTitle && $0.submenu == nil })
        else { return }
        menu.performActionForItem(at: index)
    }

    private func hideAtLaunch(_ window: NSWindow) {
        window.orderOut(nil)
        // Fora da montagem da janela, como quem fecha no botão vermelho.
        Task { @MainActor in window.close() }
    }

    /// Guarda o pedido para a casca da janela aplicar. O mais novo vale.
    func request(_ destination: AppDestination, in orbit: OrbitID? = nil) {
        pendingOrbit = orbit
        pending = destination
    }

    /// Abre a janela (voltando ao Dock) e, se pedido, leva a uma tela.
    func open(_ destination: AppDestination? = nil, in orbit: OrbitID? = nil) {
        // A janela pedida fica, mesmo a primeira depois de uma abertura pelo login.
        hiding.userOpened()
        if let destination { request(destination, in: orbit) }
        NSApp.setActivationPolicy(.regular)
        if let window, window.isVisible {
            window.makeKeyAndOrderFront(nil)
        } else if let openWindow {
            openWindow()
        } else if let window {
            window.makeKeyAndOrderFront(nil)
        } else {
            openFromWindowMenu()
        }
        NSApp.activate(ignoringOtherApps: true)
    }

    /// O pedido pendente, que deixa de estar pendente. A casca de uma órbita não pega o de outra: ele
    /// espera a troca.
    func take(in orbit: OrbitID? = nil) -> AppDestination? {
        if let orbit, let pendingOrbit, orbit != pendingOrbit { return nil }
        defer { pending = nil }
        return pending
    }
}

/// Entrega ao `AppRouter` a ação de abrir a janela, que só existe dentro de uma view.
struct WindowOpenerLink: View {
    let router: AppRouter
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        let action = openWindow
        // Guardar não redesenha nada: a propriedade fica fora da observação.
        let _ = router.openWindow = { action(id: AppRouter.windowID) }
        Color.clear.frame(width: 0, height: 0).accessibilityHidden(true)
    }
}
