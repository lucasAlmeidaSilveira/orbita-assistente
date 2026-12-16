import CryptoKit
import Foundation
import OrbitaCore
import Security

/// O que o Órbita guarda para entrar num conector: a chave que o usuário colou, ou o login feito no
/// navegador. Vai só para o Keychain: nunca para o banco, o XPC, um log ou um prompt.
public enum ConnectorSecret: Codable, Sendable, Hashable {
    case key(String)
    case login(ConnectorCredential)
}

/// O login de um conector (OAuth 2.1), como veio do servidor de autorização.
public struct ConnectorCredential: Codable, Sendable, Hashable {
    public var accessToken: String
    public var refreshToken: String?
    public var expiresAt: Date?
    public var client: OAuthClient
    public var tokenEndpoint: URL
    /// O servidor MCP para o qual o login vale.
    public var resource: String

    public init(
        accessToken: String, refreshToken: String? = nil, expiresAt: Date? = nil, client: OAuthClient, tokenEndpoint: URL, resource: String
    ) {
        self.accessToken = accessToken
        self.refreshToken = refreshToken
        self.expiresAt = expiresAt
        self.client = client
        self.tokenEndpoint = tokenEndpoint
        self.resource = resource
    }

    /// Já venceu, ou vence antes de um uso terminar.
    public func isExpiring(at now: Date) -> Bool {
        expiresAt.map { $0.timeIntervalSince(now) < 60 } ?? false
    }
}

/// O Órbita cadastrado no servidor de autorização (Dynamic Client Registration), um por login.
public struct OAuthClient: Codable, Sendable, Hashable {
    public enum Method: String, Codable, Sendable {
        case none
        case post = "client_secret_post"
        case basic = "client_secret_basic"
    }

    public var id: String
    public var secret: String?
    public var method: Method

    public init(id: String, secret: String? = nil, method: Method = .none) {
        self.id = id
        self.secret = secret
        self.method = method
    }
}

/// Por que o login não deu certo, em texto para os Ajustes. Nunca traz o código nem o token.
public struct LoginProblem: Error, LocalizedError, Sendable, Hashable {
    public let text: String
    /// O servidor recusou o login guardado: só entrando de novo.
    public let isFinal: Bool

    public init(_ text: String, isFinal: Bool = false) {
        self.text = text
        self.isFinal = isFinal
    }

    public var errorDescription: String? { text }
}

/// Um login que espera o usuário no navegador.
public struct PendingLogin: Sendable {
    /// A página que o app abre.
    public let url: URL
    /// Espera a volta do navegador e troca o código pelo login.
    public let finish: @Sendable () async throws -> ConnectorCredential
    public let cancel: @Sendable () -> Void

    public init(url: URL, finish: @escaping @Sendable () async throws -> ConnectorCredential, cancel: @escaping @Sendable () -> Void) {
        self.url = url
        self.finish = finish
        self.cancel = cancel
    }
}

/// Quem faz o login dos conectores. Nos testes, um de mentira.
public protocol ConnectorAuthorizing: Sendable {
    func begin(_ server: URL) async throws -> PendingLogin
    /// Um login novo a partir do guardado.
    func refresh(_ credential: ConnectorCredential) async throws -> ConnectorCredential
}

/// O login de um servidor MCP com a conta do usuário, pelo navegador: acha o servidor de
/// autorização, cadastra o Órbita nele, abre a página e recebe a volta neste Mac. Segue a
/// autorização do MCP (OAuth 2.1 com PKCE, RFC 9728, 8414, 7591, 8707 e 9207).
public struct ConnectorOAuth: ConnectorAuthorizing {
    private let mcp: any McpCalling
    private let send: ApiHTTPClient.Send
    private let now: @Sendable () -> Date

    public init(
        mcp: any McpCalling, send: @escaping ApiHTTPClient.Send = ApiHTTPClient.ephemeralSend(), now: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.mcp = mcp
        self.send = send
        self.now = now
    }

    // MARK: Entrar

    public func begin(_ server: URL) async throws -> PendingLogin {
        let plan = try await plan(for: server)
        let callback = try await LoginCallback.start()
        do {
            let client = try await register(redirect: callback.redirect, at: plan)
            let verifier = Self.random()
            let state = Self.random()
            let url = try Self.authorization(plan, client: client, redirect: callback.redirect, verifier: verifier, state: state)
            return PendingLogin(url: url, finish: {
                let answer = try await callback.answer(state: state, timeout: ConnectorLimits.loginTimeout)
                let code = try Self.code(in: answer, from: plan)
                return try await token([
                    "grant_type": "authorization_code", "code": code, "redirect_uri": callback.redirect, "code_verifier": verifier,
                ], client: client, at: plan.token, resource: plan.resource)
            }, cancel: { callback.stop() })
        } catch {
            callback.stop()
            throw error
        }
    }

    public func refresh(_ credential: ConnectorCredential) async throws -> ConnectorCredential {
        guard let refreshToken = credential.refreshToken else { throw LoginProblem("O login venceu.", isFinal: true) }
        var fresh = try await token(
            ["grant_type": "refresh_token", "refresh_token": refreshToken], client: credential.client, at: credential.tokenEndpoint,
            resource: credential.resource
        )
        // O servidor só manda um novo quando troca: sem ele, o de agora segue valendo.
        if fresh.refreshToken == nil { fresh.refreshToken = refreshToken }
        return fresh
    }

    // MARK: Descoberta

    /// O que se sabe do servidor de autorização, já conferido.
    struct Plan: Sendable, Hashable {
        var issuer: String
        var authorization: URL
        var token: URL
        var registration: URL?
        var methods: [String]
        var scope: String?
        var resource: String
        var sendsIssuer: Bool
    }

    func plan(for server: URL) async throws -> Plan {
        var challenge = McpChallenge()
        do {
            // Sem login: a recusa diz onde está o servidor de autorização.
            await (try mcp.open(McpServer(url: server))).close()
        } catch let problem as McpProblem {
            guard case .needsLogin(let found) = problem.kind else { throw LoginProblem(Self.sentence(problem.text)) }
            challenge = found
        }

        var resource = Connector.server(of: server.absoluteString)
        var issuer: String
        var scopes: [String]?
        if let metadata = try await protectedResource(of: server, challenge: challenge) {
            guard let first = (metadata["authorization_servers"] as? [String])?.first else {
                throw LoginProblem("O servidor não diz onde entrar. Use uma chave de acesso, se o serviço tiver uma.")
            }
            // Um servidor só pode pedir login para ele mesmo.
            if let named = metadata["resource"] as? String {
                guard Self.covers(named, server: server) else { throw LoginProblem("O login que o servidor oferece é de outro endereço: o Órbita não entra.") }
                resource = named
            }
            issuer = first
            scopes = metadata["scopes_supported"] as? [String]
        } else {
            // Os servidores de antes: a autorização fica na raiz do próprio endereço.
            guard let root = Self.root(of: server) else { throw LoginProblem("O endereço do conector não serve para entrar.") }
            issuer = root
        }

        guard let metadata = try await authorizationServer(issuer) else {
            throw LoginProblem("O servidor não oferece login pelo navegador. Use uma chave de acesso, se o serviço tiver uma.")
        }
        guard let authorization = Self.endpoint(metadata["authorization_endpoint"]), let token = Self.endpoint(metadata["token_endpoint"]) else {
            throw LoginProblem("O servidor não diz onde entrar, ou o endereço dele não é https.")
        }
        guard (metadata["code_challenge_methods_supported"] as? [String])?.contains("S256") == true else {
            throw LoginProblem("O login do servidor não tem a proteção que o MCP exige (PKCE): o Órbita não entra.")
        }
        var scope = challenge.scope ?? scopes?.joined(separator: " ")
        // Sem ele, alguns servidores dão um login que vence e não se renova.
        if (metadata["scopes_supported"] as? [String])?.contains("offline_access") == true,
           scope?.split(separator: " ").contains("offline_access") != true {
            scope = [scope, "offline_access"].compactMap { $0 }.joined(separator: " ")
        }
        return Plan(
            issuer: issuer, authorization: authorization, token: token, registration: Self.endpoint(metadata["registration_endpoint"]),
            methods: metadata["token_endpoint_auth_methods_supported"] as? [String] ?? ["client_secret_basic"],
            scope: scope.flatMap { $0.isEmpty ? nil : $0 }, resource: resource,
            sendsIssuer: metadata["authorization_response_iss_parameter_supported"] as? Bool ?? false
        )
    }

    private func protectedResource(of server: URL, challenge: McpChallenge) async throws -> [String: Any]? {
        if let named = challenge.resourceMetadata {
            guard let url = Self.endpoint(named) else { throw LoginProblem("O servidor manda entrar por um endereço que não é https.") }
            return try await object(at: url)
        }
        guard let root = Self.root(of: server) else { return nil }
        let path = server.path == "/" ? "" : server.path
        for address in Self.unique([root + "/.well-known/oauth-protected-resource" + path, root + "/.well-known/oauth-protected-resource"]) {
            if let url = URL(string: address), let found = try await object(at: url) { return found }
        }
        return nil
    }

    private func authorizationServer(_ issuer: String) async throws -> [String: Any]? {
        guard let url = Self.endpoint(issuer), let root = Self.root(of: url) else {
            throw LoginProblem("O servidor manda entrar por um endereço que não é https.")
        }
        var path = url.path
        while path.hasSuffix("/") { path.removeLast() }
        let addresses = path.isEmpty
            ? [root + "/.well-known/oauth-authorization-server", root + "/.well-known/openid-configuration"]
            : [
                root + "/.well-known/oauth-authorization-server" + path, root + "/.well-known/openid-configuration" + path,
                root + path + "/.well-known/openid-configuration",
            ]
        for address in addresses {
            guard let url = URL(string: address), let found = try await object(at: url) else { continue }
            // Quem responde tem de ser quem foi procurado (RFC 8414, 3.3).
            guard found["issuer"] as? String == issuer else {
                throw LoginProblem("O servidor de login se apresenta com outro endereço: o Órbita não entra.")
            }
            return found
        }
        return nil
    }

    /// O JSON deste endereço; `nil` quando ele não existe ali.
    private func object(at url: URL) async throws -> [String: Any]? {
        var request = URLRequest(url: url, timeoutInterval: ApiLimits.timeout)
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        let reply = try await deliver(request)
        guard (200..<300).contains(reply.status) else {
            if reply.status >= 500 || reply.status == 429 { throw LoginProblem("O servidor de login está fora do ar (HTTP \(reply.status)).") }
            return nil
        }
        return (try? JSONSerialization.jsonObject(with: reply.body)) as? [String: Any]
    }

    // MARK: Cadastro

    private func register(redirect: String, at plan: Plan) async throws -> OAuthClient {
        guard let endpoint = plan.registration else {
            throw LoginProblem("O servidor não deixa o Órbita se cadastrar sozinho. Use uma chave de acesso, se o serviço tiver uma.")
        }
        let wanted: OAuthClient.Method = plan.methods.contains("none") ? .none : plan.methods.contains("client_secret_post") ? .post : .basic
        var body: [String: Any] = [
            "client_name": "Órbita", "redirect_uris": [redirect], "grant_types": ["authorization_code", "refresh_token"],
            "response_types": ["code"], "token_endpoint_auth_method": wanted.rawValue, "application_type": "native",
        ]
        if let scope = plan.scope { body["scope"] = scope }
        var request = URLRequest(url: endpoint, timeoutInterval: ApiLimits.timeout)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.httpBody = try JSONSerialization.data(withJSONObject: body)
        let reply = try await deliver(request)
        let object = (try? JSONSerialization.jsonObject(with: reply.body)) as? [String: Any] ?? [:]
        guard (200..<300).contains(reply.status), let id = object["client_id"] as? String else {
            throw LoginProblem("O servidor não aceitou o cadastro do Órbita\(Self.reason(object, status: reply.status)).")
        }
        let secret = (object["client_secret"] as? String).flatMap { $0.isEmpty ? nil : $0 }
        let method = (object["token_endpoint_auth_method"] as? String).flatMap(OAuthClient.Method.init) ?? wanted
        return OAuthClient(id: id, secret: secret, method: secret == nil ? .none : method)
    }

    // MARK: A página e a volta

    static func authorization(_ plan: Plan, client: OAuthClient, redirect: String, verifier: String, state: String) throws -> URL {
        var items = [
            ("response_type", "code"), ("client_id", client.id), ("redirect_uri", redirect), ("state", state),
            ("code_challenge", challenge(for: verifier)), ("code_challenge_method", "S256"), ("resource", plan.resource),
        ]
        if let scope = plan.scope { items.append(("scope", scope)) }
        guard var parts = URLComponents(url: plan.authorization, resolvingAgainstBaseURL: false) else {
            throw LoginProblem("O servidor não diz onde entrar.")
        }
        parts.percentEncodedQuery = [parts.percentEncodedQuery, form(items)].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: "&")
        guard let url = parts.url else { throw LoginProblem("O servidor não diz onde entrar.") }
        return url
    }

    /// O código da volta, depois de conferir quem respondeu (RFC 9207). O `state` já foi conferido.
    static func code(in answer: [String: String], from plan: Plan) throws -> String {
        guard answer["iss"].map({ $0 == plan.issuer }) ?? !plan.sendsIssuer else {
            throw LoginProblem("A resposta do login veio de outro servidor: o Órbita não entrou.")
        }
        if let error = answer["error"] {
            throw LoginProblem(error == "access_denied" ? "O acesso foi recusado no navegador." : "O servidor de login recusou o pedido.")
        }
        guard let code = answer["code"], !code.isEmpty else { throw LoginProblem("O login voltou sem o código.") }
        return code
    }

    private func token(_ fields: [String: String], client: OAuthClient, at endpoint: URL, resource: String) async throws -> ConnectorCredential {
        var fields = fields
        fields["resource"] = resource
        var request = URLRequest(url: endpoint, timeoutInterval: ApiLimits.timeout)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        if client.method == .basic, let secret = client.secret {
            let pair = Self.encode(client.id) + ":" + Self.encode(secret)
            request.setValue("Basic " + Data(pair.utf8).base64EncodedString(), forHTTPHeaderField: "Authorization")
        } else {
            fields["client_id"] = client.id
            if client.method == .post { fields["client_secret"] = client.secret }
        }
        request.httpBody = Data(Self.form(fields.sorted { $0.key < $1.key }.map { ($0.key, $0.value) }).utf8)
        let reply = try await deliver(request)
        let object = (try? JSONSerialization.jsonObject(with: reply.body)) as? [String: Any] ?? [:]
        guard (200..<300).contains(reply.status), let access = object["access_token"] as? String, !access.isEmpty,
              ApiService.isHeaderValue(access) else {
            let refused = ["invalid_grant", "invalid_client", "unauthorized_client"].contains(object["error"] as? String ?? "")
            throw LoginProblem("O servidor de login não deu o acesso\(Self.reason(object, status: reply.status)).", isFinal: refused)
        }
        let seconds = (object["expires_in"] as? NSNumber)?.doubleValue ?? (object["expires_in"] as? String).flatMap(Double.init)
        return ConnectorCredential(
            accessToken: access, refreshToken: object["refresh_token"] as? String, expiresAt: seconds.map { now().addingTimeInterval($0) },
            client: client, tokenEndpoint: endpoint, resource: resource
        )
    }

    private func deliver(_ request: URLRequest) async throws -> ApiResponse {
        var request = request
        request.setValue("Orbita", forHTTPHeaderField: "User-Agent")
        do {
            return try await send(request)
        } catch let error as URLError where error.code == .cancelled {
            throw CancellationError()
        } catch let error as URLError {
            throw LoginProblem(Self.sentence(McpHTTPSession.text(of: error)))
        }
    }

    // MARK: Regras

    /// Um endereço que pode receber o login: `https`, ou `http` só neste Mac.
    static func endpoint(_ value: Any?) -> URL? {
        guard let text = value as? String, Connector.isAddress(text) else { return nil }
        return URL(string: text)
    }

    /// "https://mcp.exemplo.com", com a porta quando ela está escrita.
    static func root(of url: URL) -> String? {
        guard let scheme = url.scheme?.lowercased(), let host = url.host(percentEncoded: true)?.lowercased() else { return nil }
        return "\(scheme)://\(host.contains(":") ? "[\(host)]" : host)" + (url.port.map { ":\($0)" } ?? "")
    }

    /// O `resource` que o servidor diz ser cobre o endereço cadastrado: a mesma raiz, e o caminho dele ou um acima.
    static func covers(_ resource: String, server: URL) -> Bool {
        guard let url = URL(string: resource), let root = root(of: url), root == Self.root(of: server) else { return false }
        func parts(_ url: URL) -> [String] { url.path.split(separator: "/").map(String.init) }
        return parts(server).starts(with: parts(url))
    }

    static func random() -> String {
        var bytes = [UInt8](repeating: 0, count: 32)
        // Sem bytes aleatórios do sistema não há login seguro.
        precondition(SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes) == errSecSuccess)
        return base64URL(Data(bytes))
    }

    static func challenge(for verifier: String) -> String {
        base64URL(Data(SHA256.hash(data: Data(verifier.utf8))))
    }

    private static func base64URL(_ data: Data) -> String {
        data.base64EncodedString().replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    static func form(_ items: [(String, String)]) -> String {
        items.map { "\(encode($0.0))=\(encode($0.1))" }.joined(separator: "&")
    }

    static func encode(_ text: String) -> String {
        let allowed = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")
        return text.addingPercentEncoding(withAllowedCharacters: allowed) ?? ""
    }

    private static func unique(_ items: [String]) -> [String] {
        var seen: Set<String> = []
        return items.filter { seen.insert($0).inserted }
    }

    /// " (invalid_client, HTTP 400)": só o código do erro, que é uma palavra do protocolo.
    private static func reason(_ object: [String: Any], status: Int) -> String {
        guard let error = object["error"] as? String, error.wholeMatch(of: /[a-z0-9_]{1,40}/) != nil else { return " (HTTP \(status))" }
        return " (\(error), HTTP \(status))"
    }

    private static func sentence(_ text: String) -> String {
        text.prefix(1).uppercased() + text.dropFirst()
    }
}
