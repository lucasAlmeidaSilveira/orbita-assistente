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
    private let options = LaunchOptions.current

    init() {
        FontRegistry.registerBundledFonts()
        let options = LaunchOptions.current
        let client: any RuntimeClient = options.demo
            ? DemoRuntimeClient(sample: options.mode == .fluxo ? .flow : options.crowded ? .crowded : .design)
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
    }

    var body: some Scene {
        Window("Órbita", id: "main") {
            AppShell(model: model, flow: flow, providers: providers, route: options.route, detail: options.detail, lumeScript: options.lume)
                .environment(\.orbitaMotionDisabled, options.still)
                .task {
                    model.start()
                    await SnapshotRunner.run(options, model: model, flow: flow)
                }
        }
        .windowStyle(.hiddenTitleBar)
        .defaultSize(width: Tokens.Size.windowDefault.width, height: Tokens.Size.windowDefault.height)
        .windowResizability(.contentMinSize)
        .commands {
            // Uma janela só: sem "Nova janela".
            CommandGroup(replacing: .newItem) {}
        }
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

    /// Sem item na barra de menus nesta fase: fechar a janela encerra o app. O Helper continua no ar.
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        true
    }
}
