import Foundation
import os
import OrbitaCore

/// Um servidor MCP com o login de agora. Só existe na memória do Helper, durante o uso: não é
/// `Codable` para não ir parar no banco, num log nem no XPC.
public struct McpServer: Sendable, Hashable {
    public var url: URL
    /// O que vai em `Authorization: Bearer`; `nil` num servidor que não pede login.
    public var token: String?

    public init(url: URL, token: String? = nil) {
        self.url = url
        self.token = token
    }
}

/// O que o servidor diz quando recusa por falta de login (`WWW-Authenticate`).
public struct McpChallenge: Sendable, Hashable {
    public var resourceMetadata: String?
    public var scope: String?

    public init(resourceMetadata: String? = nil, scope: String? = nil) {
        self.resourceMetadata = resourceMetadata
        self.scope = scope
    }

    init(header: String?) {
        func value(_ name: String) -> String? {
            guard let header, let match = try? Regex("(?i)\(name)\\s*=\\s*\"([^\"]*)\"").firstMatch(in: header) else { return nil }
            return match.output[1].substring.map(String.init).flatMap { $0.isEmpty ? nil : $0 }
        }
        resourceMetadata = value("resource_metadata")
        scope = value("scope")
    }
}

/// Por que o uso de um conector não deu certo. `text` é escrito pelo Órbita e nunca traz o login.
/// `detail` é o que o servidor disse: texto de fora, que vai à tela e nunca ao modelo.
public struct McpProblem: Error, LocalizedError, Sendable, Hashable {
    public enum Kind: Sendable, Hashable {
        case failed
        /// O login falta, venceu ou foi recusado.
        case needsLogin(McpChallenge)
    }

    public var kind: Kind
    public var text: String
    public var detail: String?

    public init(_ text: String, detail: String? = nil, kind: Kind = .failed) {
        self.text = text
        self.detail = detail
        self.kind = kind
    }

    public var needsLogin: Bool {
        if case .needsLogin = kind { true } else { false }
    }

    public var errorDescription: String? {
        guard let detail, !detail.isEmpty else { return text }
        return "\(text) O servidor disse: \(detail)"
    }
}

/// O que uma ferramenta devolveu, em texto. É texto de fora, sempre.
public struct ConnectorReply: Sendable, Hashable {
    public var text: String
    /// O servidor diz que não deu certo.
    public var isError: Bool

    public init(text: String, isError: Bool = false) {
        self.text = text
        self.isError = isError
    }
}

/// Quem fala com os servidores MCP. Nos testes, um de mentira.
public protocol McpCalling: Sendable {
    /// Combina a versão do protocolo. Vale para os pedidos seguintes, até `close`.
    func open(_ server: McpServer) async throws -> any McpSession
}

public protocol McpSession: Sendable {
    func tools() async throws -> [ConnectorTool]
    /// `arguments` é um objeto JSON.
    func call(_ tool: ConnectorTool, arguments: Data) async throws -> ConnectorReply
    func close() async
}

/// A resposta HTTP a um pedido. Quando ela vem como eventos (SSE), `body` é só a mensagem que
/// responde ao pedido. Os nomes dos cabeçalhos vêm em minúsculas.
public struct McpReply: Sendable, Hashable {
    public var status: Int
    public var headers: [String: String]
    public var body: Data

    public init(status: Int, headers: [String: String] = [:], body: Data = Data()) {
        self.status = status
        self.headers = headers
        self.body = body
    }
}

/// O cliente MCP do Helper, pelo transporte Streamable HTTP. Fala a revisão de 2026-07-28 (cada
/// pedido leva a versão) e as de antes (que começam por `initialize`): pergunta uma vez por
/// servidor, com `server/discover`, e guarda a resposta enquanto o Helper roda.
///
/// Só usa as ferramentas: não oferece ao servidor o modelo, os arquivos nem perguntas ao usuário.
public final class McpHTTPClient: McpCalling {
    /// Faz o pedido. O número é o `id` da mensagem que responde a ele; `nil` num aviso, que não tem resposta.
    public typealias Send = @Sendable (URLRequest, Int?) async throws -> McpReply

    enum Era: Sendable { case modern, legacy }

    private let send: Send
    private let eras = OSAllocatedUnfairLock<[String: Era]>(initialState: [:])

    public init(send: @escaping Send = McpHTTPClient.ephemeralSend()) {
        self.send = send
    }

    public func open(_ server: McpServer) async throws -> any McpSession {
        let key = Connector.server(of: server.url.absoluteString)
        let known = eras.withLock { $0[key] }
        let session = McpHTTPSession(server: server, send: send)
        do {
            let era = try await session.start(known)
            eras.withLock { $0[key] = era }
            return session
        } catch {
            // O servidor pode ter mudado de versão: a próxima vez pergunta de novo.
            eras.withLock { $0[key] = nil }
            throw error
        }
    }

    // MARK: Rede

    /// A sessão do Helper: efêmera, sem cookie, cache nem credencial guardada, sem seguir
    /// redirecionamento (o login vai só ao endereço cadastrado).
    public static func ephemeralSend() -> Send {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpCookieStorage = nil
        configuration.httpShouldSetCookies = false
        configuration.urlCache = nil
        configuration.urlCredentialStorage = nil
        configuration.timeoutIntervalForRequest = ConnectorLimits.timeout
        configuration.timeoutIntervalForResource = ConnectorLimits.timeout
        configuration.waitsForConnectivity = false
        let session = URLSession(configuration: configuration, delegate: StaysOnAddress(), delegateQueue: nil)
        return { request, id in
            let (bytes, response) = try await session.bytes(for: request)
            defer { bytes.task.cancel() }
            guard let http = response as? HTTPURLResponse else { throw URLError(.badServerResponse) }
            var headers: [String: String] = [:]
            for (name, value) in http.allHeaderFields {
                if let name = name as? String, let value = value as? String { headers[name.lowercased()] = value }
            }
            let isStream = headers["content-type"]?.lowercased().hasPrefix("text/event-stream") == true
            var reply = McpReply(status: http.statusCode, headers: headers)
            // Um aviso não tem resposta: o que vier no corpo não interessa.
            guard let id else { return reply }
            var events = McpEvents()
            var line = Data()
            var read = 0
            for try await byte in bytes {
                read += 1
                guard read <= ConnectorLimits.maxResponse else {
                    throw McpProblem("a resposta do conector passa de \(ConnectorLimits.maxResponse / 1_000_000) MB: peça menos dados.")
                }
                guard isStream else {
                    reply.body.append(byte)
                    continue
                }
                guard byte == UInt8(ascii: "\n") else {
                    line.append(byte)
                    continue
                }
                if line.last == UInt8(ascii: "\r") { line.removeLast() }
                let event = events.add(line: String(decoding: line, as: UTF8.self))
                line.removeAll(keepingCapacity: true)
                // O servidor pode deixar a conexão aberta: a resposta certa já encerra a leitura.
                if let event, McpMessage.answers(event, id: id) {
                    reply.body = Data(event.utf8)
                    return reply
                }
            }
            return reply
        }
    }
}

/// Junta as linhas de um `text/event-stream` em eventos.
struct McpEvents {
    private var data: [String] = []

    /// O texto do evento que esta linha fecha; `nil` enquanto ele não acabou.
    mutating func add(line: String) -> String? {
        guard !line.isEmpty else {
            defer { data = [] }
            return data.isEmpty ? nil : data.joined(separator: "\n")
        }
        guard let colon = line.firstIndex(of: ":") else { return nil }
        guard line[..<colon] == "data" else { return nil }
        var value = line[line.index(after: colon)...]
        if value.first == " " { value.removeFirst() }
        data.append(String(value))
        return nil
    }
}

/// Uma mensagem JSON-RPC que responde a um pedido.
enum McpMessage {
    case result([String: Any])
    case error(code: Int, message: String, data: [String: Any])

    init?(_ body: Data) {
        guard let object = (try? JSONSerialization.jsonObject(with: body)) as? [String: Any] else { return nil }
        if let result = object["result"] as? [String: Any] {
            self = .result(result)
        } else if let error = object["error"] as? [String: Any] {
            self = .error(
                code: (error["code"] as? NSNumber)?.intValue ?? 0, message: error["message"] as? String ?? "",
                data: error["data"] as? [String: Any] ?? [:]
            )
        } else {
            return nil
        }
    }

    static func answers(_ event: String, id: Int) -> Bool {
        guard let object = (try? JSONSerialization.jsonObject(with: Data(event.utf8))) as? [String: Any] else { return false }
        return (object["id"] as? NSNumber)?.intValue == id && (object["result"] != nil || object["error"] != nil)
    }
}

/// Uma ida ao servidor: a versão combinada e os pedidos de uma rodada.
actor McpHTTPSession: McpSession {
    static let modernVersion = "2026-07-28"
    /// As versões que começam por `initialize`, da mais nova para a mais antiga.
    static let legacyVersions = ["2025-11-25", "2025-06-18", "2025-03-26"]
    /// Os erros que só um servidor da revisão nova dá: cabeçalho que não bate, capacidade que falta e versão.
    static let modernErrors: Set<Int> = [-32020, -32021, -32022]
    static let unsupportedVersion = -32022
    static let maxPages = 20

    private let server: McpServer
    private let send: McpHTTPClient.Send
    private var era = McpHTTPClient.Era.modern
    private var version = McpHTTPSession.modernVersion
    private var sessionID: String?
    private var lastID = 0

    init(server: McpServer, send: @escaping McpHTTPClient.Send) {
        self.server = server
        self.send = send
    }

    // MARK: Versão

    func start(_ known: McpHTTPClient.Era?) async throws -> McpHTTPClient.Era {
        switch known {
        case .modern: return .modern
        case .legacy: try await initialize()
        case nil: if try await !speaksModern() { try await initialize() }
        }
        return era
    }

    /// Pergunta as versões. O servidor de antes não conhece o pedido e o recusa de algum jeito.
    private func speaksModern() async throws -> Bool {
        let reply = try await post("server/discover", params: [:])
        try refuse(reply, allowingClientErrors: true)
        switch McpMessage(reply.body) {
        case .result(let result):
            guard let versions = result["supportedVersions"] as? [String] else { return false }
            if versions.contains(Self.modernVersion) { return true }
            return try needsLegacy(versions)
        case .error(Self.unsupportedVersion, _, let data):
            return try needsLegacy(data["supported"] as? [String] ?? [])
        case .error(let code, let message, _) where Self.modernErrors.contains(code):
            throw McpProblem("o conector recusou o pedido.", detail: Self.detail(message))
        default:
            return false
        }
    }

    private func needsLegacy(_ versions: [String]) throws -> Bool {
        guard versions.contains(where: Self.legacyVersions.contains) else {
            throw McpProblem("o conector fala uma versão do MCP que o Órbita não conhece.")
        }
        return false
    }

    private func initialize() async throws {
        era = .legacy
        version = Self.legacyVersions[0]
        sessionID = nil
        let reply = try await post("initialize", params: [
            "protocolVersion": version, "capabilities": [String: Any](), "clientInfo": Self.clientInfo,
        ])
        try refuse(reply)
        guard case .result(let result) = McpMessage(reply.body), let agreed = result["protocolVersion"] as? String else {
            throw McpProblem("o endereço não respondeu como um servidor MCP.")
        }
        guard Self.legacyVersions.contains(agreed) else {
            throw McpProblem("o conector fala uma versão do MCP que o Órbita não conhece.")
        }
        version = agreed
        sessionID = reply.headers["mcp-session-id"]
        try refuse(try await post("notifications/initialized", params: [:], isNotice: true))
    }

    // MARK: Ferramentas

    func tools() async throws -> [ConnectorTool] {
        var found: [ConnectorTool] = []
        var names: Set<String> = []
        var cursors: Set<String> = []
        var cursor: String?
        for _ in 0..<Self.maxPages {
            let result = try await request("tools/list", params: cursor.map { ["cursor": $0] } ?? [:])
            for tool in (result["tools"] as? [[String: Any]] ?? []).compactMap(McpTools.tool) where names.insert(tool.name).inserted {
                found.append(tool)
            }
            guard found.count < ConnectorLimits.maxTools, let next = result["nextCursor"] as? String, cursors.insert(next).inserted else { break }
            cursor = next
        }
        return Array(found.prefix(ConnectorLimits.maxTools))
    }

    func call(_ tool: ConnectorTool, arguments: Data) async throws -> ConnectorReply {
        guard let object = (try? JSONSerialization.jsonObject(with: arguments)) as? [String: Any] else {
            throw McpProblem("os argumentos não são um objeto JSON.")
        }
        var headers: [String: String] = [:]
        if era == .modern {
            for header in tool.headers {
                if let value = McpTools.headerValue(at: header.path, in: object) { headers["Mcp-Param-\(header.name)"] = value }
            }
        }
        let reply = try await post("tools/call", params: ["name": tool.name, "arguments": object], name: tool.name, headers: headers)
        try refuse(reply, allowingClientErrors: true)
        switch McpMessage(reply.body) {
        case .result(let result):
            if result["resultType"] as? String == "input_required" {
                throw McpProblem("a ferramenta pede uma confirmação que o Órbita não dá: o usuário precisa fazer isso direto no serviço.")
            }
            return ConnectorReply(text: McpTools.text(of: result), isError: result["isError"] as? Bool ?? false)
        case .error(_, let message, _):
            return ConnectorReply(text: message.isEmpty ? "(erro sem texto)" : message, isError: true)
        case nil:
            throw McpProblem("o conector não devolveu o resultado (HTTP \(reply.status)).")
        }
    }

    /// Encerra a sessão das versões de antes. Não dar certo não muda nada: ela vence sozinha.
    func close() async {
        guard era == .legacy, sessionID != nil else { return }
        var request = URLRequest(url: server.url, timeoutInterval: 10)
        request.httpMethod = "DELETE"
        identify(&request)
        sessionID = nil
        _ = try? await send(request, nil)
    }

    // MARK: Pedidos

    private static let clientInfo = ["name": "Orbita", "version": "1.0"]

    /// Um pedido que precisa dar certo.
    private func request(_ method: String, params: [String: Any]) async throws -> [String: Any] {
        let reply = try await post(method, params: params)
        try refuse(reply, allowingClientErrors: true)
        switch McpMessage(reply.body) {
        case .result(let result): return result
        case .error(_, let message, _): throw McpProblem("o conector recusou o pedido.", detail: Self.detail(message))
        case nil: throw McpProblem("o conector não respondeu ao pedido (HTTP \(reply.status)).")
        }
    }

    private func post(
        _ method: String, params: [String: Any], name: String? = nil, headers: [String: String] = [:], isNotice: Bool = false
    ) async throws -> McpReply {
        var params = params
        if era == .modern {
            params["_meta"] = [
                "io.modelcontextprotocol/protocolVersion": version,
                "io.modelcontextprotocol/clientInfo": Self.clientInfo,
                "io.modelcontextprotocol/clientCapabilities": [String: Any](),
            ]
        }
        var message: [String: Any] = ["jsonrpc": "2.0", "method": method]
        if !params.isEmpty { message["params"] = params }
        var id: Int?
        if !isNotice {
            lastID += 1
            id = lastID
            message["id"] = lastID
        }
        var request = URLRequest(url: server.url, timeoutInterval: ConnectorLimits.timeout)
        request.httpMethod = "POST"
        identify(&request)
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json, text/event-stream", forHTTPHeaderField: "Accept")
        if era == .modern {
            request.setValue(method, forHTTPHeaderField: "Mcp-Method")
            if let name { request.setValue(McpTools.encoded(name), forHTTPHeaderField: "Mcp-Name") }
            for (name, value) in headers { request.setValue(value, forHTTPHeaderField: name) }
        }
        request.httpBody = try JSONSerialization.data(withJSONObject: message, options: [.withoutEscapingSlashes])
        do {
            return try await send(request, id)
        } catch let error as URLError where error.code == .cancelled {
            throw CancellationError()
        } catch let error as URLError {
            throw McpProblem(Self.text(of: error))
        }
    }

    private func identify(_ request: inout URLRequest) {
        request.setValue("Orbita", forHTTPHeaderField: "User-Agent")
        request.setValue(version, forHTTPHeaderField: "MCP-Protocol-Version")
        if let token = server.token { request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization") }
        if let sessionID { request.setValue(sessionID, forHTTPHeaderField: "Mcp-Session-Id") }
    }

    /// O que o código HTTP já decide. `allowingClientErrors`: um 4xx comum ainda pode trazer um erro
    /// do protocolo no corpo, e quem pediu o lê.
    private func refuse(_ reply: McpReply, allowingClientErrors: Bool = false) throws {
        switch reply.status {
        case 200..<300:
            return
        case 401:
            throw McpProblem(
                server.token == nil ? "o conector pede login." : "o conector não aceitou o login.",
                kind: .needsLogin(McpChallenge(header: reply.headers["www-authenticate"]))
            )
        case 403:
            throw McpProblem("o conector não deixou: falta permissão na conta ou na chave (HTTP 403).")
        case 429:
            throw McpProblem("o conector pediu para esperar: foram pedidos demais (HTTP 429).")
        case 300..<400:
            throw McpProblem("o endereço do conector manda para outro (HTTP \(reply.status)): cadastre o endereço final.")
        case 500...:
            throw McpProblem("o servidor do conector está fora do ar (HTTP \(reply.status)).")
        default:
            if !allowingClientErrors { throw McpProblem("o conector recusou o pedido (HTTP \(reply.status)).") }
        }
    }

    static func detail(_ message: String) -> String? {
        let line = message.split(whereSeparator: \.isNewline).joined(separator: " ")
        return line.isEmpty ? nil : String(line.prefix(200))
    }

    static func text(of error: URLError) -> String {
        switch error.code {
        case .timedOut: "o servidor do conector não respondeu a tempo."
        case .cannotFindHost, .dnsLookupFailed: "o endereço do conector não foi achado."
        case .cannotConnectToHost: "o servidor do conector não aceitou a conexão."
        case .notConnectedToInternet, .networkConnectionLost: "sem internet."
        case .serverCertificateUntrusted, .serverCertificateHasBadDate, .serverCertificateNotYetValid, .serverCertificateHasUnknownRoot,
             .secureConnectionFailed:
            "o certificado do servidor do conector não é confiável."
        default: "o servidor do conector não respondeu (\(error.code.rawValue))."
        }
    }
}
