import Foundation
import Testing
@testable import OrbitaCore

/// As rotas de API: o caminho que o agente pede, a API escrita nos Ajustes, a ficha e o pedido de
/// chamada na saída do turno.
@Suite("Rotas de API: tipos")
struct ApiTypesTests {
    @Test("O caminho da chamada: começa por /, só trechos de URL; sem ?, #, trecho vazio no meio, . ou ..")
    func paths() {
        for good in ["/", "/api/mcp-admin/tasks", "/api/tasks/42", "/api/tasks/", "/v1/pedidos:buscar/abc-9_x%20y", "/api/@me"] {
            #expect(ApiPath.isValid(good), "\(good)")
        }
        for bad in ["", "api/tasks", "//api", "/api//tasks", "/api/../admin", "/api/./x", "/api/..", "/api/tasks?x=1", "/api/tasks#a",
                    "/api/ta sks", "/api/{id}", "/api/tasks\n", "/" + String(repeating: "a", count: ApiPath.maxLength)] {
            #expect(!ApiPath.isValid(bad), "\(bad)")
        }
    }

    @Test("A API escrita: nome curto, https (http só em localhost), cabeçalho e chave sem quebra de linha, notas até o limite")
    func draft() {
        let good = ApiServiceDraft(
            name: " Painel ", url: " https://painel.exemplo.com/ ", key: " abc123\n", notes: "  POST /api/tasks cria uma task.\n"
        ).normalized
        #expect(good.name == "painel" && good.url == "https://painel.exemplo.com" && good.key == "abc123")
        #expect(good.notes == "POST /api/tasks cria uma task.")
        #expect(good.problems.isEmpty)
        #expect(ApiServiceDraft(name: "local", url: "http://localhost:8080/api").problems.isEmpty)

        let refused: [(ApiServiceDraft, String)] = [
            (ApiServiceDraft(name: "tres_print", url: "https://a.com"), "O nome"),
            (ApiServiceDraft(name: "loja", url: "http://painel.exemplo.com"), "https://"),
            (ApiServiceDraft(name: "loja", url: "https://usuario:senha@painel.exemplo.com"), "https://"),
            (ApiServiceDraft(name: "loja", url: "https://painel.exemplo.com?x=1"), "https://"),
            (ApiServiceDraft(name: "loja", url: "https://a.com", keyHeader: "X Chave"), "cabeçalho"),
            (ApiServiceDraft(name: "loja", url: "https://a.com", keyPrefix: "Bearer\r\nX-Outro: 1 "), "antes da chave"),
            (ApiServiceDraft(name: "loja", url: "https://a.com", key: "abc\r\nX-Outro: 1"), "chave"),
            (ApiServiceDraft(name: "loja", url: "https://a.com", notes: String(repeating: "a", count: ApiService.maxNotes + 1)), "notas"),
        ]
        for (draft, reason) in refused {
            #expect(draft.problems.contains { $0.contains(reason) }, "\(draft.name) \(draft.url) → \(draft.problems)")
        }
    }

    @Test("A API gravada pelo primeiro build, com a lista de rotas, abre com as rotas nas notas")
    func oldService() throws {
        let json = #"""
            {"name":"painel","url":"https://painel.exemplo.com","keyHeader":"Authorization","keyPrefix":"Bearer ","hasKey":true,
             "routes":[{"method":"GET","path":"/api/tasks","summary":"Lista."},{"method":"PATCH","path":"/api/tasks/{id}","summary":""}],
             "createdAt":"2026-12-07T12:00:00Z"}
            """#
        let service = try OrbitaJSON.decode(ApiService.self, from: json)
        #expect(service.notes == "GET /api/tasks — Lista.\nPATCH /api/tasks/{id}")
        #expect(service.hasKey && service.url == "https://painel.exemplo.com")
        let again = try OrbitaJSON.decode(ApiService.self, from: OrbitaJSON.encode(service))
        #expect(again == service)
    }

    @Test("A ficha gravada antes das Rotas de API lê como nenhuma API; a do primeiro build, que marcava rotas, lê as APIs delas")
    func oldAgent() throws {
        let agent = Agent(id: AgentID("io"), planet: "Io", role: "Dev", context: "Você é o Io.", createdAt: Date(timeIntervalSince1970: 0))
        var object = try #require(try JSONSerialization.jsonObject(with: OrbitaJSON.encode(agent)) as? [String: Any])
        #expect(object.removeValue(forKey: "apis") != nil)
        let decoded = try OrbitaJSON.decode(Agent.self, from: try JSONSerialization.data(withJSONObject: object))
        #expect(decoded.apis.isEmpty && decoded == agent)

        object["skills"] = ["api"]
        object["apiRoutes"] = [
            ["api": "painel", "route": "PATCH /api/tasks/{id}"], ["api": "agenda", "route": "GET /x"], ["api": "painel", "route": "GET /api/tasks"],
        ]
        let legacy = try OrbitaJSON.decode(Agent.self, from: try JSONSerialization.data(withJSONObject: object))
        #expect(legacy.apis == ["agenda", "painel"])
    }

    @Test("Sem a habilidade, a ficha não leva API; a mesma duas vezes não passa; a proposta que tira a habilidade leva as APIs junto")
    func agentRules() {
        var agent = Agent(id: AgentID("io"), planet: "Io", role: "Dev", context: "Você é o Io.", skills: [.api], apis: ["painel"])
        let validator = AgentValidator()
        #expect(validator.validate(agent, existing: [agent], mode: .update).isEmpty)
        agent.apis = ["painel", "painel"]
        #expect(validator.validate(agent, existing: [agent], mode: .update).contains { $0.message.contains("duas vezes") })
        agent.apis = ["painel"]
        agent.skills = []
        #expect(validator.validate(agent, existing: [agent], mode: .update).contains { $0.field == "apis" })

        agent.skills = [.api, .web]
        #expect(AgentDraft(planet: "Io", role: "Dev", context: "Você é o Io.", skills: [.web]).applied(to: agent).apis.isEmpty)
        #expect(AgentDraft(planet: "Io", role: "Dev", context: "Você é o Io.", skills: [.web, .api]).applied(to: agent).apis == ["painel"])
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
