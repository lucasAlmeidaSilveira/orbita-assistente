import Darwin
import Foundation
import os
import OrbitaConnectors
import OrbitaCore
import OrbitaProviders
import OrbitaRuntime
import OrbitaStore

/// Processo em segundo plano do Órbita. O launchd sobe no login e quando o app conecta no
/// serviço Mach; é o único que abre o banco, roda o `claude` e toca no Keychain (pela chave que
/// cifra a sessão do WhatsApp, pelas chaves das APIs e pelos logins dos conectores). Aqui moram as órbitas
/// (`docs/ARCHITECTURE.md`), cada uma com a equipe, as conversas e os turnos dela.
@main
enum OrbitaHelper {
    private static let log = Logger(subsystem: OrbitaXPC.appBundleID, category: "helper")

    static func main() async {
        do {
            let (server, provider) = try await boot()
            let termination = stopOnTerminate(provider)
            server.resume()
            log.info("Helper no ar")
            // Fica vivo sem acordar a CPU: tudo acontece por XPC e pelos turnos da equipe.
            await withUnsafeContinuation { (_: UnsafeContinuation<Void, Never>) in }
            withExtendedLifetime((server, termination)) {}
        } catch {
            log.fault("Helper não subiu: \(error.localizedDescription, privacy: .public)")
            exit(EXIT_FAILURE)
        }
    }

    private static func boot() async throws -> (RuntimeXPCServer, ClaudeCodeProvider) {
        // Tudo sai pelo Claude Code deste Mac, com o login do plano: não há chave de API.
        let claudeCode = ClaudeCodeConnection()
        // O notebook do Kaggle responde no lugar do Claude quando o usuário escolhe. O token dele sai do
        // Keychain aqui no Helper, e de mais lugar nenhum.
        let kaggle = KaggleConnection(secrets: KeychainStore())
        let provider = ClaudeCodeProvider(connection: claudeCode, kaggle: kaggle)
        let mcp = McpHTTPClient()
        let apis = ApiHTTPClient()
        let databases = databases()
        let planUsage = planUsage()
        // Uma empresa por órbita, cada uma com o banco, as skills e as chaves dela.
        let hub = OrbitHub(
            origin: try OrbitaDatabase(url: OrbitaDatabase.defaultURL), folder: OrbitHub.defaultFolder,
            whatsapp: whatsapp(secrets: KeychainStore()), secrets: KeychainStore()
        ) { seat in
            var skills = SkillsCLI.system
            if let folder = seat.skillsFolder { skills.folder = folder }
            return Company(
                database: seat.database, provider: provider, claudeCode: claudeCode, kaggle: kaggle, planUsage: planUsage,
                whatsapp: seat.whatsapp, skills: skills, databases: databases, secrets: seat.secrets, apis: apis,
                mcp: mcp, connectorAuthorizer: ConnectorOAuth(mcp: mcp), share: seat.share
            )
        }
        try await hub.start()

        let listener = NSXPCListener(machServiceName: OrbitaXPC.machServiceName)
        return (RuntimeXPCServer(port: hub, listener: listener, acceptsPeer: isTheApp), provider)
    }

    /// O SIGTERM do launchd (logout, `launchctl bootout`): antes de sair, os processos do `claude`
    /// que ainda rodam são encerrados pelo PID (SIGTERM e, 3 s depois, SIGKILL). Depois o Helper
    /// sai pelo mesmo sinal.
    private static func stopOnTerminate(_ provider: ClaudeCodeProvider) -> any DispatchSourceSignal {
        signal(SIGTERM, SIG_IGN)
        let source = DispatchSource.makeSignalSource(signal: SIGTERM, queue: DispatchQueue(label: "helper.terminate"))
        source.setEventHandler {
            Task.detached {
                log.info("SIGTERM: encerrando os processos do Claude Code")
                await provider.shutdown()
                signal(SIGTERM, SIG_DFL)
                raise(SIGTERM)
            }
        }
        source.resume()
        return source
    }

    /// O conector do WhatsApp (somente leitura), se o pacote foi montado com o bridge. Sem ele o
    /// resto do app funciona, e os Ajustes dizem que o conector não está instalado.
    private static func whatsapp(secrets: any SecretStore) -> WhatsAppSource? {
        guard let resources = Bundle.main.resourceURL,
              let installation = WhatsAppBoot.Installation.find(in: resources) else {
            log.info("Bridge do WhatsApp ausente do pacote ou Node não encontrado")
            return nil
        }
        return WhatsAppBoot.source(installation, secrets: secrets)
    }

    /// O conector de banco de dados (somente leitura), se o pacote foi montado com ele. Sem ele, a
    /// consulta de um agente volta com o aviso de que o conector não está instalado.
    private static func databases() -> NodeDatabaseRunner? {
        guard let resources = Bundle.main.resourceURL,
              let installation = NodeDatabaseRunner.Installation.find(in: resources) else {
            log.info("Conector de banco de dados ausente do pacote ou Node não encontrado")
            return nil
        }
        return NodeDatabaseRunner(installation)
    }

    /// Os limites do plano do Claude Code: o login salvo é lido só na hora de cada leitura,
    /// e nada é lido enquanto a fonte está desligada.
    private static func planUsage() -> PlanUsageClient {
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "dev"
        return PlanUsageClient(
            credentials: ClaudeCodeCredentials(),
            configuration: .init(userAgent: PlanUsageClient.userAgent(version: version)),
            send: PlanUsageClient.ephemeralSend()
        )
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
