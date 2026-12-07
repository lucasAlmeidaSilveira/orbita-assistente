import Foundation
import Security
import OrbitaConnectors
import OrbitaCore
import OrbitaProviders

/// O que o Helper precisa para subir o `whatsapp-bridge`: onde estão o Node e o script,
/// e a chave que cifra a sessão.
public enum WhatsAppBoot {
    /// Conta no Keychain (serviço `dev.orbita.assistente`) com a chave da sessão.
    public static let sessionAccount = "whatsapp.session"
    /// Variável de ambiente que leva a chave ao bridge (CONTRACTS.md, seção 8).
    public static let sessionVariable = "ORBITA_SESSION_KEY"

    /// A chave de 32 bytes (base64) que cifra a sessão do WhatsApp. Nasce aqui na primeira vez
    /// e só existe no Keychain: o bridge a recebe por variável de ambiente e nunca a grava.
    public static func sessionKey(in store: any SecretStore) throws -> String {
        if let stored = try store.secret(for: sessionAccount), Data(base64Encoded: stored)?.count == 32 {
            return stored
        }
        var bytes = [UInt8](repeating: 0, count: 32)
        let status = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
        guard status == errSecSuccess else { throw KeychainError(status: status) }
        let key = Data(bytes).base64EncodedString()
        try store.setSecret(key, for: sessionAccount)
        return key
    }

    /// Onde o bridge mora dentro do pacote: `Contents/Resources/Sidecars/whatsapp-bridge`.
    public struct Installation: Sendable, Hashable {
        public let node: URL
        public let script: URL

        /// `nil` quando o pacote foi montado sem o bridge ou o Node não está mais no lugar.
        public static func find(in resources: URL, fileManager: FileManager = .default) -> Installation? {
            let sidecars = resources.appendingPathComponent("Sidecars", isDirectory: true)
            let script = sidecars.appendingPathComponent("whatsapp-bridge/dist/main.js")
            guard fileManager.fileExists(atPath: script.path) else { return nil }
            // O caminho do Node é gravado na montagem do app; os outros são onde ele costuma estar.
            let recorded = (try? String(contentsOf: sidecars.appendingPathComponent("node-path"), encoding: .utf8))?
                .trimmingCharacters(in: .whitespacesAndNewlines)
            let candidates = [recorded, "/opt/homebrew/bin/node", "/usr/local/bin/node"].compactMap { $0 }
            guard let node = candidates.first(where: { !$0.isEmpty && fileManager.isExecutableFile(atPath: $0) }) else {
                return nil
            }
            return Installation(node: URL(fileURLWithPath: node), script: script)
        }
    }

    /// A fonte WhatsApp pronta para o runtime: processo supervisionado, sessão cifrada.
    public static func source(
        _ installation: Installation, secrets: any SecretStore,
        sessionDirectory: URL = WhatsAppSource.defaultSessionDirectory,
        audio: AudioInbox? = AudioInbox(transcriber: LocalTranscriber()),
        photos: ImageInbox? = ImageInbox()
    ) -> WhatsAppSource {
        let launcher = SidecarProcess.launcher(
            executable: installation.node,
            arguments: [installation.script.path],
            // Lida a cada subida: se o Keychain recusar, o bridge não sobe sem chave.
            environment: { [sessionVariable: try sessionKey(in: secrets)] },
            workingDirectory: installation.script.deletingLastPathComponent().deletingLastPathComponent()
        )
        return WhatsAppSource(
            supervisor: SidecarSupervisor(launcher: launcher), sessionDirectory: sessionDirectory, audio: audio, photos: photos
        )
    }
}
