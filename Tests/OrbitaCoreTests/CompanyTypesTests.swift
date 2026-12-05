import Foundation
import Testing
@testable import OrbitaCore

/// Os tipos da empresa: a ficha do agente e as regras dela, as conversas e a saída dos turnos.
@Suite("Empresa: tipos")
struct CompanyTypesTests {
    private static let date = Date(timeIntervalSince1970: 1_796_212_800)

    private static func agent(_ planet: String, skills: Set<Skill> = [], context: String = "Cuida dos prompts.") -> Agent {
        Agent(id: AgentID(planet: planet), planet: planet, role: "Engenharia de prompt", context: context, skills: skills, createdAt: date)
    }

    // MARK: Ficha

    @Test("Uma ficha completa passa e volta igual do JSON")
    func roundTrip() throws {
        var agent = Self.agent("Titã", skills: [.prompts, .code, .readWhatsApp])
        agent.repositories = [AgentRepository(name: "orbita", path: "/Users/x/Dev/orbita")]
        agent.listen = ["5511999999999@s.whatsapp.net"]
        agent.routine = "0 17 * * 5"
        #expect(AgentValidator().validate(agent, existing: [], mode: .create).isEmpty)
        let back = try OrbitaJSON.decode(Agent.self, from: try OrbitaJSON.encode(agent))
        #expect(back == agent)
        #expect(agent.id.rawValue == "tita")
        #expect(agent.handle == "tita")
        #expect(agent.sortedSkills == [.readWhatsApp, .code, .prompts])
    }

    @Test("O nome é único sem acento e sem caixa, e não pode ser de quem já fala nas conversas")
    func names() {
        let validator = AgentValidator()
        let tita = Self.agent("Titã")
        #expect(validator.validate(Self.agent("Tita"), existing: [tita], mode: .create).contains { $0.field == "planet" })
        // Renomear para o nome de um colega também é recusado.
        var io = Self.agent("Io")
        io.planet = "TITÃ"
        #expect(validator.validate(io, existing: [tita, Self.agent("Io")], mode: .update).contains { $0.field == "planet" })
        // O próprio agente pode ser gravado de novo.
        #expect(validator.validate(tita, existing: [tita], mode: .update).isEmpty)
        for reserved in ["Lume", "Você", "Sistema"] {
            #expect(validator.validate(Self.agent(reserved), existing: [], mode: .create).contains { $0.field == "planet" })
        }
        #expect(validator.validate(Self.agent("X"), existing: [], mode: .create).contains { $0.field == "planet" })
    }

    @Test("Cargo e contexto são obrigatórios e têm teto; a memória tem teto")
    func texts() {
        let validator = AgentValidator()
        var agent = Self.agent("Io", context: "   ")
        #expect(validator.validate(agent, existing: [], mode: .create).map(\.field) == ["context"])
        agent.context = String(repeating: "a", count: Agent.maxContext + 1)
        #expect(validator.validate(agent, existing: [], mode: .create).map(\.field) == ["context"])
        agent.context = "Desenvolve."
        agent.role = ""
        #expect(validator.validate(agent, existing: [], mode: .create).map(\.field) == ["role"])
        agent.role = "Desenvolvimento"
        agent.memory = String(repeating: "m", count: Agent.maxMemory + 1)
        #expect(validator.validate(agent, existing: [], mode: .create).map(\.field) == ["memory"])
    }

    @Test("Escuta só com Ler WhatsApp, repositórios só com Código, rotina e modelo válidos")
    func coherence() {
        let validator = AgentValidator()
        var agent = Self.agent("Europa")
        agent.listen = ["5511@s.whatsapp.net"]
        #expect(validator.validate(agent, existing: [], mode: .create).map(\.field) == ["listen"])
        agent.listen = []
        agent.repositories = [AgentRepository(name: "orbita", path: "Dev/orbita")]
        // Sem a habilidade e com caminho relativo: os dois problemas.
        #expect(validator.validate(agent, existing: [], mode: .create).map(\.field) == ["repositories", "repositories"])
        agent.skills = [.code]
        agent.repositories = [AgentRepository(name: "a", path: "/a"), AgentRepository(name: "a", path: "/b")]
        #expect(validator.validate(agent, existing: [], mode: .create).map(\.field) == ["repositories"])
        agent.repositories = []
        agent.routine = "toda sexta"
        #expect(validator.validate(agent, existing: [], mode: .create).map(\.field) == ["routine"])
        agent.routine = nil
        agent.model = ModelRef(provider: .openai, model: "gpt")
        #expect(validator.validate(agent, existing: [], mode: .create).map(\.field) == ["model"])
    }

    @Test("A ficha proposta cria o agente com o padrão e a cor menos usada; aplicada, mantém o que é da tela")
    func draft() {
        let existing = [Self.agent("Titã"), Self.agent("Ceres")]
        let draft = AgentDraft(planet: "  Io ", role: " Desenvolvimento ", context: " Desenvolve. ", skills: [.code])
        let created = draft.agent(existing: existing, now: Self.date)
        #expect(created.id.rawValue == "io")
        #expect(created.planet == "Io")
        #expect(created.model == ModelCatalog.agentDefault)
        // As duas existentes são ciano: a nova pega outra cor.
        #expect(created.color != .cyan)

        var current = created
        current.memory = "Anotação."
        current.repositories = [AgentRepository(name: "orbita", path: "/orbita")]
        current.routine = "0 9 * * 1-5"
        current.version = 4
        let edited = AgentDraft(planet: "Io", role: "Dev", context: "Outro.", skills: [.web], model: ModelCatalog.model(alias: "haiku"))
            .applied(to: current)
        #expect(edited.id == current.id)
        #expect(edited.role == "Dev")
        #expect(edited.memory == "Anotação.")
        #expect(edited.routine == "0 9 * * 1-5")
        #expect(edited.version == 4)
        #expect(edited.model.model == "claude-haiku-5-5")
        // Sem a habilidade Código, os repositórios saem junto.
        #expect(edited.repositories.isEmpty)
    }

    @Test("Os apelidos dos modelos vêm do catálogo")
    func aliases() {
        #expect(ModelCatalog.alias(of: "claude-sonnet-5-5") == "sonnet")
        #expect(ModelCatalog.model(alias: "FABLE")?.model == "claude-fable-5-2")
        #expect(ModelCatalog.model(alias: "gpt") == nil)
    }

    // MARK: Conversas

    @Test("O autor viaja como texto, e a conversa e a proposta voltam iguais do JSON")
    func conversations() throws {
        for author in [Author.user, .lume, .system, .agent(AgentID("tita"))] {
            #expect(Author(wireValue: author.wireValue) == author)
        }
        #expect(Author(wireValue: "agent:") == nil)
        #expect(Author(wireValue: "outro") == nil)

        let conversation = Conversation(number: 3, kind: .direct(AgentID("tita")), createdAt: Self.date)
        #expect(conversation.ref == "c3")
        #expect(conversation.agent == AgentID("tita"))
        #expect(try OrbitaJSON.decode(Conversation.self, from: try OrbitaJSON.encode(conversation)) == conversation)
        #expect(Conversation(number: 1, kind: .lume).agent == nil)

        let proposal = Proposal(
            conversationID: conversation.id, author: .lume,
            kind: .editAgent(AgentID("tita"), AgentDraft(planet: "Titã", role: "Prompts", context: "Novo.")),
            title: "Editar Titã", detail: "Muda o contexto.", baseVersion: 2, createdAt: Self.date
        )
        #expect(try OrbitaJSON.decode(Proposal.self, from: try OrbitaJSON.encode(proposal)) == proposal)

        let pending = Pending(agent: AgentID("tita"), reason: .directMessage(conversation: conversation.id, message: UUID()), createdAt: Self.date)
        #expect(pending.isDirect)
        #expect(pending.conversationID == conversation.id)
        #expect(try OrbitaJSON.decode(Pending.self, from: try OrbitaJSON.encode(pending)) == pending)
    }

    // MARK: Saídas

    @Test("A saída do turno: a memória só troca com update")
    func turnOutput() throws {
        let kept = try OrbitaJSON.decode(TurnOutput.self, from: """
            {"messages":[{"conversation":"c1","text":"Oi.","mentions":["Ceres"]}],"memory":{"update":false,"text":"ignorado"}}
            """)
        #expect(kept.messages == [TurnOutput.Message(conversation: "c1", text: "Oi.", mentions: ["Ceres"])])
        #expect(kept.memory == nil)
        let changed = try OrbitaJSON.decode(TurnOutput.self, from: """
            {"messages":[],"memory":{"update":true,"text":""}}
            """)
        // Texto vazio com update apaga a memória.
        #expect(changed.memory == "")
        #expect(throws: (any Error).self) {
            try OrbitaJSON.decode(TurnOutput.self, from: #"{"messages":[]}"#)
        }
    }

    @Test("O turno do Lume: leitura e ações planas viram tipos")
    func receptionTurn() throws {
        let turn = try OrbitaJSON.decode(ReceptionTurn.self, from: """
            {"reply":"Proponho a Titã.","read":{"kind":"none","agent":""},"actions":[
              {"kind":"createAgent","agent":"","planet":"Titã","role":"Prompts","context":"Cuida dos prompts.","skills":["prompts","web"],"model":"sonnet","manual":""},
              {"kind":"editAgent","agent":"Io","planet":"Io","role":"Dev","context":"Desenvolve.","skills":[],"model":"","manual":""},
              {"kind":"editManual","agent":"","planet":"","role":"","context":"","skills":[],"model":"","manual":"Somos três."}
            ]}
            """)
        #expect(turn.read == .none)
        #expect(turn.actions == [
            .createAgent(AgentDraft(planet: "Titã", role: "Prompts", context: "Cuida dos prompts.", skills: [.prompts, .web], model: ModelCatalog.agentDefault)),
            .editAgent(name: "Io", AgentDraft(planet: "Io", role: "Dev", context: "Desenvolve.")),
            .editManual("Somos três."),
        ])
        let reading = try OrbitaJSON.decode(ReceptionTurn.self, from: """
            {"reply":"Vou ler a ficha.","read":{"kind":"agent","agent":"Io"},"actions":[]}
            """)
        #expect(reading.read == .agent("Io"))
        for bad in [
            #"{"reply":"","read":{"kind":"tudo","agent":""},"actions":[]}"#,
            #"{"reply":"","read":{"kind":"none","agent":""},"actions":[{"kind":"apagar","agent":"","planet":"","role":"","context":"","skills":[],"model":"","manual":""}]}"#,
            #"{"reply":"","read":{"kind":"none","agent":""},"actions":[{"kind":"createAgent","agent":"","planet":"A","role":"","context":"","skills":[],"model":"gpt","manual":""}]}"#,
        ] {
            #expect(throws: (any Error).self) { try OrbitaJSON.decode(ReceptionTurn.self, from: bad) }
        }
    }

    @Test("Os schemas são JSON, fechados e pedem todos os campos")
    func schemas() throws {
        for text in [TurnOutput.jsonSchema, ReceptionTurn.jsonSchema] {
            let root = try #require(try JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any])
            #expect(root["additionalProperties"] as? Bool == false)
            let properties = try #require(root["properties"] as? [String: Any])
            #expect(Set(root["required"] as? [String] ?? []) == Set(properties.keys))
        }
        // O schema do Lume oferece os modelos do catálogo pelo apelido, e vazio para o padrão.
        #expect(ReceptionTurn.jsonSchema.contains(#""enum":["","haiku","sonnet","fable"]"#))
    }
}
