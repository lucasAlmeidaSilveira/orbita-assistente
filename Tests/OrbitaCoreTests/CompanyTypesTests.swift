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

    @Test("As pendências: só a conversa direta (e a resposta a uma proposta dela) roda com o expediente desligado")
    func pendings() throws {
        let conversation = UUID(), other = UUID()
        let reasons: [Pending.Reason] = [
            .directMessage(conversation: conversation, message: other), .mention(conversation: conversation, message: other),
            .userMessage(conversation: conversation, message: other), .demandAssigned(demand: other, conversation: conversation),
            .demandChanged(demand: other, conversation: conversation), .newDemand(demand: other, conversation: conversation),
            .proposalAnswered(proposal: other, conversation: conversation, inDirect: true),
            .proposalAnswered(proposal: other, conversation: conversation, inDirect: false),
        ]
        let pendings = reasons.map { Pending(agent: AgentID("io"), reason: $0, createdAt: Self.date) }
        #expect(pendings.map(\.isDirect) == [true, false, false, false, false, false, true, false])
        #expect(pendings.allSatisfy { $0.conversationID == conversation })
        #expect(pendings.map { $0.demandID != nil } == [false, false, false, true, true, true, false, false])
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

        for text in [TurnOutput.jsonSchema, ReceptionTurn.jsonSchema] {
            #expect(!text.contains("null"))
            #expect(try JSONSerialization.jsonObject(with: Data(text.utf8)) is [String: Any])
        }
        #expect(TurnOutput.jsonSchema.contains(#""required":["demandUpdates","memory","messages","newConversations","newDemands","proposals","pullRequest"]"#))
    }

    @Test("A proposta de código e o pedido de PR vêm planos; sem demanda, o turno não pede PR")
    func codeOutput() throws {
        let output = try OrbitaJSON.decode(TurnOutput.self, from: #"""
            {"messages":[],"newConversations":[],"demandUpdates":[],"newDemands":[],
             "proposals":[{"kind":"code","conversation":"","agent":"","planet":"","role":"","context":"","skills":[],"model":"","text":"",
                           "demand":"d12","repository":"orbita-assistente","summary":"Muda o prompt.","plan":"1. Editar.","testing":"Scripts/test.sh","sites":["registry.npmjs.org"]}],
             "pullRequest":{"demand":"d12","title":"Muda o prompt","body":"O que mudou."},
             "memory":{"update":false,"text":""}}
            """#)
        #expect(output.proposals.map(\.kind) == [.code(demand: "d12", CodeChange(
            repository: "orbita-assistente", summary: "Muda o prompt.", plan: "1. Editar.", testing: "Scripts/test.sh", sites: ["registry.npmjs.org"]
        ))])
        #expect(output.pullRequest == TurnOutput.PullRequest(demand: "d12", title: "Muda o prompt", body: "O que mudou."))

        let none = try OrbitaJSON.decode(TurnOutput.self, from: #"""
            {"messages":[],"newConversations":[],"demandUpdates":[],"newDemands":[],"proposals":[],
             "pullRequest":{"demand":" ","title":"","body":""},"memory":{"update":false,"text":""}}
            """#)
        #expect(none.pullRequest == nil)
        // A saída de antes desta etapa, sem o campo, continua valendo.
        let old = try OrbitaJSON.decode(TurnOutput.self, from: #"{"messages":[],"memory":{"update":false,"text":""}}"#)
        #expect(old.pullRequest == nil)
    }

    @Test("A alteração de código: textos aparados, sites reduzidos ao domínio e o que falta dito")
    func codeChange() {
        let change = CodeChange(
            repository: " orbita ", summary: " Muda X. ", plan: "Passos.", testing: "Testes.",
            sites: ["https://Registry.npmjs.org/pacote", "registry.npmjs.org", " github.com:443 "]
        ).normalized
        #expect(change.repository == "orbita" && change.summary == "Muda X.")
        #expect(change.sites == ["registry.npmjs.org", "github.com"])
        #expect(change.problem == nil)
        #expect(CodeChange(repository: "orbita", summary: "Muda.", plan: "", testing: "t").problem == "A proposta de código veio sem o plano.")
        #expect(CodeChange(repository: "orbita", summary: "Muda.", plan: "p", testing: "").problem == "A proposta de código não diz como vai testar.")
        #expect(CodeChange(repository: "orbita", summary: "Muda.", plan: "p", testing: "t", sites: ["localhost"]).problem == "“localhost” não é um domínio.")
        #expect(CodeChange(repository: "orbita", summary: "Muda.", plan: "p", testing: "t", sites: ["a b.com"]).problem == "“a b.com” não é um domínio.")
        #expect(!CodeChange.isDomain("-x.com") && CodeChange.isDomain("api.github.com"))
    }

    @Test("A liberação diz a branch e o que ninguém escreve na pasta de trabalho; a demanda antiga não tem PR")
    func codeGrant() throws {
        let grant = CodeGrant(
            demandID: UUID(), agentID: AgentID("io"), repository: "orbita", repositoryPath: "/Users/x/orbita",
            folder: "/Users/x/orbita-io-d12", branch: CodeGrant.branch(planet: "io", demand: "d12"), baseBranch: "main"
        )
        #expect(grant.branch == "orbita/io/d12" && grant.isActive)
        // A configuração e os ganchos do git do clone: rodariam comando na mão de quem usasse a pasta.
        #expect(grant.protectedPaths == ["/Users/x/orbita-io-d12/.git/config", "/Users/x/orbita-io-d12/.git/hooks"])

        let demand = Demand(title: "Título", origin: .user, conversationID: UUID(), createdAt: Date(timeIntervalSince1970: 1_796_212_800))
        var text = try OrbitaJSON.encodeString(demand)
        #expect(try OrbitaJSON.decode(Demand.self, from: text).pullRequest == nil)
        var withRequest = demand
        withRequest.pullRequest = PullRequestRef(url: "https://github.com/a/b/pull/12", number: 12, branch: "orbita/io/d12", checkedAt: Date(timeIntervalSince1970: 1_796_212_800))
        text = try OrbitaJSON.encodeString(withRequest)
        #expect(try OrbitaJSON.decode(Demand.self, from: text) == withRequest)
        #expect(withRequest.pullRequest?.title == "PR #12")
    }
}
