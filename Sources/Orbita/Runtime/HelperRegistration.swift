import Foundation
import OrbitaCore
import ServiceManagement

/// Registro do Helper como LaunchAgent do usuário. O plist mora dentro do app,
/// em `Contents/Library/LaunchAgents`, e o launchd sobe o Helper quando o app conecta.
enum HelperRegistration {
    /// Garante o registro. Devolve uma mensagem para a tela quando não dá para registrar.
    @MainActor
    static func ensureRegistered() async -> String? {
        guard Bundle.main.bundleIdentifier == OrbitaXPC.appBundleID else {
            return "O Helper só é registrado pelo app empacotado. Rode Scripts/build-app.sh e abra build/Orbita.app."
        }
        let service = SMAppService.agent(plistName: OrbitaXPC.launchAgentPlistName)
        let bundled = fingerprint()
        switch service.status {
        case .enabled:
            // O launchd guarda o plist e a assinatura do Helper do momento do registro. Se o pacote
            // mudou (versão nova do app, ou só remontado: a assinatura ad-hoc muda a cada montagem),
            // o macOS recusa o Helper ("Launch Constraint Violation", saída 78) até registrar de novo.
            guard UserDefaults.standard.data(forKey: registeredPlistKey) != bundled else { return nil }
            return await reregister(service, plist: bundled)
        case .requiresApproval:
            return "Permita o Órbita em Ajustes do Sistema › Geral › Itens de Início."
        case .notRegistered, .notFound:
            return register(service, plist: bundled)
        @unknown default:
            return nil
        }
    }

    /// O Helper está registrado e mesmo assim não respondeu: registra de novo. Depois de remontar
    /// o app com o Helper antigo ainda de pé, o registro novo às vezes nasce preso à assinatura
    /// velha e o launchd segue recusando (saída 78); com o Helper parado, registrar de novo resolve.
    @MainActor
    static func repair() async {
        guard Bundle.main.bundleIdentifier == OrbitaXPC.appBundleID else { return }
        let service = SMAppService.agent(plistName: OrbitaXPC.launchAgentPlistName)
        guard service.status == .enabled else { return }
        _ = await reregister(service, plist: fingerprint())
    }

    /// Tira o registro, espera ele sair de verdade e registra de novo.
    @MainActor
    private static func reregister(_ service: SMAppService, plist: Data?) async -> String? {
        try? await service.unregister()
        for _ in 0..<40 where service.status == .enabled {
            try? await Task.sleep(for: .milliseconds(50))
        }
        return register(service, plist: plist)
    }

    private static let registeredPlistKey = "helperPlistRegistrado"

    /// O que identifica o Helper registrado: o plist do pacote mais o tamanho e a data do
    /// executável (barato de ler a cada abertura; muda sempre que o app é remontado).
    private static func fingerprint() -> Data? {
        let bundle = Bundle.main.bundleURL
        let plist = bundle
            .appendingPathComponent("Contents/Library/LaunchAgents", isDirectory: true)
            .appendingPathComponent(OrbitaXPC.launchAgentPlistName)
        guard var data = try? Data(contentsOf: plist) else { return nil }
        let helper = bundle.appendingPathComponent("Contents/MacOS/OrbitaHelper")
        if let attributes = try? FileManager.default.attributesOfItem(atPath: helper.path) {
            let size = (attributes[.size] as? NSNumber)?.int64Value ?? 0
            let modified = (attributes[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0
            data.append(Data("\n\(size)-\(Int64(modified))".utf8))
        }
        return data
    }

    private static func register(_ service: SMAppService, plist: Data?) -> String? {
        do {
            try service.register()
            UserDefaults.standard.set(plist, forKey: registeredPlistKey)
            return nil
        } catch {
            return "Não consegui registrar o Helper: \(error.localizedDescription)"
        }
    }
}

/// Um registro por vez: as órbitas conectam ao mesmo tempo, e dois registros juntos se atropelariam.
@MainActor
final class HelperRegistrationGate {
    private var running: Task<String?, Never>?

    func ensure() async -> String? {
        if let running { return await running.value }
        let task = Task { await HelperRegistration.ensureRegistered() }
        running = task
        defer { running = nil }
        return await task.value
    }
}
