import Foundation
import Testing
import OrbitaCore
@testable import OrbitaRuntime

/// Os schemas da saída estruturada que vão à API. Escolhas (`anyOf`) aninhadas fazem a gramática
/// compilada estourar ("The compiled grammar is too large"): o do Lume tem uma só, no rascunho.
@Suite("Schemas da saída estruturada")
struct SchemaShapeTests {
    static let all: [(name: String, model: String, schema: String)] = [
        ("lume", ModelCatalog.lume.model, LumeTurn.jsonSchema),
        ("lume-conversa", ModelCatalog.lumeConversation.model, LumeAssistantTurn.jsonSchema),
        ("agente", "claude-haiku-5-5", AgentOutput.jsonSchema),
        ("agente-ferramentas", "claude-sonnet-5-5", AgentOutput.toolsJSONSchema),
        ("agente-chat", "claude-haiku-5-5", AgentChatTurn.jsonSchema(tools: false)),
        ("agente-ferramentas-chat", "claude-sonnet-5-5", AgentChatTurn.jsonSchema(tools: true)),
        ("nomes", ModelCatalog.planetNames.model, PlanetNameSearch.pickSchema),
        ("regra", "claude-sonnet-5-5", RuntimeService.RuleDraft.schema),
    ]

    @Test("Todos são JSON válido")
    func parse() throws {
        for entry in Self.all {
            #expect((try? JSONSerialization.jsonObject(with: Data(entry.schema.utf8))) != nil, "\(entry.name)")
        }
    }

    @Test("Os do planeta com ferramentas e do chat seguem as regras da saída estruturada: todo objeto fechado e com tudo obrigatório")
    func toolAndChatShapes() throws {
        func check(_ node: Any, path: String) {
            if let object = node as? [String: Any] {
                if object["type"] as? String == "object", let properties = object["properties"] as? [String: Any] {
                    #expect(object["additionalProperties"] as? Bool == false, "\(path)")
                    #expect(Set(object["required"] as? [String] ?? []) == Set(properties.keys), "\(path)")
                }
                for (key, value) in object { check(value, path: path + "." + key) }
            } else if let list = node as? [Any] {
                for (index, value) in list.enumerated() { check(value, path: path + "[\(index)]") }
            }
        }
        for schema in [AgentOutput.toolsJSONSchema, AgentChatTurn.jsonSchema(tools: false), AgentChatTurn.jsonSchema(tools: true)] {
            check(try JSONSerialization.jsonObject(with: Data(schema.utf8)), path: "$")
            // Nenhuma escolha a mais que as do schema da decisão: a ação entra na escolha das saídas.
            let choices = { (text: String) in text.components(separatedBy: "\"anyOf\"").count - 1 }
            #expect(choices(schema) == choices(AgentOutput.jsonSchema))
        }
    }

    @Test("O do Lume é plano: uma escolha só, a do rascunho")
    func lumeIsFlat() {
        for schema in [LumeTurn.jsonSchema, LumeAssistantTurn.jsonSchema] {
            #expect(schema.components(separatedBy: "\"anyOf\"").count - 1 == 1)
            #expect(!schema.contains("\"format\""))
        }
    }

    @Test("O da conversa tem todos os tipos de ação e decodifica uma resposta com leitura e ação")
    func assistantShape() throws {
        let schema = try #require(try JSONSerialization.jsonObject(with: Data(LumeAssistantTurn.jsonSchema.utf8)) as? [String: Any])
        let properties = try #require(schema["properties"] as? [String: Any])
        let actions = try #require(properties["actions"] as? [String: Any])
        let item = try #require(actions["items"] as? [String: Any])
        let fields = try #require(item["properties"] as? [String: Any])
        let kind = try #require(fields["kind"] as? [String: Any])
        #expect(kind["enum"] as? [String] == LumeAction.Kind.allCases.map(\.rawValue))
        #expect(Set(try #require(schema["required"] as? [String])) == Set(properties.keys))

        let json = """
        { "text": "Proponho pausar.", "read": { "kind": "none", "agent": "", "search": "", "days": 0 },
          "actions": [{ "kind": "pauseAgent", "agent": "kepler", "target": "", "carries": "", "text": "", "number": 0, "flag": false }],
          "draft": null, "connections": [], "replies": [], "nameOptions": [], "tool": "none", "idea": "" }
        """
        let turn = try OrbitaJSON.decode(LumeAssistantTurn.self, from: json)
        #expect(turn.actions == [LumeAction(kind: .pauseAgent, agent: "kepler")])
        #expect(turn.read == .none)
        #expect(turn.creation.draft == nil)
    }

    @Test("A forma plana do gatilho, do filtro e da fonte vazia decodifica no rascunho de sempre")
    func flatDecodes() throws {
        let json = """
        { "planet": "Draugr", "planetMeaning": "Orbita um pulsar.", "planetSource": "", "role": "Radar", "summary": "Avisa.",
          "orbit": "comunicacao", "trigger": { "kind": "event", "event": "message", "cron": "", "seconds": 0 },
          "sources": ["whatsapp"],
          "filters": [
            { "type": "chat", "contact": "1@g.us", "senders": [], "keyword": "" },
            { "type": "keyword", "contact": "", "senders": [], "keyword": "atraso" }
          ],
          "rules": [], "sensitivity": "balanced", "model": { "provider": "anthropic", "model": "claude-haiku-5-5" },
          "autonomy": "observe", "permissions": ["readMessages", "notify"], "outputs": ["alert"],
          "inferredFields": [], "openQuestions": [] }
        """
        let draft = try OrbitaJSON.decode(AgentManifestDraft.self, from: json)
        #expect(draft.trigger == .event(.message))
        #expect(draft.filters == [.chat("1@g.us"), .keyword("atraso")])
        #expect(draft.planetSource == nil)

        let schedule = try OrbitaJSON.decode(Trigger.self, from: #"{ "kind": "schedule", "event": "tick", "cron": "0 18 * * 5", "seconds": 0 }"#)
        #expect(schedule == .schedule(cron: "0 18 * * 5"))
        let manual = try OrbitaJSON.decode(Trigger.self, from: #"{ "kind": "manual", "event": "tick", "cron": "", "seconds": 0 }"#)
        #expect(manual == .manual)
        // A forma do contrato continua valendo.
        #expect(try OrbitaJSON.decode(Trigger.self, from: #"{ "event": "task" }"#) == .event(.task))
    }

    /// Grava os schemas para `Scripts/check-schemas.sh` conferir na API de verdade.
    @Test("Grava os schemas", .enabled(if: ProcessInfo.processInfo.environment["ORBITA_DUMP_SCHEMAS"] != nil))
    func dump() throws {
        let folder = URL(fileURLWithPath: try #require(ProcessInfo.processInfo.environment["ORBITA_DUMP_SCHEMAS"]))
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        for entry in Self.all {
            try entry.schema.write(to: folder.appendingPathComponent("\(entry.name).\(entry.model).json"), atomically: true, encoding: .utf8)
        }
    }

    @Test("Etapa 10: o rascunho aceita a fonte Claude Code, e o rascunho com ela decodifica")
    func claudeCodeSource() throws {
        let schema = try #require(try JSONSerialization.jsonObject(with: Data(AgentManifestDraft.jsonSchema.utf8)) as? [String: Any])
        let properties = try #require(schema["properties"] as? [String: Any])
        let sources = try #require(properties["sources"] as? [String: Any])
        let items = try #require(sources["items"] as? [String: Any])
        #expect(items["enum"] as? [String] == ["whatsapp", "claude-code"])
        #expect(LumeTurn.jsonSchema.contains(#""enum": ["whatsapp", "claude-code"]"#))

        let json = """
        { "planet": "Vigia", "planetMeaning": "Fica de olho.", "planetSource": "", "role": "Vigia dos limites", "summary": "Avisa.",
          "orbit": "maquina", "trigger": { "kind": "event", "event": "metric", "cron": "", "seconds": 0 },
          "sources": ["claude-code"], "filters": [],
          "rules": [], "sensitivity": "balanced", "model": { "provider": "anthropic", "model": "claude-haiku-5-5" },
          "autonomy": "suggest", "permissions": ["notify"], "outputs": ["alert"],
          "inferredFields": [], "openQuestions": [] }
        """
        let draft = try OrbitaJSON.decode(AgentManifestDraft.self, from: json)
        #expect(draft.sources == [.claudeCode])
        #expect(draft.trigger == .event(.metric))
        #expect(draft.manifest(now: testDate).sources.map(\.source) == [.claudeCode])
    }
}
