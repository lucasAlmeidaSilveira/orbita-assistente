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
        /// O usuário e um agente; responde com o expediente ligado ou não. Cada agente tem a Geral
        /// (`isGeneral`) e as de assunto, que o usuário abre.
        case direct(AgentID)
        /// De equipe: um tema e quem foi chamado. Toda demanda tem a sua.
        case team(topic: String)
    }

    public enum State: String, Codable, Sendable {
        case open
        /// Parada pela trava contra conversa em círculo; a mensagem do usuário ou "Continuar" a destrava.
        case paused
    }

    public let id: UUID
    /// O número que vira a referência curta no prompt (`c3`). O banco dá o seguinte ao maior ao gravar.
    public var number: Int
    public var kind: Kind
    public var state: State
    /// Numa conversa de equipe: os agentes que já foram chamados ou falaram nela.
    public var participants: [AgentID]
    /// A demanda de que a conversa trata, se for a de uma.
    public var demandID: UUID?
    /// Quem abriu. Sem `@`, a mensagem do usuário acorda quem abriu.
    public var openedBy: Author
    /// Mensagens seguidas de agentes sem progresso (proposta, mudança de demanda ou fala do
    /// usuário), para a trava.
    public var agentStreak: Int
    public let createdAt: Date
    /// A hora da última mensagem.
    public var updatedAt: Date
    /// Numa conversa direta de assunto: o título, que o agente dá na primeira resposta e o usuário
    /// troca quando quiser. `nil` enquanto ninguém deu; a Geral não precisa de um.
    public var title: String?
    /// A conversa direta Geral do agente: é para ela que vão os pedidos do Lume, o WhatsApp e a
    /// rotina. Há uma por agente (índice único no banco); as outras diretas são de assunto.
    public var isGeneral: Bool
    /// O resumo do que já saiu da janela dos turnos, escrito por quem trabalha na conversa. `nil`
    /// enquanto ela cabe inteira num turno.
    public var digest: ConversationDigest?

    /// `isGeneral` vazio: a direta é a Geral, como era antes das conversas de assunto.
    public init(
        id: UUID = UUID(), number: Int = 0, kind: Kind, state: State = .open, participants: [AgentID] = [],
        demandID: UUID? = nil, openedBy: Author = .user, agentStreak: Int = 0,
        createdAt: Date = Date(), updatedAt: Date? = nil, title: String? = nil, isGeneral: Bool? = nil,
        digest: ConversationDigest? = nil
    ) {
        self.id = id
        self.number = number
        self.kind = kind
        self.state = state
        self.participants = participants
        self.demandID = demandID
        self.openedBy = openedBy
        self.agentStreak = agentStreak
        self.createdAt = createdAt
        self.updatedAt = updatedAt ?? createdAt
        self.title = title
        self.isGeneral = isGeneral ?? kind.isDirect
        self.digest = digest
    }

    private enum CodingKeys: String, CodingKey {
        case id, number, kind, state, participants, demandID, openedBy, agentStreak, createdAt, updatedAt, title, isGeneral, digest
    }

    /// As conversas gravadas antes das de equipe não têm os campos novos, e a direta gravada antes
    /// das conversas de assunto é a Geral.
    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(UUID.self, forKey: .id)
        number = try container.decode(Int.self, forKey: .number)
        kind = try container.decode(Kind.self, forKey: .kind)
        state = try container.decode(State.self, forKey: .state)
        participants = try container.decodeIfPresent([AgentID].self, forKey: .participants) ?? []
        demandID = try container.decodeIfPresent(UUID.self, forKey: .demandID)
        openedBy = try container.decodeIfPresent(Author.self, forKey: .openedBy) ?? .user
        agentStreak = try container.decodeIfPresent(Int.self, forKey: .agentStreak) ?? 0
        createdAt = try container.decode(Date.self, forKey: .createdAt)
        updatedAt = try container.decode(Date.self, forKey: .updatedAt)
        title = try container.decodeIfPresent(String.self, forKey: .title)
        isGeneral = try container.decodeIfPresent(Bool.self, forKey: .isGeneral) ?? kind.isDirect
        digest = try container.decodeIfPresent(ConversationDigest.self, forKey: .digest)
    }

    /// Mensagens seguidas de agentes sem progresso que pausam uma conversa de equipe.
    public static let streakLimit = 20
    public static let maxTopic = 80
    public static let maxTitle = 60

    /// O título como fica gravado: numa linha só, sem espaço sobrando.
    public static func normalizedTitle(_ raw: String) -> String {
        raw.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    /// Como o modelo cita a conversa.
    public var ref: String { "c\(number)" }

    /// O agente da conversa direta; `nil` nas outras.
    public var agent: AgentID? {
        if case .direct(let id) = kind { return id }
        return nil
    }

    /// O tema de uma conversa de equipe; `nil` nas outras.
    public var topic: String? {
        if case .team(let topic) = kind { return topic }
        return nil
    }

    public var isTeam: Bool { topic != nil }

    /// Uma conversa direta de assunto (não a Geral).
    public var isDirectTopic: Bool { agent != nil && !isGeneral }
}

extension Conversation.Kind {
    public var isDirect: Bool {
        if case .direct = self { return true }
        return false
    }
}

/// O resumo de uma conversa longa. Um turno leva só as últimas mensagens de cada conversa; quando
/// as mais antigas vão sair dessa janela, o turno as mostra uma última vez e quem responde escreve
/// o resumo novo: as decisões e os combinados não se perdem com elas.
public struct ConversationDigest: Codable, Sendable, Hashable {
    public var text: String
    /// Quantas mensagens, do começo da conversa, o resumo cobre. As mensagens só entram no fim,
    /// então a contagem diz sempre as mesmas.
    public var covered: Int
    /// Quem escreveu: um agente ou o Lume.
    public var by: Author
    public var updatedAt: Date

    public init(text: String, covered: Int, by: Author, updatedAt: Date = Date()) {
        self.text = text
        self.covered = covered
        self.by = by
        self.updatedAt = updatedAt
    }

    public static let maxText = 2_000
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
    /// As imagens da mensagem (`ImageStore`), pelo id: as que o usuário anexou, ou as que o Lume
    /// passou a um agente com o pedido.
    public let images: [UUID]
    /// Os arquivos `.md` da mensagem, com o texto inteiro: os que o usuário anexou, ou os que o
    /// Lume passou a um agente com o pedido.
    public let files: [MessageFile]

    public init(
        id: UUID = UUID(), conversationID: UUID, author: Author, text: String, mentions: [AgentID] = [],
        proposalID: UUID? = nil, turnID: UUID? = nil, isError: Bool = false, createdAt: Date = Date(),
        images: [UUID] = [], files: [MessageFile] = []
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
        self.images = images
        self.files = files
    }

    private enum CodingKeys: String, CodingKey {
        case id, conversationID, author, text, mentions, proposalID, turnID, isError, createdAt, images, files
    }

    /// As mensagens gravadas antes das imagens não têm `images`, e as de antes dos arquivos, `files`.
    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(UUID.self, forKey: .id)
        conversationID = try container.decode(UUID.self, forKey: .conversationID)
        author = try container.decode(Author.self, forKey: .author)
        text = try container.decode(String.self, forKey: .text)
        mentions = try container.decode([AgentID].self, forKey: .mentions)
        proposalID = try container.decodeIfPresent(UUID.self, forKey: .proposalID)
        turnID = try container.decodeIfPresent(UUID.self, forKey: .turnID)
        isError = try container.decode(Bool.self, forKey: .isError)
        createdAt = try container.decode(Date.self, forKey: .createdAt)
        images = try container.decodeIfPresent([UUID].self, forKey: .images) ?? []
        files = try container.decodeIfPresent([MessageFile].self, forKey: .files) ?? []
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
        /// Trocar só o contexto de um agente: o que quem tem a habilidade Prompts propõe.
        case editContext(AgentID, before: String, after: String)
        /// Uma pergunta ao usuário ("posso seguir assim?"). O Aprovar só registra a resposta.
        case decision(String)
        /// Alterar os repositórios da demanda da proposta, uma parte por repositório. O Aprovar cria
        /// a liberação de código de cada parte.
        case code(CodeChange)
    }

    public enum State: String, Codable, Sendable {
        case pending
        case approved
        case rejected
        /// O que ela mudaria já mudou por outro caminho, ou uma proposta mais nova tomou o lugar.
        case expired
        /// Aprovada, mas a execução foi recusada (a ficha não passa na validação, por exemplo).
        case failed
        /// O usuário respondeu com um comentário, que fica em `note`: quem propôs lê e propõe de novo.
        case commented
    }

    public let id: UUID
    public let conversationID: UUID
    /// A demanda de que a proposta trata, se houver.
    public let demandID: UUID?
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
    /// Por que quem propôs recomenda aprovar, em uma frase; `nil` quando não recomenda.
    public var recommendation: String?
    /// Quem respondeu foi o Órbita, com a aprovação do que a equipe recomenda ligada, e não o usuário.
    public var isAutomatic: Bool
    /// Saiu de um turno com mensagens do WhatsApp: o texto dela não vai ao celular.
    public var fromOutside: Bool

    /// O maior motivo de uma recomendação.
    public static let maxRecommendation = 300

    /// O motivo como o modelo escreveu, em uma linha e dentro do teto; `nil` quando ele não recomenda.
    public static func recommendation(from text: String) -> String? {
        let line = text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        guard !line.isEmpty else { return nil }
        return line.count > maxRecommendation ? String(line.prefix(maxRecommendation - 1)) + "…" : line
    }

    public init(
        id: UUID = UUID(), conversationID: UUID, demandID: UUID? = nil, author: Author, kind: Kind, title: String,
        detail: String, state: State = .pending, note: String? = nil, baseVersion: Int? = nil,
        createdAt: Date = Date(), resolvedAt: Date? = nil, recommendation: String? = nil, isAutomatic: Bool = false,
        fromOutside: Bool = false
    ) {
        self.id = id
        self.conversationID = conversationID
        self.demandID = demandID
        self.author = author
        self.kind = kind
        self.title = title
        self.detail = detail
        self.state = state
        self.note = note
        self.baseVersion = baseVersion
        self.createdAt = createdAt
        self.resolvedAt = resolvedAt
        self.recommendation = recommendation
        self.isAutomatic = isAutomatic
        self.fromOutside = fromOutside
    }

    private enum CodingKeys: String, CodingKey {
        case id, conversationID, demandID, author, kind, title, detail, state, note, baseVersion, createdAt, resolvedAt
        case recommendation, isAutomatic, fromOutside
    }

    /// A proposta de código gravada antes das partes abre com uma parte só, de quem propôs.
    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(UUID.self, forKey: .id)
        conversationID = try container.decode(UUID.self, forKey: .conversationID)
        demandID = try container.decodeIfPresent(UUID.self, forKey: .demandID)
        author = try container.decode(Author.self, forKey: .author)
        let kind = try container.decode(Kind.self, forKey: .kind)
        if case .code(let change) = kind, case .agent(let id) = author {
            self.kind = .code(change.filling(author: id))
        } else {
            self.kind = kind
        }
        title = try container.decode(String.self, forKey: .title)
        detail = try container.decode(String.self, forKey: .detail)
        state = try container.decode(State.self, forKey: .state)
        note = try container.decodeIfPresent(String.self, forKey: .note)
        baseVersion = try container.decodeIfPresent(Int.self, forKey: .baseVersion)
        createdAt = try container.decode(Date.self, forKey: .createdAt)
        resolvedAt = try container.decodeIfPresent(Date.self, forKey: .resolvedAt)
        // As gravadas antes da recomendação não têm os dois.
        recommendation = try container.decodeIfPresent(String.self, forKey: .recommendation)
        isAutomatic = try container.decodeIfPresent(Bool.self, forKey: .isAutomatic) ?? false
        fromOutside = try container.decodeIfPresent(Bool.self, forKey: .fromOutside) ?? false
    }
}

/// A resposta do usuário a uma proposta.
public enum ProposalAnswer: Codable, Sendable, Hashable {
    case approve
    case reject
    /// Nem sim nem não: o comentário vai para a conversa e acorda quem propôs.
    case comment(String)
}
