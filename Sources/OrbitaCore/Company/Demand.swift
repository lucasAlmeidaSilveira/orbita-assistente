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
    /// Os PRs que o trabalho de código desta demanda abriu: um por repositório, na ordem em que abriram.
    public var pullRequests: [PullRequestRef]
    /// A mensagem do WhatsApp de onde a demanda nasceu, quando nasceu de uma.
    public var quote: DemandQuote?
    /// A revisão do trabalho de código por outro agente, antes de a demanda pedir o usuário. `nil`
    /// enquanto não houve nenhuma (não há quem revise, ou o código ainda não ficou pronto).
    public var review: DemandReview?
    public let createdAt: Date
    public var updatedAt: Date

    public init(
        id: UUID = UUID(), number: Int = 0, title: String, details: String = "", origin: Author,
        priority: Priority = .normal, assignee: AgentID? = nil, state: State? = nil, conversationID: UUID,
        pullRequests: [PullRequestRef] = [], quote: DemandQuote? = nil, createdAt: Date = Date(), updatedAt: Date? = nil,
        review: DemandReview? = nil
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
        self.pullRequests = pullRequests
        self.quote = quote
        self.review = review
        self.createdAt = createdAt
        self.updatedAt = updatedAt ?? createdAt
    }

    public static let maxTitle = 120
    public static let maxDetails = 4_000

    private enum CodingKeys: String, CodingKey {
        case id, number, title, details, origin, priority, assignee, state, conversationID, pullRequests, pullRequest, quote, review
        case createdAt, updatedAt
    }

    /// A demanda gravada antes dos PRs por repositório tinha um só, em `pullRequest`.
    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(UUID.self, forKey: .id)
        number = try container.decode(Int.self, forKey: .number)
        title = try container.decode(String.self, forKey: .title)
        details = try container.decode(String.self, forKey: .details)
        origin = try container.decode(Author.self, forKey: .origin)
        priority = try container.decode(Priority.self, forKey: .priority)
        assignee = try container.decodeIfPresent(AgentID.self, forKey: .assignee)
        state = try container.decode(State.self, forKey: .state)
        conversationID = try container.decode(UUID.self, forKey: .conversationID)
        if let requests = try container.decodeIfPresent([PullRequestRef].self, forKey: .pullRequests) {
            pullRequests = requests
        } else {
            pullRequests = try container.decodeIfPresent(PullRequestRef.self, forKey: .pullRequest).map { [$0] } ?? []
        }
        quote = try container.decodeIfPresent(DemandQuote.self, forKey: .quote)
        review = try container.decodeIfPresent(DemandReview.self, forKey: .review)
        createdAt = try container.decode(Date.self, forKey: .createdAt)
        updatedAt = try container.decode(Date.self, forKey: .updatedAt)
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(id, forKey: .id)
        try container.encode(number, forKey: .number)
        try container.encode(title, forKey: .title)
        try container.encode(details, forKey: .details)
        try container.encode(origin, forKey: .origin)
        try container.encode(priority, forKey: .priority)
        try container.encodeIfPresent(assignee, forKey: .assignee)
        try container.encode(state, forKey: .state)
        try container.encode(conversationID, forKey: .conversationID)
        try container.encode(pullRequests, forKey: .pullRequests)
        try container.encodeIfPresent(quote, forKey: .quote)
        try container.encodeIfPresent(review, forKey: .review)
        try container.encode(createdAt, forKey: .createdAt)
        try container.encode(updatedAt, forKey: .updatedAt)
    }

    /// Os PRs que esperam o merge do usuário.
    public var openPullRequests: [PullRequestRef] { pullRequests.filter { $0.state == .open } }
    /// Os PRs com deploy sendo acompanhado depois do merge.
    public var deployingPullRequests: [PullRequestRef] { pullRequests.filter { $0.deploy?.state.isWatching == true } }

    /// O PR de uma liberação, se ela já abriu um.
    public func pullRequest(of grant: CodeGrant) -> PullRequestRef? {
        pullRequests.first { $0.belongs(to: grant) }
    }

    /// Grava o PR no lugar do que é da mesma branch e repositório, ou no fim.
    public mutating func store(_ request: PullRequestRef) {
        if let index = pullRequests.firstIndex(where: { $0.url == request.url || ($0.branch == request.branch && $0.repository.lowercased() == request.repository.lowercased()) }) {
            pullRequests[index] = request
        } else {
            pullRequests.append(request)
        }
    }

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
/// A revisão do trabalho de código de uma demanda: quando cada liberação abriu o PR, um agente com
/// a habilidade Revisar que não fez parte confere o diff com o pedido, e só depois a demanda pede o
/// usuário. Quem decide o merge continua sendo o usuário: a revisão não aprova nada no GitHub.
public struct DemandReview: Codable, Sendable, Hashable {
    public enum State: String, Codable, Sendable {
        /// O revisor foi chamado e ainda não respondeu.
        case waiting
        /// Confere com o pedido: a demanda passou a pedir o usuário.
        case approved
        /// O revisor pediu mudanças a quem fez.
        case changes
        /// A revisão não saiu (o diff não pôde ser lido, o turno falhou, o revisor saiu da equipe):
        /// a demanda seguiu para o usuário sem ela.
        case skipped
    }

    public var reviewer: AgentID
    public var state: State
    /// Quantas vezes o trabalho já foi para a revisão, contando esta.
    public var rounds: Int
    /// O que o revisor disse, ou por que a revisão não saiu.
    public var note: String
    public var updatedAt: Date

    public init(reviewer: AgentID, state: State = .waiting, rounds: Int = 1, note: String = "", updatedAt: Date = Date()) {
        self.reviewer = reviewer
        self.state = state
        self.rounds = rounds
        self.note = note
        self.updatedAt = updatedAt
    }

    /// Quantas vezes um trabalho vai para a revisão: depois disso, a decisão é do usuário.
    public static let maxRounds = 2
}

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
