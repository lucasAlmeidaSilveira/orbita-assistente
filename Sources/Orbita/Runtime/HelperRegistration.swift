import Foundation
import OrbitaCore
import ServiceManagement

/// Registro do Helper como LaunchAgent do usuário. O plist mora dentro do app,
/// em `Contents/Library/LaunchAgents`, e o launchd sobe o Helper quando o app conecta.
enum HelperRegistration {
    /// Garante o registro. Devolve uma mensagem para a tela quando não dá para registrar.
    @MainActor
    static func ensureRegistered() -> String? {
        guard Bundle.main.bundleIdentifier == OrbitaXPC.appBundleID else {
            return "O Helper só é registrado pelo app empacotado. Rode Scripts/build-app.sh e abra build/Orbita.app."
        }
        let service = SMAppService.agent(plistName: OrbitaXPC.launchAgentPlistName)
        switch service.status {
        case .enabled:
            return nil
        case .requiresApproval:
            return "Permita o Órbita em Ajustes do Sistema › Geral › Itens de Início."
        case .notRegistered, .notFound:
            do {
                try service.register()
                return nil
            } catch {
                return "Não consegui registrar o Helper: \(error.localizedDescription)"
            }
        @unknown default:
            return nil
        }
    }
}
