import Foundation

/// O que espera um agente: o motivo de ele acordar. Fica no banco e sobrevive a reinício; um turno
/// leva todas as pendências do agente e as marca como consumidas.
public struct Pending: Codable, Sendable, Hashable, Identifiable {
    public enum Reason: Codable, Sendable, Hashable {
        /// Uma mensagem do usuário na conversa direta. Roda mesmo com o expediente desligado.
        case directMessage(conversation: UUID, message: UUID)
        /// Alguém chamou o agente com `@` numa conversa de equipe.
        case mention(conversation: UUID, message: UUID)
        /// O usuário escreveu, sem chamar ninguém, numa conversa de equipe que é do agente.
        case userMessage(conversation: UUID, message: UUID)
        /// Uma demanda passou a ser dele.
        case demandAssigned(demand: UUID, conversation: UUID)
        /// Outro mudou uma demanda dele (ou a tirou dele).
        case demandChanged(demand: UUID, conversation: UUID)
        /// Uma demanda nova sem responsável, para quem tem a habilidade Coordenar.
        case newDemand(demand: UUID, conversation: UUID)
        /// O usuário respondeu uma proposta dele. `inDirect`: a proposta estava na conversa direta,
        /// e a resposta roda mesmo com o expediente desligado.
        case proposalAnswered(proposal: UUID, conversation: UUID, inDirect: Bool)
        /// Mensagens novas numa conversa do WhatsApp que ele escuta, depois de ela parar. A
        /// `conversation` é a direta dele com o usuário, onde o turno aparece.
        case whatsapp(conversation: UUID, chat: ContactID, messages: [String])
        /// Quem escuta o WhatsApp levou para a conversa de uma demanda dele o que chegou por lá e
        /// completa o trabalho. `message` é a fala com esse contexto, na conversa da demanda.
        case whatsappContext(demand: UUID, conversation: UUID, message: UUID)
        /// A rotina dele venceu.
        case routine(conversation: UUID, at: Date)
        /// O trabalho de código de uma demanda ficou pronto (cada liberação abriu o PR) e ele, que
        /// tem a habilidade Revisar e não fez parte, confere antes de a demanda pedir o usuário.
        case review(demand: UUID, conversation: UUID)
        /// Uma demanda dele está aberta e parada: ninguém foi chamado nela, e nada espera o usuário.
        case resume(demand: UUID, conversation: UUID)
        /// O Lume, pelo usuário, pediu algo a ele. A `conversation` é a direta dele, onde o pedido
        /// fica escrito e onde ele responde. Roda mesmo com o expediente desligado.
        case lumeRequest(conversation: UUID, message: UUID)
    }

    public let id: UUID
    public let agent: AgentID
    public let reason: Reason
    public let createdAt: Date
    /// O turno que a consumiu; `nil` enquanto espera.
    public var turnID: UUID?

    public init(id: UUID = UUID(), agent: AgentID, reason: Reason, createdAt: Date = Date(), turnID: UUID? = nil) {
        self.id = id
        self.agent = agent
        self.reason = reason
        self.createdAt = createdAt
        self.turnID = turnID
    }

    /// Pendência que roda com o expediente desligado: o que o usuário pediu direto, ou pelo Lume.
    public var isDirect: Bool {
        switch reason {
        case .directMessage, .lumeRequest: true
        case .proposalAnswered(_, _, let inDirect): inDirect
        case .mention, .userMessage, .demandAssigned, .demandChanged, .newDemand, .whatsapp, .whatsappContext, .routine,
             .review, .resume: false
        }
    }

    /// A conversa de onde a pendência veio.
    public var conversationID: UUID {
        switch reason {
        case .directMessage(let conversation, _), .mention(let conversation, _), .userMessage(let conversation, _),
             .demandAssigned(_, let conversation), .demandChanged(_, let conversation), .newDemand(_, let conversation),
             .proposalAnswered(_, let conversation, _), .whatsapp(let conversation, _, _),
             .whatsappContext(_, let conversation, _), .routine(let conversation, _), .lumeRequest(let conversation, _),
             .review(_, let conversation), .resume(_, let conversation):
            conversation
        }
    }

    /// A demanda de que a pendência trata, se for de uma.
    public var demandID: UUID? {
        switch reason {
        case .demandAssigned(let demand, _), .demandChanged(let demand, _), .newDemand(let demand, _),
             .whatsappContext(let demand, _, _), .review(let demand, _), .resume(let demand, _): demand
        case .directMessage, .mention, .userMessage, .proposalAnswered, .whatsapp, .routine, .lumeRequest: nil
        }
    }

    /// Um pedido do Lume: a resposta do agente volta para a conversa com o Lume.
    public var isLumeRequest: Bool {
        if case .lumeRequest = reason { true } else { false }
    }

    /// Continua valendo quando a conversa é limpa: o WhatsApp e a rotina não citam nada dela.
    public var outlivesClearing: Bool {
        switch reason {
        case .whatsapp, .routine: true
        case .directMessage, .mention, .userMessage, .demandAssigned, .demandChanged, .newDemand, .proposalAnswered,
             .whatsappContext, .lumeRequest, .review, .resume: false
        }
    }
}

/// Um turno de um agente: uma chamada ao modelo com as pendências dele. Gravado uma vez, quando
/// termina, e nunca alterado.
public struct AgentTurn: Codable, Sendable, Hashable, Identifiable {
    public enum Outcome: Codable, Sendable, Hashable {
        case ok
        case failed(String)
    }

    public let id: UUID
    public let agent: AgentID
    public let pendings: [UUID]
    public let model: String
    public let startedAt: Date
    public let endedAt: Date
    public let outcome: Outcome
    /// O que a saída pediu e o Helper recusou, com o motivo.
    public let rejections: [String]
    public let usage: UsageTotals
    /// As demandas de que o turno tratou: as das conversas das pendências dele ou, sem nenhuma,
    /// as que ele criou. É por elas que o consumo do turno entra na conta de cada demanda.
    public let demands: [UUID]

    public init(
        id: UUID = UUID(), agent: AgentID, pendings: [UUID], model: String, startedAt: Date, endedAt: Date,
        outcome: Outcome, rejections: [String] = [], usage: UsageTotals = UsageTotals(), demands: [UUID] = []
    ) {
        self.id = id
        self.agent = agent
        self.pendings = pendings
        self.model = model
        self.startedAt = startedAt
        self.endedAt = endedAt
        self.outcome = outcome
        self.rejections = rejections
        self.usage = usage
        self.demands = demands
    }

    private enum CodingKeys: String, CodingKey {
        case id, agent, pendings, model, startedAt, endedAt, outcome, rejections, usage, demands
    }

    /// Os turnos gravados antes do consumo por demanda não têm `demands`.
    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(UUID.self, forKey: .id)
        agent = try container.decode(AgentID.self, forKey: .agent)
        pendings = try container.decode([UUID].self, forKey: .pendings)
        model = try container.decode(String.self, forKey: .model)
        startedAt = try container.decode(Date.self, forKey: .startedAt)
        endedAt = try container.decode(Date.self, forKey: .endedAt)
        outcome = try container.decode(Outcome.self, forKey: .outcome)
        rejections = try container.decode([String].self, forKey: .rejections)
        usage = try container.decode(UsageTotals.self, forKey: .usage)
        demands = try container.decodeIfPresent([UUID].self, forKey: .demands) ?? []
    }
}

/// A saída de um turno de agente. O modelo cita conversas e demandas por referência curta (`c3`,
/// `d12`), que o código troca pelo id e recusa quando não existe. Na chamada ao modelo tudo vai
/// plano, sem `null`: o campo que não se usa vem vazio.
public struct TurnOutput: Sendable, Hashable, Decodable {
    public struct Message: Sendable, Hashable, Decodable {
        /// A referência da conversa (`c3`).
        public var conversation: String
        public var text: String
        /// Os nomes de quem é chamado com `@`.
        public var mentions: [String]

        public init(conversation: String, text: String, mentions: [String] = []) {
            self.conversation = conversation
            self.text = text
            self.mentions = mentions
        }
    }

    /// Uma conversa de equipe que o agente abre, chamando colegas.
    public struct NewConversation: Sendable, Hashable, Decodable {
        public var topic: String
        /// Os nomes de quem é chamado.
        public var with: [String]
        public var text: String

        public init(topic: String, with: [String], text: String) {
            self.topic = topic
            self.with = with
            self.text = text
        }
    }

    /// Uma mudança numa demanda. Só o comentário é livre; o resto pede Coordenar, ou ser o
    /// responsável (para o estado da própria).
    public struct DemandUpdate: Sendable, Hashable, Decodable {
        public enum Assignee: Sendable, Hashable {
            case keep
            case none
            case named(String)
        }

        /// A referência da demanda (`d12`).
        public var demand: String
        public var priority: Demand.Priority?
        public var assignee: Assignee
        public var state: Demand.State?
        /// O que o agente diz na conversa da demanda; vazio quando não diz nada.
        public var comment: String

        public init(
            demand: String, priority: Demand.Priority? = nil, assignee: Assignee = .keep,
            state: Demand.State? = nil, comment: String = ""
        ) {
            self.demand = demand
            self.priority = priority
            self.assignee = assignee
            self.state = state
            self.comment = comment
        }

        private enum CodingKeys: String, CodingKey { case demand, priority, assignee, state, comment }

        public init(from decoder: any Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            demand = try container.decode(String.self, forKey: .demand)
            priority = try TurnOutput.optional(Demand.Priority.self, container, .priority)
            state = try TurnOutput.optional(Demand.State.self, container, .state)
            assignee = TurnOutput.assignee(try container.decodeIfPresent(String.self, forKey: .assignee) ?? "")
            comment = try container.decodeIfPresent(String.self, forKey: .comment) ?? ""
        }
    }

    public struct NewDemand: Sendable, Hashable, Decodable {
        public var title: String
        public var details: String
        public var priority: Demand.Priority
        /// O nome do responsável; vazio deixa sem. Atribuir pede Coordenar.
        public var assignee: String
        /// A mensagem do WhatsApp de onde o pedido veio, pela referência do turno (`m4`); vazio: nenhuma.
        public var quote: String
        /// Uma conversa de equipe deste turno, ainda sem demanda, que passa a ser a da demanda (`c3`):
        /// o assunto que virou trabalho continua nela, sem abrir outra. Vazio: a demanda abre a dela.
        public var conversation: String
        /// Os colegas chamados para a conversa da demanda: acordam e trabalham nela.
        public var with: [String]

        public init(
            title: String, details: String = "", priority: Demand.Priority = .normal, assignee: String = "", quote: String = "",
            conversation: String = "", with: [String] = []
        ) {
            self.title = title
            self.details = details
            self.priority = priority
            self.assignee = assignee
            self.quote = quote
            self.conversation = conversation
            self.with = with
        }

        private enum CodingKeys: String, CodingKey { case title, details, priority, assignee, quote, conversation, with }

        public init(from decoder: any Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            title = try container.decode(String.self, forKey: .title)
            details = try container.decodeIfPresent(String.self, forKey: .details) ?? ""
            priority = try TurnOutput.optional(Demand.Priority.self, container, .priority) ?? .normal
            assignee = try container.decodeIfPresent(String.self, forKey: .assignee) ?? ""
            quote = try container.decodeIfPresent(String.self, forKey: .quote) ?? ""
            conversation = try container.decodeIfPresent(String.self, forKey: .conversation) ?? ""
            with = try container.decodeIfPresent([String].self, forKey: .with) ?? []
        }
    }

    /// Uma parte da proposta de código, como o modelo pede: quem altera, pelo nome (vazio: quem
    /// propõe), e o repositório, pelo nome na ficha dele.
    public struct CodePartRequest: Sendable, Hashable, Decodable {
        public var agent: String
        public var repository: String
        public var summary: String
        public var plan: String
        public var testing: String
        public var sites: [String]
        /// O tipo da alteração, que abre o nome da branch. Sem ele, ou com um que não existe, `feat`:
        /// é só o nome, e não derruba a saída do turno.
        public var type: ChangeType

        public init(
            agent: String = "", repository: String, summary: String, plan: String = "", testing: String = "", sites: [String] = [],
            type: ChangeType = .feat
        ) {
            self.agent = agent
            self.repository = repository
            self.summary = summary
            self.plan = plan
            self.testing = testing
            self.sites = sites
            self.type = type
        }

        private enum CodingKeys: String, CodingKey { case agent, repository, summary, plan, testing, sites, type }

        public init(from decoder: any Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            func text(_ key: CodingKeys) throws -> String { try container.decodeIfPresent(String.self, forKey: key) ?? "" }
            agent = try text(.agent)
            repository = try text(.repository)
            summary = try text(.summary)
            plan = try text(.plan)
            testing = try text(.testing)
            sites = try container.decodeIfPresent([String].self, forKey: .sites) ?? []
            type = ChangeType(rawValue: try text(.type).trimmingCharacters(in: .whitespaces).lowercased()) ?? .feat
        }
    }

    /// O que o agente pede ao usuário. Vira cartão na conversa e só vale com o Aprovar.
    public struct ProposalRequest: Sendable, Hashable, Decodable {
        public enum Kind: Sendable, Hashable {
            /// Trocar o contexto de um colega, pelo nome (pede a habilidade Prompts).
            case editContext(agent: String, context: String)
            /// Criar um agente (pede a habilidade Prompts).
            case createAgent(AgentDraft)
            /// Trocar as skills do skills.sh de um colega, pelo nome (pede a habilidade Prompts).
            /// `packs` é a lista inteira que fica.
            case editPacks(agent: String, packs: [String])
            /// Uma pergunta de sim ou não ao usuário.
            case decision(String)
            /// Alterar os repositórios de uma demanda, uma parte por repositório (pede a habilidade
            /// Código). `demand` é a referência da demanda (`d12`), ou `TurnOutput.newDemand` para a
            /// primeira criada neste turno.
            case code(demand: String, parts: [CodePartRequest])
        }

        /// A referência da conversa onde o cartão aparece. A proposta de código não usa: o cartão
        /// dela vai para a conversa da demanda.
        public var conversation: String
        public var kind: Kind
        /// Por que o agente recomenda aprovar; vazio quando não recomenda. Com a aprovação das
        /// recomendadas ligada, é o que deixa a proposta valer sem o usuário.
        public var recommendation: String

        public init(conversation: String, kind: Kind, recommendation: String = "") {
            self.conversation = conversation
            self.kind = kind
            self.recommendation = recommendation
        }

        private enum CodingKeys: String, CodingKey {
            case conversation, kind, agent, planet, role, context, skills, model, text, packs, demand, parts, recommendation
        }

        public init(from decoder: any Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            conversation = try container.decodeIfPresent(String.self, forKey: .conversation) ?? ""
            func text(_ key: CodingKeys) throws -> String { try container.decodeIfPresent(String.self, forKey: key) ?? "" }
            recommendation = try text(.recommendation)
            let name = try container.decode(String.self, forKey: .kind)
            switch name {
            case "editContext":
                kind = .editContext(agent: try text(.agent), context: try text(.context))
            case "createAgent":
                var model: ModelRef?
                let alias = try text(.model)
                if !alias.isEmpty {
                    guard let known = ModelCatalog.model(alias: alias) else {
                        throw DecodingError.dataCorruptedError(forKey: .model, in: container, debugDescription: "modelo desconhecido: \(alias)")
                    }
                    model = known
                }
                kind = .createAgent(AgentDraft(
                    planet: try text(.planet), role: try text(.role), context: try text(.context),
                    skills: Set(try container.decodeIfPresent([Skill].self, forKey: .skills) ?? []), model: model,
                    packs: try container.decodeIfPresent([String].self, forKey: .packs)
                ))
            case "editPacks":
                kind = .editPacks(agent: try text(.agent), packs: try container.decodeIfPresent([String].self, forKey: .packs) ?? [])
            case "decision":
                kind = .decision(try text(.text))
            case "code":
                kind = .code(demand: try text(.demand), parts: try container.decodeIfPresent([CodePartRequest].self, forKey: .parts) ?? [])
            default:
                throw DecodingError.dataCorruptedError(forKey: .kind, in: container, debugDescription: "proposta desconhecida: \(name)")
            }
        }
    }

    /// O pedido de abrir (ou atualizar) o PR de uma liberação de código: um repositório de uma
    /// demanda. O Helper confere, sobe a branch e abre o PR; o merge é do usuário.
    public struct PullRequest: Sendable, Hashable, Decodable {
        /// A referência da demanda (`d12`).
        public var demand: String
        /// O repositório da liberação, pelo nome na ficha. Vazio: a única liberação do agente na demanda.
        public var repository: String
        public var title: String
        public var body: String

        public init(demand: String, repository: String = "", title: String, body: String = "") {
            self.demand = demand
            self.repository = repository
            self.title = title
            self.body = body
        }

        private enum CodingKeys: String, CodingKey { case demand, repository, title, body }

        public init(from decoder: any Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            demand = try container.decodeIfPresent(String.self, forKey: .demand) ?? ""
            repository = try container.decodeIfPresent(String.self, forKey: .repository) ?? ""
            title = try container.decodeIfPresent(String.self, forKey: .title) ?? ""
            body = try container.decodeIfPresent(String.self, forKey: .body) ?? ""
        }

        public static let maxTitle = 120
        public static let maxBody = 8_000
    }

    /// O título de uma conversa direta de assunto que ainda não tem um, dado na primeira resposta.
    public struct Title: Sendable, Hashable, Decodable {
        /// A referência da conversa (`c3`).
        public var conversation: String
        public var title: String

        public init(conversation: String, title: String) {
            self.conversation = conversation
            self.title = title
        }
    }

    /// Uma consulta a um banco da ficha (pede a habilidade Banco de dados). O Helper confere que
    /// é só leitura, roda e chama o agente de novo, no mesmo turno, com o resultado.
    public struct Query: Sendable, Hashable, Decodable {
        /// O nome do banco na ficha.
        public var database: String
        public var sql: String

        public init(database: String, sql: String) {
            self.database = database
            self.sql = sql
        }

        /// Quanto cabe numa consulta.
        public static let maxSQL = 4_000
    }

    /// Uma chamada a uma rota de API da ficha (pede a habilidade Rotas de API). O Helper confere que
    /// a rota está marcada, chama com a chave e chama o agente de novo, no mesmo turno, com a resposta.
    public struct Call: Sendable, Hashable, Decodable {
        /// O nome da API.
        public var api: String
        public var method: ApiMethod
        /// O caminho, com os trechos entre chaves já preenchidos (`/api/tasks/42`).
        public var path: String
        /// A consulta sem o `?` (`status=aberta&limite=10`); vazia quando não tem.
        public var query: String
        /// O corpo em JSON; vazio quando não tem.
        public var body: String

        public init(api: String, method: ApiMethod, path: String, query: String = "", body: String = "") {
            self.api = api
            self.method = method
            self.path = path
            self.query = query
            self.body = body
        }

        private enum CodingKeys: String, CodingKey { case api, method, path, query, body }

        public init(from decoder: any Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            api = try container.decode(String.self, forKey: .api)
            method = try container.decode(ApiMethod.self, forKey: .method)
            path = try container.decode(String.self, forKey: .path)
            query = try container.decodeIfPresent(String.self, forKey: .query) ?? ""
            body = try container.decodeIfPresent(String.self, forKey: .body) ?? ""
        }
    }

    /// O uso de uma ferramenta de um conector da ficha (pede a habilidade Conectores). O Helper
    /// confere que a ficha deixa, chama o servidor e chama o agente de novo, no mesmo turno, com o
    /// resultado.
    public struct ConnectorCall: Sendable, Hashable, Decodable {
        /// O nome do conector.
        public var connector: String
        public var tool: String
        /// Os argumentos, um objeto JSON em texto; vazio quando a ferramenta não pede nenhum.
        public var arguments: String

        public init(connector: String, tool: String, arguments: String = "") {
            self.connector = connector
            self.tool = tool
            self.arguments = arguments
        }

        private enum CodingKeys: String, CodingKey { case connector, tool, arguments }

        public init(from decoder: any Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            connector = try container.decode(String.self, forKey: .connector)
            tool = try container.decode(String.self, forKey: .tool)
            arguments = try container.decodeIfPresent(String.self, forKey: .arguments) ?? ""
        }
    }

    /// Um pedido de leitura dos logs do GitHub Actions de um repositório da ficha (pede a habilidade
    /// Código). O Helper confere que o repositório é do agente, lê com o `gh` e chama o agente de
    /// novo, no mesmo turno, com o que achou.
    public struct LogRequest: Sendable, Hashable, Decodable {
        /// O nome do repositório na ficha; vazio quando ele tem um só, ou quando `run` é um endereço.
        public var repository: String
        /// O número ou o endereço de um run, um PR (`PR 12`), ou `latest`: a lista dos últimos runs.
        public var run: String
        /// O nome do job; vazio lê os que falharam.
        public var job: String

        public init(repository: String = "", run: String, job: String = "") {
            self.repository = repository
            self.run = run
            self.job = job
        }

        private enum CodingKeys: String, CodingKey { case repository, run, job }

        public init(from decoder: any Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            repository = try container.decodeIfPresent(String.self, forKey: .repository) ?? ""
            run = try container.decodeIfPresent(String.self, forKey: .run) ?? ""
            job = try container.decodeIfPresent(String.self, forKey: .job) ?? ""
        }

        /// Como o agente pede a lista dos últimos runs.
        public static let latest = "latest"
    }

    /// O veredito de uma revisão que o turno pediu (`<revisao>`): o trabalho de código de uma
    /// demanda confere com o pedido, ou precisa mudar antes de chegar ao usuário.
    public struct Review: Sendable, Hashable, Decodable {
        public enum Verdict: String, Sendable, Decodable {
            case approved
            case changes
        }

        /// A referência da demanda (`d12`).
        public var demand: String
        public var verdict: Verdict
        /// Aprovado: o que foi conferido, em uma ou duas linhas. Mudanças: o que falta ou está
        /// errado, com o arquivo, para quem fez corrigir.
        public var comment: String

        public init(demand: String, verdict: Verdict, comment: String = "") {
            self.demand = demand
            self.verdict = verdict
            self.comment = comment
        }

        public static let maxComment = 2_000
    }

    /// O resumo novo de uma conversa longa, quando o turno mostrou as mensagens que vão sair da
    /// janela e pediu por ele.
    public struct Digest: Sendable, Hashable, Decodable {
        /// A referência da conversa (`c3`).
        public var conversation: String
        public var text: String

        public init(conversation: String, text: String) {
            self.conversation = conversation
            self.text = text
        }
    }

    /// O que o agente pede para abrir antes de responder: o texto de uma skill da ficha que veio só
    /// pela descrição, de um arquivo `.md` da conversa cujo texto ficou fora do turno, ou de um
    /// aprendizado da equipe que veio só pelo título. O Helper chama de novo, no mesmo turno, com o
    /// texto; é uma rodada só por turno.
    public struct Open: Sendable, Hashable, Decodable {
        /// Os nomes das skills.
        public var skills: [String]
        /// As referências dos arquivos (`a2`).
        public var files: [String]
        /// As referências dos aprendizados (`ap3`).
        public var lessons: [String]

        public init(skills: [String] = [], files: [String] = [], lessons: [String] = []) {
            self.skills = skills
            self.files = files
            self.lessons = lessons
        }

        private enum CodingKeys: String, CodingKey { case skills, files, lessons }

        public init(from decoder: any Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            func names(_ key: CodingKeys) throws -> [String] {
                (try container.decodeIfPresent([String].self, forKey: key) ?? [])
                    .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
            }
            skills = try names(.skills)
            files = try names(.files)
            lessons = try names(.lessons)
        }

        public var isEmpty: Bool { skills.isEmpty && files.isEmpty && lessons.isEmpty }
    }

    /// Um aprendizado que o agente grava para a equipe: como se resolve um tipo de pedido. Sem
    /// `ref`, é novo; com a referência de um que o turno mostrou (`ap3`), troca o título e o texto dele.
    public struct LessonNote: Sendable, Hashable, Decodable {
        public var ref: String
        public var title: String
        public var text: String
        /// A demanda em que ele nasceu, pela referência (`d12`); vazio quando não nasceu de uma.
        public var demand: String

        public init(ref: String = "", title: String, text: String, demand: String = "") {
            self.ref = ref
            self.title = title
            self.text = text
            self.demand = demand
        }

        private enum CodingKeys: String, CodingKey { case ref, title, text, demand }

        public init(from decoder: any Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            ref = try container.decodeIfPresent(String.self, forKey: .ref) ?? ""
            title = try container.decodeIfPresent(String.self, forKey: .title) ?? ""
            text = try container.decodeIfPresent(String.self, forKey: .text) ?? ""
            demand = try container.decodeIfPresent(String.self, forKey: .demand) ?? ""
        }
    }

    public var messages: [Message]
    public var newConversations: [NewConversation]
    public var demandUpdates: [DemandUpdate]
    public var newDemands: [NewDemand]
    public var proposals: [ProposalRequest]
    /// As consultas ao banco. Na rodada em que vêm, o resto da saída não vale: o agente responde
    /// na rodada seguinte, com o resultado.
    public var queries: [Query]
    /// As chamadas às rotas de API. Como as consultas: na rodada em que vêm, o resto da saída não
    /// vale, e o agente responde na rodada seguinte, com as respostas.
    public var calls: [Call]
    /// Os usos de conectores. Como as consultas e as chamadas: na rodada em que vêm, o resto da saída
    /// não vale, e o agente responde na rodada seguinte, com os resultados.
    public var connectorCalls: [ConnectorCall]
    /// As leituras dos logs do GitHub Actions. Como as consultas: na rodada em que vêm, o resto da
    /// saída não vale, e o agente responde na rodada seguinte, com os logs.
    public var logs: [LogRequest]
    /// Os PRs que o turno pede, um por liberação; vazio quando não pede nenhum.
    public var pullRequests: [PullRequest]
    /// Os títulos das conversas diretas de assunto que ainda não têm um.
    public var titles: [Title]
    /// O que ele pede para abrir. Como as consultas: na rodada em que vem, o resto da saída não
    /// vale, e o agente responde na rodada seguinte, com o texto.
    public var open: Open
    /// Os resumos das conversas longas que o turno pediu; vazio nas outras vezes.
    public var digests: [Digest]
    /// Os vereditos das revisões que o turno pediu; vazio nas outras vezes.
    public var reviews: [Review]
    /// Os aprendizados que o turno grava para a equipe; vazio quando não grava, que é o normal.
    public var lessons: [LessonNote]
    /// O texto novo inteiro da memória; `nil` mantém a de agora.
    public var memory: String?

    public init(
        messages: [Message] = [], newConversations: [NewConversation] = [], demandUpdates: [DemandUpdate] = [],
        newDemands: [NewDemand] = [], proposals: [ProposalRequest] = [], queries: [Query] = [], calls: [Call] = [],
        pullRequests: [PullRequest] = [], titles: [Title] = [], open: Open = Open(), digests: [Digest] = [],
        reviews: [Review] = [], lessons: [LessonNote] = [], memory: String? = nil, connectorCalls: [ConnectorCall] = [],
        logs: [LogRequest] = []
    ) {
        self.messages = messages
        self.newConversations = newConversations
        self.demandUpdates = demandUpdates
        self.newDemands = newDemands
        self.proposals = proposals
        self.queries = queries
        self.calls = calls
        self.connectorCalls = connectorCalls
        self.logs = logs
        self.pullRequests = pullRequests
        self.titles = titles
        self.open = open
        self.digests = digests
        self.reviews = reviews
        self.lessons = lessons
        self.memory = memory
    }

    private enum CodingKeys: String, CodingKey {
        case messages, newConversations, demandUpdates, newDemands, proposals, queries, calls, pullRequests, titles, open, digests, reviews
        case lessons, memory, connectorCalls, logs
    }

    /// Na proposta de código, a demanda que o mesmo turno criou em `newDemands` (a primeira).
    public static let newDemand = "nova"

    /// Na chamada ao modelo a memória vai plana, sem `null`: `update` diz se ela troca.
    private struct FlatMemory: Decodable {
        let update: Bool
        let text: String
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        messages = try container.decode([Message].self, forKey: .messages)
        newConversations = try container.decodeIfPresent([NewConversation].self, forKey: .newConversations) ?? []
        demandUpdates = try container.decodeIfPresent([DemandUpdate].self, forKey: .demandUpdates) ?? []
        newDemands = try container.decodeIfPresent([NewDemand].self, forKey: .newDemands) ?? []
        proposals = try container.decodeIfPresent([ProposalRequest].self, forKey: .proposals) ?? []
        queries = (try container.decodeIfPresent([Query].self, forKey: .queries) ?? [])
            .filter { !$0.sql.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        calls = (try container.decodeIfPresent([Call].self, forKey: .calls) ?? [])
            .filter { !$0.api.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        connectorCalls = (try container.decodeIfPresent([ConnectorCall].self, forKey: .connectorCalls) ?? [])
            .filter { !$0.connector.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        logs = (try container.decodeIfPresent([LogRequest].self, forKey: .logs) ?? [])
            .filter { !$0.run.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        // Plano, sem `null`: o pedido com a demanda vazia não é pedido.
        pullRequests = (try container.decodeIfPresent([PullRequest].self, forKey: .pullRequests) ?? [])
            .filter { !$0.demand.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        titles = (try container.decodeIfPresent([Title].self, forKey: .titles) ?? [])
            .filter { !$0.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        open = try container.decodeIfPresent(Open.self, forKey: .open) ?? Open()
        digests = (try container.decodeIfPresent([Digest].self, forKey: .digests) ?? [])
            .filter { !$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        reviews = try container.decodeIfPresent([Review].self, forKey: .reviews) ?? []
        // Plano, sem `null`: o item sem título nem texto não é aprendizado.
        lessons = (try container.decodeIfPresent([LessonNote].self, forKey: .lessons) ?? []).filter {
            !($0.title + $0.text).trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
        let flat = try container.decode(FlatMemory.self, forKey: .memory)
        memory = flat.update ? flat.text : nil
    }

    /// Um campo de escolha que vem vazio quando não muda.
    static func optional<Value: RawRepresentable, Key: CodingKey>(
        _ type: Value.Type, _ container: KeyedDecodingContainer<Key>, _ key: Key
    ) throws -> Value? where Value.RawValue == String {
        let raw = try container.decodeIfPresent(String.self, forKey: key) ?? ""
        guard !raw.isEmpty else { return nil }
        guard let value = Value(rawValue: raw) else {
            throw DecodingError.dataCorruptedError(forKey: key, in: container, debugDescription: "valor desconhecido: \(raw)")
        }
        return value
    }

    /// Como o modelo diz "tira o responsável". Não é nome de agente: o nome tem pelo menos 2 caracteres.
    public static let nobody = "-"

    static func assignee(_ raw: String) -> DemandUpdate.Assignee {
        let name = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if name.isEmpty { return .keep }
        return name == nobody ? .none : .named(name)
    }

    static let priorities = Demand.Priority.allCases.map(\.rawValue)
    static let states = Demand.State.allCases.map(\.rawValue)

    static func object(_ properties: [String: Any]) -> [String: Any] {
        ["type": "object", "additionalProperties": false, "required": properties.keys.sorted(), "properties": properties]
    }

    static func list(_ properties: [String: Any]) -> [String: Any] {
        ["type": "array", "items": object(properties)]
    }

    public static let jsonSchema: String = {
        let text: [String: Any] = ["type": "string"]
        let names: [String: Any] = ["type": "array", "items": text]
        let aliases = ModelCatalog.entries.compactMap { ModelCatalog.alias(of: $0.model.model) }
        return SchemaText.encode(object([
            "messages": list(["conversation": text, "text": text, "mentions": names]),
            "newConversations": list(["topic": text, "with": names, "text": text]),
            "demandUpdates": list([
                "demand": text, "priority": ["enum": [""] + priorities], "assignee": text,
                "state": ["enum": [""] + states], "comment": text,
            ]),
            "newDemands": list([
                "title": text, "details": text, "priority": ["enum": priorities], "assignee": text, "quote": text,
                "conversation": text, "with": names,
            ]),
            "proposals": list([
                "kind": ["enum": ["editContext", "createAgent", "editPacks", "decision", "code"]], "conversation": text, "agent": text,
                "planet": text, "role": text, "context": text,
                "skills": ["type": "array", "items": ["enum": Skill.allCases.map(\.rawValue)]],
                "model": ["enum": [""] + aliases], "text": text, "packs": names,
                "demand": text, "recommendation": text,
                "parts": list([
                    "agent": text, "repository": text, "type": ["enum": ChangeType.allCases.map(\.rawValue)], "summary": text,
                    "plan": text, "testing": text, "sites": names,
                ]),
            ]),
            "queries": list(["database": text, "sql": text]),
            "calls": list([
                "api": text, "method": ["enum": ApiMethod.allCases.map(\.rawValue)], "path": text, "query": text, "body": text,
            ]),
            "connectorCalls": list(["connector": text, "tool": text, "arguments": text]),
            "logs": list(["repository": text, "run": text, "job": text]),
            "pullRequests": list(["demand": text, "repository": text, "title": text, "body": text]),
            "titles": list(["conversation": text, "title": text]),
            "open": object(["skills": names, "files": names, "lessons": names]),
            "digests": list(["conversation": text, "text": text]),
            "reviews": list(["demand": text, "verdict": ["enum": ["approved", "changes"]], "comment": text]),
            "lessons": list(["ref": text, "title": text, "text": text, "demand": text]),
            "memory": object(["update": ["type": "boolean"], "text": text]),
        ]))
    }()
}

/// O que o Lume devolve a cada rodada: a resposta, uma leitura (o resultado volta na rodada
/// seguinte) e o que ele pede. Mudar agente ou o manual vira cartão e só vale com o Aprovar;
/// criar e mudar demanda e pedir algo a um agente ele faz na hora, porque é o usuário que está pedindo.
public struct ReceptionTurn: Sendable, Hashable, Decodable {
    public enum Read: Sendable, Hashable {
        case none
        /// A ficha inteira de um agente (contexto e memória), pelo nome.
        case agent(String)
        /// Uma demanda com as últimas mensagens da conversa dela, pela referência (`d12`).
        case demand(String)
        /// O texto de um arquivo `.md` da conversa que ficou fora do turno, pela referência (`a2`).
        case file(String)
    }

    /// Nas que viram cartão, `recommendation` é por que o Lume recomenda aprovar; vazio quando não recomenda.
    public enum Action: Sendable, Hashable {
        case createAgent(AgentDraft, recommendation: String = "")
        /// A ficha nova de um agente que existe, chamado pelo nome de agora.
        case editAgent(name: String, AgentDraft, recommendation: String = "")
        case editManual(String, recommendation: String = "")
        /// Uma demanda nova no quadro, com o nome do responsável (vazio: sem).
        case createDemand(title: String, details: String, priority: Demand.Priority, assignee: String)
        /// Muda uma demanda, pela referência.
        case updateDemand(TurnOutput.DemandUpdate)
        /// Pede algo a um agente, pelo nome: ele atende num turno dele, com as habilidades dele, e a
        /// resposta volta para a conversa com o Lume. `request` é o pedido como o agente o lê, já
        /// com o que devolver e os limites (`ReceptionTurn.brief`). `images`: as referências (`i1`)
        /// das imagens da conversa que vão junto com o pedido; `files`, as dos arquivos (`a1`).
        case askAgent(name: String, request: String, images: [String] = [], files: [String] = [])
    }

    public var reply: String
    public var read: Read
    public var actions: [Action]
    /// O resumo novo da conversa com o usuário, quando a rodada mostrou as mensagens que vão sair
    /// da janela e pediu por ele; vazio nas outras vezes.
    public var digest: String

    public init(reply: String, read: Read = .none, actions: [Action] = [], digest: String = "") {
        self.reply = reply
        self.read = read
        self.actions = actions
        self.digest = digest
    }

    private enum CodingKeys: String, CodingKey { case reply, read, actions, digest }

    private struct FlatRead: Decodable {
        let kind: String
        let agent: String?
        let demand: String?
        let file: String?
    }

    /// Uma ação plana, sem `null`: os campos que a ação não usa vêm vazios, ou não vêm (no schema
    /// enxuto, cada ação traz só os dela).
    private struct FlatAction: Decodable {
        let kind: String
        let agent: String?
        let planet: String?
        let role: String?
        let context: String?
        let skills: [Skill]?
        let model: String?
        let manual: String?
        let routine: String?
        /// As skills do skills.sh que ficam na ficha: a lista inteira. O schema pede sempre; sem o
        /// campo, as de agora ficam.
        let packs: [String]?
        let demand: String?
        let title: String?
        let details: String?
        let priority: String?
        let state: String?
        let request: String?
        /// O que o agente devolve (o formato, o tamanho, as fontes) e o que fica de fora do pedido.
        /// O schema pede sempre; sem os campos, o pedido vai só com o `request`.
        let deliver: String?
        let limits: String?
        /// As imagens que vão com o pedido a um agente. O schema pede sempre; sem o campo, nenhuma.
        let images: [String]?
        /// Os arquivos que vão com o pedido a um agente. O schema pede sempre; sem o campo, nenhum.
        let files: [String]?
        /// Por que ele recomenda aprovar. O schema pede sempre; sem o campo, não recomenda.
        let recommendation: String?
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        reply = try container.decode(String.self, forKey: .reply)
        digest = try container.decodeIfPresent(String.self, forKey: .digest) ?? ""
        let flatRead = try container.decode(FlatRead.self, forKey: .read)
        switch flatRead.kind {
        case "none": read = .none
        case "agent": read = .agent(flatRead.agent ?? "")
        case "demand": read = .demand(flatRead.demand ?? "")
        case "file": read = .file(flatRead.file ?? "")
        default:
            throw DecodingError.dataCorruptedError(forKey: .read, in: container, debugDescription: "leitura desconhecida: \(flatRead.kind)")
        }
        actions = try container.decode([FlatAction].self, forKey: .actions).map { flat in
            func choice<Value: RawRepresentable>(_ raw: String?, _ type: Value.Type) throws -> Value? where Value.RawValue == String {
                guard let raw, !raw.isEmpty else { return nil }
                guard let value = Value(rawValue: raw) else {
                    throw DecodingError.dataCorruptedError(forKey: .actions, in: container, debugDescription: "valor desconhecido: \(raw)")
                }
                return value
            }
            var model: ModelRef?
            if let alias = flat.model, !alias.isEmpty {
                guard let known = ModelCatalog.model(alias: alias) else {
                    throw DecodingError.dataCorruptedError(forKey: .actions, in: container, debugDescription: "modelo desconhecido: \(alias)")
                }
                model = known
            }
            // "" mantém a rotina (ou cria sem), "-" tira, e um horário de cron põe.
            let routine = flat.routine?.trimmingCharacters(in: .whitespacesAndNewlines)
            let draft = AgentDraft(
                planet: flat.planet ?? "", role: flat.role ?? "", context: flat.context ?? "", skills: Set(flat.skills ?? []), model: model,
                routine: (routine ?? "").isEmpty ? nil : routine, packs: flat.packs
            )
            let agent = flat.agent ?? ""
            switch flat.kind {
            case "createAgent": return .createAgent(draft, recommendation: flat.recommendation ?? "")
            case "editAgent": return .editAgent(name: agent, draft, recommendation: flat.recommendation ?? "")
            case "editManual": return .editManual(flat.manual ?? "", recommendation: flat.recommendation ?? "")
            case "createDemand":
                return .createDemand(
                    title: flat.title ?? "", details: flat.details ?? "",
                    priority: try choice(flat.priority, Demand.Priority.self) ?? .normal, assignee: agent
                )
            case "updateDemand":
                return .updateDemand(TurnOutput.DemandUpdate(
                    demand: flat.demand ?? "", priority: try choice(flat.priority, Demand.Priority.self),
                    assignee: TurnOutput.assignee(agent), state: try choice(flat.state, Demand.State.self)
                ))
            case "askAgent":
                return .askAgent(
                    name: agent, request: Self.brief(request: flat.request ?? "", deliver: flat.deliver ?? "", limits: flat.limits ?? ""),
                    images: flat.images ?? [], files: flat.files ?? []
                )
            default:
                throw DecodingError.dataCorruptedError(forKey: .actions, in: container, debugDescription: "ação desconhecida: \(flat.kind)")
            }
        }
    }

    /// O pedido a um agente como ele o lê: o que fazer e para quê, o que devolver e os limites,
    /// cada parte no seu parágrafo. O agente não lê a conversa com o Lume: é tudo o que ele sabe.
    /// Sem o que fazer, não há pedido.
    public static func brief(request: String, deliver: String, limits: String) -> String {
        let request = request.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !request.isEmpty else { return "" }
        var parts = [request]
        let deliver = deliver.trimmingCharacters(in: .whitespacesAndNewlines)
        if !deliver.isEmpty { parts.append("O que devolver: \(deliver)") }
        let limits = limits.trimmingCharacters(in: .whitespacesAndNewlines)
        if !limits.isEmpty { parts.append("Limites: \(limits)") }
        return parts.joined(separator: "\n\n")
    }

    /// As ações que viram cartão. As de demanda e o pedido a um agente valem na hora.
    public static func needsApproval(_ action: Action) -> Bool {
        switch action {
        case .createAgent, .editAgent, .editManual: true
        case .createDemand, .updateDemand, .askAgent: false
        }
    }

    public static let jsonSchema: String = {
        let text: [String: Any] = ["type": "string"]
        let aliases = ModelCatalog.entries.compactMap { ModelCatalog.alias(of: $0.model.model) }
        return SchemaText.encode(TurnOutput.object([
            "reply": text, "digest": text,
            "read": TurnOutput.object(["kind": ["enum": ["none", "agent", "demand", "file"]], "agent": text, "demand": text, "file": text]),
            "actions": TurnOutput.list([
                "kind": ["enum": ["createAgent", "editAgent", "editManual", "createDemand", "updateDemand", "askAgent"]],
                "agent": text, "planet": text, "role": text, "context": text,
                "skills": ["type": "array", "items": ["enum": Skill.allCases.map(\.rawValue)]],
                "model": ["enum": [""] + aliases], "manual": text, "routine": text,
                "packs": ["type": "array", "items": text],
                "demand": text, "title": text, "details": text,
                "priority": ["enum": [""] + TurnOutput.priorities], "state": ["enum": [""] + TurnOutput.states],
                "request": text, "deliver": text, "limits": text, "recommendation": text,
                "images": ["type": "array", "items": text], "files": ["type": "array", "items": text],
            ]),
        ]))
    }()
}

/// JSON Schema em texto, com as chaves em ordem: o mesmo schema dá sempre o mesmo texto, e o
/// prompt que o leva pode ir para o cache.
enum SchemaText {
    static func encode(_ schema: [String: Any]) -> String {
        guard let data = try? JSONSerialization.data(withJSONObject: schema, options: [.sortedKeys, .withoutEscapingSlashes]),
              let text = String(data: data, encoding: .utf8) else {
            preconditionFailure("schema que não vira JSON")
        }
        return text
    }
}
