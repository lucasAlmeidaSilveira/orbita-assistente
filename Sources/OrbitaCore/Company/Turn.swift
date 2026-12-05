import Foundation

/// O que espera um agente: o motivo de ele acordar. Fica no banco e sobrevive a reinício; um turno
/// leva todas as pendências do agente e as marca como consumidas.
public struct Pending: Codable, Sendable, Hashable, Identifiable {
    public enum Reason: Codable, Sendable, Hashable {
        /// Uma mensagem do usuário na conversa direta. Roda mesmo com o expediente desligado.
        case directMessage(conversation: UUID, message: UUID)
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

    /// Pendência que roda com o expediente desligado: o que o usuário pediu direto.
    public var isDirect: Bool {
        switch reason {
        case .directMessage: true
        }
    }

    /// A conversa de onde a pendência veio.
    public var conversationID: UUID {
        switch reason {
        case .directMessage(let conversation, _): conversation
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

    public init(
        id: UUID = UUID(), agent: AgentID, pendings: [UUID], model: String, startedAt: Date, endedAt: Date,
        outcome: Outcome, rejections: [String] = [], usage: UsageTotals = UsageTotals()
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
    }
}

/// A saída de um turno de agente. O modelo cita as conversas por referência curta (`c3`), que o
/// código troca pelo id e recusa quando não existe.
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

    public var messages: [Message]
    /// O texto novo inteiro da memória; `nil` mantém a de agora.
    public var memory: String?

    public init(messages: [Message] = [], memory: String? = nil) {
        self.messages = messages
        self.memory = memory
    }

    private enum CodingKeys: String, CodingKey { case messages, memory }

    /// Na chamada ao modelo a memória vai plana, sem `null`: `update` diz se ela troca.
    private struct FlatMemory: Decodable {
        let update: Bool
        let text: String
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        messages = try container.decode([Message].self, forKey: .messages)
        let flat = try container.decode(FlatMemory.self, forKey: .memory)
        memory = flat.update ? flat.text : nil
    }

    public static let jsonSchema: String = {
        let schema: [String: Any] = [
            "type": "object",
            "additionalProperties": false,
            "required": ["messages", "memory"],
            "properties": [
                "messages": [
                    "type": "array",
                    "items": [
                        "type": "object",
                        "additionalProperties": false,
                        "required": ["conversation", "text", "mentions"],
                        "properties": [
                            "conversation": ["type": "string"],
                            "text": ["type": "string"],
                            "mentions": ["type": "array", "items": ["type": "string"]],
                        ] as [String: Any],
                    ] as [String: Any],
                ] as [String: Any],
                "memory": [
                    "type": "object",
                    "additionalProperties": false,
                    "required": ["update", "text"],
                    "properties": [
                        "update": ["type": "boolean"],
                        "text": ["type": "string"],
                    ] as [String: Any],
                ] as [String: Any],
            ] as [String: Any],
        ]
        return SchemaText.encode(schema)
    }()
}

/// O que o Lume devolve a cada rodada: a resposta, uma leitura (o resultado volta na rodada
/// seguinte) e as mudanças que ele propõe, que viram cartões e só valem com o Aprovar.
public struct ReceptionTurn: Sendable, Hashable, Decodable {
    public enum Read: Sendable, Hashable {
        case none
        /// A ficha inteira de um agente (contexto e memória), pelo nome.
        case agent(String)
    }

    public enum Action: Sendable, Hashable {
        case createAgent(AgentDraft)
        /// A ficha nova de um agente que existe, chamado pelo nome de agora.
        case editAgent(name: String, AgentDraft)
        case editManual(String)
    }

    public var reply: String
    public var read: Read
    public var actions: [Action]

    public init(reply: String, read: Read = .none, actions: [Action] = []) {
        self.reply = reply
        self.read = read
        self.actions = actions
    }

    private enum CodingKeys: String, CodingKey { case reply, read, actions }

    private struct FlatRead: Decodable {
        let kind: String
        let agent: String
    }

    /// Uma ação plana, sem `null`: os campos que a ação não usa vêm vazios.
    private struct FlatAction: Decodable {
        let kind: String
        let agent: String
        let planet: String
        let role: String
        let context: String
        let skills: [Skill]
        let model: String
        let manual: String
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        reply = try container.decode(String.self, forKey: .reply)
        let flatRead = try container.decode(FlatRead.self, forKey: .read)
        switch flatRead.kind {
        case "none": read = .none
        case "agent": read = .agent(flatRead.agent)
        default:
            throw DecodingError.dataCorruptedError(forKey: .read, in: container, debugDescription: "leitura desconhecida: \(flatRead.kind)")
        }
        actions = try container.decode([FlatAction].self, forKey: .actions).map { flat in
            var model: ModelRef?
            if !flat.model.isEmpty {
                guard let known = ModelCatalog.model(alias: flat.model) else {
                    throw DecodingError.dataCorruptedError(forKey: .actions, in: container, debugDescription: "modelo desconhecido: \(flat.model)")
                }
                model = known
            }
            let draft = AgentDraft(planet: flat.planet, role: flat.role, context: flat.context, skills: Set(flat.skills), model: model)
            switch flat.kind {
            case "createAgent": return .createAgent(draft)
            case "editAgent": return .editAgent(name: flat.agent, draft)
            case "editManual": return .editManual(flat.manual)
            default:
                throw DecodingError.dataCorruptedError(forKey: .actions, in: container, debugDescription: "ação desconhecida: \(flat.kind)")
            }
        }
    }

    public static let jsonSchema: String = {
        let aliases = ModelCatalog.entries.compactMap { ModelCatalog.alias(of: $0.model.model) }
        let schema: [String: Any] = [
            "type": "object",
            "additionalProperties": false,
            "required": ["reply", "read", "actions"],
            "properties": [
                "reply": ["type": "string"],
                "read": [
                    "type": "object",
                    "additionalProperties": false,
                    "required": ["kind", "agent"],
                    "properties": [
                        "kind": ["enum": ["none", "agent"]],
                        "agent": ["type": "string"],
                    ] as [String: Any],
                ] as [String: Any],
                "actions": [
                    "type": "array",
                    "items": [
                        "type": "object",
                        "additionalProperties": false,
                        "required": ["kind", "agent", "planet", "role", "context", "skills", "model", "manual"],
                        "properties": [
                            "kind": ["enum": ["createAgent", "editAgent", "editManual"]],
                            "agent": ["type": "string"],
                            "planet": ["type": "string"],
                            "role": ["type": "string"],
                            "context": ["type": "string"],
                            "skills": ["type": "array", "items": ["enum": Skill.allCases.map(\.rawValue)]],
                            "model": ["enum": [""] + aliases],
                            "manual": ["type": "string"],
                        ] as [String: Any],
                    ] as [String: Any],
                ] as [String: Any],
            ] as [String: Any],
        ]
        return SchemaText.encode(schema)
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
