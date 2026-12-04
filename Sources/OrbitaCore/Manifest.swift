import Foundation

/// Todo agente é um manifesto declarativo: criar um agente é gerar um manifesto válido.
public struct AgentManifest: Codable, Sendable, Identifiable, Hashable {
    public let id: AgentID
    /// Nome exibido: "Proxima".
    public var planet: String
    /// Frase curta com o sentido do nome.
    public var planetMeaning: String
    /// Página que confirmou o nome (quando o Lume pesquisou).
    public var planetSource: URL?
    /// Função exibida: "Escuta WhatsApp".
    public var role: String
    /// Uma frase: o que o agente faz.
    public var summary: String
    public var orbit: Orbit
    public var trigger: Trigger
    public var sources: [SourceRef]
    public var filters: [Filter]
    public var rules: [Rule]
    public var sensitivity: Sensitivity
    public var model: ModelRef
    public var autonomy: Autonomy
    public var permissions: Set<Permission>
    public var outputs: Set<PayloadKind>
    public var widget: WidgetSpec?
    public var isEnabled: Bool
    /// Veio da carga inicial: só então o agente usa o prompt nativo (`Prompts/<id>.md`).
    /// O Lume e a interface não mudam este campo. Ausente no JSON vale `false`.
    public var isNative: Bool
    /// Instruções escritas pelo usuário (fase 9): entram no SYSTEM no lugar do prompt do agente
    /// (o nativo ou o genérico). `nil` = o original; fora do JSON quando `nil`.
    public var instructions: String?
    /// Planeta com ferramentas: as pastas, os sites e o tempo de cada execução, que roda pelo
    /// Claude Code. `nil` = o planeta de sempre, uma decisão por evento sem ferramentas. Fora do
    /// JSON quando `nil`. Só o usuário liga, no editor: o Lume não cria nem muda.
    public var tools: AgentTools?
    /// Incrementa a cada alteração salva.
    public var version: Int
    public var createdAt: Date
    public var updatedAt: Date

    public init(
        id: AgentID,
        planet: String,
        planetMeaning: String,
        planetSource: URL? = nil,
        role: String,
        summary: String,
        orbit: Orbit,
        trigger: Trigger,
        sources: [SourceRef] = [],
        filters: [Filter] = [],
        rules: [Rule] = [],
        sensitivity: Sensitivity = .balanced,
        model: ModelRef,
        autonomy: Autonomy = .observe,
        permissions: Set<Permission> = [],
        outputs: Set<PayloadKind> = [],
        widget: WidgetSpec? = nil,
        isEnabled: Bool = false,
        isNative: Bool = false,
        instructions: String? = nil,
        tools: AgentTools? = nil,
        version: Int = 1,
        createdAt: Date,
        updatedAt: Date
    ) {
        self.id = id
        self.planet = planet
        self.planetMeaning = planetMeaning
        self.planetSource = planetSource
        self.role = role
        self.summary = summary
        self.orbit = orbit
        self.trigger = trigger
        self.sources = sources
        self.filters = filters
        self.rules = rules
        self.sensitivity = sensitivity
        self.model = model
        self.autonomy = autonomy
        self.permissions = permissions
        self.outputs = outputs
        self.widget = widget
        self.isEnabled = isEnabled
        self.isNative = isNative
        self.instructions = instructions
        self.tools = tools
        self.version = version
        self.createdAt = createdAt
        self.updatedAt = updatedAt
    }
}

extension AgentManifest {
    /// Lido à mão só para aceitar o JSON gravado antes de `isNative`, `instructions` e `tools` existirem.
    /// O `budget` do JSON gravado antes de os limites saírem é ignorado.
    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(AgentID.self, forKey: .id)
        planet = try container.decode(String.self, forKey: .planet)
        planetMeaning = try container.decode(String.self, forKey: .planetMeaning)
        planetSource = try container.decodeIfPresent(URL.self, forKey: .planetSource)
        role = try container.decode(String.self, forKey: .role)
        summary = try container.decode(String.self, forKey: .summary)
        orbit = try container.decode(Orbit.self, forKey: .orbit)
        trigger = try container.decode(Trigger.self, forKey: .trigger)
        sources = try container.decode([SourceRef].self, forKey: .sources)
        filters = try container.decode([Filter].self, forKey: .filters)
        rules = try container.decode([Rule].self, forKey: .rules)
        sensitivity = try container.decode(Sensitivity.self, forKey: .sensitivity)
        model = try container.decode(ModelRef.self, forKey: .model)
        autonomy = try container.decode(Autonomy.self, forKey: .autonomy)
        permissions = try container.decode(Set<Permission>.self, forKey: .permissions)
        outputs = try container.decode(Set<PayloadKind>.self, forKey: .outputs)
        widget = try container.decodeIfPresent(WidgetSpec.self, forKey: .widget)
        isEnabled = try container.decode(Bool.self, forKey: .isEnabled)
        isNative = try container.decodeIfPresent(Bool.self, forKey: .isNative) ?? false
        instructions = try container.decodeIfPresent(String.self, forKey: .instructions)
        tools = try container.decodeIfPresent(AgentTools.self, forKey: .tools)
        version = try container.decode(Int.self, forKey: .version)
        createdAt = try container.decode(Date.self, forKey: .createdAt)
        updatedAt = try container.decode(Date.self, forKey: .updatedAt)
    }
}

public enum Orbit: String, Codable, Sendable, CaseIterable {
    case comunicacao, projetos, maquina
}

/// Em JSON: `{"event":"message"}`, `{"schedule":"0 18 * * 5"}`, `{"continuousSeconds":60}` ou `{"manual":true}`.
public enum Trigger: Sendable, Hashable {
    /// Reage a eventos desse tipo que cheguem por trajetória.
    case event(PayloadKind)
    /// Cron de 5 campos, fuso do Mac.
    case schedule(cron: String)
    /// Ex.: 60 para métricas.
    case continuous(everySeconds: Int)
    case manual
}

extension Trigger: Codable {
    private enum CodingKeys: String, CodingKey { case event, schedule, continuousSeconds, manual, kind, cron, seconds }
    private enum FlatKind: String, Decodable { case event, schedule, continuous, manual }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        // Forma plana da saída estruturada do Lume: {"kind", "event", "cron", "seconds"}.
        if let flat = try container.decodeIfPresent(FlatKind.self, forKey: .kind) {
            switch flat {
            case .event: self = .event(try container.decode(PayloadKind.self, forKey: .event))
            case .schedule: self = .schedule(cron: try container.decode(String.self, forKey: .cron))
            case .continuous: self = .continuous(everySeconds: try container.decode(Int.self, forKey: .seconds))
            case .manual: self = .manual
            }
            return
        }
        if let kind = try container.decodeIfPresent(PayloadKind.self, forKey: .event) {
            self = .event(kind)
        } else if let cron = try container.decodeIfPresent(String.self, forKey: .schedule) {
            self = .schedule(cron: cron)
        } else if let seconds = try container.decodeIfPresent(Int.self, forKey: .continuousSeconds) {
            self = .continuous(everySeconds: seconds)
        } else if try container.decodeIfPresent(Bool.self, forKey: .manual) == true {
            self = .manual
        } else {
            throw DecodingError.dataCorrupted(.init(
                codingPath: decoder.codingPath,
                debugDescription: "Gatilho precisa de event, schedule, continuousSeconds ou manual"
            ))
        }
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case .event(let kind): try container.encode(kind, forKey: .event)
        case .schedule(let cron): try container.encode(cron, forKey: .schedule)
        case .continuous(let seconds): try container.encode(seconds, forKey: .continuousSeconds)
        case .manual: try container.encode(true, forKey: .manual)
        }
    }
}

public enum Autonomy: String, Codable, Sendable, CaseIterable { case observe, suggest, act }
public enum Sensitivity: String, Codable, Sendable, CaseIterable { case conservative, balanced, attentive }

public struct SourceRef: Codable, Sendable, Hashable {
    public var source: SourceID
    public init(source: SourceID) { self.source = source }
}

/// Em JSON: `{"type":"chat","contact":"..."}`, `{"type":"groupSenders","contact":"...","senders":[...]}`,
/// `{"type":"never","contact":"..."}` ou `{"type":"keyword","keyword":"..."}`.
public enum Filter: Sendable, Hashable {
    /// Conversa direta ou grupo escutado.
    case chat(ContactID)
    /// Em grupo, só estas pessoas.
    case groupSenders(group: ContactID, senders: [ContactID])
    /// "Nunca ler": vence qualquer outro filtro.
    case never(ContactID)
    /// Sinal extra, não substitui chat.
    case keyword(String)
}

extension Filter: Codable {
    private enum CodingKeys: String, CodingKey { case type, contact, senders, keyword }
    private enum Kind: String, Codable { case chat, groupSenders, never, keyword }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        switch try container.decode(Kind.self, forKey: .type) {
        case .chat:
            self = .chat(try container.decode(ContactID.self, forKey: .contact))
        case .groupSenders:
            self = .groupSenders(
                group: try container.decode(ContactID.self, forKey: .contact),
                senders: try container.decode([ContactID].self, forKey: .senders)
            )
        case .never:
            self = .never(try container.decode(ContactID.self, forKey: .contact))
        case .keyword:
            self = .keyword(try container.decode(String.self, forKey: .keyword))
        }
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case .chat(let contact):
            try container.encode(Kind.chat, forKey: .type)
            try container.encode(contact, forKey: .contact)
        case .groupSenders(let group, let senders):
            try container.encode(Kind.groupSenders, forKey: .type)
            try container.encode(group, forKey: .contact)
            try container.encode(senders, forKey: .senders)
        case .never(let contact):
            try container.encode(Kind.never, forKey: .type)
            try container.encode(contact, forKey: .contact)
        case .keyword(let keyword):
            try container.encode(Kind.keyword, forKey: .type)
            try container.encode(keyword, forKey: .keyword)
        }
    }
}

public struct Rule: Codable, Sendable, Identifiable, Hashable {
    public let id: UUID
    public var kind: Kind
    /// Linguagem natural, exibida e editável.
    public var text: String
    public var origin: Origin
    public var isEnabled: Bool

    public init(id: UUID = UUID(), kind: Kind, text: String, origin: Origin = .user, isEnabled: Bool = true) {
        self.id = id
        self.kind = kind
        self.text = text
        self.origin = origin
        self.isEnabled = isEnabled
    }

    public enum Kind: String, Codable, Sendable { case create, ignore, condition }

    /// Em JSON: `"user"`, `"lume"` ou `{"correction":"<uuid da decisão>"}`.
    public enum Origin: Sendable, Hashable {
        case user, lume, correction(Decision.ID)
    }
}

extension Rule.Origin: Codable {
    private enum CodingKeys: String, CodingKey { case correction }

    public init(from decoder: any Decoder) throws {
        if let text = try? decoder.singleValueContainer().decode(String.self) {
            switch text {
            case "user": self = .user
            case "lume": self = .lume
            default:
                throw DecodingError.dataCorrupted(.init(
                    codingPath: decoder.codingPath,
                    debugDescription: "Origem de regra inválida: \(text)"
                ))
            }
            return
        }
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self = .correction(try container.decode(UUID.self, forKey: .correction))
    }

    public func encode(to encoder: any Encoder) throws {
        switch self {
        case .user:
            var container = encoder.singleValueContainer()
            try container.encode("user")
        case .lume:
            var container = encoder.singleValueContainer()
            try container.encode("lume")
        case .correction(let decision):
            var container = encoder.container(keyedBy: CodingKeys.self)
            try container.encode(decision, forKey: .correction)
        }
    }
}

public struct ModelRef: Codable, Sendable, Hashable {
    public var provider: ProviderID
    /// Id do modelo no provedor, configurável na tela Modelos.
    public var model: String
    /// Quanto o modelo raciocina antes de responder. `nil` = o padrão do tipo de chamada
    /// (`CONTRACTS.md`, seção 2): baixo para decidir, médio para escrever prompt.
    public var effort: Effort?

    public init(provider: ProviderID, model: String, effort: Effort? = nil) {
        self.provider = provider
        self.model = model
        self.effort = effort
    }

    /// O mesmo modelo, sem olhar o esforço: é o que o catálogo e a tela Modelos comparam.
    public func isSameModel(as other: ModelRef) -> Bool {
        provider == other.provider && model == other.model
    }
}

/// Esforço de raciocínio de uma chamada. O que o modelo pensa é cobrado como saída: quanto menor,
/// mais barata e mais rápida a resposta.
public enum Effort: String, Codable, Sendable, CaseIterable {
    case low, medium, high
}

extension AgentManifest {
    /// O esforço das decisões quando ninguém escolheu um: decidir sobre um evento é classificar
    /// (baixo); escrever um prompt de código pede mais (médio).
    public var defaultEffort: Effort {
        outputs.contains(.codePrompt) ? .medium : .low
    }

    /// O esforço que vale: o escolhido em Modelos ou o padrão.
    public var effectiveEffort: Effort {
        model.effort ?? defaultEffort
    }

    /// Quem organiza tarefas (o Kepler): é disparado por tarefa e devolve tarefa. Só ele tira uma
    /// tarefa do projeto, vê as tarefas abertas com id e apaga duplicata. O que o runtime trata de
    /// um jeito especial sai da forma do manifesto, não do id (fase 9).
    public var organizesTasks: Bool {
        trigger == .event(.task) && outputs.contains(.task)
    }

    /// Quem escreve prompts de código (o Galileo): tem `codePrompt` nas saídas. Só é disparado
    /// por tarefa com `needsCode`, e o prompt é conferido em código.
    public var writesCodePrompts: Bool {
        outputs.contains(.codePrompt)
    }
}

public enum ProviderID: String, Codable, Sendable, CaseIterable { case anthropic, openai, local, agentSDK }

public enum Permission: String, Codable, Sendable, CaseIterable {
    case readMessages, readSystemMetrics, readRepository
    case createTasks, createNotes, notify, createCodePrompt
    /// Exclusivo do Lume.
    case editSystem
    /// Planeta com ferramentas: pesquisar na web (e abrir os sites liberados).
    case useWeb
    /// Planeta com ferramentas: ler arquivos nas pastas liberadas.
    case readFiles
    /// Planeta com ferramentas: criar e editar arquivos nas pastas com escrita.
    case writeFiles
    /// Planeta com ferramentas: rodar comandos nas pastas com escrita.
    case runCommands

    /// As permissões das ferramentas: só valem com `AgentManifest.tools`, e só o usuário as liga.
    public static let tools: Set<Permission> = [.useWeb, .readFiles, .writeFiles, .runCommands]
}

/// As ferramentas de um planeta (`AgentManifest.tools`). O que cada uma pode fazer é conferido em
/// código, na montagem do `claude` e no `PermissionGuard`, nunca só no prompt.
public struct AgentTools: Codable, Sendable, Hashable {
    /// Pastas que o planeta lê. As com `canWrite` são as únicas onde ele cria arquivos e roda comandos.
    public var folders: [FolderGrant]
    /// Sites que ele pode abrir e que os comandos alcançam (só o domínio: `exemplo.com`, `*.exemplo.com`).
    /// Vazio: só a busca na web, e comandos sem rede.
    public var sites: [String]
    /// Quanto uma execução pode durar, em minutos. Passou, o processo é encerrado e a decisão falha.
    public var maxMinutes: Int

    public init(folders: [FolderGrant] = [], sites: [String] = [], maxMinutes: Int = AgentTools.defaultMinutes) {
        self.folders = folders
        self.sites = sites
        self.maxMinutes = maxMinutes
    }

    public static let defaultMinutes = 10
    public static let minutes = 1...30

    /// As pastas onde o planeta escreve e roda comandos.
    public var writableFolders: [FolderGrant] { folders.filter(\.canWrite) }
}

public struct FolderGrant: Codable, Sendable, Hashable {
    /// Caminho absoluto, sem `..` nem barra no fim.
    public var path: String
    public var canWrite: Bool

    public init(path: String, canWrite: Bool = false) {
        self.path = path
        self.canWrite = canWrite
    }

    /// O nome que a tela e o log mostram: a última parte do caminho.
    public var name: String { (path as NSString).lastPathComponent }
}

extension AgentManifest {
    /// Planeta com ferramentas: cada disparo é uma execução do Claude Code (`AgentTools`).
    public var usesTools: Bool { tools != nil }
}

extension PayloadKind {
    /// Permissão que o agente precisa ter para emitir uma saída deste tipo.
    /// `nil` significa que o tipo não exige permissão própria.
    public var requiredPermission: Permission? {
        switch self {
        case .task: .createTasks
        case .alert: .notify
        case .summary: .createNotes
        case .codePrompt: .createCodePrompt
        // A ação pede a permissão do seu tipo (`AgentAction.requiredPermission`).
        case .message, .metric, .tick, .action: nil
        }
    }
}
