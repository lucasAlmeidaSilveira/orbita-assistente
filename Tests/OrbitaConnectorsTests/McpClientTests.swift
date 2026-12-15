import Foundation
import Testing
import OrbitaCore
@testable import OrbitaConnectors

/// Um servidor MCP de mentira: guarda os pedidos e responde o que o teste mandar. Sem rede.
private final class FakeServer: @unchecked Sendable {
    struct Request {
        var method: String
        var headers: [String: String]
        var message: [String: Any]
        var httpMethod: String
        var params: [String: Any] { message["params"] as? [String: Any] ?? [:] }
    }

    private let lock = NSLock()
    private var recorded: [Request] = []
    private let reply: (Request) throws -> McpReply

    init(_ reply: @escaping (Request) throws -> McpReply) { self.reply = reply }

    var requests: [Request] { lock.withLock { recorded } }
    var methods: [String] { requests.map(\.method) }

    var client: McpHTTPClient {
        McpHTTPClient { request, _ in
            let message = request.httpBody.flatMap { try? JSONSerialization.jsonObject(with: $0) } as? [String: Any] ?? [:]
            let item = Request(
                method: message["method"] as? String ?? "", headers: request.allHTTPHeaderFields ?? [:], message: message,
                httpMethod: request.httpMethod ?? ""
            )
            self.lock.withLock { self.recorded.append(item) }
            return try self.reply(item)
        }
    }

    static func result(_ json: String, headers: [String: String] = [:]) -> McpReply {
        McpReply(status: 200, headers: headers, body: Data(#"{"jsonrpc":"2.0","id":1,"result":\#(json)}"#.utf8))
    }

    static func error(_ status: Int, code: Int, data: String = "{}") -> McpReply {
        McpReply(status: status, body: Data(#"{"jsonrpc":"2.0","id":1,"error":{"code":\#(code),"message":"não\ndá","data":\#(data)}}"#.utf8))
    }
}

@Suite("Conectores: o cliente MCP")
struct McpClientTests {
    private static let server = McpServer(url: URL(string: "https://mcp.exemplo.com/mcp?read_only=true")!, token: "segredo")
    private static let tool = ConnectorTool(name: "execute_sql", headers: [ConnectorTool.Header(name: "Region", path: ["alvo", "regiao"])])

    private static let modern = #"{"resultType":"complete","supportedVersions":["2026-07-28"],"capabilities":{"tools":{}}}"#

    @Test("Servidor da revisão nova: sem initialize; cada pedido leva a versão, o método, o nome e o login; a pergunta da versão sai uma vez só")
    func modernServer() async throws {
        let fake = FakeServer { request in
            switch request.method {
            case "server/discover": FakeServer.result(Self.modern)
            case "tools/call": FakeServer.result(#"{"resultType":"complete","content":[{"type":"text","text":"42"}],"isError":false}"#)
            default: McpReply(status: 500)
            }
        }
        let client = fake.client
        let session = try await client.open(Self.server)
        let reply = try await session.call(Self.tool, arguments: Data(#"{"query":"select 1","alvo":{"regiao":"São Paulo"}}"#.utf8))
        await session.close()
        #expect(reply == ConnectorReply(text: "42"))

        let again = try await client.open(Self.server)
        _ = try await again.call(Self.tool, arguments: Data("{}".utf8))
        #expect(fake.methods == ["server/discover", "tools/call", "tools/call"])

        let call = fake.requests[1]
        #expect(call.headers["MCP-Protocol-Version"] == "2026-07-28" && call.headers["Mcp-Method"] == "tools/call")
        #expect(call.headers["Mcp-Name"] == "execute_sql" && call.headers["Authorization"] == "Bearer segredo")
        #expect(call.headers["Accept"] == "application/json, text/event-stream")
        // O argumento que o servidor quer no cabeçalho vai codificado: nunca vira outro cabeçalho.
        #expect(call.headers["Mcp-Param-Region"] == "=?base64?U8OjbyBQYXVsbw==?=")
        #expect(fake.requests[2].headers["Mcp-Param-Region"] == nil)
        let meta = try #require(call.params["_meta"] as? [String: Any])
        #expect(meta["io.modelcontextprotocol/protocolVersion"] as? String == "2026-07-28")
        // O Órbita não oferece ao servidor o modelo, os arquivos nem perguntas ao usuário.
        #expect((meta["io.modelcontextprotocol/clientCapabilities"] as? [String: Any])?.isEmpty == true)
        #expect((call.params["arguments"] as? [String: Any])?["query"] as? String == "select 1")
    }

    @Test("Servidor de antes: initialize, o aviso, a sessão em cada pedido e o DELETE no fim", arguments: [400, 404, 405, 200])
    func legacyServer(status: Int) async throws {
        let fake = FakeServer { request in
            if request.httpMethod == "DELETE" { return McpReply(status: 200) }
            switch request.method {
            case "server/discover": return FakeServer.error(status, code: -32601)
            case "initialize": return FakeServer.result(#"{"protocolVersion":"2025-06-18","capabilities":{}}"#, headers: ["mcp-session-id": "s1"])
            case "notifications/initialized": return McpReply(status: 202)
            case "tools/list":
                return request.params["cursor"] == nil
                    ? FakeServer.result(#"{"tools":[{"name":"a","inputSchema":{"type":"object"},"annotations":{"readOnlyHint":true}}],"nextCursor":"p2"}"#)
                    : FakeServer.result(#"{"tools":[{"name":"a"},{"name":"b"},{"name":"nome ruim"}],"nextCursor":"p2"}"#)
            default: return McpReply(status: 500)
            }
        }
        let session = try await fake.client.open(Self.server)
        let tools = try await session.tools()
        await session.close()
        // As páginas se juntam, sem repetir, e o cursor que volta ao mesmo lugar não vira laço.
        #expect(tools.map(\.name) == ["a", "b"] && tools.map(\.isRead) == [true, false])
        #expect(fake.methods == ["server/discover", "initialize", "notifications/initialized", "tools/list", "tools/list", ""])
        #expect(fake.requests[1].params["protocolVersion"] as? String == "2025-11-25")
        #expect(fake.requests[2].message["id"] == nil)
        for request in fake.requests.dropFirst(2) {
            #expect(request.headers["Mcp-Session-Id"] == "s1" && request.headers["MCP-Protocol-Version"] == "2025-06-18")
            #expect(request.headers["Mcp-Method"] == nil && request.params["_meta"] == nil)
        }
        #expect(fake.requests.last?.httpMethod == "DELETE")
    }

    @Test("Fora do ar, sem permissão, redirecionamento ou versão desconhecida não viram tentativa na versão antiga")
    func refusals() async throws {
        let cases: [(McpReply, String)] = [
            (McpReply(status: 503), "fora do ar"), (McpReply(status: 403), "permissão"), (McpReply(status: 429), "esperar"),
            (McpReply(status: 308), "endereço final"), (FakeServer.error(400, code: -32022, data: #"{"supported":["2030-01-01"]}"#), "versão"),
            (FakeServer.error(400, code: -32020), "recusou"),
        ]
        for (reply, reason) in cases {
            let fake = FakeServer { _ in reply }
            let problem = await #expect(throws: McpProblem.self) { _ = try await fake.client.open(Self.server) }
            #expect(problem?.text.contains(reason) == true && problem?.needsLogin == false, "\(reply.status)")
            #expect(fake.methods == ["server/discover"])
        }
    }

    @Test("O 401 diz onde entrar; o que o servidor escreve no erro vai à parte, nunca no texto que o modelo lê")
    func challenge() async throws {
        let header = #"Bearer error="invalid_token", resource_metadata="https://mcp.exemplo.com/.well-known/oauth-protected-resource/mcp", scope="db:read db:write""#
        let fake = FakeServer { _ in McpReply(status: 401, headers: ["www-authenticate": header]) }
        let problem = await #expect(throws: McpProblem.self) { _ = try await fake.client.open(Self.server) }
        #expect(problem?.kind == .needsLogin(McpChallenge(
            resourceMetadata: "https://mcp.exemplo.com/.well-known/oauth-protected-resource/mcp", scope: "db:read db:write"
        )))

        let refusing = FakeServer { $0.method == "server/discover" ? FakeServer.result(Self.modern) : FakeServer.error(400, code: -32602) }
        let session = try await refusing.client.open(Self.server)
        let listed = await #expect(throws: McpProblem.self) { _ = try await session.tools() }
        #expect(listed?.text == "o conector recusou o pedido." && listed?.detail == "não dá")
        // O erro de uma ferramenta volta como resultado: é texto de fora.
        #expect(try await session.call(Self.tool, arguments: Data("{}".utf8)) == ConnectorReply(text: "não\ndá", isError: true))
    }

    @Test("A ferramenta que pede confirmação do usuário não vale como feita")
    func inputRequired() async throws {
        let fake = FakeServer {
            $0.method == "server/discover" ? FakeServer.result(Self.modern) : FakeServer.result(#"{"resultType":"input_required","inputRequests":{}}"#)
        }
        let session = try await fake.client.open(Self.server)
        let problem = await #expect(throws: McpProblem.self) { _ = try await session.call(Self.tool, arguments: Data("{}".utf8)) }
        #expect(problem?.text.contains("confirmação") == true)
    }

    @Test("Eventos: junta as linhas de dados, ignora comentário e outros campos, e acha a mensagem que responde ao pedido")
    func events() {
        var events = McpEvents()
        var found: [String] = []
        for line in [": oi", "event: message", "id: 7", #"data: {"id":3,"#, #"data:"result":{}}"#, "", "", "data: x", ""] {
            if let event = events.add(line: line) { found.append(event) }
        }
        #expect(found == ["{\"id\":3,\n\"result\":{}}", "x"])
        #expect(McpMessage.answers(found[0], id: 3) && !McpMessage.answers(found[0], id: 4) && !McpMessage.answers("x", id: 3))
        #expect(!McpMessage.answers(#"{"id":3,"method":"ping"}"#, id: 3))
    }

    // MARK: Ferramentas

    private static func tool(_ json: String) throws -> ConnectorTool? {
        McpTools.tool(try #require(try JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any]))
    }

    @Test("Os argumentos viram uma linha cada, com o tipo e a descrição; os obrigatórios primeiro")
    func signature() throws {
        let tool = try #require(try Self.tool(#"""
            {"name":"list_tables","description":"Lists\n  all tables.","annotations":{"readOnlyHint":true},
             "inputSchema":{"type":"object","required":["project_id"],"$defs":{"Ordem":{"enum":["asc","desc"]}},"properties":{
               "schemas":{"type":"array","items":{"type":"string"},"description":"The schemas"},
               "project_id":{"type":"string","description":"The\nproject"},
               "ordem":{"$ref":"#/$defs/Ordem"},
               "filtro":{"type":"object","required":["a"],"properties":{"a":{"type":"integer"},"b":{"anyOf":[{"type":"string"},{"type":"null"}]}}}}}}
            """#))
        #expect(tool.summary == "Lists all tables." && tool.isRead)
        #expect(tool.arguments == """
            - project_id (string, obrigatório): The project
            - filtro ({ a: integer, b?: string | null }, opcional)
            - ordem ("asc" | "desc", opcional)
            - schemas (string[], opcional): The schemas
            """)
    }

    @Test("Sem a marca de leitura, conta como a que muda; um schema que aponta para si mesmo não trava; o longo perde as descrições")
    func oddTools() throws {
        #expect(try Self.tool(#"{"name":"x","annotations":{"destructiveHint":false}}"#)?.isRead == false)
        #expect(try Self.tool(#"{"name":"tem espaço"}"#) == nil)
        let loop = try Self.tool(##"{"name":"x","inputSchema":{"properties":{"no":{"$ref":"#/properties/no"}}}}"##)
        #expect(loop?.arguments == "- no (object, opcional)")

        let properties = (0..<40).map { #""campo\#($0)":{"type":"string","description":"\#(String(repeating: "a", count: 150))"}"# }
        let long = try #require(try Self.tool(#"{"name":"x","inputSchema":{"properties":{\#(properties.joined(separator: ","))}}}"#))
        #expect(long.arguments.count <= ConnectorLimits.maxSignature + 1 && long.arguments.contains("- campo0 (string, opcional)\n"))
    }

    @Test("O cabeçalho que a ferramenta pede só vale nas regras do protocolo; fora delas, a ferramenta fica de fora")
    func headerRules() throws {
        let good = try Self.tool(#"{"name":"x","inputSchema":{"properties":{"a":{"type":"object","properties":{"b":{"type":"boolean","x-mcp-header":"B"}}}}}}"#)
        #expect(good?.headers == [ConnectorTool.Header(name: "B", path: ["a", "b"])])
        for bad in [#"{"type":"string","x-mcp-header":"A\r\nX: 1"}"#, #"{"type":"number","x-mcp-header":"A"}"#, #"{"type":"string","x-mcp-header":""}"#] {
            #expect(try Self.tool(#"{"name":"x","inputSchema":{"properties":{"a":\#(bad)}}}"#) == nil)
        }
        #expect(McpTools.headerValue(at: ["a", "b"], in: ["a": ["b": true]]) == "true" && McpTools.headerValue(at: ["a"], in: ["a": 42]) == "42")
        #expect(McpTools.headerValue(at: ["a"], in: ["a": NSNull()]) == nil)
        #expect(McpTools.encoded("us-west1") == "us-west1" && McpTools.encoded("a\r\nX: 1").hasPrefix("=?base64?"))
        #expect(McpTools.encoded(" padded ") == "=?base64?IHBhZGRlZCA=?=")
        #expect(McpTools.encoded("=?base64?literal?=") == "=?base64?PT9iYXNlNjQ/bGl0ZXJhbD89?=")
    }

    @Test("O resultado em texto: o que não é texto fica só dito, e o estruturado vale quando não há texto")
    func results() throws {
        func text(_ json: String) throws -> String {
            McpTools.text(of: try #require(try JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any]))
        }
        #expect(try text(#"{"content":[{"type":"text","text":"a"},{"type":"image","mimeType":"image/png","data":"AAAA"},{"type":"resource","resource":{"uri":"x","text":"b"}}]}"#)
            == "a\n[image image/png, que o Órbita não mostra]\nb")
        #expect(try text(#"{"content":[],"structuredContent":{"b":1,"a":"x/y"}}"#) == #"{"a":"x/y","b":1}"#)
        #expect(try text("{}") == "")
    }

    // MARK: De verdade

    private static let isReal = ProcessInfo.processInfo.environment["ORBITA_REAL_MCP"] == "1"

    /// O pedido do teste sai com um nome genérico, e não com o do app.
    private static func anonymous(_ request: URLRequest) -> URLRequest {
        var request = request
        request.setValue("mcp-client", forHTTPHeaderField: "User-Agent")
        request.httpBody = request.httpBody.map {
            Data(String(decoding: $0, as: UTF8.self).replacingOccurrences(of: "Orbita", with: "mcp-client").utf8)
        }
        return request
    }

    private static var realClient: McpHTTPClient {
        let send = McpHTTPClient.ephemeralSend()
        return McpHTTPClient { try await send(anonymous($0), $1) }
    }

    /// Servidores abertos e sem login: só com `ORBITA_REAL_MCP=1`. Não chama o modelo.
    @Test("De verdade: lê as ferramentas de servidores MCP públicos", .enabled(if: isReal),
          arguments: ["https://mcp.deepwiki.com/mcp", "https://docs.mcp.cloudflare.com/mcp", "https://learn.microsoft.com/api/mcp"])
    func realServers(address: String) async throws {
        let session = try await Self.realClient.open(McpServer(url: try #require(URL(string: address))))
        let tools = try await session.tools()
        await session.close()
        print("REAL", address, tools.map { "\($0.name) [\($0.isRead ? "lê" : "muda")]\n\($0.arguments)" }.joined(separator: "\n"))
        #expect(!tools.isEmpty)
    }

    /// Até a porta: acha onde se entra no Supabase, sem cadastrar nada nem entrar.
    @Test("De verdade: o Supabase pede login, e o Órbita acha onde entrar com PKCE", .enabled(if: isReal))
    func realSupabase() async throws {
        let server = try #require(URL(string: SupabaseConnector.address(project: "", readOnly: true)))
        let send = ApiHTTPClient.ephemeralSend()
        let oauth = ConnectorOAuth(mcp: Self.realClient, send: { try await send(Self.anonymous($0)) })
        let plan = try await oauth.plan(for: server)
        print("REAL", plan)
        #expect(plan.authorization.scheme == "https" && plan.token.scheme == "https" && plan.registration != nil)
        // O login do Só leitura não grava: por isso mudar o endereço pede outro login.
        #expect(plan.scope?.contains("database:read") == true && plan.scope?.contains(":write") == false)
    }
}
