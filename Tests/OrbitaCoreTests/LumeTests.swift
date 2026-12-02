import Foundation
import Testing
@testable import OrbitaCore

@Suite("Lume: rascunho, turno e nomes")
struct LumeTests {
    /// O que o modelo devolve: todo campo presente, opcionais em `null`.
    static let modelTurn = """
    {
      "text": "Entendi. Vou chamá-lo de Draugr.",
      "draft": {
        "planet": "Draugr",
        "planetMeaning": "Orbita um pulsar, estrela que emite sinais regulares",
        "planetSource": null,
        "role": "Radar de urgências",
        "summary": "Avisa quando alguém do grupo Produção fala de atraso, problema ou urgência.",
        "orbit": "comunicacao",
        "trigger": { "event": "message" },
        "sources": ["whatsapp"],
        "filters": [{ "type": "chat", "contact": "120363000000000001@g.us" }, { "type": "keyword", "keyword": "atraso" }],
        "rules": [{ "kind": "create", "text": "Avise só quando algo parou ou vai atrasar uma entrega." }],
        "sensitivity": "conservative",
        "model": { "provider": "anthropic", "model": "claude-haiku-5-5" },
        "autonomy": "observe",
        "permissions": ["readMessages", "notify", "createTasks"],
        "outputs": ["alert", "task"],
        "inferredFields": ["name", "trigger"],
        "openQuestions": [{ "field": "source", "question": "Onde ele deve escutar?", "options": ["Só o grupo Produção", "Produção + conversas diretas"] }]
      },
      "connections": [{ "agent": "kepler", "direction": "out", "carries": "task" }],
      "replies": ["Trocar modelo"],
      "nameOptions": [],
      "tool": "none",
      "idea": null
    }
    """

    @Test("O turno do modelo decodifica com os opcionais em null")
    func decodesModelTurn() throws {
        let turn = try OrbitaJSON.decode(LumeTurn.self, from: Self.modelTurn)
        let draft = try #require(turn.draft)
        #expect(draft.planetSource == nil)
        #expect(draft.inferredFields == [.name, .trigger])
        #expect(draft.openQuestions.first?.field == "source")
        #expect(draft.filters.count == 2)
        #expect(turn.connections == [LumeTurn.Connection(agent: AgentID("kepler"), direction: .out, carries: .task)])
        #expect(turn.tool == LumeTurn.Tool.none)
        #expect(turn.idea == nil)
    }

    @Test("O rascunho vira manifesto desligado, com o id pelo nome e regras do Lume")
    func draftToManifest() throws {
        let draft = try #require(try OrbitaJSON.decode(LumeTurn.self, from: Self.modelTurn).draft)
        let manifest = draft.manifest(now: Fixtures.date)
        #expect(manifest.id == AgentID("draugr"))
        #expect(manifest.isEnabled == false)
        #expect(manifest.isNative == false)
        #expect(manifest.sources == [SourceRef(source: .whatsapp)])
        #expect(manifest.permissions == [.readMessages, .notify, .createTasks])
        #expect(manifest.rules.map(\.origin) == [.lume])
        #expect(ManifestValidator().validate(manifest, existing: [], mode: .create) == [])
    }

    @Test("Regra com o mesmo texto mantém o id de um turno para o outro")
    func ruleIDsAreStable() throws {
        var draft = try #require(try OrbitaJSON.decode(LumeTurn.self, from: Self.modelTurn).draft)
        let first = draft.manifest(now: Fixtures.date)
        draft.rules.append(.init(kind: .ignore, text: "Ignore piadas."))
        let second = draft.manifest(now: Fixtures.date.addingTimeInterval(60), previous: first)
        #expect(second.rules.first?.id == first.rules.first?.id)
        #expect(second.rules.count == 2)
        #expect(second.rules.last?.id != first.rules.first?.id)
        #expect(second.createdAt == first.createdAt)
    }

    @Test("O JSON da folha omite perguntas e campos deduzidos e volta igual")
    func sheetRoundTrip() throws {
        let manifest = Fixtures.manifest()
        let draft = AgentManifestDraft(manifest)
        let text = String(decoding: try OrbitaJSON.encode(draft, pretty: true), as: UTF8.self)
        #expect(!text.contains("inferredFields"))
        #expect(!text.contains("openQuestions"))
        #expect(!text.contains("planetSource"))
        let decoded = try OrbitaJSON.decode(AgentManifestDraft.self, from: text)
        #expect(decoded == draft)
        let back = decoded.manifest(now: Fixtures.date, previous: manifest)
        #expect(back.rules.map(\.id) == manifest.rules.map(\.id))
        #expect(back.filters == manifest.filters)
        #expect(back.trigger == manifest.trigger)
    }

    @Test("Os schemas são JSON válido e o do turno inclui o do rascunho")
    func schemasParse() throws {
        let turn = try #require(try JSONSerialization.jsonObject(with: Data(LumeTurn.jsonSchema.utf8)) as? [String: Any])
        let draft = try #require(try JSONSerialization.jsonObject(with: Data(AgentManifestDraft.jsonSchema.utf8)) as? [String: Any])
        #expect((turn["required"] as? [String])?.count == 7)
        #expect((draft["required"] as? [String])?.count == 17)
        // A saída estruturada não aceita limites de tamanho nem de quantidade.
        for schema in [LumeTurn.jsonSchema, AgentManifestDraft.jsonSchema] {
            for word in ["minLength", "maxLength", "maxItems", "minItems", "minimum", "maximum"] {
                #expect(!schema.contains(word), "\(word) no schema")
            }
        }
        // O modelo não pode pedir a permissão exclusiva do Lume.
        #expect(!AgentManifestDraft.jsonSchema.contains("editSystem"))
    }

    @Test("Manifesto gravado antes de isNative existir decodifica como não nativo")
    func legacyManifest() throws {
        var object = try #require(try JSONSerialization.jsonObject(with: OrbitaJSON.encode(Fixtures.manifest())) as? [String: Any])
        object.removeValue(forKey: "isNative")
        let manifest = try OrbitaJSON.decode(AgentManifest.self, from: JSONSerialization.data(withJSONObject: object))
        #expect(manifest.isNative == false)
    }

    @Test("Fonte de nome só de domínio aceito, subdomínio incluído", arguments: [
        ("https://pt.wikipedia.org/wiki/Draugr", true),
        ("https://exoplanet.eu/catalog/psr_b1257+12_b/", true),
        ("https://www.iau.org/public/themes/naming_exoworlds/", true),
        ("https://wikipedia.org.exemplo.com/x", false),
        ("https://falsawikipedia.org/x", false),
        ("ftp://wikipedia.org/x", false),
    ])
    func allowedSources(url: String, allowed: Bool) throws {
        let source = try #require(URL(string: url))
        #expect(PlanetNames.isAllowedSource(source) == allowed)
    }

    @Test("A lista de partida tira os nomes em uso sem acento e sem diferenciar maiúsculas")
    func starterAvailable() {
        let names = PlanetNames.available(excluding: ["proxima", "MERCURIO", "Kepler"]).map(\.name)
        #expect(!names.contains("Proxima"))
        #expect(!names.contains("Mercúrio"))
        #expect(!names.contains("Kepler"))
        #expect(names.contains("Draugr"))
    }

    @Test("Id pelo nome do planeta", arguments: [("Mercúrio", "mercurio"), ("Próxima b", "proxima-b"), ("TOI-700 d", "toi-700-d")])
    func idFromPlanet(planet: String, id: String) {
        #expect(AgentID(planet: planet).rawValue == id)
    }
}
