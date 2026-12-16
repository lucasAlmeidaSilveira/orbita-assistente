import Foundation
import Testing
import OrbitaCore
@testable import OrbitaConnectors

// Testes do conector do Claude Code. Os de cliente, login e decodificação vieram do
// Orbita antigo (`../orbita`, commit 88f558e); as fixtures são uma resposta real de dezembro de 2026.

enum PlanFixtures {
    /// Cópia aparada de uma resposta real (dezembro de 2026), com os valores.
    static let currentResponse = Data("""
    {
      "five_hour": {"utilization": 9.0, "resets_at": "2026-12-01T23:00:00.489797+00:00", "limit_dollars": null},
      "seven_day": {"utilization": 25.0, "resets_at": "2026-12-07T04:00:00.489816+00:00"},
      "seven_day_opus": null,
      "seven_day_sonnet": null,
      "extra_usage": {"is_enabled": false, "monthly_limit": 4000},
      "limits": [
        {"kind": "session", "group": "session", "percent": 9, "severity": "normal",
         "resets_at": "2026-12-01T23:00:00.489797+00:00", "scope": null, "is_active": false},
        {"kind": "weekly_all", "group": "weekly", "percent": 25, "severity": "normal",
         "resets_at": "2026-12-07T04:00:00.489816+00:00", "scope": null, "is_active": false},
        {"kind": "weekly_scoped", "group": "weekly", "percent": 46, "severity": "normal",
         "resets_at": "2026-12-07T04:00:00.489975+00:00",
         "scope": {"model": {"id": null, "display_name": "Fable"}, "surface": null}, "is_active": true}
      ]
    }
    """.utf8)

    /// A forma antiga, sem a lista `limits`.
    static let legacyResponse = Data("""
    {
      "five_hour": {"utilization": 12.5, "resets_at": "2026-12-01T23:00:00Z"},
      "seven_day": {"utilization": 40.0, "resets_at": "2026-12-07T04:00:00Z"},
      "seven_day_opus": {"utilization": 71.0, "resets_at": "2026-12-07T04:00:00Z"},
      "seven_day_sonnet": null
    }
    """.utf8)

    static func date(_ iso: String) -> Date { OrbitaJSON.parseDate(iso)! }
}

struct StubCredentials: ClaudeCodeCredentialReading {
    var result: Result<ClaudeCodeCredential, PlanUsageError>
    func read() async throws(PlanUsageError) -> ClaudeCodeCredential { try result.get() }
}

/// Responde todo pedido com a mesma resposta e guarda o que foi mandado.
final class StubSender: @unchecked Sendable {
    private let lock = NSLock()
    private var recorded: [URLRequest] = []
    private let status: Int
    private let headers: [String: String]
    private let body: Data
    private let failure: URLError?

    init(status: Int = 200, headers: [String: String] = [:], body: Data = Data(), failure: URLError? = nil) {
        self.status = status
        self.headers = headers
        self.body = body
        self.failure = failure
    }

    var requests: [URLRequest] { lock.withLock { recorded } }

    var send: PlanUsageClient.Send {
        { [self] request in
            lock.withLock { recorded.append(request) }
            if let failure { throw failure }
            return (body, HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: "HTTP/1.1", headerFields: headers)!)
        }
    }
}

@Suite("Conector do Claude Code: o pedido de uso")
struct PlanUsageClientTests {
    private let now = PlanFixtures.date("2026-12-01T18:00:00Z")

    private func credential(expiresIn seconds: TimeInterval = 3600) -> ClaudeCodeCredential {
        ClaudeCodeCredential(accessToken: "test-token", expiresAt: now.addingTimeInterval(seconds), plan: "max")
    }

    private func client(_ credentials: Result<ClaudeCodeCredential, PlanUsageError>, _ sender: StubSender) -> PlanUsageClient {
        let now = now
        return PlanUsageClient(
            credentials: StubCredentials(result: credentials), configuration: .init(userAgent: "Orbita/test (macOS)"),
            send: sender.send, now: { now }
        )
    }

    private func failure(of client: PlanUsageClient) async -> PlanUsageError? {
        do {
            _ = try await client.fetch()
            return nil
        } catch {
            return error
        }
    }

    @Test("O pedido é só de leitura e leva os cabeçalhos certos")
    func readOnlyRequest() async throws {
        let sender = StubSender(body: PlanFixtures.currentResponse)
        let usage = try await client(.success(credential()), sender).fetch()

        let request = try #require(sender.requests.first)
        #expect(sender.requests.count == 1)
        #expect(request.httpMethod == "GET")
        #expect(request.httpBody == nil)
        #expect(request.url?.absoluteString == "https://api.anthropic.com/api/oauth/usage")
        #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer test-token")
        #expect(request.value(forHTTPHeaderField: "anthropic-beta") == "oauth-2025-04-20")
        #expect(request.value(forHTTPHeaderField: "User-Agent") == "Orbita/test (macOS)")

        #expect(usage.limits.count == 3)
        #expect(usage.plan == "max")
        #expect(usage.fetchedAt == now)
    }

    @Test("Token vencido nunca sai do Mac")
    func expiredTokenStaysHome() async {
        let sender = StubSender(body: PlanFixtures.currentResponse)
        #expect(await failure(of: client(.success(credential(expiresIn: -1)), sender)) == .sessionExpired)
        #expect(sender.requests.isEmpty)
    }

    @Test("Sem login, o erro vem sem pedido")
    func missingLogin() async {
        let sender = StubSender()
        #expect(await failure(of: client(.failure(.credentialsNotFound), sender)) == .credentialsNotFound)
        #expect(sender.requests.isEmpty)
    }

    @Test("Cada código HTTP vira um erro", arguments: [
        (401, PlanUsageError.sessionExpired), (403, .unauthorized), (500, .server(status: 500)), (503, .server(status: 503)),
    ])
    func httpStatuses(status: Int, expected: PlanUsageError) async {
        #expect(await failure(of: client(.success(credential()), StubSender(status: status))) == expected)
    }

    @Test("429 traz o Retry-After")
    func rateLimited() async {
        let sender = StubSender(status: 429, headers: ["Retry-After": "120"])
        #expect(await failure(of: client(.success(credential()), sender)) == .rateLimited(retryAfter: 120))
    }

    @Test("Falha de rede vira network")
    func network() async {
        let sender = StubSender(failure: URLError(.notConnectedToInternet))
        #expect(await failure(of: client(.success(credential()), sender)) == .network)
    }

    @Test("Corpo que não é JSON vira resposta inesperada")
    func notJSON() async {
        #expect(await failure(of: client(.success(credential()), StubSender(body: Data("<html>".utf8)))) == .invalidResponse)
    }

    @Test("Critério de aceite: login ausente, vencido, sem permissão, rede fora e resposta desconhecida viram estado com texto")
    func everyFailureHasText() async {
        let cases: [(PlanUsageClient, PlanUsageError)] = [
            (client(.failure(.credentialsNotFound), StubSender()), .credentialsNotFound),
            (client(.success(credential(expiresIn: -60)), StubSender()), .sessionExpired),
            (client(.success(credential()), StubSender(status: 403)), .unauthorized),
            (client(.success(credential()), StubSender(failure: URLError(.networkConnectionLost))), .network),
            (client(.success(credential()), StubSender(body: Data(#"{"limits": 3}"#.utf8))), .invalidResponse),
        ]
        var titles: Set<String> = []
        for (client, expected) in cases {
            let error = await failure(of: client)
            #expect(error == expected)
            let state = PlanUsageState(isConnected: true, error: error)
            #expect(state.error?.title.isEmpty == false)
            #expect(state.error?.message.isEmpty == false)
            titles.insert(state.error?.title ?? "")
        }
        #expect(titles.count == cases.count, "cada falha tem um texto próprio")
    }

    @Test("O User-Agent é ASCII e não identifica ninguém")
    func userAgent() {
        #expect(PlanUsageClient.userAgent(version: "0.1.0") == "Orbita/0.1.0 (macOS)")
        #expect(PlanUsageClient.userAgent(version: "") == "Orbita/dev (macOS)")
        #expect(PlanUsageClient.userAgent(version: "ção 1") == "Orbita/dev (macOS)")
    }
}

@Suite("Conector do Claude Code: o login salvo")
struct ClaudeCodeCredentialTests {
    @Test("Lê só os três campos de que precisa")
    func readsOnlyWhatItNeeds() throws {
        let payload = Data("""
        {"claudeAiOauth": {"accessToken": "abc", "refreshToken": "never-read", "expiresAt": 1796151600000,
                           "subscriptionType": "max", "scopes": ["user:profile"]},
         "mcpOAuth": {"some-server": {"accessToken": "never-read"}}}
        """.utf8)
        let credential = try ClaudeCodeCredential(claudeCodePayload: payload)
        #expect(credential.accessToken == "abc")
        #expect(credential.plan == "max")
        #expect(credential.expiresAt == Date(timeIntervalSince1970: 1_796_151_600))
    }

    @Test("Sem login de assinatura, não encontrado")
    func noSubscriptionLogin() {
        #expect(throws: PlanUsageError.credentialsNotFound) {
            try ClaudeCodeCredential(claudeCodePayload: Data(#"{"mcpOAuth": {}}"#.utf8))
        }
    }

    @Test("Lixo é ilegível")
    func garbage() {
        #expect(throws: PlanUsageError.credentialsUnreadable) {
            try ClaudeCodeCredential(claudeCodePayload: Data("not json".utf8))
        }
    }

    @Test("O token nunca aparece na descrição nem no dump")
    func tokenNeverPrinted() {
        let credential = ClaudeCodeCredential(accessToken: "super-secret", expiresAt: nil, plan: nil)
        #expect(!"\(credential)".contains("super-secret"))
        #expect(!String(reflecting: credential).contains("super-secret"))
        var dumped = ""
        dump(credential, to: &dumped)
        #expect(!dumped.contains("super-secret"))
    }

    @Test("Sem item no Keychain nem arquivo, não encontrado")
    func missingEverywhere() async {
        let reader = ClaudeCodeCredentials(
            service: "orbita-teste-\(UUID().uuidString)", account: "ninguem",
            fallbackFile: URL(fileURLWithPath: "/nonexistent/\(UUID().uuidString).json")
        )
        await #expect(throws: PlanUsageError.credentialsNotFound) { try await reader.read() }
    }

    @Test("O security preso não prende a leitura: passado o prazo, ele é encerrado e a leitura falha")
    func securityDeadline() throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sleep")
        process.arguments = ["5"]
        let start = Date()
        let result = try #require(ClaudeCodeCredentials.run(process, timeout: 0.2))
        #expect(Date().timeIntervalSince(start) < 3)
        #expect(result.status == SIGTERM)
        #expect(result.output.isEmpty)
    }

    @Test("Dentro do prazo, a saída e o código chegam inteiros")
    func securityInTime() throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/echo")
        process.arguments = ["{}"]
        let result = try #require(ClaudeCodeCredentials.run(process, timeout: 5))
        #expect(result.status == 0)
        #expect(String(decoding: result.output, as: UTF8.self) == "{}\n")
    }

    @Test("Critério de aceite: o conector nunca grava no Keychain, renova o token, escreve em disco ou registra nada")
    func connectorIsReadOnly() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let keychainWrites = [
            "add-generic-password", "delete-generic-password", "add-internet-password",
            "SecItemAdd", "SecItemUpdate", "SecItemDelete", "SecKeychainAdd",
        ]
        let tokenRenewal = ["/oauth/token", "refreshToken", "refresh_token", "grant_type"]
        let diskAndLogs = [
            ".write(to", "createFile(", "forWritingTo", "createDirectory(", "UserDefaults",
            "print(", "NSLog(", "Logger(", "os_log(",
        ]
        let sources = try Self.swiftFiles(in: root.appendingPathComponent("Sources"))
        #expect(sources.count > 40)
        for file in sources {
            // Em todo o código: ninguém renova o token do Claude Code, e o item do login dele só aparece
            // na leitura. O Helper grava no Keychain as chaves de API, o login dos conectores e a sessão
            // do WhatsApp, nunca ele. Renovar, só o login dos conectores (MCP), que é outro, e só no
            // arquivo dele.
            if file.path != Self.connectorLogin {
                for word in tokenRenewal {
                    #expect(!Self.renews(file, word), "\(file.path) contém \(word)")
                }
            }
            if file.text.contains("Claude Code-credentials") {
                #expect(file.path == "OrbitaConnectors/ClaudeCodeCredentials.swift", "\(file.path) cita o item do login do Claude Code")
            }
            // No módulo dos conectores, arquivo nenhum grava no Keychain.
            if file.path.hasPrefix("OrbitaConnectors/") {
                for word in keychainWrites {
                    #expect(!file.text.contains(word), "\(file.path) contém \(word)")
                }
            }
        }
        // Quem faz e usa o login dos conectores nem conhece o do Claude Code, e não escreve nada em
        // disco nem em log.
        for name in [Self.connectorLogin, "OrbitaConnectors/LoginCallback.swift", "OrbitaConnectors/McpClient.swift", "OrbitaConnectors/McpTools.swift"] {
            let file = try #require(sources.first { $0.path == name })
            for word in diskAndLogs + ["ClaudeCode", "Claude Code", "ANTHROPIC", "anthropic"] {
                #expect(!file.text.contains(word), "\(name) contém \(word)")
            }
        }
        let uses = try #require(sources.first { $0.path == Self.connectorUse }).text
        #expect(!uses.contains("ClaudeCode") && !uses.contains("Claude Code"))
        // A leitura do login, o pedido e a resposta: nada em disco nem em log.
        for name in ["ClaudeCodeCredentials.swift", "PlanUsageClient.swift", "PlanUsageResponse.swift"] {
            let file = try #require(sources.first { $0.path == "OrbitaConnectors/\(name)" })
            for word in diskAndLogs {
                #expect(!file.text.contains(word), "\(name) contém \(word)")
            }
        }
        // O único comando do Keychain é o de leitura.
        let reader = try #require(sources.first { $0.path == "OrbitaConnectors/ClaudeCodeCredentials.swift" }).text
        #expect(reader.contains(#"["find-generic-password", "-s", service, "-a", account, "-w"]"#))
        #expect(reader.components(separatedBy: "process.arguments").count == 2)
    }

    private static let connectorLogin = "OrbitaConnectors/ConnectorLogin.swift"
    private static let connectorUse = "OrbitaRuntime/Company/Company+Connectors.swift"

    /// O arquivo fala em renovar um token. No uso dos conectores, o único sinal aceito é o do token de
    /// renovação do login deles, para tirá-lo do que o servidor devolve.
    private static func renews(_ file: (path: String, text: String), _ word: String) -> Bool {
        let text = file.path == connectorUse ? file.text.replacingOccurrences(of: "credential.refreshToken", with: "") : file.text
        return text.contains(word)
    }

    /// Os `.swift` de uma pasta e das de dentro, com o caminho a partir dela.
    private static func swiftFiles(in folder: URL) throws -> [(path: String, text: String)] {
        let depth = folder.standardizedFileURL.pathComponents.count
        let items = try #require(FileManager.default.enumerator(at: folder, includingPropertiesForKeys: nil))
        return try items.compactMap { $0 as? URL }.filter { $0.pathExtension == "swift" }.map { url in
            let path = url.standardizedFileURL.pathComponents.dropFirst(depth).joined(separator: "/")
            return (path: path, text: try String(contentsOf: url, encoding: .utf8))
        }
    }
}

@Suite("Conector do Claude Code: o pedido não segue redirecionamento")
struct PlanUsageRedirectTests {
    @Test("A sessão recusa o redirecionamento: a resposta 3xx volta como está e o token não vai a outro endereço")
    func refusesRedirects() async throws {
        let delegate = RefusesRedirects()
        // A URLSession só consulta o delegado se ele responde ao seletor do redirecionamento.
        #expect(delegate.responds(to: #selector(URLSessionTaskDelegate.urlSession(_:task:willPerformHTTPRedirection:newRequest:completionHandler:))))
        let usage = try #require(URL(string: "https://api.anthropic.com/api/oauth/usage"))
        let elsewhere = try #require(URL(string: "https://example.com/usage"))
        let response = try #require(HTTPURLResponse(url: usage, statusCode: 302, httpVersion: nil, headerFields: ["Location": elsewhere.absoluteString]))
        let session = URLSession(configuration: .ephemeral)
        defer { session.invalidateAndCancel() }
        // A tarefa nunca começa: nada sai do Mac.
        let next = await delegate.urlSession(
            session, task: session.dataTask(with: usage), willPerformHTTPRedirection: response, newRequest: URLRequest(url: elsewhere)
        )
        #expect(next == nil)
    }
}

@Suite("Conector do Claude Code: a resposta")
struct PlanUsageDecodingTests {
    private let fetchedAt = PlanFixtures.date("2026-12-01T18:18:34Z")

    private func usage(_ data: Data) throws -> PlanUsage {
        PlanUsage(response: try PlanUsageResponse.decode(data), plan: "max", fetchedAt: fetchedAt)
    }

    @Test("A forma atual dá os três limites")
    func currentShape() throws {
        let usage = try usage(PlanFixtures.currentResponse)
        #expect(usage.limits.map(\.kind) == [.session, .weekly, .weeklyModel("Fable")])
        #expect(usage.limits.map(\.usedPercent) == [9, 25, 46])
        #expect(usage.plan == "max")
        let session = try #require(usage.limit(.session)?.resetsAt)
        #expect(abs(session.timeIntervalSince(PlanFixtures.date("2026-12-01T23:00:00Z"))) < 1)
        let fable = try #require(usage.limit(.weeklyModel("Fable"))?.resetsAt)
        #expect(abs(fable.timeIntervalSince(PlanFixtures.date("2026-12-07T04:00:00Z"))) < 1)
    }

    @Test("Sem a lista, vale a forma antiga")
    func legacyShape() throws {
        let usage = try usage(PlanFixtures.legacyResponse)
        #expect(usage.limits.map(\.kind) == [.session, .weekly, .weeklyModel("Opus")])
        #expect(usage.limits.map(\.usedPercent) == [12.5, 40, 71])
    }

    @Test("Item estragado é pulado e tipo desconhecido continua")
    func malformedAndUnknown() throws {
        let data = Data("""
        {"limits": [
          "garbage",
          {"percent": 50},
          {"kind": "monthly_team", "percent": 33, "resets_at": null},
          {"kind": "session", "percent": 5, "resets_at": null}
        ]}
        """.utf8)
        let usage = try usage(data)
        #expect(usage.limits.map(\.kind) == [.session, .other("monthly_team")])
        #expect(usage.limit(.session)?.resetsAt == nil)
    }

    @Test("Limite repetido ganha id próprio")
    func duplicates() throws {
        let data = Data("""
        {"limits": [
          {"kind": "weekly_scoped", "percent": 10, "scope": {"model": {"display_name": "Fable"}}},
          {"kind": "weekly_scoped", "percent": 20, "scope": {"model": {"display_name": "Fable"}}}
        ]}
        """.utf8)
        #expect(Set(try usage(data).limits.map(\.id)).count == 2)
    }

    @Test("Conta vazia não tem limites")
    func empty() throws {
        #expect(try usage(Data("{}".utf8)).limits.isEmpty)
    }

    @Test("Formatos de data", arguments: [
        "2026-12-01T23:00:00.489797+00:00", "2026-12-01T23:00:00.489Z", "2026-12-01T23:00:00Z", "2026-12-01T20:00:00-03:00",
    ])
    func timestamps(_ string: String) throws {
        let date = try #require(ISO8601Timestamp.parse(string))
        #expect(abs(date.timeIntervalSince(PlanFixtures.date("2026-12-01T23:00:00Z"))) < 1)
    }

    @Test("O que não é data não vira data")
    func notATimestamp() {
        #expect(ISO8601Timestamp.parse("soon") == nil)
    }
}
