import Foundation

/// O que um agente pode fazer além de conversar. Conversar não é caso: todo agente conversa.
/// Cada habilidade é conferida em código no Helper, nunca só no prompt (`docs/ARCHITECTURE.md`).
public enum Skill: String, Codable, Sendable, CaseIterable, Comparable {
    /// Priorizar, atribuir, concluir e descartar demandas.
    case coordinate
    /// Receber as mensagens das conversas do WhatsApp que escuta.
    case readWhatsApp
    /// Pesquisar e ler páginas.
    case web
    /// Ler os repositórios dele e os logs do GitHub Actions deles; alterar só com proposta aprovada.
    case code
    /// Conferir o trabalho de código de um colega com o que foi pedido, antes de ele chegar ao usuário.
    case review
    /// Consultar os bancos de dados da ficha, só para ler.
    case database
    /// Chamar as rotas de API marcadas na ficha, com a chave guardada no Órbita.
    case api
    /// Usar as ferramentas dos conectores (servidores MCP) marcados na ficha, com o login guardado no Órbita.
    case connectors
    /// Ler o contexto e a memória dos outros agentes e propor mudanças.
    case prompts

    public static func < (left: Skill, right: Skill) -> Bool {
        allCases.firstIndex(of: left)! < allCases.firstIndex(of: right)!
    }

    /// O nome na interface e no prompt.
    public var label: String {
        switch self {
        case .coordinate: "Coordenar"
        case .readWhatsApp: "Ler WhatsApp"
        case .web: "Web"
        case .code: "Código"
        case .review: "Revisar"
        case .database: "Banco de dados"
        case .api: "Rotas de API"
        case .connectors: "Conectores"
        case .prompts: "Prompts"
        }
    }

    /// O que a habilidade dá, em uma frase, para o Lume e para a ficha.
    public var note: String {
        switch self {
        case .coordinate: "prioriza, atribui e conclui demandas"
        case .readWhatsApp: "recebe as mensagens das conversas do WhatsApp que escuta"
        case .web: "pesquisa e lê páginas na web"
        case .code: "lê os repositórios dele e os logs do GitHub Actions, e altera código com proposta aprovada"
        case .review: "confere o código que um colega fez com o que foi pedido, antes de o PR chegar a você"
        case .database: "consulta os bancos de dados apontados na ficha dele, só para ler"
        case .api: "chama qualquer rota das APIs marcadas na ficha dele, com a chave que fica no Órbita"
        case .connectors: "usa os conectores (MCP) marcados na ficha dele, como o Supabase, com o login que fica no Órbita"
        case .prompts: "lê o contexto dos outros agentes e propõe mudanças"
        }
    }
}

/// A cor da esfera do planeta.
public enum PlanetColor: String, Codable, Sendable, CaseIterable {
    case cyan, violet, green, amber
}

/// Um repositório que o agente com Código pode ler.
public struct AgentRepository: Codable, Sendable, Hashable {
    /// O nome curto, que vai no prompt e na proposta ("orbita-assistente").
    public var name: String
    /// Caminho absoluto da pasta.
    public var path: String

    public init(name: String, path: String) {
        self.name = name
        self.path = path
    }
}

/// Um agente da empresa: um planeta com um cargo, um contexto livre e habilidades.
/// É dado, nunca código específico por agente.
public struct Agent: Codable, Sendable, Hashable, Identifiable {
    public let id: AgentID
    /// O nome exibido, de planeta.
    public var planet: String
    /// O cargo, em uma linha.
    public var role: String
    /// O texto que define o agente: responsabilidade, como trabalha, com quem fala.
    public var context: String
    public var skills: Set<Skill>
    public var model: ModelRef
    /// O que o próprio agente anota ao fim de um turno. O usuário lê e edita na ficha.
    public var memory: String
    /// Só com `readWhatsApp`: as conversas que ele recebe.
    public var listen: [ListenedChat]
    /// Só com `readWhatsApp`: o modelo (o id, do catálogo) do turno que só traz mensagens novas do
    /// WhatsApp, a triagem. `nil`: o da ficha. Ler o que chegou e separar o que é pedido pede menos
    /// do que o trabalho do cargo, e é o turno que mais se repete.
    public var triageModel: String?
    /// Só com `code`: as pastas que ele pode ler.
    public var repositories: [AgentRepository]
    /// Só com `database`: os bancos que ele consulta, só para ler.
    public var databases: [AgentDatabase]
    /// Só com `api`: as APIs que ele chama (`ApiService.name`), em ordem de nome. Ele chama qualquer
    /// rota delas.
    public var apis: [String]
    /// Só com `connectors`: os conectores que ele usa, em ordem de nome, e se por ali ele muda dados.
    public var connectors: [AgentConnector]
    /// Cron de 5 campos em que ele acorda sozinho; `nil` sem rotina.
    public var routine: String?
    /// As skills do skills.sh que entram no prompt dele, pelo nome (`SkillPack.name`), na ordem
    /// em que entram. Só valem as instaladas.
    public var packs: [String]
    public var color: PlanetColor
    public var createdAt: Date
    public var updatedAt: Date
    public var version: Int

    public init(
        id: AgentID, planet: String, role: String, context: String, skills: Set<Skill> = [],
        model: ModelRef = ModelCatalog.agentDefault, memory: String = "", listen: [ListenedChat] = [],
        repositories: [AgentRepository] = [], databases: [AgentDatabase] = [], apis: [String] = [],
        routine: String? = nil, packs: [String] = [],
        color: PlanetColor = .cyan, createdAt: Date = Date(), updatedAt: Date? = nil, version: Int = 1,
        triageModel: String? = nil, connectors: [AgentConnector] = []
    ) {
        self.id = id
        self.planet = planet
        self.role = role
        self.context = context
        self.skills = skills
        self.model = model
        self.memory = memory
        self.listen = listen
        self.triageModel = triageModel
        self.repositories = repositories
        self.databases = databases
        self.apis = apis
        self.connectors = connectors
        self.routine = routine
        self.packs = packs
        self.color = color
        self.createdAt = createdAt
        self.updatedAt = updatedAt ?? createdAt
        self.version = version
    }

    /// A ficha gravada antes de existirem as skills não tem `packs`, a de antes da habilidade
    /// Banco de dados não tem `databases`, a de antes das Rotas de API não tem `apis`, e a de antes dos
    /// Conectores não tem `connectors`: lê como nenhuma.
    /// A do primeiro build das Rotas de API marcava rotas (`apiRoutes`): vale a API de cada uma.
    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(AgentID.self, forKey: .id)
        planet = try container.decode(String.self, forKey: .planet)
        role = try container.decode(String.self, forKey: .role)
        context = try container.decode(String.self, forKey: .context)
        skills = try container.decode(Set<Skill>.self, forKey: .skills)
        model = try container.decode(ModelRef.self, forKey: .model)
        memory = try container.decode(String.self, forKey: .memory)
        listen = try container.decode([ListenedChat].self, forKey: .listen)
        triageModel = try container.decodeIfPresent(String.self, forKey: .triageModel)
        repositories = try container.decode([AgentRepository].self, forKey: .repositories)
        databases = try container.decodeIfPresent([AgentDatabase].self, forKey: .databases) ?? []
        if let apis = try container.decodeIfPresent([String].self, forKey: .apis) {
            self.apis = apis
        } else {
            let legacy = try decoder.container(keyedBy: LegacyKeys.self)
            let routes = try legacy.decodeIfPresent([LegacyApiRoute].self, forKey: .apiRoutes) ?? []
            apis = Array(Set(routes.map(\.api))).sorted()
        }
        connectors = try container.decodeIfPresent([AgentConnector].self, forKey: .connectors) ?? []
        routine = try container.decodeIfPresent(String.self, forKey: .routine)
        packs = try container.decodeIfPresent([String].self, forKey: .packs) ?? []
        color = try container.decode(PlanetColor.self, forKey: .color)
        createdAt = try container.decode(Date.self, forKey: .createdAt)
        updatedAt = try container.decode(Date.self, forKey: .updatedAt)
        version = try container.decode(Int.self, forKey: .version)
    }

    private enum LegacyKeys: String, CodingKey {
        case apiRoutes
    }

    private struct LegacyApiRoute: Decodable {
        var api: String
    }

    public static let maxPlanet = 24
    public static let maxRole = 80
    public static let maxContext = 8_000
    public static let maxMemory = 4_000
    /// Quantas skills do skills.sh um agente leva: a descrição de cada uma entra no SYSTEM de todo turno.
    public static let maxPacks = 4

    /// O modelo de um turno com estas pendências: o da triagem quando a ficha tem um e o turno só
    /// traz mensagens novas do WhatsApp; o da ficha em todos os outros. O da triagem roda sem
    /// `--effort`: o esforço da ficha foi escolhido para o modelo dela.
    public func model(for pendings: [Pending]) -> ModelRef {
        guard let triageModel, skills.contains(.readWhatsApp), !pendings.isEmpty,
              pendings.allSatisfy({ if case .whatsapp = $0.reason { true } else { false } })
        else { return model }
        return ModelRef(provider: model.provider, model: triageModel)
    }

    /// Como o nome é comparado numa menção: sem acento, sem caixa ("Titã" e "tita" são o mesmo).
    public var handle: String { AgentID(planet: planet).rawValue }

    /// As habilidades em ordem fixa, para o prompt e para a tela.
    public var sortedSkills: [Skill] { skills.sorted() }
}

extension ModelCatalog {
    /// O modelo de um agente novo quando ninguém escolheu: o intermediário.
    public static let agentDefault = ModelRef(provider: .anthropic, model: "claude-sonnet-5-5")

    /// O apelido curto de um modelo do catálogo ("haiku", "sonnet", "opus", "fable"), para o Lume escolher.
    public static func alias(of model: String) -> String? {
        guard let label = label(of: model) else { return nil }
        return label.split(separator: " ").first.map { $0.lowercased() }
    }

    /// O modelo do catálogo com esse apelido.
    public static func model(alias: String) -> ModelRef? {
        entries.first { self.alias(of: $0.model.model) == alias.lowercased() }?.model
    }
}

/// A ficha de um agente como o Lume (ou outro agente) a propõe: só o que se decide em texto.
/// Escuta, repositórios, bancos, rotas de API, conectores e rotina ficam com a ficha, na tela.
public struct AgentDraft: Codable, Sendable, Hashable {
    public var planet: String
    public var role: String
    public var context: String
    public var skills: Set<Skill>
    /// `nil`: o padrão ao criar, o de agora ao editar.
    public var model: ModelRef?
    public var color: PlanetColor?
    /// A rotina, como horário de cron. `nil`: nenhuma ao criar, a de agora ao editar. `"-"` tira.
    public var routine: String?
    /// As skills do skills.sh, pelo nome. `nil`: nenhuma ao criar, as de agora ao editar.
    public var packs: [String]?

    /// O que tira a rotina de um agente que tem uma.
    public static let noRoutine = "-"

    public init(
        planet: String, role: String, context: String, skills: Set<Skill> = [],
        model: ModelRef? = nil, color: PlanetColor? = nil, routine: String? = nil, packs: [String]? = nil
    ) {
        self.planet = planet
        self.role = role
        self.context = context
        self.skills = skills
        self.model = model
        self.color = color
        self.routine = routine
        self.packs = packs
    }

    /// Os nomes como a ficha os guarda: em minúsculas, sem vazio e sem repetir, na ordem em que vieram.
    public static func normalized(_ packs: [String]) -> [String] {
        var seen: Set<String> = []
        return packs.map(SkillPack.handle).filter { !$0.isEmpty && seen.insert($0).inserted }
    }

    /// O agente novo desta ficha. A cor que falta é a menos usada pela equipe.
    public func agent(existing: [Agent], now: Date) -> Agent {
        let name = planet.trimmingCharacters(in: .whitespacesAndNewlines)
        return Agent(
            id: AgentID(planet: name), planet: name,
            role: role.trimmingCharacters(in: .whitespacesAndNewlines),
            context: context.trimmingCharacters(in: .whitespacesAndNewlines),
            skills: skills, model: model ?? ModelCatalog.agentDefault,
            routine: routine == Self.noRoutine ? nil : routine, packs: Self.normalized(packs ?? []),
            color: color ?? Self.leastUsedColor(in: existing), createdAt: now
        )
    }

    /// A ficha aplicada a um agente que já existe: o id, a memória, a escuta, os repositórios, os
    /// bancos, as rotas de API, os conectores e a rotina ficam; uma habilidade que sai leva junto o que só ela usa.
    public func applied(to agent: Agent) -> Agent {
        var edited = agent
        edited.planet = planet.trimmingCharacters(in: .whitespacesAndNewlines)
        edited.role = role.trimmingCharacters(in: .whitespacesAndNewlines)
        edited.context = context.trimmingCharacters(in: .whitespacesAndNewlines)
        edited.skills = skills
        // O esforço é escolha do usuário na ficha: a proposta que troca o modelo não mexe nele.
        if let model { edited.model = ModelRef(provider: model.provider, model: model.model, effort: agent.model.effort) }
        if let color { edited.color = color }
        if let routine { edited.routine = routine == Self.noRoutine ? nil : routine }
        if let packs { edited.packs = Self.normalized(packs) }
        if !skills.contains(.readWhatsApp) {
            edited.listen = []
            edited.triageModel = nil
        }
        if !skills.contains(.code) { edited.repositories = [] }
        if !skills.contains(.database) { edited.databases = [] }
        if !skills.contains(.api) { edited.apis = [] }
        if !skills.contains(.connectors) { edited.connectors = [] }
        return edited
    }

    static func leastUsedColor(in agents: [Agent]) -> PlanetColor {
        PlanetColor.allCases.min { left, right in
            agents.filter { $0.color == left }.count < agents.filter { $0.color == right }.count
        } ?? .cyan
    }
}

/// Um problema numa ficha, com o campo e o texto para a tela.
public struct AgentIssue: Codable, Sendable, Hashable {
    public let field: String
    public let message: String

    public init(field: String, message: String) {
        self.field = field
        self.message = message
    }
}

/// As regras de uma ficha. Todo agente passa por aqui antes de ser gravado: criado pelo Lume,
/// editado na ficha ou proposto por outro agente.
public struct AgentValidator: Sendable {
    public enum Mode: Sendable {
        case create
        case update
    }

    /// Nomes que não podem ser de agente: são de quem já fala nas conversas.
    public static let reservedHandles: Set<String> = ["lume", "voce", "usuario", "sistema"]

    public init() {}

    /// `installed` são os nomes das skills instaladas; `nil` quando quem valida não sabe (a
    /// tela, antes de o Helper responder), e aí só a forma da lista é conferida.
    public func validate(_ agent: Agent, existing: [Agent], mode: Mode, installed: Set<String>? = nil) -> [AgentIssue] {
        var issues: [AgentIssue] = []
        let others = existing.filter { $0.id != agent.id }

        if agent.id.rawValue.wholeMatch(of: /[a-z][a-z0-9-]{1,31}/) == nil {
            issues.append(AgentIssue(field: "planet", message: "O nome precisa começar com letra e ter de 2 a 24 caracteres."))
        }
        if mode == .create, existing.contains(where: { $0.id == agent.id }) {
            issues.append(AgentIssue(field: "planet", message: "Já existe um agente chamado “\(agent.planet)”."))
        }
        let name = agent.planet.trimmingCharacters(in: .whitespacesAndNewlines)
        if name.count < 2 || name.count > Agent.maxPlanet {
            issues.append(AgentIssue(field: "planet", message: "O nome precisa ter de 2 a \(Agent.maxPlanet) caracteres."))
        }
        let handle = agent.handle
        if Self.reservedHandles.contains(handle) || Self.reservedHandles.contains(agent.id.rawValue) {
            issues.append(AgentIssue(field: "planet", message: "“\(name)” não pode ser nome de agente."))
        } else if others.contains(where: { $0.handle == handle || $0.id.rawValue == handle }) {
            // O nome é como os colegas o chamam: dois iguais deixariam a menção sem dono.
            issues.append(AgentIssue(field: "planet", message: "Já existe um agente chamado “\(name)”."))
        }

        let role = agent.role.trimmingCharacters(in: .whitespacesAndNewlines)
        if role.isEmpty {
            issues.append(AgentIssue(field: "role", message: "Diga o cargo do agente."))
        } else if role.count > Agent.maxRole {
            issues.append(AgentIssue(field: "role", message: "Use no máximo \(Agent.maxRole) caracteres no cargo."))
        }

        let context = agent.context.trimmingCharacters(in: .whitespacesAndNewlines)
        if context.isEmpty {
            issues.append(AgentIssue(field: "context", message: "Escreva o contexto: é ele que define o agente."))
        } else if agent.context.count > Agent.maxContext {
            issues.append(AgentIssue(field: "context", message: "O contexto passa de \(Agent.maxContext) caracteres."))
        }
        if agent.memory.count > Agent.maxMemory {
            issues.append(AgentIssue(field: "memory", message: "A memória passa de \(Agent.maxMemory) caracteres."))
        }

        if agent.model.provider != .anthropic || ModelCatalog.label(of: agent.model.model) == nil {
            issues.append(AgentIssue(field: "model", message: "Escolha um modelo do Claude Code."))
        }

        if let triage = agent.triageModel {
            if !agent.skills.contains(.readWhatsApp) {
                issues.append(AgentIssue(field: "triageModel", message: "Só quem tem a habilidade Ler WhatsApp tem modelo de triagem."))
            } else if ModelCatalog.label(of: triage) == nil {
                issues.append(AgentIssue(field: "triageModel", message: "Escolha um modelo do Claude Code para a triagem."))
            }
        }

        if !agent.listen.isEmpty, !agent.skills.contains(.readWhatsApp) {
            issues.append(AgentIssue(field: "listen", message: "Só quem tem a habilidade Ler WhatsApp escuta conversas."))
        }
        if agent.listen.count > ListenedChat.maxListened {
            issues.append(AgentIssue(field: "listen", message: "Um agente escuta no máximo \(ListenedChat.maxListened) conversas."))
        }
        if Set(agent.listen.map(\.id)).count != agent.listen.count {
            issues.append(AgentIssue(field: "listen", message: "A mesma conversa está duas vezes na escuta."))
        }
        if !agent.repositories.isEmpty, !agent.skills.contains(.code) {
            issues.append(AgentIssue(field: "repositories", message: "Só quem tem a habilidade Código tem repositórios."))
        }
        for repository in agent.repositories {
            if repository.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                issues.append(AgentIssue(field: "repositories", message: "Todo repositório precisa de um nome."))
            }
            if !repository.path.hasPrefix("/") {
                issues.append(AgentIssue(field: "repositories", message: "O caminho de “\(repository.name)” precisa ser absoluto."))
            }
        }
        if Set(agent.repositories.map(\.name)).count != agent.repositories.count {
            issues.append(AgentIssue(field: "repositories", message: "Dois repositórios têm o mesmo nome."))
        }

        if !agent.databases.isEmpty, !agent.skills.contains(.database) {
            issues.append(AgentIssue(field: "databases", message: "Só quem tem a habilidade Banco de dados tem bancos."))
        }
        if agent.databases.count > AgentDatabase.maxDatabases {
            issues.append(AgentIssue(field: "databases", message: "Um agente consulta no máximo \(AgentDatabase.maxDatabases) bancos."))
        }
        for database in agent.databases {
            let name = database.name.trimmingCharacters(in: .whitespacesAndNewlines)
            if name.isEmpty {
                issues.append(AgentIssue(field: "databases", message: "Todo banco precisa de um nome."))
            }
            if !database.envFile.hasPrefix("/") {
                issues.append(AgentIssue(field: "databases", message: "O caminho do .env de “\(name)” precisa ser absoluto."))
            }
            if database.host.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                issues.append(AgentIssue(field: "databases", message: "Escolha qual host do .env vale para “\(name)”."))
            }
        }
        if Set(agent.databases.map { $0.name.lowercased() }).count != agent.databases.count {
            issues.append(AgentIssue(field: "databases", message: "Dois bancos têm o mesmo nome."))
        }

        if !agent.apis.isEmpty, !agent.skills.contains(.api) {
            issues.append(AgentIssue(field: "apis", message: "Só quem tem a habilidade Rotas de API chama APIs."))
        }
        if agent.apis.count > ApiService.maxServices {
            issues.append(AgentIssue(field: "apis", message: "Um agente chama no máximo \(ApiService.maxServices) APIs."))
        }
        if Set(agent.apis).count != agent.apis.count {
            issues.append(AgentIssue(field: "apis", message: "A mesma API está duas vezes na ficha."))
        }

        if !agent.connectors.isEmpty, !agent.skills.contains(.connectors) {
            issues.append(AgentIssue(field: "connectors", message: "Só quem tem a habilidade Conectores usa conectores."))
        }
        if agent.connectors.count > Connector.maxConnectors {
            issues.append(AgentIssue(field: "connectors", message: "Um agente usa no máximo \(Connector.maxConnectors) conectores."))
        }
        if Set(agent.connectors.map(\.name)).count != agent.connectors.count {
            issues.append(AgentIssue(field: "connectors", message: "O mesmo conector está duas vezes na ficha."))
        }

        if let routine = agent.routine, !CronExpression.isValid(routine) {
            issues.append(AgentIssue(field: "routine", message: "A rotina não é um horário válido."))
        }

        if agent.packs.count > Agent.maxPacks {
            issues.append(AgentIssue(field: "packs", message: "Um agente leva no máximo \(Agent.maxPacks) skills."))
        }
        if Set(agent.packs).count != agent.packs.count {
            issues.append(AgentIssue(field: "packs", message: "A mesma skill está duas vezes na ficha."))
        }
        if let installed {
            for name in agent.packs where !installed.contains(name) {
                issues.append(AgentIssue(field: "packs", message: "A skill “\(name)” não está instalada. Instale nos Ajustes."))
            }
        }
        return issues
    }
}

/// O manual da empresa: um texto só, que todo agente lê.
public struct CompanyManual: Codable, Sendable, Hashable {
    public var text: String
    public var updatedAt: Date?

    public init(text: String = "", updatedAt: Date? = nil) {
        self.text = text
        self.updatedAt = updatedAt
    }

    public static let maxText = 8_000
    public static let empty = CompanyManual()
}
