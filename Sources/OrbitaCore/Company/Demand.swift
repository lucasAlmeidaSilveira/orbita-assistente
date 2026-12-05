import Foundation

/// Uma demanda: uma linha do quadro de trabalho da empresa, compartilhado por todos. Criar e
/// comentar é livre; priorizar, atribuir, concluir e descartar pedem a habilidade Coordenar (o
/// usuário pode sempre, e o responsável muda o estado da própria).
public struct Demand: Codable, Sendable, Hashable, Identifiable {
    public enum Priority: String, Codable, Sendable, CaseIterable, Comparable {
        case urgent, high, normal, low

        public static func < (left: Priority, right: Priority) -> Bool {
            allCases.firstIndex(of: left)! < allCases.firstIndex(of: right)!
        }

        public var label: String {
            switch self {
            case .urgent: "Urgente"
            case .high: "Alta"
            case .normal: "Normal"
            case .low: "Baixa"
            }
        }
    }

    public enum State: String, Codable, Sendable, CaseIterable {
        /// Sem responsável.
        case new
        /// Com responsável, esperando a vez.
        case queued
        case inProgress
        /// Parada esperando o usuário.
        case needsYou
        case done
        case discarded

        /// Ainda no quadro.
        public var isOpen: Bool { self != .done && self != .discarded }

        public var label: String {
            switch self {
            case .new: "Nova"
            case .queued: "Na fila"
            case .inProgress: "Em andamento"
            case .needsYou: "Pede você"
            case .done: "Concluída"
            case .discarded: "Descartada"
            }
        }
    }

    public let id: UUID
    /// O número que vira a referência curta (`d12`). O banco dá o seguinte ao maior ao gravar.
    public var number: Int
    public var title: String
    public var details: String
    /// Quem criou: o usuário, o Lume ou um agente.
    public let origin: Author
    public var priority: Priority
    public var assignee: AgentID?
    public var state: State
    /// A conversa da demanda: é nela que se comenta e se trabalha.
    public let conversationID: UUID
    /// O PR que o trabalho de código desta demanda abriu.
    public var pullRequest: PullRequestRef?
    /// A mensagem do WhatsApp de onde a demanda nasceu, quando nasceu de uma.
    public var quote: DemandQuote?
    public let createdAt: Date
    public var updatedAt: Date

    public init(
        id: UUID = UUID(), number: Int = 0, title: String, details: String = "", origin: Author,
        priority: Priority = .normal, assignee: AgentID? = nil, state: State? = nil, conversationID: UUID,
        pullRequest: PullRequestRef? = nil, quote: DemandQuote? = nil, createdAt: Date = Date(), updatedAt: Date? = nil
    ) {
        self.id = id
        self.number = number
        self.title = title
        self.details = details
        self.origin = origin
        self.priority = priority
        self.assignee = assignee
        self.state = state ?? (assignee == nil ? .new : .queued)
        self.conversationID = conversationID
        self.pullRequest = pullRequest
        self.quote = quote
        self.createdAt = createdAt
        self.updatedAt = updatedAt ?? createdAt
    }

    public static let maxTitle = 120
    public static let maxDetails = 4_000

    /// Como o modelo e a tela citam a demanda.
    public var ref: String { "d\(number)" }

    /// A ordem do quadro: a prioridade e, dentro dela, a mais antiga primeiro.
    public static func boardOrder(_ left: Demand, _ right: Demand) -> Bool {
        if left.priority != right.priority { return left.priority < right.priority }
        if left.createdAt != right.createdAt { return left.createdAt < right.createdAt }
        return left.number < right.number
    }

    /// Aplica a mudança, mantendo o quadro coerente: "nova" é sem responsável, e as outras abertas
    /// têm um. Devolve o problema quando a mudança não pode valer; sem problema, `self` já mudou.
    public mutating func apply(_ change: DemandChange, at date: Date) -> String? {
        var edited = self
        if let title = change.title?.trimmingCharacters(in: .whitespacesAndNewlines) {
            guard !title.isEmpty else { return "A demanda precisa de um título." }
            guard title.count <= Self.maxTitle else { return "O título passa de \(Self.maxTitle) caracteres." }
            edited.title = title
        }
        if let details = change.details?.trimmingCharacters(in: .whitespacesAndNewlines) {
            guard details.count <= Self.maxDetails else { return "A descrição passa de \(Self.maxDetails) caracteres." }
            edited.details = details
        }
        if let priority = change.priority { edited.priority = priority }
        switch change.assignee {
        case .keep:
            break
        case .none:
            edited.assignee = nil
            if edited.state.isOpen { edited.state = .new }
        case .agent(let agent):
            edited.assignee = agent
            if edited.state == .new { edited.state = .queued }
        }
        if let state = change.state {
            switch state {
            case .new:
                edited.assignee = nil
            case .queued, .inProgress, .needsYou:
                guard edited.assignee != nil else { return "Uma demanda \(state.label.lowercased()) precisa de responsável." }
            case .done, .discarded:
                break
            }
            edited.state = state
        }
        guard edited != self else { return nil }
        edited.updatedAt = date
        self = edited
        return nil
    }
}

/// O que muda numa demanda. O que vem `nil` (ou `.keep`) fica como está.
public struct DemandChange: Codable, Sendable, Hashable {
    public enum Assignment: Codable, Sendable, Hashable {
        case keep
        /// Tira o responsável: a demanda volta a ser "nova".
        case none
        case agent(AgentID)
    }

    public var title: String?
    public var details: String?
    public var priority: Demand.Priority?
    public var assignee: Assignment
    public var state: Demand.State?

    public init(
        title: String? = nil, details: String? = nil, priority: Demand.Priority? = nil,
        assignee: Assignment = .keep, state: Demand.State? = nil
    ) {
        self.title = title
        self.details = details
        self.priority = priority
        self.assignee = assignee
        self.state = state
    }

    /// Mexe em prioridade, responsável ou estado: o que pede a habilidade Coordenar.
    public var coordinates: Bool { priority != nil || assignee != .keep || state != nil }
    public var isEmpty: Bool { !coordinates && title == nil && details == nil }
}

/// Uma demanda como o usuário (ou o Lume, por ele) a cria.
public struct DemandDraft: Codable, Sendable, Hashable {
    public var title: String
    public var details: String
    public var priority: Demand.Priority
    public var assignee: AgentID?

    public init(title: String, details: String = "", priority: Demand.Priority = .normal, assignee: AgentID? = nil) {
        self.title = title
        self.details = details
        self.priority = priority
        self.assignee = assignee
    }
}
