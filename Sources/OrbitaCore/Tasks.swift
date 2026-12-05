import Foundation

public struct TaskItem: Codable, Sendable, Identifiable, Hashable {
    public let id: UUID
    public var title: String
    /// Os detalhes que os agentes passaram adiante com a tarefa (`TaskDraft.details`). Não aparecem
    /// na tela: ficam para o prompt ser gerado de novo com eles.
    public var details: String?
    /// `nil` = Caixa geral.
    public var project: Project.ID?
    public var due: Date?
    public var urgency: Urgency?
    public var needsCode: Bool
    public var prompt: CodePrompt?
    public var status: TaskStatus
    public var origin: TaskOrigin
    public let correlationID: UUID
    public let createdAt: Date
    public var completedAt: Date?

    public init(
        id: UUID = UUID(), title: String, details: String? = nil, project: Project.ID? = nil, due: Date? = nil,
        urgency: Urgency? = nil, needsCode: Bool = false, prompt: CodePrompt? = nil,
        status: TaskStatus = .open, origin: TaskOrigin = TaskOrigin(), correlationID: UUID = UUID(),
        createdAt: Date = Date(), completedAt: Date? = nil
    ) {
        self.id = id
        self.title = title
        self.details = details
        self.project = project
        self.due = due
        self.urgency = urgency
        self.needsCode = needsCode
        self.prompt = prompt
        self.status = status
        self.origin = origin
        self.correlationID = correlationID
        self.createdAt = createdAt
        self.completedAt = completedAt
    }
}

public enum TaskStatus: String, Codable, Sendable, CaseIterable {
    case open, generatingPrompt, promptReady, inProgress, done
}

public struct TaskOrigin: Codable, Sendable, Hashable {
    /// Ex.: ["proxima", "kepler", "galileo"].
    public var agents: [AgentID]
    public var messageIDs: [String]
    /// Trecho exibido na tarefa.
    public var quote: String?
    public var senderName: String?

    public init(agents: [AgentID] = [], messageIDs: [String] = [], quote: String? = nil, senderName: String? = nil) {
        self.agents = agents
        self.messageIDs = messageIDs
        self.quote = quote
        self.senderName = senderName
    }
}

public struct CodePrompt: Codable, Sendable, Hashable {
    public var version: Int
    /// Seções fixas, ver AGENTS.md (Galileo).
    public var markdown: String
    public var gaps: [Gap]
    public var context: [ContextRef]
    public var startInPlanMode: Bool

    public init(version: Int = 1, markdown: String, gaps: [Gap] = [], context: [ContextRef] = [], startInPlanMode: Bool = true) {
        self.version = version
        self.markdown = markdown
        self.gaps = gaps
        self.context = context
        self.startInPlanMode = startInPlanMode
    }
}

/// Uma versão guardada do prompt de uma tarefa. Ficam as 10 últimas; o texto fica no Helper e
/// só volta à tarefa com `restorePrompt`.
public struct PromptVersion: Codable, Sendable, Identifiable, Hashable {
    /// Quantas versões o histórico guarda por tarefa.
    public static let kept = 10

    public let version: Int
    /// Quando foi gravada. `nil` nas que já existiam antes de o histórico existir.
    public let savedAt: Date?

    public var id: Int { version }

    public init(version: Int, savedAt: Date?) {
        self.version = version
        self.savedAt = savedAt
    }
}

public struct Gap: Codable, Sendable, Identifiable, Hashable {
    public let id: UUID
    public var question: String
    public var options: [String]
    /// Marcador no markdown: "⟨local da arte: aguardando você⟩".
    public var placeholder: String
    public var answer: String?

    public init(id: UUID = UUID(), question: String, options: [String], placeholder: String, answer: String? = nil) {
        self.id = id
        self.question = question
        self.options = options
        self.placeholder = placeholder
        self.answer = answer
    }
}

public enum ContextRef: Sendable, Hashable {
    case repository(path: String)
    case claudeMD(path: String)
    case stack(String)
    case conversation(correlationID: UUID)

    public var kind: ContextKind {
        switch self {
        case .repository: .repository
        case .claudeMD: .claudeMD
        case .stack: .stack
        case .conversation: .conversation
        }
    }
}

/// O tipo de um item de contexto, sem o valor: é o que o modelo diz ter usado.
public enum ContextKind: String, Codable, Sendable, CaseIterable {
    case repository, claudeMD, stack, conversation
}

/// Em JSON: `{"type":"repository","path":"…"}`, `{"type":"claudeMD","path":"…"}`,
/// `{"type":"stack","stack":"…"}`, `{"type":"conversation","correlationID":"…"}`.
extension ContextRef: Codable {
    private enum CodingKeys: String, CodingKey { case type, path, stack, correlationID }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        switch try container.decode(ContextKind.self, forKey: .type) {
        case .repository: self = .repository(path: try container.decode(String.self, forKey: .path))
        case .claudeMD: self = .claudeMD(path: try container.decode(String.self, forKey: .path))
        case .stack: self = .stack(try container.decode(String.self, forKey: .stack))
        case .conversation: self = .conversation(correlationID: try container.decode(UUID.self, forKey: .correlationID))
        }
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(kind, forKey: .type)
        switch self {
        case .repository(let path), .claudeMD(let path): try container.encode(path, forKey: .path)
        case .stack(let stack): try container.encode(stack, forKey: .stack)
        case .conversation(let id): try container.encode(id, forKey: .correlationID)
        }
    }
}

public struct Project: Codable, Sendable, Identifiable, Hashable {
    public let id: UUID
    public var name: String
    public var people: [ContactID]
    public var signals: [String]
    /// Caminho local, ex.: "~/Dev/loja".
    public var repositoryPath: String?
    /// Detectada ou digitada.
    public var stack: String?

    public init(
        id: UUID = UUID(), name: String, people: [ContactID] = [], signals: [String] = [],
        repositoryPath: String? = nil, stack: String? = nil
    ) {
        self.id = id
        self.name = name
        self.people = people
        self.signals = signals
        self.repositoryPath = repositoryPath
        self.stack = stack
    }
}
