import AppKit
import SwiftUI
import OrbitaCore
import OrbitaDesign

@main
struct OrbitaApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @State private var model: SystemModel
    @State private var flow: FlowModel
    @State private var providers: ProvidersModel
    @State private var menuBar: MenuBarModel
    private let router = AppRouter.shared
    private let options = LaunchOptions.current

    init() {
        FontRegistry.registerBundledFonts()
        let options = LaunchOptions.current
        let client: any RuntimeClient = options.demo
            ? DemoRuntimeClient(sample: options.demoSample)
            : XPCRuntimeClient()
        let isDemo = options.demo
        let register: @MainActor () async -> String? = { isDemo ? nil : await HelperRegistration.ensureRegistered() }
        let repairRegistration: @MainActor () async -> Void = { await HelperRegistration.repair() }
        let repair = isDemo ? nil : repairRegistration
        let system = SystemModel(client: client, registerHelper: register, repairHelper: repair)
        system.mode = options.mode
        _model = State(initialValue: system)
        // A demonstração não mexe nas posições que você arrumou no Fluxo de verdade.
        _flow = State(initialValue: FlowModel(system: system, defaults: isDemo ? Self.demoDefaults() : .standard))
        _providers = State(initialValue: ProvidersModel(client: client))
        _menuBar = State(initialValue: MenuBarModel(system: system))
        // O app é residente: a conexão com o Helper nasce com o app, não com a janela. Com a
        // janela fechada, a barra de menus (e depois as notificações) continuam recebendo os avisos.
        system.start()
    }

    var body: some Scene {
        Window("Órbita", id: AppRouter.windowID) {
            AppShell(
                model: model, flow: flow, providers: providers, router: router,
                route: options.route, detail: options.detail, lumeScript: options.lume
            )
            .environment(\.orbitaMotionDisabled, options.still)
            .task { await SnapshotRunner.run(options, model: model, flow: flow, router: router) }
        }
        .windowStyle(.hiddenTitleBar)
        .defaultSize(width: Tokens.Size.windowDefault.width, height: Tokens.Size.windowDefault.height)
        .windowResizability(.contentMinSize)
        .commands {
            // Uma janela só: sem "Nova janela".
            CommandGroup(replacing: .newItem) {}
        }

        MenuBarExtra {
            MenuBarContent(model: menuBar, router: router)
        } label: {
            MenuBarLabel(model: menuBar)
        }
        .menuBarExtraStyle(.window)
    }
}

/// O painel dentro do `MenuBarExtra`: fecha o painel quando a ação leva à janela.
private struct MenuBarContent: View {
    let model: MenuBarModel
    let router: AppRouter
    @State private var dismisser = MenuBarDismisser.Holder()

    var body: some View {
        MenuBarPanel(model: model) { destination in
            dismisser.dismiss()
            router.open(destination)
        }
        .background(MenuBarDismisser(holder: dismisser))
        .background(WindowOpenerLink(router: router))
    }
}

extension OrbitaApp {
    /// Posições do Fluxo só desta sessão de demonstração.
    private static func demoDefaults() -> UserDefaults {
        let name = "orbita-assistente.demo"
        let defaults = UserDefaults(suiteName: name) ?? .standard
        defaults.removePersistentDomain(forName: name)
        return defaults
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        // Fora do pacote .app (swift run) o processo nasce sem Dock nem foco.
        if Bundle.main.bundleIdentifier == nil {
            NSApp.setActivationPolicy(.regular)
            NSApp.activate(ignoringOtherApps: true)
        }
    }

    /// O app é residente (fase 6): fechar a janela não encerra. Ele sai do Dock (`AppRouter`) e
    /// fica na barra de menus; ⌘Q ou "Encerrar" no painel é que encerram. O Helper segue no ar.
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        false
    }

    /// Clicar no ícone do Dock (ou abrir o app de novo) com a janela fechada traz a janela de volta.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if !flag { AppRouter.shared.open() }
        return true
    }
}
