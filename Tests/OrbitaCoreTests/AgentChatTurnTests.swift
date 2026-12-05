import Foundation
import Testing
@testable import OrbitaCore

/// O turno do chat de um agente: a saída de sempre, a resposta e a mudança proposta, plana no schema.
@Suite("Chat do agente: o turno")
struct AgentChatTurnTests {
    private static func turn(edit: String) -> String {
        """
        {"reply":"Feito.","verdict":"ignored","confidence":"high","summary":"Conversa","steps":[],"rulesApplied":[],"outputs":[],"edit":\(edit)}
        """
    }

    private static let noEdit = #"{"change":false,"instructions":"","autonomy":"","replaceRules":false,"rules":[]}"#

    @Test("Sem mudança, o turno é a resposta e a saída de sempre")
    func plain() throws {
        let turn = try OrbitaJSON.decode(AgentChatTurn.self, from: Self.turn(edit: Self.noEdit))
        #expect(turn.reply == "Feito.")
        #expect(turn.output.verdict == .ignored)
        #expect(turn.edit == nil)
    }

    @Test("A mudança plana vira AgentSelfEdit: texto vazio e autonomia vazia mantêm; replaceRules troca a lista")
    func edit() throws {
        let full = try OrbitaJSON.decode(AgentChatTurn.self, from: Self.turn(edit: """
            {"change":true,"instructions":"  Você resume só a Loja.  ","autonomy":"act","replaceRules":true,"rules":[{"kind":"ignore","text":"Ignore figurinhas"}]}
            """))
        #expect(full.edit == AgentSelfEdit(
            instructions: "Você resume só a Loja.", autonomy: .act, rules: [.init(kind: .ignore, text: "Ignore figurinhas")]
        ))
        let onlyRules = try OrbitaJSON.decode(AgentChatTurn.self, from: Self.turn(edit: """
            {"change":true,"instructions":"","autonomy":"","replaceRules":true,"rules":[]}
            """))
        // Lista vazia com replaceRules: tira todas as regras ativas.
        #expect(onlyRules.edit == AgentSelfEdit(rules: []))
        // "change" sem nada que mude não é proposta.
        let empty = try OrbitaJSON.decode(AgentChatTurn.self, from: Self.turn(edit: """
            {"change":true,"instructions":"","autonomy":"","replaceRules":false,"rules":[{"kind":"create","text":"x"}]}
            """))
        #expect(empty.edit == nil)
        #expect(throws: DecodingError.self) {
            try OrbitaJSON.decode(AgentChatTurn.self, from: Self.turn(edit: """
                {"change":true,"instructions":"","autonomy":"tudo","replaceRules":false,"rules":[]}
                """))
        }
    }

    @Test("Aplicar mantém o id da regra igual, as desligadas e o resto do manifesto")
    func applied() {
        let kept = Rule(kind: .create, text: "Crie tarefa de orçamento", origin: .lume)
        let dropped = Rule(kind: .ignore, text: "Ignore bom dia")
        let off = Rule(kind: .ignore, text: "Ignore memes", isEnabled: false)
        var manifest = AgentManifest(
            id: AgentID("vega"), planet: "Vega", planetMeaning: "", role: "Resume", summary: "", orbit: .comunicacao,
            trigger: .manual, sources: [], filters: [], rules: [kept, dropped, off], sensitivity: .balanced,
            model: ModelRef(provider: .anthropic, model: "claude-sonnet-5-5"), autonomy: .suggest,
            permissions: [.createNotes], outputs: [.summary], isEnabled: true, isNative: false,
            createdAt: Date(timeIntervalSince1970: 0), updatedAt: Date(timeIntervalSince1970: 0)
        )
        manifest.instructions = "antigas"
        let edit = AgentSelfEdit(rules: [.init(kind: .create, text: "Crie tarefa de orçamento"), .init(kind: .condition, text: " Só da Loja "), .init(kind: .create, text: "  ")])
        let edited = edit.applied(to: manifest)
        #expect(edited.rules.count == 3)
        #expect(edited.rules[0] == kept)
        #expect(edited.rules[1].kind == .condition && edited.rules[1].text == "Só da Loja" && edited.rules[1].origin == .user)
        #expect(edited.rules[2] == off)
        #expect(edited.instructions == "antigas")
        #expect(edited.autonomy == .suggest)
        #expect(AgentSelfEdit(autonomy: .act).applied(to: manifest).rules == manifest.rules)
    }

    @Test("O schema é o da saída, mais reply e edit obrigatórios; com ferramentas, também o acted e a ação")
    func schema() throws {
        for tools in [false, true] {
            let data = Data(AgentChatTurn.jsonSchema(tools: tools).utf8)
            let root = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
            let required = try #require(root["required"] as? [String])
            #expect(required.first == "reply" && required.last == "edit")
            #expect(Set(required) == ["reply", "verdict", "confidence", "summary", "steps", "rulesApplied", "outputs", "edit"])
            let properties = try #require(root["properties"] as? [String: Any])
            let verdicts = try #require((properties["verdict"] as? [String: Any])?["enum"] as? [String])
            #expect(verdicts.contains("acted") == tools)
            let edit = try #require(properties["edit"] as? [String: Any])
            #expect(edit["additionalProperties"] as? Bool == false)
            #expect(Set(edit["required"] as? [String] ?? []) == ["change", "instructions", "autonomy", "replaceRules", "rules"])
        }
    }
}
