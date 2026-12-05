import AppKit
import SwiftUI
import OrbitaCore
import OrbitaDesign

@main
struct OrbitaApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @State private var model: SystemModel
    /// As ligações entre planetas no Sistema: arrastar, o inspetor da trajetória e o "Ligar" do ⌘K.
    @State private var links: TrajectoryModel
    @State private var providers: ProvidersModel
    @State private var menuBar: MenuBarModel
    /// Os limites do Claude Code: os mesmos na barra de menus e em Fontes.
    @State private var plan: PlanUsageModel
    /// O Orbita antigo, enquanto estiver instalado (fase 7, decisão 9).
    @State private var legacy: LegacyAppModel
    private let router = AppRouter.shared
    private let options = LaunchOptions.current
    /// O painel ⌥Espaço e o atalho dele vivem enquanto o app viver, com ou sem janela.
    private let commandPanel: CommandPanelController
    private let hotKey: GlobalHotKey
    /// As notificações. `nil` sem pacote `.app` e na demonstração.
    private let notifier: Notifier?
    /// Onde o app guarda as preferências da janela; a demonstração usa um domínio só dela.
    private let defaults: UserDefaults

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
        _model = State(initialValue: system)
        let plan = PlanUsageModel(system: system)
        plan.start()
        _plan = State(initialValue: plan)
        let links = TrajectoryModel(system: system, plan: plan)
        _links = State(initialValue: links)
        defaults = isDemo ? Self.demoDefaults() : .standard
        _providers = State(initialValue: ProvidersModel(client: client))
        // A demonstração não mexe nos itens de início do Mac.
        let menuBar = MenuBarModel(system: system, plan: plan, loginItem: isDemo ? .inMemory() : .system())
        _menuBar = State(initialValue: menuBar)
        // O Orbita antigo de verdade só fora da demonstração. A demonstração e as capturas não
        // guardam "Agora não" nem "o aviso já apareceu".
        let legacy = isDemo
            ? options.demoLegacy()
            : LegacyAppModel(control: SystemLegacyApp(), defaults: options.snapshot == nil ? .standard : nil)
        _legacy = State(initialValue: legacy)
        // Na abertura (não pelo login nem numa captura), enquanto o aviso do Orbita antigo não
        // apareceu, a janela abre em Fontes.
        if options.snapshot == nil {
            AppDelegate.onLaunch = { atLogin in
                if !atLogin, legacy.opensSourcesAtLaunch() { AppRouter.shared.open(.route(.fontes)) }
            }
        }

        let panel = CommandPanelController(model: CommandPaletteModel(system: system, links: links) { AppRouter.shared.open($0) })
        commandPanel = panel
        let hotKey = GlobalHotKey { panel.toggle() }
        self.hotKey = hotKey
        // A captura de tela não toma o ⌥Espaço da máquina: quem abre o painel nela é `--screen=painel`.
        if options.snapshot == nil || options.forcesHotKey {
            Task { @MainActor in menuBar.shortcutUnavailable = !hotKey.register() }
        }
        // Sem notificação na demonstração e na captura de tela; sem pacote `.app` não há central.
        notifier = isDemo || options.snapshot != nil ? nil : Self.makeNotifier(system: system)
        notifier?.start()
        // O app é residente: a conexão com o Helper nasce com o app, não com a janela. Com a
        // janela fechada, a barra de menus (e depois as notificações) continuam recebendo os avisos.
        system.start()
    }

    /// Liga as notificações do sistema ao app. A resposta (Aprovar, Recusar, clique) volta para o
    /// mesmo `Notifier`, que só passa a existir depois da central: daí a caixa.
    private static func makeNotifier(system: SystemModel) -> Notifier? {
        final class Box { weak var notifier: Notifier? }
        let box = Box()
        guard let center = SystemNotificationCenter.make(onResponse: { [box] id, action, info in
            await box.notifier?.respond(to: id, action: action, info: info)
        }) else { return nil }
        let notifier = Notifier(system: system, center: center) { AppRouter.shared.open($0) }
        box.notifier = notifier
        return notifier
    }

    var body: some Scene {
        Window(AppRouter.windowTitle, id: AppRouter.windowID) {
            AppShell(
                model: model, links: links, providers: providers, plan: plan, router: router, defaults: defaults,
                legacy: legacy, loginItem: menuBar.loginItem, route: options.route, detail: options.detail, lumeScript: options.lume, showsPalette: options.showsPalette,
                showsLume: options.showsLume, chat: options.chat
            )
            .environment(\.orbitaMotionDisabled, options.still)
            .task { await SnapshotRunner.run(options, model: model, links: links, router: router, commandPanel: commandPanel) }
        }
        .windowStyle(.hiddenTitleBar)
        .defaultSize(width: Tokens.Size.windowDefault.width, height: Tokens.Size.windowDefault.height)
        .windowResizability(.contentMinSize)
        .commands {
            // Uma janela só: sem "Nova janela".
            CommandGroup(replacing: .newItem) {}
        }

        MenuBarExtra {
            MenuBarContent(model: menuBar, router: router, commandPanel: commandPanel)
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
    let commandPanel: CommandPanelController
    @State private var dismisser = MenuBarDismisser.Holder()

    var body: some View {
        MenuBarPanel(
            model: model,
            open: { destination in
                dismisser.dismiss()
                router.open(destination)
            },
            palette: {
                dismisser.dismiss()
                commandPanel.show()
            }
        )
        .background(MenuBarDismisser(holder: dismisser))
        .background(WindowOpenerLink(router: router))
    }
}

extension OrbitaApp {
    /// Preferências só desta sessão de demonstração (as sugestões dispensadas no editor do planeta).
    private static func demoDefaults() -> UserDefaults {
        let name = "orbita-assistente.demo"
        let defaults = UserDefaults(suiteName: name) ?? .standard
        defaults.removePersistentDomain(forName: name)
        return defaults
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    /// O que o app faz quando termina de abrir, sabendo se foi pelo login. Preenchido pelo
    /// `OrbitaApp`, que nasce antes.
    @MainActor static var onLaunch: ((_ atLogin: Bool) -> Void)?

    func applicationDidFinishLaunching(_ notification: Notification) {
        // Fora do pacote .app (swift run) o processo nasce sem Dock nem foco.
        if Bundle.main.bundleIdentifier == nil {
            NSApp.setActivationPolicy(.regular)
            NSApp.activate(ignoringOtherApps: true)
        }
        // Aberto pelo login (fase 7, decisão 8): só a barra de menus, sem janela. O evento de
        // abertura só é o atual aqui dentro.
        let atLogin = LoginLaunch.isLoginLaunch()
        if atLogin {
            AppRouter.shared.startHidden()
        } else if !LaunchOptions.current.startsClosed {
            AppRouter.shared.showAtLaunch()
        }
        Self.onLaunch?(atLogin)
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
