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
            CompanyShell(
                model: company.model, plan: company.plan, router: router, route: options.route,
                conversation: options.conversation, review: options.review, script: options.lume, showsPalette: options.showsPalette
            )
            .environment(\.orbitaMotionDisabled, options.still)
            .task { await SnapshotRunner.run(options, host: company.snapshotHost, router: router) }
        }
        .windowStyle(.hiddenTitleBar)
        .defaultSize(width: Tokens.Size.windowDefault.width, height: Tokens.Size.windowDefault.height)
        .windowResizability(.contentMinSize)
        .commands {
            // Uma janela só: sem "Nova janela".
            CommandGroup(replacing: .newItem) {}
        }

        MenuBarExtra {
            CompanyMenuBarContent(
                model: company.model, plan: company.plan, loginItem: company.loginItem, router: router,
                commandPanel: company.commandPanel
            )
        } label: {
            CompanyMenuBarLabel(model: company.model, plan: company.plan)
        }
        .menuBarExtraStyle(.window)
    }
}

/// O que vive enquanto o app viver, com ou sem janela: o modelo da empresa, ligado ao Helper ou à
/// demonstração, os limites do plano, o painel ⌥Espaço e as notificações.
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
        if let sample = options.demo {
            let claudeCode = options.claudeCode.map { DemoCompany.claudeCode($0) } ?? DemoCompany.connected
            client = DemoCompanyClient(sample: sample, claudeCode: claudeCode, plan: options.plan.map { DemoCompany.plan($0) })
        } else {
            client = XPCCompanyClient()
        }
        let isDemo = options.demo != nil
        let repairRegistration: @MainActor () async -> Void = { await HelperRegistration.repair() }
        model = CompanyModel(
            client: client,
            registerHelper: { isDemo ? nil : await HelperRegistration.ensureRegistered() },
            repairHelper: isDemo ? nil : repairRegistration,
            // A demonstração não guarda a ordem da equipe: cada abertura começa na de criação.
            orderDefaults: isDemo ? nil : .standard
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
        let commands = CommandPaletteModel(company: model) { AppRouter.shared.open($0) }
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
            shortcutUnavailable: commandPanel.model.shortcutUnavailable,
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
