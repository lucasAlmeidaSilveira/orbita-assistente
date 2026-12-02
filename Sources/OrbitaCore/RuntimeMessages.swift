import Foundation

/// Pedidos do app ao Helper. Viajam como JSON pelo XPC.
public enum RuntimeRequest: Codable, Sendable {
    // Sistema
    case snapshot
    case setEnabled(AgentID, Bool)
    case upsertManifest(AgentManifest)
    case deleteAgent(AgentID)
    case setTrajectories([Trajectory])
    // Lume
    case lumeSend(conversationID: UUID, text: String)
    case testOnHistory(AgentManifest, days: Int)
    case launch(AgentManifest)
    // Log e aprovações
    case decisions(DecisionQuery)
    case correct(Correction)
    case resolveApproval(ApprovalRequest.ID, approve: Bool)
    // Tarefas
    case tasks(TaskQuery)
    case updateTask(TaskItem)
    case answerGap(task: UUID, gap: UUID, answer: String)
    case regeneratePrompt(task: UUID)
    case openInClaudeCode(task: UUID)
    // Projetos
    case upsertProject(Project)
    // WhatsApp
    case whatsappStatus
    case whatsappConnect
    case whatsappDisconnect
    case listChats(query: String?)
    /// Prévia ao vivo: decisões sobre as mensagens de hoje, sem gravar.
    case previewRules(AgentManifest)
    // Modelos
    /// Estado de cada provedor. A chave nunca volta para a interface.
    case providerStatus
    /// Grava a chave no Keychain do Helper; `nil` remove.
    case setProviderKey(ProviderID, key: String?)
}

public enum RuntimeResponse: Codable, Sendable {
    case ok
    case snapshot(SystemSnapshot)
    case decisions([Decision])
    case tasks([TaskItem])
    case chats([ChatSummary])
    case preview([PreviewItem])
    case testResult([PreviewItem])
    case whatsapp(WhatsAppStatus)
    case providers([ProviderStatus])
    case invalid([ManifestIssue])
    case failure(message: String)
}

/// Avisos do Helper para o app.
public enum RuntimeUpdate: Codable, Sendable {
    case snapshot(SystemSnapshot)
    case decisionAppended(Decision)
    case approvalChanged(ApprovalRequest)
    case taskChanged(TaskItem)
    case lumeMessage(conversationID: UUID, LumeMessage)
    case whatsapp(WhatsAppStatus)
}

public struct SystemSnapshot: Codable, Sendable, Hashable {
    public let agents: [AgentManifest]
    public let trajectories: [Trajectory]
    public let agentStatus: [AgentID: AgentStatus]
    public let pendingApprovals: [ApprovalRequest]

    public init(
        agents: [AgentManifest], trajectories: [Trajectory],
        agentStatus: [AgentID: AgentStatus], pendingApprovals: [ApprovalRequest]
    ) {
        self.agents = agents
        self.trajectories = trajectories
        self.agentStatus = agentStatus
        self.pendingApprovals = pendingApprovals
    }

    public static let empty = SystemSnapshot(agents: [], trajectories: [], agentStatus: [:], pendingApprovals: [])
}

/// Em JSON: `"orbiting"`, `"waitingForYou"`, `"eclipse"`, `"budgetExceeded"` ou `{"failing":"motivo"}`.
public enum AgentStatus: Sendable, Hashable {
    case orbiting, waitingForYou, eclipse, failing(String), budgetExceeded
}

extension AgentStatus: Codable {
    private enum CodingKeys: String, CodingKey { case failing }

    public init(from decoder: any Decoder) throws {
        if let text = try? decoder.singleValueContainer().decode(String.self) {
            switch text {
            case "orbiting": self = .orbiting
            case "waitingForYou": self = .waitingForYou
            case "eclipse": self = .eclipse
            case "budgetExceeded": self = .budgetExceeded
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
        case .orbiting, .waitingForYou, .eclipse, .budgetExceeded:
            var container = encoder.singleValueContainer()
            try container.encode(wireName)
        }
    }

    private var wireName: String {
        switch self {
        case .orbiting: "orbiting"
        case .waitingForYou: "waitingForYou"
        case .eclipse: "eclipse"
        case .budgetExceeded: "budgetExceeded"
        case .failing: "failing"
        }
    }
}

public struct DecisionQuery: Codable, Sendable, Hashable {
    public var agents: [AgentID]?
    public var verdicts: [Verdict]?
    public var minConfidence: Confidence?
    public var onlyCorrected: Bool
    public var search: String?
    public var before: Date?
    public var limit: Int

    public init(
        agents: [AgentID]? = nil, verdicts: [Verdict]? = nil, minConfidence: Confidence? = nil,
        onlyCorrected: Bool = false, search: String? = nil, before: Date? = nil, limit: Int = 50
    ) {
        self.agents = agents
        self.verdicts = verdicts
        self.minConfidence = minConfidence
        self.onlyCorrected = onlyCorrected
        self.search = search
        self.before = before
        self.limit = limit
    }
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

public struct PreviewItem: Codable, Sendable, Hashable {
    public let message: IncomingMessage
    public let verdict: Verdict
    public let detail: String

    public init(message: IncomingMessage, verdict: Verdict, detail: String) {
        self.message = message
        self.verdict = verdict
        self.detail = detail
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

    public init(
        id: UUID = UUID(), role: Role, text: String, questions: [OpenQuestion] = [],
        manifestDraft: AgentManifest? = nil, inferredFields: [String] = []
    ) {
        self.id = id
        self.role = role
        self.text = text
        self.questions = questions
        self.manifestDraft = manifestDraft
        self.inferredFields = inferredFields
    }

    public enum Role: String, Codable, Sendable { case user, lume }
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

/// O que a tela Modelos sabe de um provedor: se há adaptador e se há chave. Nunca a chave.
public struct ProviderStatus: Codable, Sendable, Hashable, Identifiable {
    public let provider: ProviderID
    /// Há adaptador para este provedor nesta versão do app.
    public let isAvailable: Bool
    public let hasKey: Bool

    public var id: ProviderID { provider }

    public init(provider: ProviderID, isAvailable: Bool, hasKey: Bool) {
        self.provider = provider
        self.isAvailable = isAvailable
        self.hasKey = hasKey
    }
}
