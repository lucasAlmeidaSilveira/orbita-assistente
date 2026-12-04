import Darwin
import Foundation
import os
import OrbitaConnectors
import OrbitaCore
import OrbitaProviders
import OrbitaRuntime
import OrbitaStore

/// Processo em segundo plano do Órbita. O launchd sobe no login e quando o app conecta no
/// serviço Mach; é o único que abre o banco, chama os provedores e toca no Keychain.
@main
enum OrbitaHelper {
    private static let log = Logger(subsystem: OrbitaXPC.appBundleID, category: "helper")

    static func main() async {
        do {
            let (server, anthropic) = try await boot()
            let termination = stopOnTerminate(anthropic)
            server.resume()
            log.info("Helper no ar")
            // Fica vivo sem acordar a CPU: tudo acontece por XPC e pelos agentes agendados.
            await withUnsafeContinuation { (_: UnsafeContinuation<Void, Never>) in }
            withExtendedLifetime((server, termination)) {}
        } catch {
            log.fault("Helper não subiu: \(error.localizedDescription, privacy: .public)")
            exit(EXIT_FAILURE)
        }
    }

    private static func boot() async throws -> (RuntimeXPCServer, AnthropicAccessProvider) {
        let database = try OrbitaDatabase(url: OrbitaDatabase.defaultURL)
        let secrets = KeychainStore()
        let keyring = ProviderKeyring(store: secrets)
        // As chamadas da Anthropic saem pela chave ou pelo Claude Code do Mac (fase 8); a escolha
        // fica em `settings` e o runtime a aplica ao subir.
        let claudeCode = ClaudeCodeConnection()
        let anthropic = AnthropicAccessProvider(
            apiKey: AnthropicProvider(apiKey: { try keyring.key(for: .anthropic) }),
            claudeCode: ClaudeCodeProvider(connection: claudeCode),
            connection: claudeCode
        )
        let runtime = RuntimeService(
            database: database, providers: [anthropic], keyring: keyring, whatsapp: whatsapp(secrets: secrets),
            planUsage: planUsage(), legacyPlan: { LegacyOrbitaPreferences.read() }
        )
        try await runtime.start(seed: seed())

        let listener = NSXPCListener(machServiceName: OrbitaXPC.machServiceName)
        return (RuntimeXPCServer(runtime: runtime, listener: listener, acceptsPeer: isTheApp), anthropic)
    }

    /// O SIGTERM do launchd (logout, `launchctl bootout`): antes de sair, os processos do `claude`
    /// que ainda rodam são encerrados pelo PID (SIGTERM e, 3 s depois, SIGKILL). Depois o Helper
    /// sai pelo mesmo sinal, como saía antes da fase 8.
    private static func stopOnTerminate(_ anthropic: AnthropicAccessProvider) -> any DispatchSourceSignal {
        signal(SIGTERM, SIG_IGN)
        let source = DispatchSource.makeSignalSource(signal: SIGTERM, queue: DispatchQueue(label: "helper.terminate"))
        source.setEventHandler {
            Task.detached {
                log.info("SIGTERM: encerrando os processos do Claude Code")
                await anthropic.shutdown()
                signal(SIGTERM, SIG_DFL)
                raise(SIGTERM)
            }
        }
        source.resume()
        return source
    }

    /// O conector do WhatsApp, se o pacote foi montado com o bridge. Sem ele o resto do app funciona
    /// e a tela do Proxima avisa que o conector não está instalado.
    private static func whatsapp(secrets: any SecretStore) -> WhatsAppSource? {
        guard let resources = Bundle.main.resourceURL,
              let installation = WhatsAppBoot.Installation.find(in: resources) else {
            log.info("Bridge do WhatsApp ausente do pacote ou Node não encontrado")
            return nil
        }
        return WhatsAppBoot.source(installation, secrets: secrets)
    }

    /// Os limites do plano do Claude Code (fase 7): o login salvo é lido só na hora de cada leitura,
    /// e nada é lido enquanto a fonte está desligada.
    private static func planUsage() -> PlanUsageClient {
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "dev"
        return PlanUsageClient(
            credentials: ClaudeCodeCredentials(),
            configuration: .init(userAgent: PlanUsageClient.userAgent(version: version)),
            send: PlanUsageClient.ephemeralSend()
        )
    }

    /// Planetas de exemplo, gravados só na primeira execução.
    private static func seed() -> SeedData? {
        guard let resources = Bundle.main.resourceURL else { return nil }
        do {
            return try SeedData.load(from: resources)
        } catch {
            log.error("Dados de exemplo ilegíveis: \(error.localizedDescription, privacy: .public)")
            return nil
        }
    }

    /// Só aceita conexão do executável do app que mora no mesmo pacote que este Helper.
    /// Com assinatura ad-hoc não há identidade de equipe para exigir; o caminho do executável é o que dá.
    private static let isTheApp: RuntimeXPCServer.PeerCheck = { connection in
        let expected = Bundle.main.bundleURL
            .appendingPathComponent("Contents/MacOS/Orbita").resolvingSymlinksInPath().path
        var buffer = [UInt8](repeating: 0, count: Int(MAXPATHLEN) * 4)
        let length = proc_pidpath(connection.processIdentifier, &buffer, UInt32(buffer.count))
        guard length > 0 else { return false }
        let peer = URL(fileURLWithPath: String(decoding: buffer.prefix(Int(length)), as: UTF8.self))
            .resolvingSymlinksInPath().path
        if peer != expected {
            log.error("Conexão recusada de \(peer, privacy: .public)")
        }
        return peer == expected
    }
}
