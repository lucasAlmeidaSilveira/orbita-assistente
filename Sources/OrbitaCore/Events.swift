import Foundation

public enum PayloadKind: String, Codable, Sendable, CaseIterable {
    case message, task, alert, metric, summary, codePrompt, tick
    /// Ação de efeito de um planeta com ferramentas (criar arquivo, rodar comando): o Órbita a
    /// executa. Não viaja por trajetória e não é gatilho de ninguém.
    case action
}

/// O que viaja entre fontes, agentes e saídas.
public struct OrbitEvent: Sendable, Identifiable, Hashable {
    public let id: UUID
    /// Sempre igual ao case de `payload`.
    public let kind: PayloadKind
    public let emitter: EmitterID
    public let payload: EventPayload
    /// Nasce na mensagem; segue para decisão, tarefa e prompt.
    public let correlationID: UUID
    public let createdAt: Date

    public init(
        id: UUID = UUID(),
        emitter: EmitterID,
        payload: EventPayload,
        correlationID: UUID = UUID(),
        createdAt: Date = Date()
    ) {
        self.id = id
        self.kind = payload.kind
        self.emitter = emitter
        self.payload = payload
        self.correlationID = correlationID
        self.createdAt = createdAt
    }
}

extension OrbitEvent: Codable {
    private enum CodingKeys: String, CodingKey { case id, kind, emitter, payload, correlationID, createdAt }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let kind = try container.decode(PayloadKind.self, forKey: .kind)
        let payload = try container.decode(EventPayload.self, forKey: .payload)
        guard payload.kind == kind else {
            throw DecodingError.dataCorruptedError(
                forKey: .kind, in: container,
                debugDescription: "kind (\(kind.rawValue)) difere do payload (\(payload.kind.rawValue))"
            )
        }
        self.id = try container.decode(UUID.self, forKey: .id)
        self.kind = kind
        self.emitter = try container.decode(EmitterID.self, forKey: .emitter)
        self.payload = payload
        self.correlationID = try container.decode(UUID.self, forKey: .correlationID)
        self.createdAt = try container.decode(Date.self, forKey: .createdAt)
    }
}

/// Em JSON: `{"kind":"task","task":{...}}`, o mesmo formato das saídas dos agentes.
public enum EventPayload: Sendable, Hashable {
    case message(IncomingMessage)
    case task(TaskDraft)
    case alert(AlertPayload)
    case metric(MetricSample)
    case summary(SummaryPayload)
    case codePrompt(CodePromptPayload)
    case tick(ScheduledTick)
    case action(AgentAction)

    public var kind: PayloadKind {
        switch self {
        case .message: .message
        case .task: .task
        case .alert: .alert
        case .metric: .metric
        case .summary: .summary
        case .codePrompt: .codePrompt
        case .tick: .tick
        case .action: .action
        }
    }
}

extension EventPayload: Codable {
    private enum CodingKeys: String, CodingKey { case kind, message, task, alert, metric, summary, codePrompt, tick, action }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        switch try container.decode(PayloadKind.self, forKey: .kind) {
        case .message: self = .message(try container.decode(IncomingMessage.self, forKey: .message))
        case .task: self = .task(try container.decode(TaskDraft.self, forKey: .task))
        case .alert: self = .alert(try container.decode(AlertPayload.self, forKey: .alert))
        case .metric: self = .metric(try container.decode(MetricSample.self, forKey: .metric))
        case .summary: self = .summary(try container.decode(SummaryPayload.self, forKey: .summary))
        case .codePrompt: self = .codePrompt(try container.decode(CodePromptPayload.self, forKey: .codePrompt))
        case .tick: self = .tick(try container.decode(ScheduledTick.self, forKey: .tick))
        case .action: self = .action(try container.decode(AgentAction.self, forKey: .action))
        }
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(kind, forKey: .kind)
        switch self {
        case .message(let value): try container.encode(value, forKey: .message)
        case .task(let value): try container.encode(value, forKey: .task)
        case .alert(let value): try container.encode(value, forKey: .alert)
        case .metric(let value): try container.encode(value, forKey: .metric)
        case .summary(let value): try container.encode(value, forKey: .summary)
        case .codePrompt(let value): try container.encode(value, forKey: .codePrompt)
        case .tick(let value): try container.encode(value, forKey: .tick)
        case .action(let value): try container.encode(value, forKey: .action)
        }
    }
}

public struct IncomingMessage: Codable, Sendable, Hashable {
    /// Id da mensagem no WhatsApp.
    public let id: String
    public let chat: ContactID
    public let chatName: String
    public let isGroup: Bool
    public let sender: ContactID
    public let senderName: String
    /// Texto ou transcrição do áudio.
    public let text: String
    public let mentionsMe: Bool
    public let quoted: QuotedMessage?
    public let attachments: [AttachmentInfo]
    public let sentAt: Date

    public init(
        id: String, chat: ContactID, chatName: String, isGroup: Bool,
        sender: ContactID, senderName: String, text: String, mentionsMe: Bool = false,
        quoted: QuotedMessage? = nil, attachments: [AttachmentInfo] = [], sentAt: Date
    ) {
        self.id = id
        self.chat = chat
        self.chatName = chatName
        self.isGroup = isGroup
        self.sender = sender
        self.senderName = senderName
        self.text = text
        self.mentionsMe = mentionsMe
        self.quoted = quoted
        self.attachments = attachments
        self.sentAt = sentAt
    }
}

public struct QuotedMessage: Codable, Sendable, Hashable {
    public let id: String
    public let senderName: String
    public let text: String

    public init(id: String, senderName: String, text: String) {
        self.id = id
        self.senderName = senderName
        self.text = text
    }
}

public struct AttachmentInfo: Codable, Sendable, Hashable {
    public let type: String
    public let mimeType: String?
    public let fileName: String?
    public let size: Int?

    public init(type: String, mimeType: String? = nil, fileName: String? = nil, size: Int? = nil) {
        self.type = type
        self.mimeType = mimeType
        self.fileName = fileName
        self.size = size
    }
}

public enum Urgency: String, Codable, Sendable { case urgent, attention }

public struct TaskDraft: Codable, Sendable, Hashable {
    public var title: String
    /// O que o próximo agente precisa saber e o título não diz: o que aconteceu, quem pediu, o
    /// essencial da conversa. Vai de um agente ao outro com a tarefa; até `detailsLimit` caracteres.
    public var details: String?
    /// Nome do projeto sugerido.
    public var projectHint: String?
    public var due: Date?
    public var needsCode: Bool
    public var urgency: Urgency?
    public var sourceMessageIDs: [String]
    /// Tarefas existentes que este rascunho altera. Vazio: tarefa nova. Um id: atualiza essa tarefa
    /// (mover de projeto, renomear). Dois ou mais: mescla na primeira e as outras saem.
    /// Preenchido, o runtime sempre pede confirmação antes de aplicar.
    public var replaces: [UUID]

    public init(
        title: String, details: String? = nil, projectHint: String? = nil, due: Date? = nil,
        needsCode: Bool = false, urgency: Urgency? = nil, sourceMessageIDs: [String] = [],
        replaces: [UUID] = []
    ) {
        self.title = title
        self.details = details
        self.projectHint = projectHint
        self.due = due
        self.needsCode = needsCode
        self.urgency = urgency
        self.sourceMessageIDs = sourceMessageIDs
        self.replaces = replaces
    }

    private enum CodingKeys: String, CodingKey { case title, details, projectHint, due, needsCode, urgency, sourceMessageIDs, replaces }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        title = try container.decode(String.self, forKey: .title)
        // Eventos gravados antes de o campo existir não o têm.
        details = try container.decodeIfPresent(String.self, forKey: .details)
        projectHint = try container.decodeIfPresent(String.self, forKey: .projectHint)
        due = try container.decodeIfPresent(Date.self, forKey: .due)
        needsCode = try container.decode(Bool.self, forKey: .needsCode)
        urgency = try container.decodeIfPresent(Urgency.self, forKey: .urgency)
        sourceMessageIDs = try container.decode([String].self, forKey: .sourceMessageIDs)
        // Eventos gravados antes de o campo existir não o têm.
        replaces = try container.decodeIfPresent([UUID].self, forKey: .replaces) ?? []
    }

    /// Quanto dos detalhes passa de um agente ao outro.
    public static let detailsLimit = 400

    /// O rascunho como segue para o próximo agente: os detalhes numa linha, sem espaço nas pontas
    /// e cortados em `detailsLimit`; sem detalhes próprios, ficam os da tarefa que o agente recebeu
    /// (o Kepler devolve `null` e os do Proxima seguem até o Galileo). Mover ou mesclar tarefas que
    /// já existem (`replaces`) não herda: os detalhes recebidos são de outra tarefa.
    public func handedOn(from received: TaskDraft?) -> TaskDraft {
        var next = self
        next.details = Self.clean(details) ?? (replaces.isEmpty ? Self.clean(received?.details) : nil)
        return next
    }

    static func clean(_ text: String?) -> String? {
        guard let text else { return nil }
        let flat = text.split(whereSeparator: \.isNewline).joined(separator: " ").trimmingCharacters(in: .whitespaces)
        guard !flat.isEmpty else { return nil }
        return flat.count > detailsLimit ? String(flat.prefix(detailsLimit)) + "…" : flat
    }
}

public struct AlertPayload: Codable, Sendable, Hashable {
    public var title: String
    public var body: String
    public var level: Urgency
    public var relatedMessageID: String?

    public init(title: String, body: String, level: Urgency, relatedMessageID: String? = nil) {
        self.title = title
        self.body = body
        self.level = level
        self.relatedMessageID = relatedMessageID
    }
}

public struct MetricSample: Codable, Sendable, Hashable {
    public var name: String
    public var value: Double
    public var unit: String
    public var at: Date

    public init(name: String, value: Double, unit: String, at: Date) {
        self.name = name
        self.value = value
        self.unit = unit
        self.at = at
    }
}

public struct SummaryPayload: Codable, Sendable, Hashable {
    public var title: String
    public var bullets: [String]
    public var periodStart: Date
    public var periodEnd: Date

    public init(title: String, bullets: [String], periodStart: Date, periodEnd: Date) {
        self.title = title
        self.bullets = bullets
        self.periodStart = periodStart
        self.periodEnd = periodEnd
    }
}

public struct CodePromptPayload: Codable, Sendable, Hashable {
    public var taskID: UUID
    public var prompt: CodePrompt

    public init(taskID: UUID, prompt: CodePrompt) {
        self.taskID = taskID
        self.prompt = prompt
    }
}

public struct ScheduledTick: Codable, Sendable, Hashable {
    public let firedAt: Date
    public let label: String
    /// O que você escreveu no chat do agente (ou o Lume, com o seu clique). Texto do usuário: vai ao
    /// prompt como instrução, fora dos dados não confiáveis. `nil` (fora do JSON) nos tiques da agenda.
    public let request: String?

    public init(firedAt: Date, label: String, request: String? = nil) {
        self.firedAt = firedAt
        self.label = label
        self.request = request
    }
}

/// Uma ação de efeito proposta por um planeta com ferramentas (`CONTRACTS.md`, seção 4). Quem a
/// executa é o Órbita, depois do `PermissionGuard` e do `AutonomyGate`, e só dentro de uma pasta
/// com escrita do manifesto. Campo que a ação não usa vai vazio, como o modelo o devolve.
public struct AgentAction: Codable, Sendable, Hashable {
    public enum Kind: String, Codable, Sendable, CaseIterable { case writeFile, runCommand }

    public var kind: Kind
    /// Uma das pastas com escrita do manifesto, escrita como está nele.
    public var folder: String
    /// `writeFile`: o caminho do arquivo, relativo à pasta. `runCommand`: vazio.
    public var path: String
    /// `writeFile`: o conteúdo inteiro do arquivo. `runCommand`: vazio.
    public var content: String
    /// `runCommand`: o comando, rodado pelo `zsh` dentro da pasta. `writeFile`: vazio.
    public var command: String

    public init(kind: Kind, folder: String, path: String = "", content: String = "", command: String = "") {
        self.kind = kind
        self.folder = folder
        self.path = path
        self.content = content
        self.command = command
    }

    /// A permissão que a ação exige do manifesto.
    public var requiredPermission: Permission {
        switch kind {
        case .writeFile: .writeFiles
        case .runCommand: .runCommands
        }
    }
}

/// Aresta do grafo: uma assinatura com condição.
public struct Trajectory: Codable, Sendable, Identifiable, Hashable {
    public let id: UUID
    public let from: EmitterID
    public let to: AgentID
    public var carries: Set<PayloadKind>
    /// Avaliada pelo agente de destino como regra extra.
    public var condition: Rule?
    public var delivery: Delivery
    public var isPaused: Bool

    public init(
        id: UUID = UUID(), from: EmitterID, to: AgentID, carries: Set<PayloadKind>,
        condition: Rule? = nil, delivery: Delivery = .immediate, isPaused: Bool = false
    ) {
        self.id = id
        self.from = from
        self.to = to
        self.carries = carries
        self.condition = condition
        self.delivery = delivery
        self.isPaused = isPaused
    }

    /// Determinístico, sem LLM: emissor bate, tipo está em `carries`, não pausada.
    public func accepts(_ event: OrbitEvent) -> Bool {
        !isPaused && from == event.emitter && carries.contains(event.kind)
    }
}

/// Em JSON: `"immediate"` ou `{"batchedSeconds":300}`.
public enum Delivery: Sendable, Hashable {
    case immediate
    case batched(everySeconds: Int)
}

extension Delivery: Codable {
    private enum CodingKeys: String, CodingKey { case batchedSeconds }

    public init(from decoder: any Decoder) throws {
        if let text = try? decoder.singleValueContainer().decode(String.self) {
            guard text == "immediate" else {
                throw DecodingError.dataCorrupted(.init(
                    codingPath: decoder.codingPath,
                    debugDescription: "Entrega inválida: \(text)"
                ))
            }
            self = .immediate
            return
        }
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self = .batched(everySeconds: try container.decode(Int.self, forKey: .batchedSeconds))
    }

    public func encode(to encoder: any Encoder) throws {
        switch self {
        case .immediate:
            var container = encoder.singleValueContainer()
            try container.encode("immediate")
        case .batched(let seconds):
            var container = encoder.container(keyedBy: CodingKeys.self)
            try container.encode(seconds, forKey: .batchedSeconds)
        }
    }
}
