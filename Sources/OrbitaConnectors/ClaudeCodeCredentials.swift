import Foundation
import OrbitaCore

// Leitura do login do Claude Code (fase 7). Veio do Orbita antigo (`../orbita`, commit 88f558e,
// licença MIT em `LICENSES/orbita-MIT.txt`): `ClaudeCodeCredentialProvider` e `ClaudeCredential`.
//
// Só leitura: nada aqui grava no Keychain, renova o token ou escreve em disco. Renovar o token
// desconectaria o Claude Code. Um teste lê este arquivo e falha se aparecer um desses caminhos.

/// A parte do login salvo que a leitura do uso precisa. Fica em memória só durante um pedido:
/// nunca vai para disco, log ou XPC.
public struct ClaudeCodeCredential: Sendable {
    public let accessToken: String
    public let expiresAt: Date?
    /// O plano da assinatura ("max", "pro").
    public let plan: String?

    public init(accessToken: String, expiresAt: Date?, plan: String?) {
        self.accessToken = accessToken
        self.expiresAt = expiresAt
        self.plan = plan
    }

    public func isExpired(at now: Date) -> Bool {
        expiresAt.map { $0 <= now } ?? false
    }
}

extension ClaudeCodeCredential: CustomStringConvertible, CustomDebugStringConvertible, CustomReflectable {
    // O token fica fora de log, de interpolação e do `dump`.
    public var description: String { "ClaudeCodeCredential(<oculto>)" }
    public var debugDescription: String { description }
    public var customMirror: Mirror { Mirror(self, children: [], displayStyle: .struct) }
}

extension ClaudeCodeCredential {
    /// Lê o JSON que o Claude Code guarda. Ele traz outros segredos (o token de renovação, os
    /// tokens dos servidores MCP); só estes três campos são lidos.
    public init(claudeCodePayload data: Data) throws(PlanUsageError) {
        struct Payload: Decodable {
            struct OAuth: Decodable {
                let accessToken: String
                let expiresAt: Double?
                let subscriptionType: String?
            }
            let claudeAiOauth: OAuth?
        }

        let payload: Payload
        do {
            payload = try JSONDecoder().decode(Payload.self, from: data)
        } catch {
            throw .credentialsUnreadable
        }
        guard let oauth = payload.claudeAiOauth, !oauth.accessToken.isEmpty else {
            throw .credentialsNotFound
        }
        self.init(
            accessToken: oauth.accessToken,
            expiresAt: oauth.expiresAt.map { Date(timeIntervalSince1970: $0 / 1000) },
            plan: oauth.subscriptionType
        )
    }
}

/// Quem entrega o login salvo. Os testes trocam por um de mentira.
public protocol ClaudeCodeCredentialReading: Sendable {
    func read() async throws(PlanUsageError) -> ClaudeCodeCredential
}

/// O login que o Claude Code já salvou neste Mac, lido pelo `/usr/bin/security`: é a mesma
/// ferramenta com que o Claude Code grava o item, então a lista de acesso dele já a inclui e o
/// macOS não pergunta nada. Sem Keychain, o Claude Code usa um arquivo, que fica de reserva.
public struct ClaudeCodeCredentials: ClaudeCodeCredentialReading {
    private let service: String
    private let account: String
    private let fallbackFile: URL

    public init(
        service: String = "Claude Code-credentials",
        account: String = NSUserName(),
        fallbackFile: URL = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".claude/.credentials.json")
    ) {
        self.service = service
        self.account = account
        self.fallbackFile = fallbackFile
    }

    public func read() async throws(PlanUsageError) -> ClaudeCodeCredential {
        if let data = try await readKeychain() {
            return try ClaudeCodeCredential(claudeCodePayload: data)
        }
        if let data = try? Data(contentsOf: fallbackFile) {
            return try ClaudeCodeCredential(claudeCodePayload: data)
        }
        throw .credentialsNotFound
    }

    /// `nil` quando o item não existe.
    private func readKeychain() async throws(PlanUsageError) -> Data? {
        let (service, account) = (service, account)
        let result: Result<Data?, PlanUsageError> = await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .utility).async {
                continuation.resume(returning: Self.findPassword(service: service, account: account))
            }
        }
        return try result.get()
    }

    private static func findPassword(service: String, account: String) -> Result<Data?, PlanUsageError> {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/security")
        process.arguments = ["find-generic-password", "-s", service, "-a", account, "-w"]
        guard let result = run(process, timeout: PlanUsageTimeouts.credentials) else {
            return .failure(.credentialsUnreadable)
        }
        switch result.status {
        case 0: return .success(result.output)
        case 44: return .success(nil)   // errSecItemNotFound
        default: return .failure(.credentialsUnreadable)
        }
    }

    /// Roda o processo e devolve o código de saída e a saída padrão; `nil` se ele nem abriu.
    /// Passado o prazo, o processo recebe o pedido normal de encerrar (`terminate()`, o SIGTERM) e
    /// sai com o código do sinal: a leitura falha em vez de ficar presa.
    static func run(_ process: Process, timeout: TimeInterval) -> (status: Int32, output: Data)? {
        let output = Pipe()
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        do {
            try process.run()
        } catch {
            return nil
        }
        let deadline = DispatchWorkItem { if process.isRunning { process.terminate() } }
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + timeout, execute: deadline)
        // Esvazia o cano antes de esperar: o conteúdo pode passar do tamanho do buffer.
        let data = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        deadline.cancel()
        return (process.terminationStatus, data)
    }
}
