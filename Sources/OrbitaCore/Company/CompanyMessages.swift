import Foundation

/// O que um agente está fazendo agora, para a barra lateral. Todo estado tem texto além da cor.
public enum AgentActivity: Codable, Sendable, Hashable {
    /// Sem nada para fazer.
    case idle
    /// Num turno.
    case working
    /// Com turno para rodar, esperando a vez: as execuções com ferramentas rodam uma por vez.
    case queued
    /// Com pendências guardadas, esperando o expediente ligar.
    case holding(Int)
    /// O último turno falhou, com o motivo.
    case failing(String)

    /// Tem turno em andamento ou esperando a vez de rodar.
    public var isBusy: Bool { self == .working || self == .queued }
}

/// Uma conversa na lista, com o começo da última mensagem.
public struct ConversationSummary: Codable, Sendable, Hashable, Identifiable {
    public var conversation: Conversation
    public var lastAuthor: Author?
    /// Até 120 caracteres, em uma linha.
    public var lastText: String?

    public var id: UUID { conversation.id }

    public init(conversation: Conversation, lastAuthor: Author? = nil, lastText: String? = nil) {
        self.conversation = conversation
        self.lastAuthor = lastAuthor
        self.lastText = lastText
    }
}

/// O estado da empresa que as telas mostram o tempo todo.
public struct CompanySnapshot: Codable, Sendable, Hashable {
    public var agents: [Agent]
    public var activity: [AgentID: AgentActivity]
    /// A chave geral: desligada, os agentes só recebem e guardam.
    public var shiftIsOn: Bool
    /// O horário em que o expediente liga sozinho, como `Routine.cron`; `nil`, só pela chave.
    public var shiftStart: String?
    /// O Órbita aprova sozinho o que quem propôs recomenda (`Proposal.recommendation`).
    public var approvesRecommended: Bool
    /// Da mais recente para a mais antiga.
    public var conversations: [ConversationSummary]
    /// As propostas que esperam o usuário, da mais antiga para a mais nova.
    public var proposals: [Proposal]
    /// As demandas abertas, na ordem do quadro (prioridade e, dentro dela, a mais antiga).
    public var demands: [Demand]
    public var lumeIsThinking: Bool
    /// O plano do Claude Code esgotou: os turnos esperam até esta hora.
    public var planPausedUntil: Date?
    /// Quem está num turno porque um colega o chamou com `@`: os sinais da tela Céu.
    public var calls: [AgentCall]

    public init(
        agents: [Agent] = [], activity: [AgentID: AgentActivity] = [:], shiftIsOn: Bool = false,
        shiftStart: String? = nil, conversations: [ConversationSummary] = [], proposals: [Proposal] = [], demands: [Demand] = [],
        lumeIsThinking: Bool = false, planPausedUntil: Date? = nil, calls: [AgentCall] = [], approvesRecommended: Bool = false
    ) {
        self.agents = agents
        self.activity = activity
        self.shiftIsOn = shiftIsOn
        self.shiftStart = shiftStart
        self.approvesRecommended = approvesRecommended
        self.conversations = conversations
        self.proposals = proposals
        self.demands = demands
        self.lumeIsThinking = lumeIsThinking
        self.planPausedUntil = planPausedUntil
        self.calls = calls
    }

    public static let empty = CompanySnapshot()

    /// Quantas pendências estão guardadas, somando a equipe.
    public var heldCount: Int {
        activity.values.reduce(0) { total, activity in
            if case .holding(let count) = activity { return total + count }
            return total
        }
    }

    public func agent(_ id: AgentID) -> Agent? {
        agents.first { $0.id == id }
    }

    public func demand(_ id: UUID?) -> Demand? {
        guard let id else { return nil }
        return demands.first { $0.id == id }
    }

    /// As conversas de equipe, da mais recente para a mais antiga.
    public var teamConversations: [ConversationSummary] {
        conversations.filter(\.conversation.isTeam)
    }

    /// Quem pede o usuário: tem proposta esperando ou demanda em "pede você".
    public func needsUser(_ agent: AgentID) -> Bool {
        proposals.contains { $0.author == .agent(agent) } || demands.contains { $0.assignee == agent && $0.state == .needsYou }
    }

    /// As demandas que ocupam o agente: as dele em andamento e, depois, as dele na fila, cada grupo
    /// na ordem do quadro. A que espera o usuário ("pede você") não conta: ele pode pegar outra.
    public func work(of agent: AgentID) -> [Demand] {
        let own = demands.filter { $0.assignee == agent }
        return own.filter { $0.state == .inProgress } + own.filter { $0.state == .queued }
    }

    /// O que o agente espera do usuário, para a página dele: as propostas dele sem resposta (da
    /// mais antiga para a mais nova) e, depois, as demandas dele em "pede você". A demanda que já
    /// tem uma proposta dele esperando aparece só pela proposta. Vazio se e só se `needsUser` é falso.
    public func asks(of agent: AgentID) -> [AgentAsk] {
        let own = proposals.filter { $0.author == .agent(agent) }
        let proposed = Set(own.compactMap(\.demandID))
        let waiting = demands.filter { $0.assignee == agent && $0.state == .needsYou && !proposed.contains($0.id) }
        return own.map(AgentAsk.proposal) + waiting.map(AgentAsk.demand)
    }
}

/// Uma coisa que um agente espera do usuário: uma proposta dele sem resposta ou uma demanda dele
/// em "pede você". Sai do retrato, não viaja pelo XPC.
public enum AgentAsk: Sendable, Hashable, Identifiable {
    case proposal(Proposal)
    case demand(Demand)

    public var id: UUID {
        switch self {
        case .proposal(let proposal): proposal.id
        case .demand(let demand): demand.id
        }
    }

    /// A conversa em que o usuário responde: a do cartão da proposta ou a da demanda.
    public var conversationID: UUID {
        switch self {
        case .proposal(let proposal): proposal.conversationID
        case .demand(let demand): demand.conversationID
        }
    }
}

/// Uma conversa aberta: as últimas mensagens, as propostas que elas carregam e se alguém responde.
public struct ConversationDetail: Codable, Sendable, Hashable {
    public var conversation: Conversation
    /// Da mais antiga para a mais nova.
    public var messages: [ConversationMessage]
    public var proposals: [Proposal]
    /// O Lume ou algum agente está respondendo.
    public var isThinking: Bool
    /// Os agentes que estão num turno por causa desta conversa.
    public var working: [AgentID]
    /// A demanda de que a conversa trata, como está agora.
    public var demand: Demand?

    public init(
        conversation: Conversation, messages: [ConversationMessage] = [], proposals: [Proposal] = [],
        isThinking: Bool = false, working: [AgentID] = [], demand: Demand? = nil
    ) {
        self.conversation = conversation
        self.messages = messages
        self.proposals = proposals
        self.isThinking = isThinking
        self.working = working
        self.demand = demand
    }

    public func proposal(_ id: UUID?) -> Proposal? {
        guard let id else { return nil }
        return proposals.first { $0.id == id }
    }

    /// Onde a tela para quando abre para responder a uma proposta: na fala que a explica (a de
    /// antes do cartão, do mesmo autor), ou no cartão. `nil` se o cartão não está entre as mensagens.
    public func landing(for proposal: UUID) -> UUID? {
        guard let index = messages.firstIndex(where: { $0.proposalID == proposal }) else { return nil }
        let card = messages[index]
        guard index > 0 else { return card.id }
        let before = messages[index - 1]
        let explains = before.author == card.author && before.proposalID == nil && !before.isError
        return explains ? before.id : card.id
    }

    /// Quantas mensagens uma conversa aberta traz.
    public static let messageLimit = 200
}

/// App → Helper (XPC), no modelo da empresa.
public enum CompanyRequest: Codable, Sendable {
    case snapshot
    /// Liga ou desliga o expediente.
    case setShift(Bool)
    /// O horário em que o expediente liga sozinho (`Routine.cron`); `nil` tira. Devolve o retrato.
    case setShiftStart(String?)
    /// Liga ou desliga a aprovação, sem o usuário, das propostas que quem propôs recomenda. Vale para
    /// as que nascem dali em diante. Devolve o retrato.
    case setApprovesRecommended(Bool)
    /// A conversa com o Lume, criada na primeira vez.
    case lumeConversation
    /// A conversa direta Geral de um agente, criada na primeira vez.
    case directConversation(AgentID)
    /// Abre uma conversa direta de assunto com um agente, com a primeira mensagem do usuário.
    /// Devolve a conversa com ela; as regras da mensagem são as de `send`.
    case openDirectConversation(AgentID, text: String, images: [Data] = [], files: [MessageFile] = [])
    /// Troca o título de uma conversa direta (até `Conversation.maxTitle`). Devolve a conversa.
    case renameConversation(UUID, title: String)
    /// Exclui uma conversa direta de assunto; a Geral só esvazia. Devolve o retrato.
    case deleteConversation(UUID)
    case conversation(UUID)
    /// Uma mensagem do usuário. Devolve a conversa com ela. Numa conversa de equipe, quem está no
    /// texto com `@` acorda; sem `@`, acorda de quem a conversa é. `images`: até
    /// `OrbitaImage.perMessage` imagens, já no formato do Órbita (`ImageNormalizer`); `files`: até
    /// `OrbitaFile.perMessage` arquivos `.md` (`MessageFile.read`). Com imagem ou arquivo, o texto
    /// pode vir vazio.
    case send(conversation: UUID, text: String, images: [Data] = [], files: [MessageFile] = [])
    /// Os bytes (JPEG) de uma imagem de mensagem, para a tela mostrar.
    case image(UUID)
    /// Abre uma conversa de equipe com a primeira mensagem do usuário, que chama com `@`.
    case openConversation(topic: String, text: String)
    /// Destrava uma conversa pausada ("Continuar").
    case resumeConversation(UUID)
    /// "Parar": interrompe quem pensa ou escreve nesta conversa (o Lume, com os pedidos dele à
    /// equipe, ou os agentes num turno por ela). O que esperava resposta ali é descartado. Devolve a conversa.
    case stopConversation(UUID)
    /// Todas as demandas, abertas e fechadas, da mais nova para a mais antiga.
    case demands
    /// Uma demanda criada pelo usuário. Devolve a conversa dela.
    case createDemand(DemandDraft)
    case updateDemand(UUID, DemandChange)
    /// Lê no GitHub como está o PR da demanda ("Conferir"). Devolve a conversa dela.
    case refreshPullRequest(UUID)
    /// Lê no GitHub um PR da demanda para o painel Revisar PR: os checks, os conflitos, os arquivos
    /// e o diff. Só lê. Devolve `pullRequestReview`.
    case pullRequestReview(demand: UUID, url: String)
    /// O merge de um PR da demanda, pelo clique do usuário no painel. Devolve a conversa dela.
    case mergePullRequest(demand: UUID, PullRequestMerge)
    /// As últimas propostas, respondidas ou não, da mais nova para a mais antiga.
    case proposals
    /// Apaga as mensagens da conversa com o Lume e cancela a resposta em andamento.
    case clearLumeConversation
    case answerProposal(UUID, ProposalAnswer)
    /// Grava a ficha editada na tela. Criar é só pelo Lume.
    case updateAgent(Agent)
    case deleteAgent(AgentID)
    case manual
    case updateManual(String)
    case usage

    // Claude Code: o acesso e os limites do plano.
    case claudeCodeStatus
    case refreshClaudeCode
    case confirmClaudeCodeAuth
    case claudeCodeLogin
    /// Liga a reserva no perfil do `ant` dado, ou desliga (`nil`), e lê se o perfil tem login.
    case setClaudeCodeReserve(profile: String?)
    case planUsageStatus
    case planUsageConnect
    case planUsageDisconnect
    case planUsageRefresh(maxAge: TimeInterval)
    case setPlanUsagePreferences(PlanUsagePreferences)

    // Kaggle: o modelo que o usuário roda num notebook, no lugar do Claude quando ele escolhe.
    case kaggleStatus
    /// Grava o endereço, o modelo e, se veio, o token (no Keychain), e testa.
    case setKaggle(KaggleDraft)
    /// O seletor: `true` põe os turnos que vão começar no Kaggle; `false`, no Claude.
    case selectEngine(usesKaggle: Bool)
    case checkKaggle
    /// Esquece o endereço e o token, e volta para o Claude.
    case removeKaggle

    // WhatsApp (somente leitura): a conexão, as conversas, "Nunca ler" e a privacidade.
    case whatsappStatus
    case whatsappConnect
    /// Encerra a sessão e apaga as mensagens lidas.
    case whatsappDisconnect
    /// As conversas do WhatsApp, por nome ou número; sem texto, as mais recentes.
    case listChats(query: String?)
    case neverRead
    /// Troca a lista de "Nunca ler". O que já tinha sido lido dessas conversas é apagado.
    case setNeverRead([ListenedChat])
    case privacy
    case setPrivacy(PrivacySettings)
    case transcription

    // Skills do skills.sh: instaladas pelo usuário, pelo CLI `npx skills`, numa pasta do Órbita.
    case skills
    /// Procura no skills.sh. Roda o CLI: não chama o modelo.
    case searchSkills(query: String)
    /// Instala (ou instala de novo, no commit mais novo) a skill `name` do repositório `dono/repo`.
    case installSkill(source: String, name: String)
    /// Traz o commit mais novo de uma skill instalada, pelo nome dela.
    case updateSkill(String)
    /// Remove a skill e a tira das fichas que a levavam.
    case removeSkill(String)
    /// O texto de uma skill instalada, como entra no prompt.
    case skillText(String)

    // Rotas de API: o usuário cadastra a API (a chave vai para o Keychain) e as rotas.
    case apis
    /// Cadastra ou muda uma API. Não fala com ela: só guarda.
    case saveApi(ApiServiceDraft)
    /// Tira a API, as rotas dela das fichas e a chave do Keychain.
    case removeApi(String)

    // Conectores: os servidores MCP que o usuário cadastra (o login e a chave vão para o Keychain).
    case connectors
    /// Cadastra ou muda um conector e, se já dá para entrar, lê as ferramentas dele.
    case saveConnector(ConnectorDraft)
    /// Tira o conector, das fichas que o marcavam e do Keychain.
    case removeConnector(String)
    /// Entra com a conta do usuário: devolve `connectorLogin`, o app abre o endereço no navegador, e
    /// o fim do login chega como aviso. No conector com chave ou sem login, é o mesmo que `refreshConnector`.
    case connectConnector(String)
    /// Lê as ferramentas de novo, com o login guardado.
    case refreshConnector(String)
    /// Desiste do login que espera o navegador.
    case cancelConnectorLogin(String)

    // Aprendizados da equipe: os agentes gravam ao resolver; o usuário lê, corrige, ensina e apaga.
    case lessons
    /// Grava um aprendizado escrito pelo usuário (novo, ou a correção de um que existe).
    case saveLesson(LessonDraft)
    case removeLesson(UUID)
}

public enum CompanyResponse: Codable, Sendable {
    case ok
    case failure(message: String)
    case snapshot(CompanySnapshot)
    case conversation(ConversationDetail)
    /// A ficha não passa na validação.
    case invalid([AgentIssue])
    case demands([Demand])
    case proposals([Proposal])
    case manual(CompanyManual)
    case usage(UsageReport)
    /// `nil` enquanto o Helper não leu o estado do Claude Code.
    case claudeCode(ClaudeCodeStatus?)
    case planUsage(PlanUsageState)
    case kaggle(KaggleStatus)
    case whatsapp(WhatsAppStatus)
    case chats([ChatSummary])
    case neverRead([ListenedChat])
    case privacy(PrivacySettings)
    case transcription(TranscriptionStatus)
    case skills(SkillsState)
    case skillListings([SkillListing])
    case skillText(String)
    /// Uma imagem, em JPEG.
    case image(Data)
    case apis(ApiState)
    case connectors(ConnectorState)
    /// A página de login de um conector, para o app abrir no navegador.
    case connectorLogin(url: String)
    case pullRequestReview(PullRequestReview)
    /// Os aprendizados da equipe, do mais novo para o mais antigo.
    case lessons([Lesson])
}

/// Helper → App: o que mudou sem o app pedir.
public enum CompanyUpdate: Codable, Sendable {
    case snapshot(CompanySnapshot)
    case conversation(ConversationDetail)
    /// Uma proposta nova, para a notificação.
    case proposalAdded(Proposal)
    /// A trava pausou esta conversa, para a notificação.
    case conversationPaused(Conversation)
    /// O deploy de um PR que teve merge pelo Órbita terminou (ou o Órbita parou de ler), para a notificação.
    case deployFinished(DeployReport)
    case claudeCode(ClaudeCodeStatus?)
    case planUsage(PlanUsageState)
    /// O notebook do Kaggle mudou: a escolha, o endereço ou se ele responde.
    case kaggle(KaggleStatus)
    case whatsapp(WhatsAppStatus)
    /// "Nunca ler" e a privacidade valem para todas as órbitas: mudaram em outra.
    case neverRead([ListenedChat])
    case privacy(PrivacySettings)
    /// As skills instaladas mudaram.
    case skills(SkillsState)
    /// As APIs cadastradas mudaram.
    case apis(ApiState)
    /// Os conectores mudaram: o usuário mexeu, ou um login terminou ou venceu.
    case connectors(ConnectorState)
    /// Os aprendizados da equipe mudaram: um agente gravou, ou o usuário mexeu.
    case lessons([Lesson])
}

/// O fim do deploy de um PR, para a notificação do app: a demanda, a conversa dela e o PR com o
/// deploy como terminou.
public struct DeployReport: Codable, Sendable, Hashable {
    public var demandID: UUID
    public var conversationID: UUID
    /// "d6"
    public var demandRef: String
    public var demandTitle: String
    public var request: PullRequestRef

    public init(demandID: UUID, conversationID: UUID, demandRef: String, demandTitle: String, request: PullRequestRef) {
        self.demandID = demandID
        self.conversationID = conversationID
        self.demandRef = demandRef
        self.demandTitle = demandTitle
        self.request = request
    }
}
