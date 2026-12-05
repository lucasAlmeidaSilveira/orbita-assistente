import Foundation

/// Quem escreveu uma mensagem ou fez uma proposta. Em JSON é uma string: `"user"`, `"lume"`,
/// `"agent:tita"`, `"system"`.
public enum Author: Hashable, Sendable {
    case user
    case lume
    case agent(AgentID)
    /// O próprio Órbita: avisos escritos em código (o que foi recusado, o que foi feito).
    case system
}

extension Author: Codable {
    public init(from decoder: any Decoder) throws {
        let container = try decoder.singleValueContainer()
        let text = try container.decode(String.self)
        guard let value = Author(wireValue: text) else {
            throw DecodingError.dataCorruptedError(in: container, debugDescription: "Autor inválido: \(text)")
        }
        self = value
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(wireValue)
    }

    public var wireValue: String {
        switch self {
        case .user: "user"
        case .lume: "lume"
        case .agent(let id): "agent:\(id.rawValue)"
        case .system: "system"
        }
    }

    public init?(wireValue: String) {
        switch wireValue {
        case "user": self = .user
        case "lume": self = .lume
        case "system": self = .system
        default:
            guard wireValue.hasPrefix("agent:") else { return nil }
            let id = String(wireValue.dropFirst("agent:".count))
            guard !id.isEmpty else { return nil }
            self = .agent(AgentID(id))
        }
    }
}

/// Uma conversa: a unidade de trabalho da empresa.
public struct Conversation: Codable, Sendable, Hashable, Identifiable {
    public enum Kind: Codable, Sendable, Hashable {
        /// O usuário e o Lume. Existe uma só.
        case lume
        /// O usuário e um agente. Uma por agente; responde com o expediente ligado ou não.
        case direct(AgentID)
    }

    public enum State: String, Codable, Sendable {
        case open
        /// Parada pela trava contra conversa em círculo; a mensagem do usuário a destrava.
        case paused
    }

    public let id: UUID
    /// O número que vira a referência curta no prompt (`c3`).
    public let number: Int
    public var kind: Kind
    public var state: State
    public let createdAt: Date
    /// A hora da última mensagem.
    public var updatedAt: Date

    public init(id: UUID = UUID(), number: Int, kind: Kind, state: State = .open, createdAt: Date = Date(), updatedAt: Date? = nil) {
        self.id = id
        self.number = number
        self.kind = kind
        self.state = state
        self.createdAt = createdAt
        self.updatedAt = updatedAt ?? createdAt
    }

    /// Como o modelo cita a conversa.
    public var ref: String { "c\(number)" }

    /// O agente da conversa direta; `nil` na do Lume.
    public var agent: AgentID? {
        if case .direct(let id) = kind { return id }
        return nil
    }
}

/// Uma mensagem de uma conversa. Só de inserção: nada a altera depois de gravada.
public struct ConversationMessage: Codable, Sendable, Hashable, Identifiable {
    public let id: UUID
    public let conversationID: UUID
    public let author: Author
    public let text: String
    /// Quem foi chamado com `@`.
    public let mentions: [AgentID]
    /// A proposta que esta mensagem carrega, mostrada como cartão.
    public let proposalID: UUID?
    /// O turno que a escreveu, quando foi um agente ou o Lume.
    public let turnID: UUID?
    /// Aviso de falha (o modelo não respondeu, o plano esgotou).
    public let isError: Bool
    public let createdAt: Date

    public init(
        id: UUID = UUID(), conversationID: UUID, author: Author, text: String, mentions: [AgentID] = [],
        proposalID: UUID? = nil, turnID: UUID? = nil, isError: Bool = false, createdAt: Date = Date()
    ) {
        self.id = id
        self.conversationID = conversationID
        self.author = author
        self.text = text
        self.mentions = mentions
        self.proposalID = proposalID
        self.turnID = turnID
        self.isError = isError
        self.createdAt = createdAt
    }

    /// O maior texto de uma mensagem, do usuário ou de um agente.
    public static let maxText = 8_000
}

/// O que precisa do clique do usuário: um cartão na conversa e uma linha em Propostas. O modelo
/// só propõe; quem executa é o Helper, em código, depois do Aprovar.
public struct Proposal: Codable, Sendable, Hashable, Identifiable {
    public enum Kind: Codable, Sendable, Hashable {
        /// Criar um agente com esta ficha.
        case createAgent(AgentDraft)
        /// Trocar a ficha de um agente (nome, cargo, contexto, habilidades, modelo).
        case editAgent(AgentID, AgentDraft)
        /// Trocar o texto do manual da empresa.
        case editManual(String)
    }

    public enum State: String, Codable, Sendable {
        case pending
        case approved
        case rejected
        /// O que ela mudaria já mudou por outro caminho, ou uma proposta mais nova tomou o lugar.
        case expired
        /// Aprovada, mas a execução foi recusada (a ficha não passa na validação, por exemplo).
        case failed
    }

    public let id: UUID
    public let conversationID: UUID
    public let author: Author
    public let kind: Kind
    /// O título e o detalhe do cartão, escritos em código quando a proposta nasce.
    public let title: String
    public let detail: String
    public var state: State
    /// O motivo quando falhou ou expirou.
    public var note: String?
    /// A versão do agente em que uma edição se baseia: se ele mudou depois, a proposta expira.
    public let baseVersion: Int?
    public let createdAt: Date
    public var resolvedAt: Date?

    public init(
        id: UUID = UUID(), conversationID: UUID, author: Author, kind: Kind, title: String, detail: String,
        state: State = .pending, note: String? = nil, baseVersion: Int? = nil, createdAt: Date = Date(), resolvedAt: Date? = nil
    ) {
        self.id = id
        self.conversationID = conversationID
        self.author = author
        self.kind = kind
        self.title = title
        self.detail = detail
        self.state = state
        self.note = note
        self.baseVersion = baseVersion
        self.createdAt = createdAt
        self.resolvedAt = resolvedAt
    }
}

/// A resposta do usuário a uma proposta.
public enum ProposalAnswer: Codable, Sendable, Hashable {
    case approve
    case reject
}
