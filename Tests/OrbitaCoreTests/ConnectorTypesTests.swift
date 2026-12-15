import Foundation
import Testing
@testable import OrbitaCore

/// Os conectores: o endereço, o conector escrito nos Ajustes, o do Supabase, a ficha e o pedido de
/// uso na saída do turno.
@Suite("Conectores: tipos")
struct ConnectorTypesTests {
    @Test("O endereço: https (http só neste Mac), com consulta, sem senha nem #; o servidor é o endereço sem a consulta")
    func addresses() {
        for good in ["https://mcp.supabase.com/mcp", "https://mcp.supabase.com/mcp?project_ref=abc&read_only=true", "http://localhost:54321/mcp"] {
            #expect(Connector.isAddress(good), "\(good)")
        }
        for bad in ["", "mcp.supabase.com", "http://mcp.supabase.com/mcp", "https://a:b@mcp.supabase.com/mcp", "https://mcp.supabase.com/mcp#x",
                    "file:///etc/passwd", "npx -y @supabase/mcp"] {
            #expect(!Connector.isAddress(bad), "\(bad)")
        }
        #expect(Connector.server(of: "https://MCP.supabase.com/mcp?read_only=true") == "https://mcp.supabase.com/mcp")
        #expect(Connector.server(of: "https://mcp.supabase.com/outro") != Connector.server(of: "https://mcp.supabase.com/mcp"))
        #expect(Connector.keychainAccount("supabase") == "mcp.supabase")
    }

    @Test("O conector escrito: nome curto, endereço que serve, chave sem quebra de linha; a chave só conta quando é com chave")
    func draft() {
        let good = ConnectorDraft(name: " Supabase ", url: " https://mcp.supabase.com/mcp/ ", auth: .key, key: " sbp_1\n", notes: " Loja. ").normalized
        #expect(good == ConnectorDraft(name: "supabase", url: "https://mcp.supabase.com/mcp/", auth: .key, key: "sbp_1", notes: "Loja."))
        #expect(good.problems.isEmpty)
        #expect(ConnectorDraft(name: "a", url: "https://a.com", auth: .login, key: "sobra").normalized.key == nil)
        #expect(ConnectorDraft(name: "a", url: "https://a.com", auth: .key, key: "  ").normalized.key == nil)

        let refused: [(ConnectorDraft, String)] = [
            (ConnectorDraft(name: "meu_banco", url: "https://a.com"), "O nome"),
            (ConnectorDraft(name: "a", url: "http://a.com"), "https://"),
            (ConnectorDraft(name: "a", url: "https://a.com", auth: .key, key: "x\r\nX-Outro: 1"), "chave"),
            (ConnectorDraft(name: "a", url: "https://a.com", notes: String(repeating: "a", count: Connector.maxNotes + 1)), "notas"),
        ]
        for (draft, reason) in refused {
            #expect(draft.problems.contains { $0.contains(reason) }, "\(draft.name) \(draft.url) → \(draft.problems)")
        }
    }

    @Test("O endereço do Supabase leva o projeto e o só leitura")
    func supabase() {
        #expect(SupabaseConnector.address(project: " abc123 ", readOnly: true) == "https://mcp.supabase.com/mcp?project_ref=abc123&read_only=true")
        #expect(SupabaseConnector.address(project: "", readOnly: true) == "https://mcp.supabase.com/mcp?read_only=true")
        #expect(SupabaseConnector.address(project: "", readOnly: false) == "https://mcp.supabase.com/mcp")
        #expect(SupabaseConnector.isProject("abc123") && !SupabaseConnector.isProject("abc&read_only=false") && !SupabaseConnector.isProject(""))
    }

    @Test("A ficha gravada antes dos conectores abre sem nenhum; a nova volta igual")
    func oldAgent() throws {
        let agent = Agent(
            id: AgentID("io"), planet: "Io", role: "Dev", context: "Você é o Io.", skills: [.connectors],
            createdAt: Date(timeIntervalSince1970: 0), connectors: [AgentConnector(name: "supabase", canChange: true)]
        )
        #expect(try OrbitaJSON.decode(Agent.self, from: OrbitaJSON.encode(agent)) == agent)
        var object = try #require(try JSONSerialization.jsonObject(with: OrbitaJSON.encode(agent)) as? [String: Any])
        #expect(object.removeValue(forKey: "connectors") != nil)
        #expect(try OrbitaJSON.decode(Agent.self, from: try JSONSerialization.data(withJSONObject: object)).connectors.isEmpty)
        // Marcado sem dizer o acesso, só consulta.
        #expect(!AgentConnector(name: "supabase").canChange)
    }

    @Test("Sem a habilidade, a ficha não leva conector; o mesmo duas vezes não passa; a proposta que tira a habilidade leva os conectores junto")
    func agentRules() {
        var agent = Agent(
            id: AgentID("io"), planet: "Io", role: "Dev", context: "Você é o Io.", skills: [.connectors], connectors: [AgentConnector(name: "supabase")]
        )
        let validator = AgentValidator()
        #expect(validator.validate(agent, existing: [agent], mode: .update).isEmpty)
        agent.connectors = [AgentConnector(name: "supabase"), AgentConnector(name: "supabase", canChange: true)]
        #expect(validator.validate(agent, existing: [agent], mode: .update).contains { $0.message.contains("duas vezes") })
        agent.connectors = [AgentConnector(name: "supabase")]
        agent.skills = []
        #expect(validator.validate(agent, existing: [agent], mode: .update).contains { $0.field == "connectors" })

        agent.skills = [.connectors, .web]
        #expect(AgentDraft(planet: "Io", role: "Dev", context: "Você é o Io.", skills: [.web]).applied(to: agent).connectors.isEmpty)
        #expect(AgentDraft(planet: "Io", role: "Dev", context: "Você é o Io.", skills: [.connectors]).applied(to: agent).connectors == agent.connectors)
    }

    @Test("O pedido de uso na saída: sem a lista, nenhum; os argumentos podem faltar; sem conector, o item sai")
    func output() throws {
        let output = try OrbitaJSON.decode(TurnOutput.self, from: #"""
            {"messages":[],"connectorCalls":[
                {"connector":"supabase","tool":"execute_sql","arguments":"{\"query\":\"select 1\"}"},
                {"connector":"supabase","tool":"list_tables"},
                {"connector":" ","tool":"list_tables","arguments":""}
            ],"memory":{"update":false,"text":""}}
            """#)
        #expect(output.connectorCalls == [
            TurnOutput.ConnectorCall(connector: "supabase", tool: "execute_sql", arguments: #"{"query":"select 1"}"#),
            TurnOutput.ConnectorCall(connector: "supabase", tool: "list_tables", arguments: ""),
        ])
        #expect(try OrbitaJSON.decode(TurnOutput.self, from: #"{"messages":[],"memory":{"update":false,"text":""}}"#).connectorCalls.isEmpty)
        #expect(TurnOutput.jsonSchema.contains(#""connectorCalls""#))
    }
}
