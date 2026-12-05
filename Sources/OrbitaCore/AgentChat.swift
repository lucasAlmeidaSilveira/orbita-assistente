import Foundation

/// A conversa com um agente (o chat dele). Fica só na memória do Helper, uma por agente, e some
/// depois de 2 horas parada, ao limpar, ao pausar ou ao apagar o agente.
public struct AgentChatState: Codable, Sendable, Hashable {
    public let agent: AgentID
    public var messages: [AgentChatMessage]
    /// O agente está respondendo à última mensagem.
    public var isThinking: Bool

    public init(agent: AgentID, messages: [AgentChatMessage] = [], isThinking: Bool = false) {
        self.agent = agent
        self.messages = messages
        self.isThinking = isThinking
    }

    /// Quantas mensagens a conversa guarda; as mais antigas saem.
    public static let maxMessages = 40
    /// Quanto uma mensagem do usuário pode ter.
    public static let maxText = 4_000
}

public struct AgentChatMessage: Codable, Sendable, Hashable, Identifiable {
    public enum Role: String, Codable, Sendable {
        /// O que você escreveu.
        case user
        /// A resposta do agente.
        case agent
        /// O que o Órbita registra na conversa: o resultado de um cartão, uma falha.
        case system
    }

    public let id: UUID
    public let role: Role
    public let text: String
    public let createdAt: Date
    /// A mudança na inteligência que o agente propôs nesta resposta.
    public var card: AgentChatCard?
    /// A decisão que a resposta gravou no log, quando ela fez alguma coisa (saídas ou ferramentas).
    public var decision: UUID?
    /// A resposta falhou (modelo, orçamento, plano): `text` diz o motivo.
    public var isError: Bool

    public init(
        id: UUID = UUID(), role: Role, text: String, createdAt: Date,
        card: AgentChatCard? = nil, decision: UUID? = nil, isError: Bool = false
    ) {
        self.id = id
        self.role = role
        self.text = text
        self.createdAt = createdAt
        self.card = card
        self.decision = decision
        self.isError = isError
    }
}

/// A proposta de mudar a inteligência do agente, que só vale com o Confirmar. O texto é escrito
/// em código, nunca pelo modelo.
public struct AgentChatCard: Codable, Sendable, Hashable, Identifiable {
    public enum State: String, Codable, Sendable {
        case pending, confirmed, declined, failed
        /// O agente mudou depois da proposta, ou a conversa ganhou outra proposta.
        case expired
    }

    public let id: UUID
    /// "Editar Vega".
    public let title: String
    /// "Muda instruções e autonomia. Autonomia: Sugerir → Agir. Agindo, ele faz sem pedir você."
    public let detail: String
    /// Passa o agente para Agir.
    public let isDestructive: Bool
    public var state: State
    /// O motivo, quando falhou.
    public var note: String?

    public init(id: UUID = UUID(), title: String, detail: String, isDestructive: Bool, state: State = .pending, note: String? = nil) {
        self.id = id
        self.title = title
        self.detail = detail
        self.isDestructive = isDestructive
        self.state = state
        self.note = note
    }
}

/// A mudança na inteligência que o agente propõe a si mesmo: instruções, regras e autonomia.
/// Ferramentas, permissões, fontes, saídas, gatilho e modelo ficam de fora de propósito.
public struct AgentSelfEdit: Sendable, Hashable {
    /// `nil`: ficam as de agora.
    public var instructions: String?
    public var autonomy: Autonomy?
    /// `nil`: ficam as de agora. Senão, a lista nova das regras ativas.
    public var rules: [RuleDraft]?

    public struct RuleDraft: Codable, Sendable, Hashable {
        public var kind: Rule.Kind
        public var text: String

        public init(kind: Rule.Kind, text: String) {
            self.kind = kind
            self.text = text
        }
    }

    public init(instructions: String? = nil, autonomy: Autonomy? = nil, rules: [RuleDraft]? = nil) {
        self.instructions = instructions
        self.autonomy = autonomy
        self.rules = rules
    }

    public var isEmpty: Bool { instructions == nil && autonomy == nil && rules == nil }

    /// O manifesto com a mudança. Regra com o mesmo tipo e texto de uma ativa mantém o id e a
    /// origem; as desligadas continuam como estão; as novas são do usuário, que confirmou.
    public func applied(to manifest: AgentManifest) -> AgentManifest {
        var edited = manifest
        if let instructions { edited.instructions = instructions }
        if let autonomy { edited.autonomy = autonomy }
        if let rules {
            let active = manifest.rules.filter(\.isEnabled)
            var kept: [Rule] = []
            for draft in rules {
                let text = draft.text.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !text.isEmpty else { continue }
                if let same = active.first(where: { $0.kind == draft.kind && $0.text == text }), !kept.contains(where: { $0.id == same.id }) {
                    kept.append(same)
                } else {
                    kept.append(Rule(kind: draft.kind, text: text, origin: .user))
                }
            }
            edited.rules = kept + manifest.rules.filter { !$0.isEnabled }
        }
        return edited
    }
}

/// Uma resposta do agente no chat: a saída de sempre (veredito, saídas, passos), o texto para
/// você e, se você pediu, a mudança proposta na inteligência dele.
public struct AgentChatTurn: Sendable, Hashable {
    public var reply: String
    public var output: AgentOutput
    public var edit: AgentSelfEdit?

    public init(reply: String, output: AgentOutput, edit: AgentSelfEdit? = nil) {
        self.reply = reply
        self.output = output
        self.edit = edit
    }
}

extension AgentChatTurn: Decodable {
    private enum CodingKeys: String, CodingKey { case reply, edit }

    /// Na chamada ao modelo a mudança vai plana, sem `null`: `change` diz se há proposta, texto
    /// vazio mantém as instruções, autonomia vazia mantém a de agora e `replaceRules` diz se a lista
    /// de regras troca.
    private struct FlatEdit: Decodable {
        let change: Bool
        let instructions: String
        let autonomy: String
        let replaceRules: Bool
        let rules: [AgentSelfEdit.RuleDraft]
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        reply = try container.decode(String.self, forKey: .reply)
        output = try AgentOutput(from: decoder)
        let flat = try container.decode(FlatEdit.self, forKey: .edit)
        guard flat.change else {
            edit = nil
            return
        }
        let instructions = flat.instructions.trimmingCharacters(in: .whitespacesAndNewlines)
        var proposal = AgentSelfEdit(instructions: instructions.isEmpty ? nil : instructions)
        if !flat.autonomy.isEmpty {
            guard let autonomy = Autonomy(rawValue: flat.autonomy) else {
                throw DecodingError.dataCorruptedError(forKey: .edit, in: container, debugDescription: "autonomia desconhecida: \(flat.autonomy)")
            }
            proposal.autonomy = autonomy
        }
        if flat.replaceRules { proposal.rules = flat.rules }
        edit = proposal.isEmpty ? nil : proposal
    }

    /// O schema da saída de sempre (com ou sem as ações do planeta com ferramentas), mais `reply` e
    /// `edit`. Montado a partir dele, para os dois não se separarem.
    public static func jsonSchema(tools: Bool) -> String {
        let base = tools ? AgentOutput.toolsJSONSchema : AgentOutput.jsonSchema
        guard var root = (try? JSONSerialization.jsonObject(with: Data(base.utf8))) as? [String: Any],
              var properties = root["properties"] as? [String: Any],
              var required = root["required"] as? [String]
        else { return base }
        properties["reply"] = ["type": "string"]
        properties["edit"] = [
            "type": "object",
            "additionalProperties": false,
            "required": ["change", "instructions", "autonomy", "replaceRules", "rules"],
            "properties": [
                "change": ["type": "boolean"],
                "instructions": ["type": "string"],
                "autonomy": ["enum": [""] + Autonomy.allCases.map(\.rawValue)],
                "replaceRules": ["type": "boolean"],
                "rules": [
                    "type": "array",
                    "items": [
                        "type": "object",
                        "additionalProperties": false,
                        "required": ["kind", "text"],
                        "properties": [
                            "kind": ["enum": ["create", "ignore", "condition"]],
                            "text": ["type": "string"],
                        ] as [String: Any],
                    ] as [String: Any],
                ] as [String: Any],
            ] as [String: Any],
        ] as [String: Any]
        required = ["reply"] + required + ["edit"]
        root["properties"] = properties
        root["required"] = required
        guard let data = try? JSONSerialization.data(withJSONObject: root, options: [.sortedKeys]),
              let text = String(data: data, encoding: .utf8) else { return base }
        return text
    }
}
