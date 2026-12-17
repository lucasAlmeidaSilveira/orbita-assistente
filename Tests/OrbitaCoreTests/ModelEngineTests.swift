import Foundation
import Testing
@testable import OrbitaCore

@Suite("Kaggle: o estado e o que o usuário digita")
struct ModelEngineTests {
    @Test("O endereço é guardado sem barra nem /v1, e só com https", arguments: [
        ("https://um-dois.trycloudflare.com", "https://um-dois.trycloudflare.com"),
        ("  https://Um-Dois.trycloudflare.com/v1/ ", "https://um-dois.trycloudflare.com"),
        ("um.trycloudflare.com", "https://um.trycloudflare.com"),
        ("http://127.0.0.1:11434/", "http://127.0.0.1:11434"),
        ("http://um.trycloudflare.com", nil), ("https://a:b@c.com", nil), ("https://a.com/?x=1", nil), ("ftp://a.com", nil), ("", nil), ("https://", nil),
    ] as [(String, String?)])
    func address(typed: String, saved: String?) {
        #expect(KaggleStatus.normalizedAddress(typed) == saved)
    }

    @Test("O token e o modelo que não servem são recusados antes de ir a algum lugar")
    func draft() {
        func problem(_ address: String = "https://a.com", _ model: String = "qwen2.5-coder:14b", _ token: String? = "abc", has: Bool = false) -> KaggleDraft.Problem? {
            KaggleDraft(address: address, model: model, token: token).problem(hasToken: has)
        }
        #expect(problem() == nil)
        #expect(problem("http://a.com") == .address)
        #expect(problem("https://a.com", "qwen; rm -rf") == .model)
        #expect(problem("https://a.com", "m", "com espaço") == .token)
        #expect(problem("https://a.com", "m", "a\r\nX-Outro: 1") == .token)
        #expect(problem("https://a.com", "m", nil) == .missingToken)
        #expect(problem("https://a.com", "m", nil, has: true) == nil)
    }

    @Test("Fora do ar, a escolha fica, mas os turnos saem pelo Claude")
    func use() {
        var status = KaggleStatus(isSelected: true, address: "https://a.com", hasToken: true)
        #expect(status.isInUse)
        status.health = .offline
        #expect(!status.isInUse && status.isFallingBack && status.text == "Fora do ar")
        status.isSelected = false
        #expect(!status.isFallingBack)
        #expect(!KaggleStatus(isSelected: true, address: "https://a.com").isInUse)
    }

    @Test("O Kaggle responde no lugar do modelo da ficha, sem esforço; o id volta ao nome do Ollama")
    func model() {
        let wanted = ModelRef(provider: .anthropic, model: "claude-opus-5-5", effort: .high)
        #expect(ModelEngine.claude.model(for: wanted) == wanted)
        let local = ModelEngine.kaggle(model: "qwen2.5-coder:14b").model(for: wanted)
        #expect(local.model == "kaggle:qwen2.5-coder:14b" && local.effort == nil)
        #expect(KaggleStatus.modelName(of: local.model) == "qwen2.5-coder:14b")
        #expect(KaggleStatus.modelName(of: "claude-opus-5-5") == nil)
    }
}

@Suite("Turno enxuto: o schema")
struct LeanSchemaTests {
    private static func parsed(_ schema: String) throws -> [String: Any] {
        try #require(try JSONSerialization.jsonObject(with: Data(schema.utf8)) as? [String: Any])
    }

    private static func fields(_ schema: String) throws -> Set<String> {
        Set(try #require(parsed(schema)["properties"] as? [String: Any]).keys)
    }

    private static var everything: LeanTurn {
        var turn = LeanTurn()
        turn.parts = Set(LeanPart.allCases)
        turn.conversations = ["c1", "c2"]
        turn.untitled = ["c2"]
        turn.demands = ["d1"]
        turn.colleagues = ["Titã"]
        turn.quotes = ["m1"]
        turn.repositories = ["loja"]
        turn.working = ["d1"]
        turn.reviewing = ["d1"]
        turn.databases = ["erp"]
        turn.apis = ["painel"]
        turn.connectors = ["supabase"]
        turn.connectorTools = ["list_tables"]
        turn.openSkills = ["guia"]
        turn.openFiles = ["a2"]
        turn.installed = ["guia"]
        return turn
    }

    @Test("O turno simples só pode falar, abrir demanda, propor e lembrar; com cada parte, entra o campo dela")
    func fields() throws {
        var plain = LeanTurn()
        plain.conversations = ["c1"]
        #expect(try Self.fields(TurnOutput.leanSchema(plain)) == ["messages", "newDemands", "proposals", "memory"])
        #expect(try Self.parsed(TurnOutput.leanSchema(plain))["required"] as? [String] == ["messages", "memory"])
        #expect(try Self.fields(TurnOutput.leanSchema(Self.everything)) == [
            "messages", "open", "queries", "calls", "connectorCalls", "logs", "reviews", "demandUpdates", "newDemands", "newConversations",
            "proposals", "pullRequests", "titles", "memory",
        ])
        // A habilidade sem o que usar (nenhum banco na ficha) não abre campo.
        plain.parts = Set(LeanPart.allCases)
        #expect(try Self.fields(TurnOutput.leanSchema(plain)) == ["messages", "newDemands", "proposals", "memory"])
    }

    @Test("As mensagens vêm primeiro e a memória por último, e só existem as referências e os nomes do turno")
    func order() throws {
        let schema = TurnOutput.leanSchema(Self.everything)
        let messages = try #require(schema.range(of: #""messages":{"#)), memory = try #require(schema.range(of: #""memory":{"#))
        let updates = try #require(schema.range(of: #""demandUpdates":{"#))
        #expect(messages.lowerBound < updates.lowerBound && updates.lowerBound < memory.lowerBound)
        #expect(schema.contains(#""conversation":{"type":"string","enum":["c1","c2"]}"#))
        #expect(schema.contains(#""mentions":{"type":"array","items":{"type":"string","enum":["Titã"]}}"#))
        // Um nome com aspas não quebra o schema.
        var turn = Self.everything
        turn.colleagues = ["Ti\"tã\\", "Io"]
        #expect(throws: Never.self) { try Self.parsed(TurnOutput.leanSchema(turn)) }
    }

    @Test("O que o schema enxuto deixa escrever é um turno que o Órbita lê, com cada campo no lugar")
    func decodes() throws {
        let output = try OrbitaJSON.decode(TurnOutput.self, from: """
        {"messages":[{"conversation":"c1","text":"oi","mentions":[]}],"queries":[{"database":"erp","sql":"SELECT 1"}],
         "demandUpdates":[{"demand":"d1","state":"done","comment":"feito"}],"newDemands":[{"title":"t","details":"d","priority":"high"}],
         "proposals":[{"kind":"decision","conversation":"c1","text":"Vamos?","recommendation":""}],"memory":{"update":false,"text":""}}
        """)
        #expect(output.messages.first?.text == "oi")
        #expect(output.queries.first?.sql == "SELECT 1")
        #expect(output.demandUpdates.count == 1 && output.newDemands.count == 1 && output.proposals.count == 1)
        let least = try OrbitaJSON.decode(TurnOutput.self, from: #"{"messages":[],"memory":{"update":false,"text":""}}"#)
        #expect(least.messages.isEmpty && least.open.isEmpty)
    }

    @Test("A rodada do Lume: ler, responder e agir, nessa ordem, só com o que existe")
    func lume() throws {
        let schema = ReceptionTurn.leanSchema(agents: ["Titã"], demands: ["d4"], openFiles: ["a2"], files: ["a1", "a2"], images: [], installed: [])
        #expect(try Self.fields(schema) == ["read", "reply", "actions"])
        let read = try #require(schema.range(of: #""read":{"#)), reply = try #require(schema.range(of: #""reply":{"#)), actions = try #require(schema.range(of: #""actions":{"#))
        #expect(read.lowerBound < reply.lowerBound && reply.lowerBound < actions.lowerBound)
        for kind in ["askAgent", "createDemand", "updateDemand", "createAgent", "editAgent", "editManual"] {
            #expect(schema.contains(#"{"const":"\#(kind)"}"#))
        }
        #expect(!schema.contains("images"))
        let empty = ReceptionTurn.leanSchema(agents: [], demands: [], openFiles: [], files: [], images: [], installed: [])
        #expect(!empty.contains("askAgent") && !empty.contains("editAgent") && !empty.contains("updateDemand"))

        let turn = try OrbitaJSON.decode(ReceptionTurn.self, from: """
        {"read":{"kind":"none"},"reply":"Pedi à Titã.","actions":[{"kind":"askAgent","agent":"Titã","request":"Leia","deliver":"um resumo","limits":""},
         {"kind":"updateDemand","demand":"d4","priority":"","agent":"","state":"done"}]}
        """)
        #expect(turn.reply == "Pedi à Titã." && turn.actions.count == 2)
    }
}
