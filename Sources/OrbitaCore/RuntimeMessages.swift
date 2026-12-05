import Foundation

/// Pedidos do app ao Helper. Viajam como JSON pelo XPC.
public enum RuntimeRequest: Codable, Sendable {
    // Sistema
    case snapshot
    case setEnabled(AgentID, Bool)
    /// Grava o manifesto. Quando mudam as fontes, o que o agente recebe ou o que ele produz, as
    /// ligações dele acompanham na mesma mudança (`TrajectoryRules.reconcile`); se a lista que
    /// resulta fere as regras de ligação, responde `.failure` e nada é gravado.
    case upsertManifest(AgentManifest)
    /// Apaga o agente, qualquer um, predefinido ou não (fase 9): as ligações dele saem, os pedidos
    /// dele em "Aguardando você" expiram e as decisões ficam no log. Não tem volta.
    case deleteAgent(AgentID)
    /// O texto que vale sem instruções próprias, montado para este rascunho: o prompt nativo com o
    /// nome dele ou o genérico (fase 9). Responde `.instructions`. Só lê: não chama o modelo.
    case originalInstructions(AgentManifest)
    case setTrajectories([Trajectory])
    /// Contagem do dia por trajetória e por agente e tipo, e o que espera entrega agrupada (a fila
    /// aparece no inspetor da trajetória).
    case flowActivity
    /// O que passou hoje por uma trajetória, da mais recente para a mais antiga (até 20).
    case trajectoryActivity(Trajectory.ID)
    // Lume
    /// Responde `.ok` ao aceitar; o Lume responde por `RuntimeUpdate.lumeMessage`.
    case lumeSend(conversationID: UUID, text: String)
    /// O rascunho corrigido à mão (campo ou JSON). Responde `.ok` ou `.invalid` com os problemas.
    case lumeUpdateDraft(conversationID: UUID, AgentManifest)
    /// Cancelar (Esc) descarta a conversa no Helper, inclusive uma resposta em andamento.
    case lumeCancel(conversationID: UUID)
    case testOnHistory(AgentManifest, days: Int)
    /// Só sai do botão "Lançar em órbita". Exige o teste deste exato manifesto.
    case launch(AgentManifest, trajectories: [Trajectory])
    // Painel do Lume (a conversa geral)
    /// Uma mensagem na conversa do painel do Lume. Responde `.ok`; o Lume responde por
    /// `RuntimeUpdate.lumeMessage`, com as ações propostas em cartões.
    case lumeAsk(conversationID: UUID, text: String)
    /// O clique num cartão: `approve: true` executa a ação guardada no Helper, `false` recusa.
    /// Responde `.ok` ou `.failure` com o motivo.
    case lumeConfirm(conversationID: UUID, action: UUID, approve: Bool)
    /// "Lançar em órbita" dentro da conversa: lança o rascunho que o Helper guarda nela, com as
    /// ligações aceitas. As mesmas regras de `launch`.
    case lumeLaunch(conversationID: UUID, trajectories: [Trajectory])
    /// O modelo da conversa do painel do Lume (o Lançar usa sempre `ModelCatalog.lume`).
    case setLumeModel(ModelRef)
    // Chat de cada agente
    /// A conversa com o agente, como está na memória do Helper. Responde `.agentChat`.
    case agentChat(AgentID)
    /// Uma mensagem para o agente. Responde `.agentChat` ao aceitar (com `isThinking`); a resposta
    /// chega por `RuntimeUpdate.agentChat`. Agente em eclipse, que não existe ou já respondendo:
    /// `.failure` com o motivo.
    case agentChatSend(AgentID, text: String)
    /// O clique no cartão de mudança: `approve: true` grava a mudança, `false` recusa. Responde
    /// `.agentChat` ou `.failure` com o motivo.
    case agentChatConfirm(AgentID, card: UUID, approve: Bool)
    /// Apaga a conversa, inclusive uma resposta em andamento. Responde `.agentChat`, vazia.
    case agentChatClear(AgentID)
    // Log e aprovações
    case decisions(DecisionQuery)
    /// O log com a mensagem de origem e a correção de cada decisão.
    case decisionLog(DecisionQuery)
    case decisionDetail(Decision.ID)
    /// Regra que resultaria desta correção e as decisões parecidas de hoje. Não grava nada.
    case proposeRule(Correction)
    /// Grava a correção. Com `rule`, a regra entra no manifesto do agente corrigido.
    case correct(Correction, rule: Rule?)
    case resolveApproval(ApprovalRequest.ID, approve: Bool)
    // Tarefas
    case tasks(TaskQuery)
    case updateTask(TaskItem)
    case answerGap(task: UUID, gap: UUID, answer: String)
    case regeneratePrompt(task: UUID)
    case openInClaudeCode(task: UUID)
    /// As versões guardadas do prompt da tarefa, da mais nova para a mais antiga.
    case promptVersions(task: UUID)
    /// Volta ao texto de uma versão guardada, como versão nova. Não chama o modelo.
    /// `draft`: o texto que está no editor e ainda não foi gravado. O Helper o guarda como versão
    /// antes de restaurar, depois de ler a versão pedida (que assim não sai do histórico de 10).
    case restorePrompt(task: UUID, version: Int, draft: String? = nil)
    // Projetos
    case projects
    case upsertProject(Project)
    case deleteProject(Project.ID)
    // WhatsApp
    case whatsappStatus
    case whatsappConnect
    case whatsappDisconnect
    case listChats(query: String?)
    /// Prévia: decisões do rascunho sobre as mensagens de hoje, sem gravar. Com `refresh: false`
    /// devolve só o que já está decidido (cache e código) e não chama o modelo; com `true`, chama
    /// para as mensagens que faltam.
    case previewRules(AgentManifest, refresh: Bool)
    // Privacidade
    case privacy
    /// Ligar a transcrição pode pedir a permissão de fala ao macOS; se ela não puder ser ligada,
    /// responde `.failure` com o motivo e nada é gravado.
    case setPrivacy(PrivacySettings)
    /// Se a transcrição local de áudio pode ser ligada neste Mac. Só lê: não pede permissão.
    case transcription
    // Modelos
    /// Estado de cada provedor. A chave nunca volta para a interface.
    case providerStatus
    /// Grava a chave no Keychain do Helper; `nil` remove.
    case setProviderKey(ProviderID, key: String?)
    /// O consumo de hoje de cada agente e do Lume, com o custo estimado.
    case usage
    // Claude Code (fase 7)
    /// O estado da fonte Claude Code. Só lê.
    case planUsageStatus
    /// Liga a fonte: grava, lê na hora e agenda. A leitura chega por `RuntimeUpdate.planUsage`.
    case planUsageConnect
    /// Desliga a fonte: cancela a leitura agendada, esquece a última e grava.
    case planUsageDisconnect
    /// Lê agora se a última leitura passou de `maxAge` segundos ou falhou; senão só devolve o estado.
    /// A leitura agendada seguinte conta a partir desta.
    case planUsageRefresh(maxAge: TimeInterval)
    /// Grava as preferências (intervalo fora da lista volta ao padrão) e reagenda a leitura.
    case setPlanUsagePreferences(PlanUsagePreferences)
    // Acesso pelo Claude Code (fase 8)
    /// Por onde as chamadas da Anthropic saem. Grava e vale na próxima chamada; a chave salva fica.
    /// Trocar para o Claude Code lê o estado dele dentro do pedido. Responde `.providers`.
    case setAnthropicAccess(AnthropicAccess)
    /// Acha o `claude` e lê a versão e o login de novo. Responde `.providers`.
    case refreshClaudeCode
    /// "Usar assim mesmo": aceita o método de login de agora, que não é o do plano. Responde `.providers`.
    case confirmClaudeCodeAuth
    /// Abre o Terminal com `claude auth login`. Responde `.ok`: o login acontece no Claude Code, e o
    /// estado se lê depois, com `refreshClaudeCode`.
    case claudeCodeLogin
}

public enum RuntimeResponse: Codable, Sendable {
    case ok
    case snapshot(SystemSnapshot)
    case decisions([Decision])
    case decisionLog([DecisionEntry])
    case decisionDetail(DecisionDetail)
    case ruleProposal(RuleProposal)
    case tasks([TaskItem])
    case promptVersions([PromptVersion])
    case projects([Project])
    case privacy(PrivacySettings)
    case chats([ChatSummary])
    case preview(PreviewResult)
    case testResult([PreviewItem])
    case whatsapp(WhatsAppStatus)
    case providers([ProviderStatus])
    case invalid([ManifestIssue])
    case flowActivity(FlowActivity)
    case trajectoryActivity([TrajectoryPassage])
    case usage(UsageReport)
    case transcription(TranscriptionStatus)
    /// Resposta de todos os pedidos da fonte Claude Code (fase 7).
    case planUsage(PlanUsageState)
    /// As instruções originais de um agente (fase 9).
    case instructions(String)
    /// A conversa com um agente.
    case agentChat(AgentChatState)
    case failure(message: String)
}

/// Avisos do Helper para o app.
public enum RuntimeUpdate: Codable, Sendable {
    case snapshot(SystemSnapshot)
    case decisionAppended(Decision)
    case approvalChanged(ApprovalRequest)
    case taskChanged(TaskItem)
    case taskRemoved(TaskItem.ID)
    case projectsChanged([Project])
    case lumeMessage(conversationID: UUID, LumeMessage)
    case whatsapp(WhatsAppStatus)
    /// Um agente publicou um alerta (fase 6). O app notifica só os urgentes.
    case alertRaised(AlertNotice)
    /// A fonte Claude Code mudou: uma leitura terminou, ela foi ligada ou desligada, ou as
    /// preferências mudaram (fase 7). Nunca leva o token.
    case planUsage(PlanUsageState)
    /// O estado dos provedores mudou sem a tela pedir (fase 8): uma chamada pelo Claude Code falhou
    /// por acesso (login, plano, modelo) ou voltou a dar certo.
    case providers([ProviderStatus])
    /// A conversa com um agente mudou: chegou a resposta, um cartão foi resolvido, ela foi apagada.
    case agentChat(AgentChatState)
}

/// Um alerta publicado: já passou pelas permissões e pela autonomia (ou foi aprovado em
/// "Aguardando você"). Leva o título e o nível, sem o corpo: é o que pode aparecer numa
/// notificação com a tela bloqueada. O corpo fica no log, na decisão de mesmo `correlationID`.
public struct AlertNotice: Codable, Sendable, Hashable, Identifiable {
    /// O id do evento do alerta.
    public let id: UUID
    /// Quem publicou; `nil` se não foi um agente.
    public let agent: AgentID?
    public let title: String
    public let level: Urgency
    public let correlationID: UUID
    public let createdAt: Date

    public init(id: UUID, agent: AgentID?, title: String, level: Urgency, correlationID: UUID, createdAt: Date) {
        self.id = id
        self.agent = agent
        self.title = title
        self.level = level
        self.correlationID = correlationID
        self.createdAt = createdAt
    }
}

public struct SystemSnapshot: Codable, Sendable, Hashable {
    public let agents: [AgentManifest]
    public let trajectories: [Trajectory]
    public let agentStatus: [AgentID: AgentStatus]
    public let pendingApprovals: [ApprovalRequest]
    /// Quem é `● NOVO`: agente lançado (não nativo) que ainda não tem nenhuma decisão no log.
    public let fresh: Set<AgentID>
    /// O modelo da conversa no painel do Lume.
    public let lumeModel: ModelRef

    public init(
        agents: [AgentManifest], trajectories: [Trajectory],
        agentStatus: [AgentID: AgentStatus], pendingApprovals: [ApprovalRequest],
        fresh: Set<AgentID> = [],
        lumeModel: ModelRef = ModelCatalog.lumeConversation
    ) {
        self.agents = agents
        self.trajectories = trajectories
        self.agentStatus = agentStatus
        self.pendingApprovals = pendingApprovals
        self.fresh = fresh
        self.lumeModel = lumeModel
    }

    private enum CodingKeys: String, CodingKey {
        case agents, trajectories, agentStatus, pendingApprovals, fresh, lumeModel
    }

    /// `lumeModel` pode faltar: um Helper de antes do painel do Lume ainda responde até ser trocado.
    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        agents = try container.decode([AgentManifest].self, forKey: .agents)
        trajectories = try container.decode([Trajectory].self, forKey: .trajectories)
        agentStatus = try container.decode([AgentID: AgentStatus].self, forKey: .agentStatus)
        pendingApprovals = try container.decode([ApprovalRequest].self, forKey: .pendingApprovals)
        fresh = try container.decode(Set<AgentID>.self, forKey: .fresh)
        lumeModel = try container.decodeIfPresent(ModelRef.self, forKey: .lumeModel) ?? ModelCatalog.lumeConversation
    }

    public static let empty = SystemSnapshot(agents: [], trajectories: [], agentStatus: [:], pendingApprovals: [])
}

/// Em JSON: `"orbiting"`, `"waitingForYou"`, `"eclipse"` ou `{"failing":"motivo"}`.
public enum AgentStatus: Sendable, Hashable {
    case orbiting, waitingForYou, eclipse, failing(String)
}

extension AgentStatus: Codable {
    private enum CodingKeys: String, CodingKey { case failing }

    public init(from decoder: any Decoder) throws {
        if let text = try? decoder.singleValueContainer().decode(String.self) {
            switch text {
            case "orbiting": self = .orbiting
            case "waitingForYou": self = .waitingForYou
            case "eclipse": self = .eclipse
            // Um Helper de antes de os limites saírem ainda responde até ser trocado.
            case "budgetExceeded": self = .orbiting
            default:
                throw DecodingError.dataCorrupted(.init(
                    codingPath: decoder.codingPath,
                    debugDescription: "Estado de agente inválido: \(text)"
                ))
            }
            return
        }
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self = .failing(try container.decode(String.self, forKey: .failing))
    }

    public func encode(to encoder: any Encoder) throws {
        switch self {
        case .failing(let reason):
            var container = encoder.container(keyedBy: CodingKeys.self)
            try container.encode(reason, forKey: .failing)
        case .orbiting, .waitingForYou, .eclipse:
            var container = encoder.singleValueContainer()
            try container.encode(wireName)
        }
    }

    private var wireName: String {
        switch self {
        case .orbiting: "orbiting"
        case .waitingForYou: "waitingForYou"
        case .eclipse: "eclipse"
        case .failing: "failing"
        }
    }
}

/// Atividade do dia nas ligações (fase 5, decisões 4 e 5). "Hoje" começa à meia-noite do fuso do Mac.
public struct FlowActivity: Codable, Sendable, Hashable {
    /// Decisões do destino que entraram por cada trajetória.
    public var trajectories: [Trajectory.ID: Int]
    /// Eventos que cada agente publicou, por tipo (o que vai às saídas fixas).
    public var outputs: [AgentID: [PayloadKind: Int]]
    /// O que espera a próxima entrega numa trajetória agrupada.
    public var pending: [Trajectory.ID: PendingDelivery]

    public init(trajectories: [Trajectory.ID: Int] = [:], outputs: [AgentID: [PayloadKind: Int]] = [:], pending: [Trajectory.ID: PendingDelivery] = [:]) {
        self.trajectories = trajectories
        self.outputs = outputs
        self.pending = pending
    }

    public static let empty = FlowActivity()
}

public struct PendingDelivery: Codable, Sendable, Hashable {
    public let count: Int
    /// Hora da próxima entrega (marca fixa do relógio).
    public let deliverAt: Date

    public init(count: Int, deliverAt: Date) {
        self.count = count
        self.deliverAt = deliverAt
    }
}

/// Uma linha de "Passou por aqui hoje": a hora e o resumo da decisão do destino.
public struct TrajectoryPassage: Codable, Sendable, Hashable {
    public let at: Date
    public let text: String

    public init(at: Date, text: String) {
        self.at = at
        self.text = text
    }
}

public struct DecisionQuery: Codable, Sendable, Hashable {
    public var agents: [AgentID]?
    public var verdicts: [Verdict]?
    public var minConfidence: Confidence?
    /// Teto de confiança: `.medium` é o filtro "confiança média ou baixa".
    public var maxConfidence: Confidence?
    public var onlyCorrected: Bool
    public var search: String?
    public var before: Date?
    public var limit: Int

    public init(
        agents: [AgentID]? = nil, verdicts: [Verdict]? = nil, minConfidence: Confidence? = nil,
        maxConfidence: Confidence? = nil, onlyCorrected: Bool = false, search: String? = nil,
        before: Date? = nil, limit: Int = 50
    ) {
        self.agents = agents
        self.verdicts = verdicts
        self.minConfidence = minConfidence
        self.maxConfidence = maxConfidence
        self.onlyCorrected = onlyCorrected
        self.search = search
        self.before = before
        self.limit = limit
    }
}

/// Uma linha do log: a decisão, a mensagem que a originou e a correção, se houve.
public struct DecisionEntry: Codable, Sendable, Hashable, Identifiable {
    public let decision: Decision
    /// `nil` quando a decisão não nasceu de uma mensagem ou a retenção já apagou o texto.
    public let message: IncomingMessage?
    public let correction: Correction?
    /// Nível do alerta (ou a urgência da tarefa) que a decisão produziu: URGENTE ou ATENÇÃO no log.
    public let urgency: Urgency?

    public var id: Decision.ID { decision.id }

    /// A decisão foi contrariada pelo usuário ("Estava certo" não conta).
    public var isCorrected: Bool {
        correction.map { $0.contradicts(decision) } ?? false
    }

    public init(decision: Decision, message: IncomingMessage? = nil, correction: Correction? = nil, urgency: Urgency? = nil) {
        self.decision = decision
        self.message = message
        self.correction = correction
        self.urgency = urgency
    }
}

/// O que o detalhe do log mostra além da linha.
public struct DecisionDetail: Codable, Sendable, Hashable {
    public let entry: DecisionEntry
    /// Até 5 mensagens anteriores da mesma conversa, da mais antiga para a mais nova.
    public let context: [IncomingMessage]
    public let outputs: [OrbitEvent]
    /// As regras de `decision.rulesApplied` que ainda existem no manifesto.
    public let rules: [Rule]
    /// Que correção cabe a esta decisão.
    public let mode: CorrectionMode

    public init(
        entry: DecisionEntry, context: [IncomingMessage] = [], outputs: [OrbitEvent] = [], rules: [Rule] = [],
        mode: CorrectionMode = .verdict
    ) {
        self.entry = entry
        self.context = context
        self.outputs = outputs
        self.rules = rules
        self.mode = mode
    }
}

/// Regra proposta a partir de uma correção, e as decisões de hoje que ela reprocessaria.
public struct RuleProposal: Codable, Sendable, Hashable {
    public let rule: Rule
    public let similar: [Decision.ID]

    public init(rule: Rule, similar: [Decision.ID] = []) {
        self.rule = rule
        self.similar = similar
    }
}

public struct PrivacySettings: Codable, Sendable, Hashable {
    /// Por quantos dias as mensagens lidas ficam no Mac.
    public var retentionDays: Int
    /// Áudios das conversas escutadas viram texto no próprio Mac antes da análise. Só fica `true`
    /// com o reconhecimento local em pt-BR disponível e a permissão de fala dada.
    public var transcribeAudio: Bool

    public init(retentionDays: Int = 7, transcribeAudio: Bool = false) {
        self.retentionDays = retentionDays
        self.transcribeAudio = transcribeAudio
    }

    public static let retentionChoices = [1, 3, 7, 14, 30]
}

/// Se a transcrição local de áudio pode ser usada neste Mac, e por que não.
public struct TranscriptionStatus: Codable, Sendable, Hashable {
    public enum State: String, Codable, Sendable {
        /// Reconhecimento local em pt-BR disponível e permissão dada.
        case ready
        /// A permissão ainda não foi perguntada: ela é pedida ao ligar "Transcrever áudios".
        case needsPermission
        /// A permissão foi negada, ou o Mac não deixa pedi-la.
        case denied
        /// Este Mac não tem reconhecimento local em português, ou esta cópia não transcreve.
        case unavailable
    }

    public let state: State
    /// O motivo, em uma frase, quando não está pronta.
    public let reason: String?

    public init(state: State, reason: String? = nil) {
        self.state = state
        self.reason = reason
    }

    public static let ready = TranscriptionStatus(state: .ready)

    /// O texto sem motor nenhum por trás: cópia sem o conector, modo demonstração.
    public static let missing = TranscriptionStatus(state: .unavailable, reason: "Esta cópia do Órbita não tem a transcrição de áudio.")
}

public struct TaskQuery: Codable, Sendable, Hashable {
    public var status: [TaskStatus]?
    public var needsCode: Bool?
    public var project: Project.ID?

    public init(status: [TaskStatus]? = nil, needsCode: Bool? = nil, project: Project.ID? = nil) {
        self.status = status
        self.needsCode = needsCode
        self.project = project
    }
}

public struct ChatSummary: Codable, Sendable, Hashable {
    public let id: ContactID
    public let name: String
    public let isGroup: Bool
    public let participantCount: Int?
    public let lastMessageAt: Date?

    public init(id: ContactID, name: String, isGroup: Bool, participantCount: Int? = nil, lastMessageAt: Date? = nil) {
        self.id = id
        self.name = name
        self.isGroup = isGroup
        self.participantCount = participantCount
        self.lastMessageAt = lastMessageAt
    }
}

/// A prévia de um rascunho sobre as mensagens de hoje (fase 6, D4: o modelo só é chamado pelo botão).
public struct PreviewResult: Codable, Sendable, Hashable {
    /// As decisões que já existem, na ordem das mensagens: as do cache e as que o código toma sozinho.
    public var items: [PreviewItem]
    /// Mensagens de hoje nas conversas escutadas (até 20).
    public var total: Int
    /// Quantas ainda não têm prévia com este rascunho. Só são decididas com `refresh`.
    public var pending: Int

    public init(items: [PreviewItem], total: Int? = nil, pending: Int = 0) {
        self.items = items
        self.total = total ?? items.count + pending
        self.pending = pending
    }
}

public struct PreviewItem: Codable, Sendable, Hashable {
    /// A mensagem decidida. No teste de quem recebe tarefas (`event(task)`), a mensagem de origem
    /// da tarefa, e só quando o rascunho pode ler mensagens e o contato não está em "Nunca ler".
    public let message: IncomingMessage?
    /// A tarefa reproduzida, no teste de quem recebe tarefas.
    public let task: TaskDraft?
    public let verdict: Verdict
    public let detail: String
    /// Nível do alerta ou urgência da tarefa que a saída teria: URGENTE ou ATENÇÃO no teste.
    public let urgency: Urgency?

    public init(message: IncomingMessage?, task: TaskDraft? = nil, verdict: Verdict, detail: String, urgency: Urgency? = nil) {
        self.message = message
        self.task = task
        self.verdict = verdict
        self.detail = detail
        self.urgency = urgency
    }
}

public struct WhatsAppStatus: Codable, Sendable, Hashable {
    public let state: State
    public let qrCode: String?
    public let me: String?
    public let lastSyncAt: Date?

    public init(state: State, qrCode: String? = nil, me: String? = nil, lastSyncAt: Date? = nil) {
        self.state = state
        self.qrCode = qrCode
        self.me = me
        self.lastSyncAt = lastSyncAt
    }

    public enum State: String, Codable, Sendable { case disconnected, waitingForQR, connecting, connected }
}

public struct LumeMessage: Codable, Sendable, Identifiable, Hashable {
    public let id: UUID
    public let role: Role
    public let text: String
    public let questions: [OpenQuestion]
    public let manifestDraft: AgentManifest?
    public let inferredFields: [String]
    /// Problemas do rascunho segundo o `ManifestValidator` e a conferência do nome.
    public let issues: [ManifestIssue]
    /// Até 3 nomes pesquisados, com sentido e fonte; clicar aplica no rascunho.
    public let nameOptions: [PlanetNameCandidate]
    /// Conexões sugeridas com agentes que já existem; só valem se o usuário aceitar.
    public let connections: [Trajectory]
    /// Respostas prontas que viram botões ("Trocar modelo").
    public let replies: [String]
    /// Resultado de `testOnHistory`, quando o Lume acabou de testar.
    public let testResult: [PreviewItem]?
    /// O turno falhou (rede, formato): o texto explica e o rascunho continua o anterior.
    public let error: String?
    /// Painel do Lume: as mudanças propostas nesta fala, cada uma esperando o seu clique.
    public let actions: [LumeActionCard]
    /// As conversas que o Lume achou por `searchChats` nesta conversa: ficam fora das recentes que o
    /// app carrega, e sem elas o rascunho mostraria só o fim do número.
    public let chats: [ChatSummary]

    public init(
        id: UUID = UUID(), role: Role, text: String, questions: [OpenQuestion] = [],
        manifestDraft: AgentManifest? = nil, inferredFields: [String] = [], issues: [ManifestIssue] = [],
        nameOptions: [PlanetNameCandidate] = [], connections: [Trajectory] = [], replies: [String] = [],
        testResult: [PreviewItem]? = nil, error: String? = nil, actions: [LumeActionCard] = [], chats: [ChatSummary] = []
    ) {
        self.actions = actions
        self.chats = chats
        self.id = id
        self.role = role
        self.text = text
        self.questions = questions
        self.manifestDraft = manifestDraft
        self.inferredFields = inferredFields
        self.issues = issues
        self.nameOptions = nameOptions
        self.connections = connections
        self.replies = replies
        self.testResult = testResult
        self.error = error
    }

    public enum Role: String, Codable, Sendable { case user, lume }

    private enum CodingKeys: String, CodingKey {
        case id, role, text, questions, manifestDraft, inferredFields, issues, nameOptions, connections, replies
        case testResult, error, actions, chats
    }

    /// `actions` e `chats` podem faltar: um Helper de antes deles ainda responde até ser trocado.
    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(UUID.self, forKey: .id)
        role = try container.decode(Role.self, forKey: .role)
        text = try container.decode(String.self, forKey: .text)
        questions = try container.decode([OpenQuestion].self, forKey: .questions)
        manifestDraft = try container.decodeIfPresent(AgentManifest.self, forKey: .manifestDraft)
        inferredFields = try container.decode([String].self, forKey: .inferredFields)
        issues = try container.decode([ManifestIssue].self, forKey: .issues)
        nameOptions = try container.decode([PlanetNameCandidate].self, forKey: .nameOptions)
        connections = try container.decode([Trajectory].self, forKey: .connections)
        replies = try container.decode([String].self, forKey: .replies)
        testResult = try container.decodeIfPresent([PreviewItem].self, forKey: .testResult)
        error = try container.decodeIfPresent(String.self, forKey: .error)
        actions = try container.decodeIfPresent([LumeActionCard].self, forKey: .actions) ?? []
        chats = try container.decodeIfPresent([ChatSummary].self, forKey: .chats) ?? []
    }
}

public struct OpenQuestion: Codable, Sendable, Hashable {
    public let field: String
    public let question: String
    public let options: [String]

    public init(field: String, question: String, options: [String]) {
        self.field = field
        self.question = question
        self.options = options
    }
}

public struct ManifestIssue: Codable, Sendable, Hashable {
    public let field: String
    public let message: String

    public init(field: String, message: String) {
        self.field = field
        self.message = message
    }
}

/// O que a tela Modelos sabe de um provedor: se há adaptador, se há chave, por onde as chamadas
/// saem e se esse caminho está pronto. Nunca a chave.
public struct ProviderStatus: Codable, Sendable, Hashable, Identifiable {
    public let provider: ProviderID
    /// Há adaptador para este provedor nesta versão do app.
    public let isAvailable: Bool
    /// Há chave no Keychain, usada ou não: trocar para o Claude Code não a apaga.
    public let hasKey: Bool
    /// Por onde as chamadas saem. Só a Anthropic escolhe (fase 8); nos outros é `nil`, e elas vão
    /// pela chave.
    public let access: AnthropicAccess?
    /// O estado do Claude Code, só na Anthropic; `nil` enquanto o Helper não o leu.
    public let claudeCode: ClaudeCodeStatus?

    public var id: ProviderID { provider }

    public init(
        provider: ProviderID, isAvailable: Bool, hasKey: Bool,
        access: AnthropicAccess? = nil, claudeCode: ClaudeCodeStatus? = nil
    ) {
        self.provider = provider
        self.isAvailable = isAvailable
        self.hasKey = hasKey
        self.access = access
        self.claudeCode = claudeCode
    }

    /// O acesso escolhido pode chamar o modelo agora: com a chave, há chave; com o Claude Code, ele
    /// está instalado e logado no plano (ou noutro método já aceito). É o que os modelos oferecidos
    /// ao Lume, o aviso do menu de modelo e a limpeza da falha dos agentes perguntam.
    public var isReady: Bool {
        guard isAvailable else { return false }
        switch access ?? .apiKey {
        case .apiKey: return hasKey
        case .claudeCode: return claudeCode?.isReady ?? false
        }
    }
}
