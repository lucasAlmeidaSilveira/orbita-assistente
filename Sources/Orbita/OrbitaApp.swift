import AppKit
import SwiftUI
import OrbitaCore
import OrbitaDesign

@main
struct OrbitaApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    /// O que o app é nesta execução: a empresa, ou a casca antiga na demonstração dela.
    private let root: AppRoot
    private let router = AppRouter.shared
    private let options = LaunchOptions.current

    init() {
        FontRegistry.registerBundledFonts()
        let options = LaunchOptions.current
        root = options.usesLegacyShell ? .legacy(LegacyRoot(options: options)) : .company(CompanyRoot(options: options))
    }

    var body: some Scene {
        Window(AppRouter.windowTitle, id: AppRouter.windowID) {
            switch root {
            case .company(let company):
                CompanyShell(
                    model: company.model, plan: company.plan, router: router, route: options.companyRoute,
                    conversation: options.companyConversation, script: options.lume, showsPalette: options.showsPalette
                )
                    .environment(\.orbitaMotionDisabled, options.still)
                    .task { await SnapshotRunner.run(options, host: company.snapshotHost, router: router) }
            case .legacy(let legacy):
                AppShell(
                    model: legacy.model, links: legacy.links, providers: legacy.providers, plan: legacy.plan, router: router,
                    defaults: legacy.defaults, legacy: legacy.legacy, loginItem: legacy.menuBar.loginItem, route: options.route,
                    detail: options.detail, lumeScript: options.lume, showsPalette: options.showsPalette,
                    showsLume: options.showsLume, chat: options.chat
                )
                .environment(\.orbitaMotionDisabled, options.still)
                .task { await SnapshotRunner.run(options, host: legacy.snapshotHost, router: router) }
            }
        }
        .windowStyle(.hiddenTitleBar)
        .defaultSize(width: Tokens.Size.windowDefault.width, height: Tokens.Size.windowDefault.height)
        .windowResizability(.contentMinSize)
        .commands {
            // Uma janela só: sem "Nova janela".
            CommandGroup(replacing: .newItem) {}
        }

        MenuBarExtra {
            switch root {
            case .company(let company):
                CompanyMenuBarContent(
                    model: company.model, plan: company.plan, loginItem: company.loginItem, router: router,
                    commandPanel: company.commandPanel
                )
            case .legacy(let legacy):
                MenuBarContent(model: legacy.menuBar, router: router, commandPanel: legacy.commandPanel)
            }
        } label: {
            switch root {
            case .company(let company): CompanyMenuBarLabel(model: company.model, plan: company.plan)
            case .legacy(let legacy): MenuBarLabel(model: legacy.menuBar)
            }
        }
        .menuBarExtraStyle(.window)
    }
}

@MainActor
enum AppRoot {
    case company(CompanyRoot)
    case legacy(LegacyRoot)
}

/// A empresa (`docs/EMPRESA.md`): um modelo só, ligado ao Helper ou à demonstração.
@MainActor
final class CompanyRoot {
    let model: CompanyModel
    /// Os limites do Claude Code: os mesmos na barra de menus e nos Ajustes.
    let plan: PlanUsageModel
    let loginItem: LoginItemModel
    /// O painel ⌥Espaço e o atalho dele vivem enquanto o app viver, com ou sem janela.
    let commandPanel: CommandPanelController
    private let hotKey: GlobalHotKey
    /// As notificações de proposta e de conversa pausada. Fora do pacote `.app` não há central.
    private let notifier: CompanyNotifier

    init(options: LaunchOptions) {
        let client: any CompanyClient
        if let sample = options.companyDemo {
            let claudeCode = options.claudeCode.map { DemoSystem.claudeCode($0) } ?? DemoCompany.connected
            client = DemoCompanyClient(sample: sample, claudeCode: claudeCode)
        } else {
            client = XPCCompanyClient()
        }
        let isDemo = options.companyDemo != nil
        let repairRegistration: @MainActor () async -> Void = { await HelperRegistration.repair() }
        model = CompanyModel(
            client: client,
            registerHelper: { isDemo ? nil : await HelperRegistration.ensureRegistered() },
            repairHelper: isDemo ? nil : repairRegistration
        )
        let plan = PlanUsageModel(link: model)
        plan.start()
        self.plan = plan
        // A demonstração não mexe nos itens de início do Mac.
        loginItem = isDemo ? .inMemory() : .system()
        let notifier = CompanyNotifier(model: model) { AppRouter.shared.open($0) }
        self.notifier = notifier
        // A demonstração não notifica.
        if !isDemo, let center = SystemNotificationCenter.make(onResponse: { [notifier] id, action, info in
            await notifier.respond(to: id, action: action, info: info)
        }) {
            notifier.start(center: center)
        }
        let commands = CompanyCommandModel(company: model) { AppRouter.shared.open($0) }
        let panel = CommandPanelController(model: commands)
        commandPanel = panel
        let hotKey = GlobalHotKey { panel.toggle() }
        self.hotKey = hotKey
        // A captura de tela não toma o ⌥Espaço da máquina: quem abre o painel nela é `--screen=painel`.
        if options.snapshot == nil || options.forcesHotKey {
            Task { @MainActor in commands.shortcutUnavailable = !hotKey.register() }
        }
        // O app é residente: a conexão com o Helper nasce com o app, não com a janela.
        model.start()
    }

    var snapshotHost: SnapshotRunner.Host {
        let model = model
        return SnapshotRunner.Host(
            isConnected: { model.isConnected },
            watch: {
                let before = (model.snapshot, model.conversations)
                return { model.snapshot != before.0 || model.conversations != before.1 }
            },
            commandPanel: commandPanel
        )
    }
}

/// A casca antiga, que a demonstração dela ainda abre (`--demo`, `--demo=cheio`…): os modelos de
/// tela do sistema de planetas, o painel ⌥Espaço e o atalho dele.
@MainActor
final class LegacyRoot {
    let model: SystemModel
    /// As ligações entre planetas no Sistema: arrastar, o inspetor da trajetória e o "Ligar" do ⌘K.
    let links: TrajectoryModel
    let providers: ProvidersModel
    let menuBar: MenuBarModel
    /// Os limites do Claude Code: os mesmos na barra de menus e em Fontes.
    let plan: PlanUsageModel
    /// O Orbita antigo de mentira (`--antigo=`).
    let legacy: LegacyAppModel
    /// O painel ⌥Espaço e o atalho dele vivem enquanto o app viver, com ou sem janela.
    let commandPanel: CommandPanelController
    private let hotKey: GlobalHotKey
    /// Preferências só desta sessão de demonstração (as sugestões dispensadas no editor do planeta).
    let defaults: UserDefaults

    init(options: LaunchOptions) {
        let client: any RuntimeClient = DemoRuntimeClient(sample: options.demoSample)
        let system = SystemModel(client: client, registerHelper: { nil }, repairHelper: nil)
        model = system
        let plan = PlanUsageModel(system: system)
        plan.start()
        self.plan = plan
        let links = TrajectoryModel(system: system, plan: plan)
        self.links = links
        defaults = Self.demoDefaults()
        providers = ProvidersModel(client: client)
        // A demonstração não mexe nos itens de início do Mac.
        let menuBar = MenuBarModel(system: system, plan: plan, loginItem: .inMemory())
        self.menuBar = menuBar
        let legacy = options.demoLegacy()
        self.legacy = legacy
        // Na abertura (não numa captura), enquanto o aviso do Orbita antigo não apareceu, a janela
        // abre em Fontes.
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
        system.start()
    }

    var snapshotHost: SnapshotRunner.Host {
        let model = model
        let links = links
        return SnapshotRunner.Host(
            isConnected: { model.connection == .connected },
            watch: {
                let before = model.snapshot
                return { model.snapshot != before }
            },
            prepare: { options in await SnapshotRunner.prepareLegacy(options, model: model, links: links) },
            commandPanel: commandPanel
        )
    }

    private static func demoDefaults() -> UserDefaults {
        let name = "orbita-assistente.demo"
        let defaults = UserDefaults(suiteName: name) ?? .standard
        defaults.removePersistentDomain(forName: name)
        return defaults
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

/// O painel da empresa dentro do `MenuBarExtra`: fecha quando a ação leva à janela.
private struct CompanyMenuBarContent: View {
    let model: CompanyModel
    let plan: PlanUsageModel
    let loginItem: LoginItemModel
    let router: AppRouter
    let commandPanel: CommandPanelController
    @State private var dismisser = MenuBarDismisser.Holder()

    var body: some View {
        CompanyMenuBarPanel(
            model: model, plan: plan, loginItem: loginItem,
            shortcutUnavailable: (commandPanel.model as? CompanyCommandModel)?.shortcutUnavailable ?? false,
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
