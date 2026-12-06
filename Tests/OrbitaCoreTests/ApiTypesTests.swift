import Foundation
import Testing
@testable import OrbitaCore

/// As rotas de API: o caminho que se cadastra, o que casa com ele, a API escrita nos Ajustes, a
/// ficha e o pedido de chamada na saída do turno.
@Suite("Rotas de API: tipos")
struct ApiTypesTests {
    @Test("O caminho da rota: começa por /, trechos de URL ou um nome entre chaves; sem ?, #, trecho vazio, . ou ..")
    func paths() {
        #expect(ApiRoute.segments(of: "/api/mcp-admin/tasks/{id}") == [.literal("api"), .literal("mcp-admin"), .literal("tasks"), .parameter("id")])
        #expect(ApiRoute.segments(of: "/") == [])
        #expect(ApiRoute.segments(of: "/v1/pedidos:buscar/{pedido_id}") != nil)
        for bad in ["api/tasks", "/api//tasks", "/api/tasks/", "/api/../admin", "/api/./x", "/api/tasks?x=1", "/api/tasks#a",
                    "/api/{id x}", "/api/{1id}", "/api/ta sks", "/api/{id}{x}", "/" + String(repeating: "a", count: 300)] {
            #expect(ApiRoute.segments(of: bad) == nil, "\(bad)")
        }
    }

    @Test("A chamada casa com a rota: os trechos fixos iguais e cada nome entre chaves preenchido por um trecho")
    func matching() {
        let route = ApiRoute(method: .patch, path: "/api/tasks/{id}")
        #expect(route.matches("/api/tasks/42"))
        #expect(route.matches("/api/tasks/abc-9_x%20y"))
        for other in ["/api/tasks", "/api/tasks/42/apagar", "/api/tasks/", "/api/tasks/..", "/api/tasks/.", "/api/Tasks/42",
                      "/api/tasks/4 2", "/api/tasks/42?x=1", "api/tasks/42", "//api/tasks/42"] {
            #expect(!route.matches(other), "\(other)")
        }
        #expect(ApiRoute(method: .get, path: "/").matches("/"))
    }

    @Test("A API escrita: nome curto, https (http só em localhost), cabeçalho e chave sem quebra de linha, rotas que servem")
    func draft() {
        let good = ApiServiceDraft(
            name: " Painel ", url: " https://painel.exemplo.com/ ", key: " abc123\n",
            routes: [
                ApiRoute(method: .patch, path: " /api/tasks/{id} ", summary: "Muda\n o estado"),
                ApiRoute(method: .get, path: "/api/tasks"),
            ]
        ).normalized
        #expect(good.name == "painel" && good.url == "https://painel.exemplo.com" && good.key == "abc123")
        #expect(good.routes.map(\.id) == ["GET /api/tasks", "PATCH /api/tasks/{id}"])
        #expect(good.routes.last?.summary == "Muda o estado")
        #expect(good.problems.isEmpty)
        #expect(ApiServiceDraft(name: "local", url: "http://localhost:8080/api", routes: [ApiRoute(method: .get, path: "/x")]).problems.isEmpty)

        let route = [ApiRoute(method: .get, path: "/x")]
        let refused: [(ApiServiceDraft, String)] = [
            (ApiServiceDraft(name: "tres_print", url: "https://a.com", routes: route), "O nome"),
            (ApiServiceDraft(name: "loja", url: "http://painel.exemplo.com", routes: route), "https://"),
            (ApiServiceDraft(name: "loja", url: "https://usuario:senha@painel.exemplo.com", routes: route), "https://"),
            (ApiServiceDraft(name: "loja", url: "https://painel.exemplo.com?x=1", routes: route), "https://"),
            (ApiServiceDraft(name: "loja", url: "https://a.com", keyHeader: "X Chave", routes: route), "cabeçalho"),
            (ApiServiceDraft(name: "loja", url: "https://a.com", keyPrefix: "Bearer\r\nX-Outro: 1 ", routes: route), "antes da chave"),
            (ApiServiceDraft(name: "loja", url: "https://a.com", key: "abc\r\nX-Outro: 1", routes: route), "chave"),
            (ApiServiceDraft(name: "loja", url: "https://a.com"), "pelo menos uma rota"),
            (ApiServiceDraft(name: "loja", url: "https://a.com", routes: [ApiRoute(method: .get, path: "/x?y=1")]), "não serve"),
            (ApiServiceDraft(name: "loja", url: "https://a.com", routes: route + route), "duas vezes"),
            (ApiServiceDraft(
                name: "loja", url: "https://a.com", routes: (0...ApiService.maxRoutes).map { ApiRoute(method: .get, path: "/r\($0)") }
            ), "no máximo"),
        ]
        for (draft, reason) in refused {
            #expect(draft.problems.contains { $0.contains(reason) }, "\(draft.name) \(draft.url) → \(draft.problems)")
        }
    }

    @Test("A ficha gravada antes das Rotas de API lê como nenhuma rota")
    func oldAgent() throws {
        let agent = Agent(id: AgentID("io"), planet: "Io", role: "Dev", context: "Você é o Io.", createdAt: Date(timeIntervalSince1970: 0))
        var object = try #require(try JSONSerialization.jsonObject(with: OrbitaJSON.encode(agent)) as? [String: Any])
        #expect(object.removeValue(forKey: "apiRoutes") != nil)
        let decoded = try OrbitaJSON.decode(Agent.self, from: try JSONSerialization.data(withJSONObject: object))
        #expect(decoded.apiRoutes.isEmpty && decoded == agent)
    }

    @Test("Sem a habilidade, a ficha não leva rota; a mesma duas vezes não passa; a proposta que tira a habilidade leva as rotas junto")
    func agentRules() {
        let route = AgentApiRoute(api: "painel", route: "POST /api/tasks")
        var agent = Agent(id: AgentID("io"), planet: "Io", role: "Dev", context: "Você é o Io.", skills: [.api], apiRoutes: [route])
        let validator = AgentValidator()
        #expect(validator.validate(agent, existing: [agent], mode: .update).isEmpty)
        agent.apiRoutes = [route, route]
        #expect(validator.validate(agent, existing: [agent], mode: .update).contains { $0.message.contains("duas vezes") })
        agent.apiRoutes = [route]
        agent.skills = []
        #expect(validator.validate(agent, existing: [agent], mode: .update).contains { $0.field == "apiRoutes" })

        agent.skills = [.api, .web]
        #expect(AgentDraft(planet: "Io", role: "Dev", context: "Você é o Io.", skills: [.web]).applied(to: agent).apiRoutes.isEmpty)
        #expect(AgentDraft(planet: "Io", role: "Dev", context: "Você é o Io.", skills: [.web, .api]).applied(to: agent).apiRoutes == [route])
    }

    @Test("O pedido de chamada na saída: consulta e corpo podem faltar; sem API, o item sai; o schema pede o método da lista")
    func output() throws {
        let output = try OrbitaJSON.decode(TurnOutput.self, from: #"""
            {"messages":[],"calls":[
                {"api":"painel","method":"PATCH","path":"/api/tasks/42","query":"","body":"{\"estado\":\"feito\"}"},
                {"api":"painel","method":"GET","path":"/api/tasks"},
                {"api":"  ","method":"GET","path":"/x","query":"","body":""}
            ],"memory":{"update":false,"text":""}}
            """#)
        #expect(output.calls == [
            TurnOutput.Call(api: "painel", method: .patch, path: "/api/tasks/42", body: #"{"estado":"feito"}"#),
            TurnOutput.Call(api: "painel", method: .get, path: "/api/tasks"),
        ])
        #expect(try OrbitaJSON.decode(TurnOutput.self, from: #"{"messages":[],"memory":{"update":false,"text":""}}"#).calls.isEmpty)
        #expect(TurnOutput.jsonSchema.contains(#""method":{"enum":["GET","POST","PUT","PATCH","DELETE"]}"#))
    }
}
