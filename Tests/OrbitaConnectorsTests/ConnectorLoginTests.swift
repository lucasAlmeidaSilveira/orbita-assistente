import Foundation
import Testing
import OrbitaCore
@testable import OrbitaConnectors

/// Um servidor MCP que pede login, para o começo da descoberta.
private struct LockedServer: McpCalling {
    var challenge = McpChallenge()
    func open(_ server: McpServer) async throws -> any McpSession {
        throw McpProblem("o conector pede login.", kind: .needsLogin(challenge))
    }
}

/// O servidor de autorização de mentira: responde por endereço e guarda o que recebeu.
private final class FakeAuthorization: @unchecked Sendable {
    private let lock = NSLock()
    private var recorded: [URLRequest] = []
    private var pages: [String: (Int, String)]

    init(_ pages: [String: (Int, String)]) { self.pages = pages }

    var requests: [URLRequest] { lock.withLock { recorded } }
    func body(of address: String) -> String {
        requests.last { $0.url?.absoluteString == address }?.httpBody.map { String(decoding: $0, as: UTF8.self) } ?? ""
    }

    var send: ApiHTTPClient.Send {
        { request in
            self.lock.withLock {
                self.recorded.append(request)
                let (status, body) = self.pages[request.url?.absoluteString ?? ""] ?? (404, "")
                return ApiResponse(status: status, body: Data(body.utf8))
            }
        }
    }
}

@Suite("Conectores: o login")
struct ConnectorLoginTests {
    private static let server = URL(string: "https://mcp.exemplo.com/mcp?project_ref=abc&read_only=true")!
    private static let resourcePage = "https://mcp.exemplo.com/.well-known/oauth-protected-resource/mcp"
    private static let issuerPage = "https://conta.exemplo.com/.well-known/oauth-authorization-server"
    private static let token = "https://conta.exemplo.com/token"
    private static let register = "https://conta.exemplo.com/register"
    private static let now = Date(timeIntervalSince1970: 1_796_212_800)

    private static func metadata(
        issuer: String = "https://conta.exemplo.com", pkce: String = #"["S256"]"#, authorize: String = "https://conta.exemplo.com/authorize?x=1",
        extra: String = ""
    ) -> String {
        #"{"issuer":"\#(issuer)","authorization_endpoint":"\#(authorize)","token_endpoint":"\#(token)","registration_endpoint":"\#(register)","#
            + #""token_endpoint_auth_methods_supported":["none"],"code_challenge_methods_supported":\#(pkce)\#(extra)}"#
    }

    private static func pages(
        resource: String = "https://mcp.exemplo.com/mcp", metadata: String = metadata(), tokenReply: (Int, String)? = nil
    ) -> [String: (Int, String)] {
        [
            resourcePage: (200, #"{"resource":"\#(resource)","authorization_servers":["https://conta.exemplo.com"],"scopes_supported":["db"]}"#),
            issuerPage: (200, metadata),
            register: (201, #"{"client_id":"cliente 1"}"#),
            token: tokenReply ?? (201, #"{"access_token":"acesso","token_type":"bearer","expires_in":3600,"refresh_token":"renova"}"#),
        ]
    }

    private static func oauth(_ fake: FakeAuthorization, challenge: McpChallenge = McpChallenge()) -> ConnectorOAuth {
        ConnectorOAuth(mcp: LockedServer(challenge: challenge), send: fake.send, now: { now })
    }

    private static func query(of url: URL) -> [String: String] {
        Dictionary(URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.map { ($0.name, $0.value ?? "") } ?? []) { first, _ in first }
    }

    @Test("O login inteiro: acha o servidor, cadastra o Órbita, abre a página com PKCE e troca o código que volta neste Mac")
    func wholeLogin() async throws {
        let fake = FakeAuthorization(Self.pages())
        let pending = try await Self.oauth(fake).begin(Self.server)
        let query = Self.query(of: pending.url)
        #expect(pending.url.absoluteString.hasPrefix("https://conta.exemplo.com/authorize?x=1&"))
        #expect(query["client_id"] == "cliente 1" && query["response_type"] == "code" && query["code_challenge_method"] == "S256")
        #expect(query["resource"] == "https://mcp.exemplo.com/mcp" && query["scope"] == "db")
        let redirect = try #require(query["redirect_uri"])
        #expect(redirect.wholeMatch(of: /http:\/\/localhost:\d+\/callback/) != nil)
        #expect(fake.body(of: Self.register).contains(#""application_type":"native""#))

        async let finished = pending.finish()
        let state = try #require(query["state"])
        // Uma volta que não é deste login, ou outra página, não encerra a espera.
        for path in ["?code=falso&state=outro", "/../admin"] {
            _ = try? await URLSession.shared.data(from: try #require(URL(string: redirect + path)))
        }
        try await Self.comeBack(to: redirect, "code=c%2Bd&state=\(state)")
        let credential = try await finished
        #expect(credential.accessToken == "acesso" && credential.refreshToken == "renova")
        #expect(credential.expiresAt == Self.now.addingTimeInterval(3_600) && credential.resource == "https://mcp.exemplo.com/mcp")

        let sent = URLComponents(string: "?" + fake.body(of: Self.token))?.queryItems ?? []
        let fields = Dictionary(sent.map { ($0.name, $0.value ?? "") }) { first, _ in first }
        #expect(fields["grant_type"] == "authorization_code" && fields["code"] == "c+d" && fields["redirect_uri"] == redirect)
        #expect(fields["client_id"] == "cliente 1" && fields["resource"] == "https://mcp.exemplo.com/mcp")
        #expect(ConnectorOAuth.challenge(for: try #require(fields["code_verifier"])) == query["code_challenge"])
        // A porta fecha no fim.
        await #expect(throws: (any Error).self) { try await Self.comeBack(to: redirect, "code=x&state=\(state)") }
    }

    /// A volta do navegador. Espera o login começar a esperar por ela.
    private static func comeBack(to redirect: String, _ query: String) async throws {
        for _ in 0..<200 {
            let (data, response) = try await URLSession.shared.data(from: URL(string: "\(redirect)?\(query)")!)
            if (response as? HTTPURLResponse)?.statusCode == 200 {
                #expect(String(decoding: data, as: UTF8.self).contains("voltar ao Órbita"))
                return
            }
            try await Task.sleep(for: .milliseconds(10))
        }
        Issue.record("a volta não foi aceita")
    }

    @Test("Desistir fecha a porta e encerra a espera")
    func cancel() async throws {
        let pending = try await Self.oauth(FakeAuthorization(Self.pages())).begin(Self.server)
        let finished = Task { try await pending.finish() }
        try await Task.sleep(for: .milliseconds(50))
        pending.cancel()
        await #expect(throws: CancellationError.self) { _ = try await finished.value }
    }

    @Test("O PKCE confere com o exemplo da RFC 7636; cada login tem o seu segredo")
    func pkce() {
        #expect(ConnectorOAuth.challenge(for: "dBjftJeZ4CVP-mB92K27uhbUJU1p1r_wW1gFWFOEjXk") == "E9Melhoa2OwvFrEMTJguCHaoeK1t8URWbuGJSstw-cM")
        #expect(ConnectorOAuth.random() != ConnectorOAuth.random() && ConnectorOAuth.random().count == 43)
    }

    @Test("Não entra: login de outro endereço, servidor que se apresenta com outro nome, sem PKCE ou com página que não é https")
    func refusals() async throws {
        let cases: [([String: (Int, String)], String)] = [
            (Self.pages(resource: "https://outro.com/mcp"), "outro endereço"),
            (Self.pages(resource: "https://mcp.exemplo.com/outro"), "outro endereço"),
            (Self.pages(metadata: Self.metadata(issuer: "https://conta.exemplo.com/")), "outro endereço"),
            (Self.pages(metadata: Self.metadata(pkce: #"["plain"]"#)), "PKCE"),
            (Self.pages(metadata: Self.metadata(authorize: "http://conta.exemplo.com/authorize")), "https"),
            (Self.pages(metadata: Self.metadata(authorize: "file:///etc/passwd")), "https"),
            (Self.pages().filter { $0.key != Self.register }, "cadastro"),
            (Self.pages().filter { $0.key != Self.issuerPage }, "chave de acesso"),
            (Self.pages().merging([Self.issuerPage: (503, "")]) { $1 }, "fora do ar"),
        ]
        for (pages, reason) in cases {
            let problem = await #expect(throws: LoginProblem.self) { _ = try await Self.oauth(FakeAuthorization(pages)).begin(Self.server) }
            #expect(problem?.text.contains(reason) == true, "\(reason): \(problem?.text ?? "entrou")")
        }
    }

    @Test("O 401 diz o endereço e o escopo; sem ele, procura nos endereços do padrão, até a raiz")
    func discovery() async throws {
        let named = "https://mcp.exemplo.com/meta"
        var pages = Self.pages(metadata: Self.metadata(extra: #","scopes_supported":["offline_access"],"authorization_response_iss_parameter_supported":true"#))
        pages[named] = pages.removeValue(forKey: Self.resourcePage)
        var plan = try await Self.oauth(FakeAuthorization(pages), challenge: McpChallenge(resourceMetadata: named, scope: "a b")).plan(for: Self.server)
        #expect(plan.scope == "a b offline_access" && plan.sendsIssuer && plan.methods == ["none"])

        // Sem os metadados do recurso, a autorização é a da raiz do próprio endereço.
        let root = Self.metadata(issuer: "https://mcp.exemplo.com")
        plan = try await Self.oauth(FakeAuthorization(["https://mcp.exemplo.com/.well-known/openid-configuration": (200, root)])).plan(for: Self.server)
        #expect(plan.issuer == "https://mcp.exemplo.com" && plan.resource == "https://mcp.exemplo.com/mcp" && plan.scope == nil)
    }

    @Test("A volta confere quem respondeu antes de olhar o resto (RFC 9207)")
    func issuer() throws {
        var plan = ConnectorOAuth.Plan(
            issuer: "https://conta.exemplo.com", authorization: Self.server, token: Self.server, methods: [], resource: "", sendsIssuer: true
        )
        #expect(try ConnectorOAuth.code(in: ["code": "c", "iss": "https://conta.exemplo.com"], from: plan) == "c")
        for answer in [["code": "c"], ["code": "c", "iss": "https://conta.exemplo.com/"], ["error": "access_denied", "iss": "https://mal.com"]] {
            let problem = #expect(throws: LoginProblem.self) { try ConnectorOAuth.code(in: answer, from: plan) }
            #expect(problem?.text.contains("outro servidor") == true)
        }
        plan.sendsIssuer = false
        #expect(try ConnectorOAuth.code(in: ["code": "c"], from: plan) == "c")
        let denied = #expect(throws: LoginProblem.self) { try ConnectorOAuth.code(in: ["error": "access_denied"], from: plan) }
        #expect(denied?.text == "O acesso foi recusado no navegador.")
    }

    @Test("Renovar: o token de renovação que não volta continua o mesmo; invalid_grant pede outro login, e servidor fora do ar não")
    func refresh() async throws {
        let client = OAuthClient(id: "c", secret: "s:1", method: .basic)
        let old = ConnectorCredential(
            accessToken: "velho", refreshToken: "renova", expiresAt: Self.now, client: client, tokenEndpoint: URL(string: Self.token)!, resource: "r"
        )
        #expect(old.isExpiring(at: Self.now.addingTimeInterval(-30)) && !old.isExpiring(at: Self.now.addingTimeInterval(-90)))
        let fake = FakeAuthorization([Self.token: (200, #"{"access_token":"novo","expires_in":"60"}"#)])
        let fresh = try await Self.oauth(fake).refresh(old)
        #expect(fresh.accessToken == "novo" && fresh.refreshToken == "renova" && fresh.expiresAt == Self.now.addingTimeInterval(60))
        #expect(fake.requests.last?.value(forHTTPHeaderField: "Authorization") == "Basic " + Data("c:s%3A1".utf8).base64EncodedString())
        #expect(!fake.body(of: Self.token).contains("client_secret"))

        for (reply, isFinal) in [((400, #"{"error":"invalid_grant","error_description":"x"}"#), true), ((503, ""), false)] {
            let problem = await #expect(throws: LoginProblem.self) { _ = try await Self.oauth(FakeAuthorization([Self.token: reply])).refresh(old) }
            #expect(problem?.isFinal == isFinal)
        }
    }
}
