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
        agent.listen = [ListenedChat(id: "5511999999999@s.whatsapp.net", name: "João", isGroup: false)]
        agent.routine = "0 17 * * 5"
        #expect(AgentValidator().validate(agent, existing: [], mode: .create).isEmpty)
        let back = try OrbitaJSON.decode(Agent.self, from: try OrbitaJSON.encode(agent))
        #expect(back == agent)
        #expect(agent.id.rawValue == "tita")
        #expect(agent.handle == "tita")
        #expect(agent.sortedSkills == [.readWhatsApp, .code, .prompts])
    }

    @Test("O modelo da triagem vale só no turno que só traz mensagens novas do WhatsApp, pede Ler WhatsApp e um modelo do catálogo, e sai com a habilidade")
    func triageModel() throws {
        var agent = Self.agent("Europa", skills: [.readWhatsApp])
        agent.model = ModelRef(provider: .anthropic, model: "claude-opus-5-5", effort: .high)
        let conversation = UUID()
        let whatsapp = Pending(agent: agent.id, reason: .whatsapp(conversation: conversation, chat: "1@g.us", messages: ["A"]), createdAt: Self.date)
        let direct = Pending(agent: agent.id, reason: .directMessage(conversation: conversation, message: UUID()), createdAt: Self.date)
        // Sem modelo de triagem, tudo roda com o da ficha.
        #expect(agent.model(for: [whatsapp]) == agent.model)
        agent.triageModel = "claude-haiku-5-5"
        #expect(AgentValidator().validate(agent, existing: [], mode: .create).isEmpty)
        #expect(agent.model(for: [whatsapp, whatsapp]) == ModelRef(provider: .anthropic, model: "claude-haiku-5-5"))
        #expect(agent.model(for: [whatsapp, direct]) == agent.model)
        #expect(agent.model(for: [direct]) == agent.model)
        #expect(agent.model(for: []) == agent.model)
        #expect(try OrbitaJSON.decode(Agent.self, from: try OrbitaJSON.encode(agent)) == agent)

        var odd = agent
        odd.triageModel = "gpt-9"
        #expect(AgentValidator().validate(odd, existing: [], mode: .create).map(\.field) == ["triageModel"])
        odd = agent
        odd.skills = []
        #expect(AgentValidator().validate(odd, existing: [], mode: .create).map(\.field) == ["triageModel"])
        #expect(odd.model(for: [whatsapp]) == odd.model)
        // A proposta que tira a habilidade leva o modelo da triagem junto; a que mantém, não mexe nele.
        let draft = AgentDraft(planet: "Europa", role: agent.role, context: agent.context, skills: [.coordinate])
        #expect(draft.applied(to: agent).triageModel == nil)
        var keeping = draft
        keeping.skills = [.readWhatsApp]
        #expect(keeping.applied(to: agent).triageModel == "claude-haiku-5-5")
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
        agent.listen = [ListenedChat(id: "5511@s.whatsapp.net", name: "João", isGroup: false)]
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
        current.model.effort = .xhigh
        current.version = 4
        let edited = AgentDraft(planet: "Io", role: "Dev", context: "Outro.", skills: [.web], model: ModelCatalog.model(alias: "haiku"))
            .applied(to: current)
        #expect(edited.id == current.id)
        #expect(edited.role == "Dev")
        #expect(edited.memory == "Anotação.")
        #expect(edited.routine == "0 9 * * 1-5")
        #expect(edited.version == 4)
        #expect(edited.model.model == "claude-haiku-5-5")
        // O esforço é do usuário, na ficha: a proposta que troca o modelo não mexe nele.
        #expect(edited.model.effort == .xhigh)
        // Sem a habilidade Código, os repositórios saem junto.
        #expect(edited.repositories.isEmpty)
    }

    @Test("Os apelidos dos modelos vêm do catálogo")
    func aliases() {
        #expect(ModelCatalog.alias(of: "claude-sonnet-5-5") == "sonnet")
        #expect(ModelCatalog.model(alias: "FABLE")?.model == "claude-fable-5-2")
        #expect(ModelCatalog.model(alias: "opus")?.model == "claude-opus-5-5")
        #expect(ModelCatalog.entries.map(\.label) == ["Haiku 5.5", "Sonnet 5.5", "Opus 5.5", "Fable 5.2"])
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
        // A direta sem dizer é a Geral; a de assunto leva o título, que vai e volta no JSON.
        #expect(conversation.isGeneral && !conversation.isDirectTopic)
        #expect(Conversation(number: 1, kind: .lume).isGeneral == false)
        let topic = Conversation(number: 4, kind: .direct(AgentID("tita")), createdAt: Self.date, title: "Férias", isGeneral: false)
        #expect(topic.isDirectTopic)
        #expect(try OrbitaJSON.decode(Conversation.self, from: try OrbitaJSON.encode(topic)) == topic)
        #expect(Conversation.normalizedTitle("  Férias\n  de\tjaneiro ") == "Férias de janeiro")

        let proposal = Proposal(
            conversationID: conversation.id, author: .lume,
            kind: .editAgent(AgentID("tita"), AgentDraft(planet: "Titã", role: "Prompts", context: "Novo.")),
            title: "Editar Titã", detail: "Muda o contexto.", baseVersion: 2, createdAt: Self.date
        )
        #expect(try OrbitaJSON.decode(Proposal.self, from: try OrbitaJSON.encode(proposal)) == proposal)
        // A gravada antes da recomendação abre sem ela, como respondida pelo usuário.
        let old = try OrbitaJSON.encodeString(proposal).replacingOccurrences(of: #""isAutomatic":false,"#, with: "")
        #expect(!old.contains("isAutomatic"))
        #expect(try OrbitaJSON.decode(Proposal.self, from: old) == proposal)
        #expect(Proposal.recommendation(from: " \n ") == nil)
        #expect(Proposal.recommendation(from: "  É o\n melhor. ") == "É o melhor.")
        #expect(Proposal.recommendation(from: String(repeating: "a", count: 400))?.count == Proposal.maxRecommendation)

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
        // Sem "titles", nenhum título; o título vazio não conta.
        #expect(kept.titles.isEmpty)
        let titled = try OrbitaJSON.decode(TurnOutput.self, from: """
            {"messages":[],"titles":[{"conversation":"c2","title":"Férias"},{"conversation":"c3","title":"  "}],"memory":{"update":false,"text":""}}
            """)
        #expect(titled.titles == [TurnOutput.Title(conversation: "c2", title: "Férias")])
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
        #expect(ReceptionTurn.jsonSchema.contains(#""enum":["","haiku","sonnet","opus","fable"]"#))
    }

    // MARK: Demandas e equipe

    @Test("A demanda: nova é sem responsável, as outras abertas têm um, e o quadro sai por prioridade")
    func demandTransitions() throws {
        let io = AgentID("io")
        var demand = Demand(number: 4, title: "Trocar o ícone", origin: .user, conversationID: UUID(), createdAt: Self.date)
        #expect(demand.ref == "d4")
        #expect(demand.state == .new)
        #expect(Demand(title: "Com dono", origin: .lume, assignee: io, conversationID: UUID()).state == .queued)
        let later = Self.date.addingTimeInterval(60)

        // Em andamento sem responsável não vale, e nada muda.
        #expect(demand.apply(DemandChange(state: .inProgress), at: later) == "Uma demanda em andamento precisa de responsável.")
        #expect(demand.state == .new)
        #expect(demand.updatedAt == Self.date)
        // Atribuir põe na fila; tirar o responsável devolve a "nova".
        #expect(demand.apply(DemandChange(priority: .urgent, assignee: .agent(io)), at: later) == nil)
        #expect(demand.state == .queued)
        #expect(demand.priority == .urgent)
        #expect(demand.updatedAt == later)
        #expect(demand.apply(DemandChange(state: .inProgress), at: later) == nil)
        #expect(demand.apply(DemandChange(assignee: .none), at: later) == nil)
        #expect(demand.state == .new)
        #expect(demand.assignee == nil)
        // Concluída sai do quadro e mantém quem fez; "nova" tira o responsável.
        #expect(demand.apply(DemandChange(assignee: .agent(io), state: .done), at: later) == nil)
        #expect(!demand.state.isOpen)
        #expect(demand.assignee == io)
        #expect(demand.apply(DemandChange(state: .new), at: later) == nil)
        #expect(demand.assignee == nil)
        // Título vazio ou comprido demais é recusado.
        #expect(demand.apply(DemandChange(title: "  "), at: later) == "A demanda precisa de um título.")
        #expect(demand.apply(DemandChange(title: String(repeating: "t", count: Demand.maxTitle + 1)), at: later) != nil)
        #expect(try OrbitaJSON.decode(Demand.self, from: try OrbitaJSON.encode(demand)) == demand)

        #expect(DemandChange(title: "Outro").coordinates == false)
        #expect(DemandChange(state: .done).coordinates)
        #expect(DemandChange().isEmpty)

        let board = [
            Demand(number: 1, title: "Baixa", origin: .user, priority: .low, conversationID: UUID(), createdAt: Self.date),
            Demand(number: 2, title: "Urgente nova", origin: .user, priority: .urgent, conversationID: UUID(), createdAt: later),
            Demand(number: 3, title: "Urgente antiga", origin: .user, priority: .urgent, conversationID: UUID(), createdAt: Self.date),
        ].sorted(by: Demand.boardOrder)
        #expect(board.map(\.number) == [3, 2, 1])
    }

    @Test("A conversa de equipe volta igual do JSON, e a gravada antes dela ganha os campos novos vazios")
    func teamConversation() throws {
        let team = Conversation(
            number: 7, kind: .team(topic: "Prompt do Lume"), participants: [AgentID("tita"), AgentID("io")], demandID: UUID(),
            openedBy: .agent(AgentID("ceres")), agentStreak: 3, createdAt: Self.date
        )
        #expect(try OrbitaJSON.decode(Conversation.self, from: try OrbitaJSON.encode(team)) == team)
        #expect(team.topic == "Prompt do Lume")
        #expect(team.isTeam)
        #expect(team.agent == nil)
        let old = #"{"id":"6F1B1C0E-7B43-4E0B-9B0A-0E6E6C1D2A11","number":2,"kind":{"lume":{}},"state":"open","createdAt":"2026-12-02T12:00:00Z","updatedAt":"2026-12-02T12:00:00Z"}"#
        let decoded = try OrbitaJSON.decode(Conversation.self, from: old)
        #expect(decoded.participants.isEmpty)
        #expect(decoded.openedBy == .user)
        #expect(decoded.agentStreak == 0)
        #expect(!decoded.isTeam)
    }

    @Test("As pendências: só a conversa direta (a fala do usuário, o pedido do Lume e a resposta a uma proposta dela) roda com o expediente desligado")
    func pendings() throws {
        let conversation = UUID(), other = UUID()
        let reasons: [Pending.Reason] = [
            .directMessage(conversation: conversation, message: other), .mention(conversation: conversation, message: other),
            .userMessage(conversation: conversation, message: other), .demandAssigned(demand: other, conversation: conversation),
            .demandChanged(demand: other, conversation: conversation), .newDemand(demand: other, conversation: conversation),
            .proposalAnswered(proposal: other, conversation: conversation, inDirect: true),
            .proposalAnswered(proposal: other, conversation: conversation, inDirect: false),
            .lumeRequest(conversation: conversation, message: other),
            .whatsappContext(demand: other, conversation: conversation, message: UUID()),
            .resume(demand: other, conversation: conversation),
        ]
        let pendings = reasons.map { Pending(agent: AgentID("io"), reason: $0, createdAt: Self.date) }
        #expect(pendings.map(\.isDirect) == [true, false, false, false, false, false, true, false, true, false, false])
        #expect(pendings.map(\.isLumeRequest) == [false, false, false, false, false, false, false, false, true, false, false])
        #expect(pendings.allSatisfy { $0.conversationID == conversation })
        #expect(pendings.map { $0.demandID != nil } == [false, false, false, true, true, true, false, false, false, true, true])
        #expect(!pendings.last!.outlivesClearing)
        for pending in pendings {
            #expect(try OrbitaJSON.decode(Pending.self, from: try OrbitaJSON.encode(pending)) == pending)
        }
    }

    @Test("A saída do turno com a equipe: conversas novas, demandas e propostas planas viram tipos")
    func teamOutput() throws {
        let json = #"""
            {"messages":[],
             "newConversations":[{"topic":"Prompt","with":["Io"],"text":"@Io, veja."}],
             "demandUpdates":[{"demand":"d4","priority":"high","assignee":"Io","state":"queued","comment":"É com você."},
                              {"demand":"d5","priority":"","assignee":"-","state":"","comment":""},
                              {"demand":"d6","priority":"","assignee":"","state":"done","comment":""}],
             "newDemands":[{"title":"Rever","details":"O quê.","priority":"low","assignee":""}],
             "proposals":[{"kind":"decision","conversation":"c2","agent":"","planet":"","role":"","context":"","skills":[],"model":"","text":"Posso?"},
                          {"kind":"editContext","conversation":"c2","agent":"Io","planet":"","role":"","context":"Novo.","skills":[],"model":"","text":""},
                          {"kind":"createAgent","conversation":"c2","agent":"","planet":"Calisto","role":"Revisão","context":"Você é a Calisto.","skills":["code"],"model":"haiku","text":""}],
             "memory":{"update":false,"text":""}}
            """#
        let output = try OrbitaJSON.decode(TurnOutput.self, from: json)
        #expect(output.newConversations == [TurnOutput.NewConversation(topic: "Prompt", with: ["Io"], text: "@Io, veja.")])
        #expect(output.demandUpdates == [
            TurnOutput.DemandUpdate(demand: "d4", priority: .high, assignee: .named("Io"), state: .queued, comment: "É com você."),
            TurnOutput.DemandUpdate(demand: "d5", assignee: .none),
            TurnOutput.DemandUpdate(demand: "d6", state: .done),
        ])
        #expect(output.newDemands == [TurnOutput.NewDemand(title: "Rever", details: "O quê.", priority: .low)])
        #expect(output.proposals.map(\.kind) == [
            .decision("Posso?"), .editContext(agent: "Io", context: "Novo."),
            .createAgent(AgentDraft(
                planet: "Calisto", role: "Revisão", context: "Você é a Calisto.", skills: [.code],
                model: ModelCatalog.model(alias: "haiku")
            )),
        ])
        // A saída da etapa 1, só com mensagens e memória, continua valendo.
        let short = try OrbitaJSON.decode(TurnOutput.self, from: #"{"messages":[],"memory":{"update":false,"text":""}}"#)
        #expect(short.newDemands.isEmpty && short.proposals.isEmpty)
        // Valor fora da lista é recusado, não consertado.
        #expect(throws: (any Error).self) {
            try OrbitaJSON.decode(TurnOutput.self, from: json.replacingOccurrences(of: #""priority":"high""#, with: #""priority":"altíssima""#))
        }
        #expect(throws: (any Error).self) {
            try OrbitaJSON.decode(TurnOutput.self, from: json.replacingOccurrences(of: #""kind":"decision""#, with: #""kind":"merge""#))
        }

        // O Lume: a leitura de demanda e as ações de demanda, que valem na hora.
        let lume = try OrbitaJSON.decode(ReceptionTurn.self, from: #"""
            {"reply":"Pus no quadro.","read":{"kind":"demand","agent":"","demand":"d4"},
             "actions":[{"kind":"createDemand","agent":"Io","planet":"","role":"","context":"","skills":[],"model":"","manual":"","demand":"","title":"Trocar o ícone","details":"O novo.","priority":"high","state":""},
                        {"kind":"updateDemand","agent":"-","planet":"","role":"","context":"","skills":[],"model":"","manual":"","demand":"d4","title":"","details":"","priority":"","state":"done"}]}
            """#)
        #expect(lume.read == .demand("d4"))
        #expect(lume.actions == [
            .createDemand(title: "Trocar o ícone", details: "O novo.", priority: .high, assignee: "Io"),
            .updateDemand(TurnOutput.DemandUpdate(demand: "d4", assignee: .none, state: .done)),
        ])
        #expect(lume.actions.map(ReceptionTurn.needsApproval) == [false, false])
        #expect(ReceptionTurn.needsApproval(.editManual("Texto.")))

        // O pedido a um agente também vale na hora, e o schema pede o campo em toda ação.
        let asking = try OrbitaJSON.decode(ReceptionTurn.self, from: #"""
            {"reply":"Pedi à Io.","read":{"kind":"none","agent":"","demand":""},
             "actions":[{"kind":"askAgent","agent":"Io","planet":"","role":"","context":"","skills":[],"model":"","manual":"","routine":"","demand":"","title":"","details":"","priority":"","state":"","request":"Pesquise o preço."}]}
            """#)
        #expect(asking.actions == [.askAgent(name: "Io", request: "Pesquise o preço.")])
        #expect(asking.actions.map(ReceptionTurn.needsApproval) == [false])
        // O pedido tem formato fixo: o que fazer, o que devolver e os limites viram o texto que o agente lê.
        let briefed = try OrbitaJSON.decode(ReceptionTurn.self, from: #"""
            {"reply":"Pedi à Io.","read":{"kind":"none","agent":"","demand":""},
             "actions":[{"kind":"askAgent","agent":"Io","planet":"","role":"","context":"","skills":[],"model":"","manual":"","routine":"","demand":"","title":"","details":"","priority":"","state":"","request":" Pesquise o preço do frete. ","deliver":"Só o valor e a fonte.","limits":" Não compare transportadoras. ","images":[],"files":[]}]}
            """#)
        #expect(briefed.actions == [.askAgent(
            name: "Io", request: "Pesquise o preço do frete.\n\nO que devolver: Só o valor e a fonte.\n\nLimites: Não compare transportadoras."
        )])
        #expect(ReceptionTurn.brief(request: "Faça.", deliver: "", limits: " ") == "Faça.")
        #expect(ReceptionTurn.brief(request: " ", deliver: "Uma linha.", limits: "") == "")
        #expect(ReceptionTurn.jsonSchema.contains(#""deliver":{"type":"string"}"#) && ReceptionTurn.jsonSchema.contains(#""limits":{"type":"string"}"#))
        #expect(ReceptionTurn.jsonSchema.contains(#""askAgent""#) && ReceptionTurn.jsonSchema.contains(#""request":{"type":"string"}"#))

        for text in [TurnOutput.jsonSchema, ReceptionTurn.jsonSchema] {
            #expect(!text.contains("null"))
            #expect(try JSONSerialization.jsonObject(with: Data(text.utf8)) is [String: Any])
        }
        #expect(TurnOutput.jsonSchema.contains(#""required":["calls","connectorCalls","demandUpdates","digests","lessons","logs","memory","messages","newConversations","newDemands","open","proposals","pullRequests","queries","reviews","titles"]"#))
        // A leitura de log: sem o run não é pedido; o repositório e o job podem faltar.
        let logged = try OrbitaJSON.decode(TurnOutput.self, from: #"{"messages":[],"logs":[{"repository":"loja","run":"8","job":"testes"},{"run":"latest"},{"repository":"loja","run":" "}],"memory":{"update":false,"text":""}}"#)
        #expect(logged.logs == [TurnOutput.LogRequest(repository: "loja", run: "8", job: "testes"), TurnOutput.LogRequest(run: TurnOutput.LogRequest.latest)])
        // O veredito de revisão e o estado dela na demanda; a demanda gravada antes abre sem revisão.
        let judged = try OrbitaJSON.decode(TurnOutput.self, from: #"{"messages":[],"reviews":[{"demand":"d3","verdict":"changes","comment":"Falta o teste."}],"memory":{"update":false,"text":""}}"#)
        #expect(judged.reviews == [TurnOutput.Review(demand: "d3", verdict: .changes, comment: "Falta o teste.")])
        #expect(throws: (any Error).self) {
            try OrbitaJSON.decode(TurnOutput.self, from: #"{"messages":[],"reviews":[{"demand":"d3","verdict":"merge","comment":""}],"memory":{"update":false,"text":""}}"#)
        }
        var reviewed = Demand(title: "Ajuda", origin: .user, conversationID: UUID(), createdAt: Self.date)
        #expect(try OrbitaJSON.decode(Demand.self, from: try OrbitaJSON.encodeString(reviewed)).review == nil)
        reviewed.review = DemandReview(reviewer: AgentID(planet: "Titã"), state: .changes, rounds: 2, note: "Falta o teste.", updatedAt: Self.date)
        #expect(try OrbitaJSON.decode(Demand.self, from: try OrbitaJSON.encodeString(reviewed)) == reviewed)
        let reviewing = Pending(agent: AgentID(planet: "Titã"), reason: .review(demand: reviewed.id, conversation: reviewed.conversationID), createdAt: Self.date)
        #expect(reviewing.demandID == reviewed.id && reviewing.conversationID == reviewed.conversationID)
        #expect(!reviewing.isDirect && !reviewing.outlivesClearing)
        #expect(try OrbitaJSON.decode(Pending.self, from: try OrbitaJSON.encodeString(reviewing)) == reviewing)
        // O resumo de conversa longa: sem texto não é resumo; no Lume é um campo só.
        let summing = try OrbitaJSON.decode(TurnOutput.self, from: #"{"messages":[],"digests":[{"conversation":"c3","text":"Combinado."},{"conversation":"c4","text":" "}],"memory":{"update":false,"text":""}}"#)
        #expect(summing.digests == [TurnOutput.Digest(conversation: "c3", text: "Combinado.")])
        #expect(try OrbitaJSON.decode(ReceptionTurn.self, from: #"{"reply":"","digest":"Resumo.","read":{"kind":"none","agent":""},"actions":[]}"#).digest == "Resumo.")
        #expect(try OrbitaJSON.decode(ReceptionTurn.self, from: #"{"reply":"","read":{"kind":"none","agent":""},"actions":[]}"#).digest == "")
        #expect(ReceptionTurn.jsonSchema.contains(#""required":["actions","digest","read","reply"]"#))
        // A conversa gravada antes do resumo abre sem ele, e a com resumo volta igual.
        let summed = Conversation(kind: .lume, createdAt: Self.date, digest: ConversationDigest(text: "Antes.", covered: 12, by: .lume, updatedAt: Self.date))
        #expect(try OrbitaJSON.decode(Conversation.self, from: try OrbitaJSON.encodeString(summed)) == summed)
        // Abrir o texto de uma skill ou de um arquivo: vazio quando não vem, sem espaço nas pontas.
        #expect(TurnOutput.jsonSchema.contains(#""open":{"additionalProperties":false,"properties":{"files":{"items":{"type":"string"},"type":"array"},"lessons":{"items":{"type":"string"},"type":"array"},"skills":"#))
        let opening = try OrbitaJSON.decode(TurnOutput.self, from: #"{"messages":[],"open":{"skills":[" guia ",""],"files":["a2"]},"memory":{"update":false,"text":""}}"#)
        #expect(opening.open == TurnOutput.Open(skills: ["guia"], files: ["a2"]) && !opening.open.isEmpty)
        #expect(try OrbitaJSON.decode(TurnOutput.self, from: #"{"messages":[],"memory":{"update":false,"text":""}}"#).open.isEmpty)
        let reading = try OrbitaJSON.decode(ReceptionTurn.self, from: #"{"reply":"","read":{"kind":"file","agent":"","demand":"","file":"a2"},"actions":[]}"#)
        #expect(reading.read == .file("a2"))
        #expect(ReceptionTurn.jsonSchema.contains(#""enum":["none","agent","demand","file"]"#))
    }

    @Test("A proposta de código vem plana, com uma parte por repositório, e os pedidos de PR em lista; sem demanda, o pedido não vale")
    func codeOutput() throws {
        let output = try OrbitaJSON.decode(TurnOutput.self, from: #"""
            {"messages":[],"newConversations":[],"demandUpdates":[],"newDemands":[],
             "proposals":[{"kind":"code","conversation":"","agent":"","planet":"","role":"","context":"","skills":[],"model":"","text":"","packs":[],
                           "demand":"d12","parts":[
                             {"agent":"","repository":"orbita-assistente","type":"fix","summary":"Muda o prompt.","plan":"1. Editar.","testing":"Scripts/test.sh","sites":["registry.npmjs.org"]},
                             {"agent":"Titã","repository":"orbita-site","summary":"Muda a ajuda.","plan":"1. Escrever.","testing":"pnpm test","sites":[]}]}],
             "queries":[],
             "pullRequests":[{"demand":"d12","repository":"orbita-site","title":"Muda o prompt","body":"O que mudou."},
                             {"demand":" ","repository":"","title":"","body":""}],
             "memory":{"update":false,"text":""}}
            """#)
        #expect(output.proposals.map(\.kind) == [.code(demand: "d12", parts: [
            TurnOutput.CodePartRequest(
                repository: "orbita-assistente", summary: "Muda o prompt.", plan: "1. Editar.", testing: "Scripts/test.sh", sites: ["registry.npmjs.org"],
                type: .fix
            ),
            TurnOutput.CodePartRequest(agent: "Titã", repository: "orbita-site", summary: "Muda a ajuda.", plan: "1. Escrever.", testing: "pnpm test"),
        ])])
        #expect(output.pullRequests == [TurnOutput.PullRequest(demand: "d12", repository: "orbita-site", title: "Muda o prompt", body: "O que mudou.")])

        // A saída sem o campo continua valendo, sem pedido de PR.
        let old = try OrbitaJSON.decode(TurnOutput.self, from: #"{"messages":[],"memory":{"update":false,"text":""}}"#)
        #expect(old.pullRequests.isEmpty)
        // O schema pede as partes, com quem faz cada uma, e os PRs com o repositório.
        #expect(TurnOutput.jsonSchema.contains(#""parts":{"items":{"additionalProperties":false,"properties":{"agent":"#))
        #expect(TurnOutput.jsonSchema.contains(#""required":["body","demand","repository","title"]"#))
        // O tipo da alteração é lista fechada; sem ele, ou com um que não existe, a parte vale como feat.
        #expect(TurnOutput.jsonSchema.contains(#""type":{"enum":["feat","fix","refactor","perf","docs","test","chore"]}"#))
        #expect(output.proposals.first.map { proposal -> [ChangeType] in
            guard case .code(_, let parts) = proposal.kind else { return [] }
            return parts.map(\.type)
        } == [.fix, .feat])
        let odd = try OrbitaJSON.decode(TurnOutput.CodePartRequest.self, from: #"{"repository":"r","summary":"s","type":"main; rm -rf"}"#)
        #expect(odd.type == .feat)
    }

    @Test("A alteração de código: textos aparados, sites reduzidos ao domínio, o que falta dito pelo repositório e um repositório por parte")
    func codeChange() {
        let io = AgentID("io"), tita = AgentID("tita")
        let part = CodePart(
            agent: io, repository: " orbita ", summary: " Muda X. ", plan: "Passos.", testing: "Testes.",
            sites: ["https://Registry.npmjs.org/pacote", "registry.npmjs.org", " github.com:443 "]
        ).normalized
        #expect(part.repository == "orbita" && part.summary == "Muda X.")
        #expect(part.sites == ["registry.npmjs.org", "github.com"])
        #expect(part.problem == nil)
        #expect(CodePart(agent: io, repository: "orbita", summary: "Muda.", plan: "", testing: "t").problem == "A proposta de código veio sem o plano.")
        #expect(CodePart(agent: io, repository: "orbita", summary: "Muda.", plan: "p", testing: "").problem == "A proposta de código não diz como vai testar.")
        #expect(CodePart(agent: io, repository: "orbita", summary: "Muda.", plan: "p", testing: "t", sites: ["localhost"]).problem == "“localhost” não é um domínio.")
        #expect(CodePart(agent: io, repository: "orbita", summary: "Muda.", plan: "p", testing: "t", sites: ["a b.com"]).problem == "“a b.com” não é um domínio.")
        #expect(!CodeChange.isDomain("-x.com") && CodeChange.isDomain("api.github.com"))

        let site = CodePart(agent: tita, repository: "site", summary: "Ajuda.", plan: "p", testing: "t")
        #expect(CodeChange(parts: [part, site]).problem == nil)
        #expect(CodeChange(parts: []).problem == "A proposta de código veio sem nenhuma parte.")
        // Com várias partes, o problema diz de qual repositório é.
        #expect(CodeChange(parts: [part, CodePart(agent: tita, repository: "site", summary: "Ajuda.", plan: "", testing: "t")]).problem
            == "site: A proposta de código veio sem o plano.")
        #expect(CodeChange(parts: [part, CodePart(agent: tita, repository: "Orbita", summary: "Outra.", plan: "p", testing: "t")]).problem
            == "“Orbita” aparece em duas partes: um repositório é uma parte só, com quem o altera.")
        #expect(CodeChange(parts: Array(repeating: site, count: CodeChange.maxParts + 1)).problem == "Só 6 repositórios por proposta de código.")
    }

    @Test("A proposta de código gravada antes das partes abre com uma parte só, de quem propôs, e grava já com as partes")
    func legacyCodeProposal() throws {
        let id = UUID(), conversation = UUID()
        let text = #"""
            {"id":"\#(id.uuidString)","conversationID":"\#(conversation.uuidString)","author":"agent:marte",
             "kind":{"code":{"_0":{"repository":"3print","summary":"Muda.","plan":"1. Editar.","testing":"phpunit","sites":[]}}},
             "title":"Backend","detail":"3print → branch orbita/marte/d6","state":"approved","createdAt":"2026-12-01T12:00:00Z"}
            """#
        let proposal = try OrbitaJSON.decode(Proposal.self, from: text)
        #expect(proposal.kind == .code(CodeChange(parts: [
            CodePart(agent: AgentID("marte"), repository: "3print", summary: "Muda.", plan: "1. Editar.", testing: "phpunit"),
        ])))
        let again = try OrbitaJSON.decode(Proposal.self, from: try OrbitaJSON.encodeString(proposal))
        #expect(again == proposal)
        #expect(try OrbitaJSON.encodeString(proposal).contains(#""parts""#))
    }

    @Test("O nome da branch é <tipo>/<descrição>: o tipo da lista fechada e o título da demanda em minúsculas, sem acento, com hífen")
    func branchName() throws {
        #expect(CodeGrant.branch(type: .feat, title: "Página de ajuda", fallback: "d1") == "feat/pagina-de-ajuda")
        #expect(CodeGrant.branch(type: .fix, title: "  Corrigir o ⌘K: não abre a busca (campo de MENSAGEM)!  ", fallback: "d6")
            == "fix/corrigir-o-k-nao-abre-a-busca-campo-de-mensagem")
        #expect(CodeGrant.branch(type: .docs, title: "Ação, coração e Ñandú 2.0", fallback: "d2") == "docs/acao-coracao-e-nandu-2-0")
        // O título comprido é cortado numa palavra inteira; o que não deixa nada dá lugar à referência da demanda.
        let long = CodeGrant.slug(of: "Relatório de vendas da semana com o total por vendedor e por região do país")
        #expect(long == "relatorio-de-vendas-da-semana-com-o-total-por")
        #expect(long.count <= CodeGrant.maxBranchDescription)
        #expect(CodeGrant.slug(of: String(repeating: "a", count: 80)).count == CodeGrant.maxBranchDescription)
        #expect(CodeGrant.branch(type: .chore, title: "🚀 ✨", fallback: "d9") == "chore/d9")
        // O que vem no título nunca chega ao git com outro caractere: nem espaço, nem ponto, nem opção.
        let hostile = CodeGrant.branch(type: .fix, title: "--force ../main; rm -rf ~ $(x) refs/heads/main", fallback: "d3")
        #expect(hostile == "fix/force-main-rm-rf-x-refs-heads-main" && CodeGrant.isWorkBranch(hostile))

        for type in ChangeType.allCases { #expect(CodeGrant.isWorkBranch("\(type.rawValue)/muda-x")) }
        #expect(CodeGrant.isWorkBranch("fix/corrige-o-login-2"))
        // As liberações de antes continuam valendo.
        #expect(CodeGrant.isWorkBranch("orbita/io/d12"))
        for name in ["main", "develop", "feature/x", "orbita", "orbita/io", "fix", "fix/", "fix/x/y", "Fix/x", "fix/-x", "fix/a b", "fix/../main", "release/1-0"] {
            #expect(!CodeGrant.isWorkBranch(name), "\(name) não é branch do Órbita")
        }

        // A parte gravada antes de a branch ter tipo abre como feat, e o tipo acompanha a parte.
        let old = try OrbitaJSON.decode(
            CodePart.self, from: #"{"agent":"io","repository":"r","summary":"s","plan":"p","testing":"t","sites":[]}"#
        )
        #expect(old.type == .feat)
        let part = CodePart(agent: AgentID("io"), repository: " r ", summary: "s", plan: "p", testing: "t", type: .refactor)
        #expect(part.normalized.type == .refactor)
        #expect(try OrbitaJSON.decode(CodePart.self, from: try OrbitaJSON.encodeString(part)) == part)
    }

    @Test("A liberação diz a branch e o que ninguém escreve na pasta de trabalho; a demanda antiga não tem PR")
    func codeGrant() throws {
        let grant = CodeGrant(
            demandID: UUID(), agentID: AgentID("io"), repository: "orbita", repositoryPath: "/Users/x/orbita",
            folder: "/Users/x/orbita-io-d12", branch: CodeGrant.branch(type: .fix, title: "Corrige o login", fallback: "d12"),
            baseBranch: "main"
        )
        #expect(grant.branch == "fix/corrige-o-login" && grant.isActive)
        // A configuração e os ganchos do git do clone: rodariam comando na mão de quem usasse a pasta.
        #expect(grant.protectedPaths == ["/Users/x/orbita-io-d12/.git/config", "/Users/x/orbita-io-d12/.git/hooks"])

        let demand = Demand(title: "Título", origin: .user, conversationID: UUID(), createdAt: Date(timeIntervalSince1970: 1_796_212_800))
        var text = try OrbitaJSON.encodeString(demand)
        #expect(try OrbitaJSON.decode(Demand.self, from: text).pullRequests.isEmpty)
        var withRequest = demand
        let request = PullRequestRef(
            url: "https://github.com/a/b/pull/12", number: 12, branch: "fix/corrige-o-login", repository: "orbita",
            checkedAt: Date(timeIntervalSince1970: 1_796_212_800)
        )
        withRequest.store(request)
        text = try OrbitaJSON.encodeString(withRequest)
        #expect(try OrbitaJSON.decode(Demand.self, from: text) == withRequest)
        #expect(withRequest.pullRequest(of: grant)?.title == "PR #12")

        // O PR de outro repositório entra ao lado; o mesmo PR lido de novo toma o lugar dele.
        var site = request
        site.url = "https://github.com/a/site/pull/3"
        site.number = 3
        site.repository = "site"
        withRequest.store(site)
        var merged = request
        merged.state = .merged
        withRequest.store(merged)
        #expect(withRequest.pullRequests.map(\.number) == [12, 3])
        #expect(withRequest.openPullRequests.map(\.number) == [3])

        // A demanda gravada com um PR só (antes dos PRs por repositório) abre com ele na lista, sem
        // repositório, e ele casa com a liberação pela branch.
        var old = try JSONSerialization.jsonObject(with: Data(try OrbitaJSON.encodeString(demand).utf8)) as! [String: Any]
        old.removeValue(forKey: "pullRequests")
        old["pullRequest"] = ["url": "https://github.com/a/b/pull/12", "number": 12, "state": "open", "branch": "orbita/io/d12", "checkedAt": "2026-12-01T12:00:00Z"]
        let legacy = try OrbitaJSON.decode(Demand.self, from: String(data: try JSONSerialization.data(withJSONObject: old), encoding: .utf8)!)
        #expect(legacy.pullRequests.map(\.number) == [12])
        #expect(legacy.pullRequests.first?.repository == "")
        // A liberação dessa época é a da branch orbita/<planeta>/<demanda>.
        let before = CodeGrant(
            demandID: UUID(), agentID: AgentID("io"), repository: "orbita", repositoryPath: "/Users/x/orbita",
            folder: "/Users/x/orbita-io-d12", branch: "orbita/io/d12", baseBranch: "main"
        )
        #expect(legacy.pullRequest(of: before)?.number == 12)
        #expect(legacy.pullRequest(of: grant) == nil)
    }

    @Test("A demanda nova cita a mensagem pela referência; a citação guarda quem pediu, onde e o texto cortado; as pendências de fora não rodam com o expediente desligado")
    func outside() throws {
        let output = try OrbitaJSON.decode(TurnOutput.self, from: #"""
            {"messages":[],"newConversations":[],"demandUpdates":[],
             "newDemands":[{"title":"Orçamento","details":"","priority":"high","assignee":"","quote":"m2"},
                           {"title":"Sem citação","details":"","priority":"normal","assignee":""}],
             "proposals":[],"memory":{"update":false,"text":""}}
            """#)
        #expect(output.newDemands.map(\.quote) == ["m2", ""])
        #expect(TurnOutput.jsonSchema.contains(#""quote""#))

        let message = IncomingMessage(
            id: "A1", chat: "grupo@g.us", chatName: "Grupo da obra", isGroup: true, sender: "joao@s.whatsapp.net", senderName: "João",
            text: "  " + String(repeating: "a", count: 1_200), sentAt: Date(timeIntervalSince1970: 1_796_212_800)
        )
        let quote = DemandQuote(message)
        #expect(quote.messageID == "A1" && quote.chatName == "Grupo da obra" && quote.senderName == "João" && quote.isGroup)
        #expect(quote.text.count == DemandQuote.maxText + 1 && quote.text.hasSuffix("…"))
        #expect(quote.place == "Grupo da obra")
        var alone = quote
        alone.chatName = " "
        #expect(alone.place == "João")
        // A demanda guarda a citação, e a de antes desta etapa segue sem.
        var demand = Demand(number: 3, title: "Orçamento", origin: .agent(AgentID("europa")), conversationID: UUID(), createdAt: message.sentAt)
        demand.quote = quote
        #expect(try OrbitaJSON.decode(Demand.self, from: OrbitaJSON.encodeString(demand)) == demand)

        let conversation = UUID()
        for reason in [Pending.Reason.whatsapp(conversation: conversation, chat: "grupo@g.us", messages: ["A1"]), .routine(conversation: conversation, at: message.sentAt)] {
            let pending = Pending(agent: AgentID("europa"), reason: reason, createdAt: message.sentAt)
            #expect(try OrbitaJSON.decode(Pending.self, from: OrbitaJSON.encodeString(pending)) == pending)
            #expect(!pending.isDirect && pending.conversationID == conversation && pending.demandID == nil)
        }
    }

    @Test("A escuta tem teto e não repete conversa; “Nunca ler” e a escuta guardam o nome que a tela mostrava")
    func listening() throws {
        let validator = AgentValidator()
        var agent = Self.agent("Europa", skills: [.readWhatsApp])
        let chat = ListenedChat(ChatSummary(id: "grupo@g.us", name: "Grupo da obra", isGroup: true, participantCount: 7))
        #expect(chat == ListenedChat(id: "grupo@g.us", name: "Grupo da obra", isGroup: true))
        agent.listen = [chat, chat]
        #expect(validator.validate(agent, existing: [], mode: .create).map(\.message) == ["A mesma conversa está duas vezes na escuta."])
        agent.listen = (0...ListenedChat.maxListened).map { ListenedChat(id: "g\($0)@g.us", name: "Grupo \($0)", isGroup: true) }
        #expect(validator.validate(agent, existing: [], mode: .create).map(\.message) == ["Um agente escuta no máximo 30 conversas."])
        agent.listen = [chat]
        #expect(validator.validate(agent, existing: [], mode: .create).isEmpty)
        #expect(try OrbitaJSON.decode(Agent.self, from: OrbitaJSON.encodeString(agent)).listen == [chat])
    }

    @Test("A rotina da tela vira cron e volta; o horário que a tela não mostra é dito como está")
    func routine() throws {
        #expect(Routine().cron == "0 9 * * 1-5")
        #expect(Routine(days: .friday, hour: 17, minute: 0).cron == "0 17 * * 5")
        #expect(Routine(cron: "0 17 * * 5") == Routine(days: .friday, hour: 17, minute: 0))
        #expect(Routine(cron: " 30  8 * * 1-5 ") == Routine(days: .weekdays, hour: 8, minute: 30))
        #expect(Routine(cron: "5 7 * * 7")?.days == .sunday)
        #expect(Routine(cron: "0 9 * * *")?.label == "Todo dia às 09:00")
        #expect(Routine.describe("15 14 * * 6") == "Sábados às 14:15")
        for cron in ["0 9,18 * * *", "*/5 * * * *", "0 9 1 * *", "0 9 * 6 *", "0 9 * * 1,3", "nada"] {
            #expect(Routine(cron: cron) == nil)
            #expect(Routine.describe(cron) == "no horário \(cron)")
        }
        // Todo cron que a tela escreve é válido para o agendador.
        for days in Routine.Days.allCases {
            #expect(CronExpression.isValid(Routine(days: days, hour: 23, minute: 59).cron))
        }

        let turn = try OrbitaJSON.decode(ReceptionTurn.self, from: #"""
            {"reply":"Ok.","read":{"kind":"none","agent":"","demand":""},"actions":[
              {"kind":"createAgent","agent":"","planet":"Titã","role":"Revisão","context":"Você é a Titã.","skills":[],"model":"","manual":"","routine":"0 17 * * 5"},
              {"kind":"editAgent","agent":"Titã","planet":"Titã","role":"Revisão","context":"Você é a Titã.","skills":[],"model":"","manual":"","routine":""},
              {"kind":"editAgent","agent":"Titã","planet":"Titã","role":"Revisão","context":"Você é a Titã.","skills":[],"model":"","manual":""}]}
            """#)
        guard case .createAgent(let created, _) = turn.actions[0], case .editAgent(_, let kept, _) = turn.actions[1],
              case .editAgent(_, let old, _) = turn.actions[2] else {
            Issue.record("ações inesperadas")
            return
        }
        #expect(created.routine == "0 17 * * 5" && kept.routine == nil && old.routine == nil)
        #expect(ReceptionTurn.jsonSchema.contains(#""routine""#))
        let agent = created.agent(existing: [], now: Date(timeIntervalSince1970: 0))
        #expect(agent.routine == "0 17 * * 5")
        #expect(kept.applied(to: agent).routine == "0 17 * * 5")
        var removal = kept
        removal.routine = AgentDraft.noRoutine
        #expect(removal.applied(to: agent).routine == nil)
        #expect(removal.agent(existing: [], now: Date(timeIntervalSince1970: 0)).routine == nil)
    }

    // MARK: O que espera o usuário

    @Test("O que um agente espera de você: as propostas dele e as demandas dele em pede você, sem repetir a demanda que já tem proposta")
    func asks() {
        let io = AgentID("io"), tita = AgentID("tita"), europa = AgentID("europa")
        let talk = UUID()
        let merge = Demand(number: 6, title: "Corrigir o atalho", origin: .user, assignee: io, state: .needsYou, conversationID: UUID())
        let review = Demand(number: 3, title: "Revisar o contexto", origin: .user, assignee: tita, state: .needsYou, conversationID: talk)
        let running = Demand(number: 1, title: "Agentes vagos", origin: .user, assignee: io, state: .inProgress, conversationID: UUID())
        let code = Proposal(
            conversationID: running.conversationID, demandID: running.id, author: .agent(io),
            kind: .code(CodeChange(parts: [CodePart(agent: io, repository: "orbita", summary: "Muda o prompt")])), title: "Agentes vagos", detail: ""
        )
        let question = Proposal(conversationID: talk, demandID: review.id, author: .agent(tita), kind: .decision("Vale para todos?"), title: "Decisão", detail: "Vale para todos?")
        let fromLume = Proposal(conversationID: UUID(), author: .lume, kind: .editManual("Somos diretos."), title: "Manual", detail: "")
        let snapshot = CompanySnapshot(proposals: [code, question, fromLume], demands: [running, review, merge])

        // Do Io: a proposta dele e a demanda parada, que não tem proposta dele.
        #expect(snapshot.asks(of: io) == [.proposal(code), .demand(merge)])
        #expect(snapshot.asks(of: io).map(\.conversationID) == [running.conversationID, merge.conversationID])
        // Da Titã: a demanda em pede você aparece só pela proposta que ela carrega.
        #expect(snapshot.asks(of: tita) == [.proposal(question)])
        // A proposta do Lume não é de ninguém da equipe.
        #expect(snapshot.asks(of: europa).isEmpty)
        for agent in [io, tita, europa] {
            #expect(snapshot.needsUser(agent) == !snapshot.asks(of: agent).isEmpty)
        }
    }

    @Test("Ocupam o agente as demandas dele em andamento e, depois, as na fila; a que espera o usuário não conta")
    func work() {
        let io = AgentID("io"), tita = AgentID("tita")
        func demand(_ number: Int, _ assignee: AgentID?, _ state: Demand.State) -> Demand {
            Demand(number: number, title: "Demanda \(number)", origin: .user, assignee: assignee, state: state, conversationID: UUID())
        }
        // Na ordem do quadro: a da fila vem antes, mas a em andamento é a que ele faz agora.
        let queued = demand(1, io, .queued), running = demand(2, io, .inProgress), merge = demand(3, io, .needsYou)
        let other = demand(4, tita, .needsYou), unowned = demand(5, nil, .new), later = demand(6, io, .inProgress)
        let snapshot = CompanySnapshot(demands: [queued, running, merge, other, unowned, later])

        #expect(snapshot.work(of: io) == [running, later, queued])
        // Só com demanda esperando o usuário, ela está livre para outra.
        #expect(snapshot.work(of: tita).isEmpty && snapshot.needsUser(tita))
        #expect(snapshot.work(of: AgentID("europa")).isEmpty)
    }

    @Test("Aberta para responder a uma proposta, a conversa para na fala que a explica, ou no cartão")
    func landing() {
        let talk = Conversation(kind: .team(topic: "Revisar"))
        let tita = Author.agent(AgentID("tita"))
        let explained = UUID(), alone = UUID(), afterNotice = UUID()
        let messages = [
            ConversationMessage(conversationID: talk.id, author: .user, text: "E aí?"),
            ConversationMessage(conversationID: talk.id, author: tita, text: "Mudar o contexto", proposalID: alone),
            ConversationMessage(conversationID: talk.id, author: tita, text: "Proponho uma linha a mais:"),
            ConversationMessage(conversationID: talk.id, author: tita, text: "Decisão", proposalID: explained),
            ConversationMessage(conversationID: talk.id, author: tita, text: "O turno falhou.", isError: true),
            ConversationMessage(conversationID: talk.id, author: tita, text: "Outra decisão", proposalID: afterNotice),
        ]
        let detail = ConversationDetail(conversation: talk, messages: messages)
        #expect(detail.landing(for: explained) == messages[2].id)
        // A fala de antes é de outro autor, é outro cartão ou é um erro: para no próprio cartão.
        #expect(detail.landing(for: alone) == messages[1].id)
        #expect(detail.landing(for: afterNotice) == messages[5].id)
        #expect(detail.landing(for: UUID()) == nil)
        #expect(ConversationDetail(conversation: talk, messages: [messages[3]]).landing(for: explained) == messages[3].id)
    }
}
