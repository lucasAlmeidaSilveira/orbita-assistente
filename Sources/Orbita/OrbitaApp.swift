import AppKit
import SwiftUI
import OrbitaCore
import OrbitaDesign

@main
struct OrbitaApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    private let company: CompanyRoot
    private let router = AppRouter.shared
    private let options = LaunchOptions.current

    init() {
        FontRegistry.registerBundledFonts()
        let options = LaunchOptions.current
        company = CompanyRoot(options: options)
    }

    var body: some Scene {
        Window(AppRouter.windowTitle, id: AppRouter.windowID) {
            OrbitsShell(orbits: company.orbits, plan: company.plan, router: router, options: options)
            .environment(\.orbitaMotionDisabled, options.still)
            .task { await SnapshotRunner.run(options, host: company.snapshotHost, router: router) }
        }
        .windowStyle(.hiddenTitleBar)
        .defaultSize(width: Tokens.Size.windowDefault.width, height: Tokens.Size.windowDefault.height)
        .windowResizability(.contentMinSize)
        .commands {
            // Uma janela só: sem "Nova janela".
            CommandGroup(replacing: .newItem) {}
            OrbitCommands(orbits: company.orbits, router: router)
        }

        MenuBarExtra {
            CompanyMenuBarContent(
                orbits: company.orbits, plan: company.plan, loginItem: company.loginItem, router: router,
                commandPanel: company.commandPanel
            )
        } label: {
            CompanyMenuBarLabel(orbits: company.orbits, plan: company.plan)
        }
        .menuBarExtraStyle(.window)
    }
}

/// O que vive enquanto o app viver, com ou sem janela: as órbitas, ligadas ao Helper ou à
/// demonstração, os limites do plano, o painel ⌥Espaço e as notificações.
@MainActor
final class CompanyRoot {
    let orbits: OrbitsModel
    /// Os limites do Claude Code: os mesmos na barra de menus e nos Ajustes.
    let plan: PlanUsageModel
    let loginItem: LoginItemModel
    /// O painel ⌥Espaço e o atalho dele vivem enquanto o app viver, com ou sem janela.
    let commandPanel: CommandPanelController
    private let hotKey: GlobalHotKey
    /// As notificações de cada órbita. Fora do pacote `.app` não há central.
    private var notifiers: [OrbitID: CompanyNotifier] = [:]
    private var center: (any NotificationCenterClient)?

    init(options: LaunchOptions) {
        let helper: any HelperClient
        if let sample = options.demo {
            let claudeCode = options.claudeCode.map { DemoCompany.claudeCode($0) } ?? DemoCompany.connected
            helper = DemoHelperClient(
                sample: sample, claudeCode: claudeCode, plan: options.plan.map { DemoCompany.plan($0) },
                kaggle: DemoCompany.kaggle(options.kaggle ?? .missing)
            )
        } else {
            helper = XPCHelperClient()
        }
        let isDemo = options.demo != nil
        let registration = HelperRegistrationGate()
        // A demonstração não guarda nada: nem a órbita aberta, nem a ordem da equipe.
        let defaults: UserDefaults? = isDemo ? nil : .standard
        let orbits = OrbitsModel(helper: helper, defaults: defaults, opening: options.orbit.map { OrbitID($0) }) { id, client in
            // Consertar o registro derruba o Helper: só a órbita original, uma vez, faz isso.
            let repair: @MainActor () async -> Void = { await HelperRegistration.repair() }
            return CompanyModel(
                client: client, registerHelper: { isDemo ? nil : await registration.ensure() },
                repairHelper: isDemo || id != .origin ? nil : repair,
                orderDefaults: defaults, orderKey: TeamOrder.defaultsKey(for: id)
            )
        }
        orbits.current.memory.route = options.route
        orbits.editor = options.orbitEditor
        self.orbits = orbits
        // Os limites do plano são do Mac: passam pela órbita original.
        let plan = PlanUsageModel(link: orbits.origin.company)
        plan.start()
        self.plan = plan
        // A demonstração não mexe nos itens de início do Mac.
        loginItem = isDemo ? .inMemory() : .system()
        let commands = CommandPaletteModel(company: orbits.origin.company, orbits: orbits) { AppRouter.shared.open($0) }
        commands.showWindow = { AppRouter.shared.open() }
        let panel = CommandPanelController(model: commands)
        commandPanel = panel
        let hotKey = GlobalHotKey { panel.toggle() }
        self.hotKey = hotKey
        // A captura de tela não toma o ⌥Espaço da máquina: quem abre o painel nela é `--screen=painel`.
        if options.snapshot == nil || options.forcesHotKey {
            Task { @MainActor in commands.shortcutUnavailable = !hotKey.register() }
        }
        // A demonstração não notifica.
        if !isDemo {
            center = SystemNotificationCenter.make(onResponse: { [weak self] id, action, info in
                await self?.respond(to: id, action: action, info: info)
            })
        }
        orbits.onAdd = { [weak self] entry in self?.notify(entry) }
        orbits.onRemove = { [weak self] id in self?.notifiers.removeValue(forKey: id)?.retire() }
        // O app é residente: a conexão com o Helper nasce com o app, não com a janela.
        orbits.start()
    }

    /// As notificações de uma órbita. O clique leva a janela a ela.
    private func notify(_ entry: OrbitsModel.Entry) {
        guard let center else { return }
        let id = entry.id
        let orbits = orbits
        let notifier = CompanyNotifier(
            model: entry.company, orbit: id, orbitName: { orbits.hasSeveral ? orbits.orbit(id)?.name : nil }
        ) { destination in
            orbits.select(id)
            AppRouter.shared.open(destination, in: id)
        }
        notifiers[id] = notifier
        notifier.start(center: center)
    }

    /// A resposta vai à órbita da notificação. O app pode ter acabado de abrir por causa dela: espera
    /// a lista de órbitas chegar.
    private func respond(to id: String, action: NotificationAction, info: [String: String]) async {
        let orbit = CompanyNotifier.orbit(in: info)
        let deadline = ContinuousClock.now + .seconds(15)
        while notifiers[orbit] == nil, ContinuousClock.now < deadline {
            try? await Task.sleep(for: .milliseconds(50))
        }
        await notifiers[orbit]?.respond(to: id, action: action, info: info)
    }

    var snapshotHost: SnapshotRunner.Host {
        let orbits = orbits
        return SnapshotRunner.Host(
            // Todas: os cartões e o seletor mostram as outras também.
            isConnected: { !orbits.orbits.isEmpty && orbits.entries.values.allSatisfy(\.company.isConnected) },
            watch: {
                let model = orbits.current.company
                let before = (orbits.currentID, orbits.orbits, model.snapshot, model.conversations)
                return {
                    orbits.currentID != before.0 || orbits.orbits != before.1
                        || model.snapshot != before.2 || model.conversations != before.3
                }
            },
            commandPanel: commandPanel
        )
    }
}

/// O painel da empresa dentro do `MenuBarExtra`: fecha quando a ação leva à janela.
private struct CompanyMenuBarContent: View {
    let orbits: OrbitsModel
    let plan: PlanUsageModel
    let loginItem: LoginItemModel
    let router: AppRouter
    let commandPanel: CommandPanelController
    @State private var dismisser = MenuBarDismisser.Holder()

    var body: some View {
        CompanyMenuBarPanel(
            orbits: orbits, plan: plan, loginItem: loginItem,
            shortcutUnavailable: commandPanel.model.shortcutUnavailable,
            open: { destination, orbit in
                dismisser.dismiss()
                if let orbit { orbits.select(orbit) }
                router.open(destination, in: orbit)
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
    func applicationDidFinishLaunching(_ notification: Notification) {
        // Fora do pacote .app (swift run) o processo nasce sem Dock nem foco.
        if Bundle.main.bundleIdentifier == nil {
            NSApp.setActivationPolicy(.regular)
            NSApp.activate(ignoringOtherApps: true)
        }
        // Aberto pelo login: só a barra de menus, sem janela. O evento de abertura só é o atual
        // aqui dentro.
        if LoginLaunch.isLoginLaunch() {
            AppRouter.shared.startHidden()
        } else if !LaunchOptions.current.startsClosed {
            AppRouter.shared.showAtLaunch()
        }
    }

    /// O app é residente: fechar a janela não encerra. Ele sai do Dock (`AppRouter`) e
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
