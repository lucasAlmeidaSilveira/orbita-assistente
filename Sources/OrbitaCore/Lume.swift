import Foundation

// MARK: Campos do manifesto na tela de lançamento

/// As 9 linhas do manifesto em formação (`Lancar1.dc.html`). O Lume usa estes nomes em
/// `inferredFields` e no `field` de cada pergunta.
public enum ManifestField: String, Codable, Sendable, CaseIterable, Hashable {
    case name, role, orbit, source, trigger, filter, model, output, autonomy

    /// Rótulo mono da linha.
    public var label: String {
        switch self {
        case .name: "NOME"
        case .role: "FUNÇÃO"
        case .orbit: "ÓRBITA"
        case .source: "FONTE"
        case .trigger: "GATILHO"
        case .filter: "FILTRO"
        case .model: "MODELO"
        case .output: "SAÍDA"
        case .autonomy: "AUTONOMIA"
        }
    }
}

extension ManifestField {
    /// As linhas que mudaram de um manifesto para outro. Cada campo do manifesto pertence a uma linha:
    /// nome (nome, sentido e fonte), função (função e resumo), fonte (fontes e conversas escutadas),
    /// filtro (sensibilidade, palavras-chave e regras), saída (saídas e permissões).
    public static func changed(from old: AgentManifest?, to new: AgentManifest) -> Set<ManifestField> {
        guard let old else { return Set(allCases) }
        var changed: Set<ManifestField> = []
        if old.planet != new.planet || old.planetMeaning != new.planetMeaning || old.planetSource != new.planetSource {
            changed.insert(.name)
        }
        if old.role != new.role || old.summary != new.summary { changed.insert(.role) }
        if old.orbit != new.orbit { changed.insert(.orbit) }
        let conversations = { (manifest: AgentManifest) in manifest.filters.filter(\.isConversation) }
        let signals = { (manifest: AgentManifest) in manifest.filters.filter { !$0.isConversation } }
        let rules = { (manifest: AgentManifest) in manifest.rules.map { [$0.kind.rawValue, $0.text] } }
        if old.sources != new.sources || conversations(old) != conversations(new) { changed.insert(.source) }
        if old.trigger != new.trigger { changed.insert(.trigger) }
        if old.sensitivity != new.sensitivity || signals(old) != signals(new) || rules(old) != rules(new) {
            changed.insert(.filter)
        }
        if old.model != new.model { changed.insert(.model) }
        if old.outputs != new.outputs || old.permissions != new.permissions { changed.insert(.output) }
        if old.autonomy != new.autonomy { changed.insert(.autonomy) }
        return changed
    }
}

extension Filter {
    /// Diz quais conversas são escutadas (linha "Fonte"); palavra-chave é sinal extra (linha "Filtro").
    public var isConversation: Bool {
        if case .keyword = self { return false }
        return true
    }
}

// MARK: Rascunho que o Lume gera

/// O manifesto como o Lume o escreve (`CONTRACTS.md`, seção 2, `AgentManifestDraft`): sem id,
/// versão, datas nem estado. É também o formato de "Ver manifesto em JSON".
public struct AgentManifestDraft: Codable, Sendable, Hashable {
    public var planet: String
    public var planetMeaning: String
    public var planetSource: URL?
    public var role: String
    public var summary: String
    public var orbit: Orbit
    public var trigger: Trigger
    public var sources: [SourceID]
    public var filters: [Filter]
    public var rules: [RuleDraft]
    public var sensitivity: Sensitivity
    public var model: ModelRef
    public var autonomy: Autonomy
    public var permissions: [Permission]
    public var outputs: [PayloadKind]
    /// Campos que o Lume deduziu sem o usuário dizer.
    public var inferredFields: [ManifestField]
    public var openQuestions: [OpenQuestion]

    public struct RuleDraft: Codable, Sendable, Hashable {
        public var kind: Rule.Kind
        public var text: String

        public init(kind: Rule.Kind, text: String) {
            self.kind = kind
            self.text = text
        }
    }

    public init(
        planet: String, planetMeaning: String, planetSource: URL? = nil, role: String, summary: String,
        orbit: Orbit, trigger: Trigger, sources: [SourceID] = [], filters: [Filter] = [], rules: [RuleDraft] = [],
        sensitivity: Sensitivity = .balanced, model: ModelRef, autonomy: Autonomy = .observe,
        permissions: [Permission] = [], outputs: [PayloadKind] = [],
        inferredFields: [ManifestField] = [], openQuestions: [OpenQuestion] = []
    ) {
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
        self.inferredFields = inferredFields
        self.openQuestions = openQuestions
    }

    /// O rascunho de um manifesto pronto, para a folha de JSON. Sem perguntas nem campos deduzidos.
    public init(_ manifest: AgentManifest) {
        self.init(
            planet: manifest.planet, planetMeaning: manifest.planetMeaning, planetSource: manifest.planetSource,
            role: manifest.role, summary: manifest.summary, orbit: manifest.orbit, trigger: manifest.trigger,
            sources: manifest.sources.map(\.source), filters: manifest.filters,
            rules: manifest.rules.filter(\.isEnabled).map { RuleDraft(kind: $0.kind, text: $0.text) },
            sensitivity: manifest.sensitivity, model: manifest.model, autonomy: manifest.autonomy,
            permissions: manifest.permissions.sorted { $0.rawValue < $1.rawValue },
            outputs: manifest.outputs.sorted { $0.rawValue < $1.rawValue }
        )
    }

    /// O manifesto que este rascunho descreve: id pelo nome, desligado até o lançamento.
    /// Regras com o mesmo tipo e texto de `previous` mantêm o id, para o rascunho não trocar
    /// de identidade a cada turno.
    public func manifest(now: Date, previous: AgentManifest? = nil) -> AgentManifest {
        var remaining = previous?.rules ?? []
        let rules = self.rules.map { draft -> Rule in
            if let index = remaining.firstIndex(where: { $0.kind == draft.kind && $0.text == draft.text }) {
                return remaining.remove(at: index)
            }
            return Rule(kind: draft.kind, text: draft.text, origin: .lume)
        }
        return AgentManifest(
            id: AgentID(planet: planet), planet: planet, planetMeaning: planetMeaning, planetSource: planetSource,
            role: role, summary: summary, orbit: orbit, trigger: trigger,
            sources: sources.map { SourceRef(source: $0) }, filters: filters, rules: rules,
            sensitivity: sensitivity, model: model, autonomy: autonomy,
            permissions: Set(permissions), outputs: Set(outputs),
            budget: previous?.budget ?? Budget(), isEnabled: false,
            createdAt: previous?.createdAt ?? now, updatedAt: now
        )
    }
}

extension AgentManifestDraft {
    private enum CodingKeys: String, CodingKey {
        case planet, planetMeaning, planetSource, role, summary, orbit, trigger, sources, filters, rules
        case sensitivity, model, autonomy, permissions, outputs, inferredFields, openQuestions
    }

    /// `planetSource`, `inferredFields` e `openQuestions` podem faltar ou vir `null`; `planetSource`
    /// também pode vir vazio, que é como a saída estruturada do Lume diz "sem fonte".
    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        planet = try container.decode(String.self, forKey: .planet)
        planetMeaning = try container.decode(String.self, forKey: .planetMeaning)
        if let text = try container.decodeIfPresent(String.self, forKey: .planetSource), !text.isEmpty {
            guard let url = URL(string: text) else {
                throw DecodingError.dataCorruptedError(forKey: .planetSource, in: container, debugDescription: "URL inválida")
            }
            planetSource = url
        } else {
            planetSource = nil
        }
        role = try container.decode(String.self, forKey: .role)
        summary = try container.decode(String.self, forKey: .summary)
        orbit = try container.decode(Orbit.self, forKey: .orbit)
        trigger = try container.decode(Trigger.self, forKey: .trigger)
        sources = try container.decode([SourceID].self, forKey: .sources)
        filters = try container.decode([Filter].self, forKey: .filters)
        rules = try container.decode([RuleDraft].self, forKey: .rules)
        sensitivity = try container.decode(Sensitivity.self, forKey: .sensitivity)
        model = try container.decode(ModelRef.self, forKey: .model)
        autonomy = try container.decode(Autonomy.self, forKey: .autonomy)
        permissions = try container.decode([Permission].self, forKey: .permissions)
        outputs = try container.decode([PayloadKind].self, forKey: .outputs)
        inferredFields = try container.decodeIfPresent([ManifestField].self, forKey: .inferredFields) ?? []
        openQuestions = try container.decodeIfPresent([OpenQuestion].self, forKey: .openQuestions) ?? []
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(planet, forKey: .planet)
        try container.encode(planetMeaning, forKey: .planetMeaning)
        try container.encodeIfPresent(planetSource, forKey: .planetSource)
        try container.encode(role, forKey: .role)
        try container.encode(summary, forKey: .summary)
        try container.encode(orbit, forKey: .orbit)
        try container.encode(trigger, forKey: .trigger)
        try container.encode(sources, forKey: .sources)
        try container.encode(filters, forKey: .filters)
        try container.encode(rules, forKey: .rules)
        try container.encode(sensitivity, forKey: .sensitivity)
        try container.encode(model, forKey: .model)
        try container.encode(autonomy, forKey: .autonomy)
        try container.encode(permissions, forKey: .permissions)
        try container.encode(outputs, forKey: .outputs)
        if !inferredFields.isEmpty { try container.encode(inferredFields, forKey: .inferredFields) }
        if !openQuestions.isEmpty { try container.encode(openQuestions, forKey: .openQuestions) }
    }
}

// MARK: Turno do Lume

/// O que o Lume devolve a cada rodada (decisão D1 da fase 4): o texto da conversa, o rascunho
/// inteiro, as sugestões e no máximo uma ferramenta para o runtime executar.
public struct LumeTurn: Codable, Sendable, Hashable {
    public var text: String
    /// `nil` quando o turno não muda o rascunho (só conversa ou só pede uma ferramenta).
    public var draft: AgentManifestDraft?
    public var connections: [Connection]
    /// Respostas prontas que viram botões ("Trocar modelo").
    public var replies: [String]
    /// Até 3 nomes tirados dos candidatos de `searchPlanetNames`.
    public var nameOptions: [PlanetNameCandidate]
    public var tool: Tool
    /// O texto da ferramenta: a ideia que orienta `searchPlanetNames` ("música", "mais forte") ou o
    /// nome (ou o número) que `searchChats` procura entre as conversas do WhatsApp.
    public var idea: String?

    public enum Tool: String, Codable, Sendable, Hashable { case none, searchPlanetNames, searchChats, testOnHistory }

    /// Sugestão de ligar o agente novo a um que já existe.
    public struct Connection: Codable, Sendable, Hashable {
        /// Id do agente existente.
        public var agent: AgentID
        public var direction: Direction
        public var carries: PayloadKind

        /// `out`: o agente novo alimenta o existente; `in`: o existente alimenta o novo.
        public enum Direction: String, Codable, Sendable, Hashable { case out, `in` }

        public init(agent: AgentID, direction: Direction, carries: PayloadKind) {
            self.agent = agent
            self.direction = direction
            self.carries = carries
        }
    }

    public init(
        text: String, draft: AgentManifestDraft? = nil, connections: [Connection] = [], replies: [String] = [],
        nameOptions: [PlanetNameCandidate] = [], tool: Tool = .none, idea: String? = nil
    ) {
        self.text = text
        self.draft = draft
        self.connections = connections
        self.replies = replies
        self.nameOptions = nameOptions
        self.tool = tool
        self.idea = idea
    }
}

// MARK: Nomes de planeta

/// `CONTRACTS.md`, seção 8.
public struct PlanetNameQuery: Codable, Sendable, Hashable {
    public var idea: String
    /// Nomes em uso.
    public var avoid: [String]

    public init(idea: String, avoid: [String]) {
        self.idea = idea
        self.avoid = avoid
    }
}

public struct PlanetNameCandidate: Codable, Sendable, Hashable {
    public var name: String
    /// Uma frase.
    public var meaning: String
    public var source: URL

    public init(name: String, meaning: String, source: URL) {
        self.name = name
        self.meaning = meaning
        self.source = source
    }
}

/// A lista de partida de `AGENTS.md`, seção 3. Ponto de partida, não limite.
public enum PlanetNames {
    public struct Starter: Sendable, Hashable {
        public let name: String
        public let meaning: String
    }

    public static let starter: [Starter] = [
        Starter(name: "Proxima", meaning: "O exoplaneta mais próximo de nós; sempre perto das suas conversas"),
        Starter(name: "Kepler", meaning: "Kepler descreveu as leis das órbitas; põe ordem no movimento"),
        Starter(name: "Galileo", meaning: "Galileu observou e descreveu com precisão"),
        Starter(name: "Hypatia", meaning: "Estudiosa de Alexandria; sintetiza conhecimento"),
        Starter(name: "Janssen", meaning: "Planeta de lava; vigia calor e carga"),
        Starter(name: "Draugr", meaning: "Orbita um pulsar, estrela que emite sinais regulares"),
        Starter(name: "Dimidium", meaning: "Primeiro planeta achado ao redor de uma estrela como o Sol"),
        Starter(name: "Mercúrio", meaning: "O mensageiro dos deuses"),
        Starter(name: "Saturno", meaning: "O planeta dos anéis: ciclos e recorrência"),
        // Fase 6: com mais nomes prontos o Lume pesquisa menos na web. Os exoplanetas têm nome próprio
        // aprovado pela IAU (NameExoWorlds 2015 e 2019); ficam de fora os que foram refutados depois
        // (Orbitar, Dagon).
        Starter(name: "Vênus", meaning: "O astro mais brilhante do céu depois do Sol e da Lua; não passa despercebido"),
        Starter(name: "Marte", meaning: "Leva o nome do deus romano da guerra; para o que pede ação"),
        Starter(name: "Júpiter", meaning: "O maior planeta do Sistema Solar; dá conta de volume"),
        Starter(name: "Urano", meaning: "Gira deitado, com o eixo quase no plano da órbita; vê por outro ângulo"),
        Starter(name: "Netuno", meaning: "Previsto por cálculo antes de ser visto; planejamento e previsão"),
        Starter(name: "Brahe", meaning: "Tycho Brahe mediu o céu com precisão por décadas; registro e medida"),
        Starter(name: "Lipperhey", meaning: "Fabricante de lentes ligado à invenção da luneta; enxerga longe"),
        Starter(name: "Harriot", meaning: "Thomas Harriot desenhou a Lua vista pela luneta em 1609; anota o que observa"),
        Starter(name: "Poltergeist", meaning: "Espírito barulhento do folclore alemão; faz barulho quando algo acontece"),
        Starter(name: "Phobetor", meaning: "Na mitologia grega, dá forma aos pesadelos; vigia o que pode dar errado"),
        Starter(name: "Smertrios", meaning: "Divindade gaulesa associada a Marte; para o que é urgente"),
        Starter(name: "Spe", meaning: "“Esperança” em latim; acompanha o que ainda vai chegar"),
        Starter(name: "Arion", meaning: "Poeta e músico da Grécia antiga; ligado a música e ritmo"),
        Starter(name: "Tadmor", meaning: "Nome antigo de Palmira, cidade de caravanas; onde as rotas se cruzam"),
        Starter(name: "Meztli", meaning: "Divindade asteca da noite e da Lua; cuida dos ciclos"),
        Starter(name: "Saffar", meaning: "Ibn al-Saffar escreveu sobre o astrolábio em Córdoba; mede e orienta"),
        Starter(name: "Majriti", meaning: "Al-Majriti revisou tabelas astronômicas em Al-Andalus; confere e corrige"),
        Starter(name: "Fortitudo", meaning: "“Fortaleza” em latim; firmeza quando aperta"),
        Starter(name: "Amateru", meaning: "De Amaterasu, deusa do Sol no xintoísmo; traz luz ao assunto"),
        Starter(name: "Quijote", meaning: "O cavaleiro de Cervantes; persegue um ideal até o fim"),
        Starter(name: "Sancho", meaning: "O escudeiro de Dom Quixote; prático, de pé no chão"),
        Starter(name: "Guarani", meaning: "Povo indígena da América do Sul; nome escolhido pelo Brasil em 2019"),
    ]

    /// Domínios aceitos como fonte de um nome pesquisado (`CONTRACTS.md`, seção 8).
    public static let allowedDomains = [
        "exoplanetarchive.ipac.caltech.edu", "exoplanet.eu", "iau.org", "nameexoworlds.iau.org", "wikipedia.org",
    ]

    /// A página é de um domínio aceito (ou de um subdomínio dele, como `pt.wikipedia.org`).
    public static func isAllowedSource(_ url: URL) -> Bool {
        guard url.scheme == "https" || url.scheme == "http", let host = url.host()?.lowercased() else { return false }
        return allowedDomains.contains { host == $0 || host.hasSuffix(".\($0)") }
    }

    /// A lista de partida sem os nomes em uso.
    public static func available(excluding used: [String]) -> [Starter] {
        let taken = Set(used.map(\.foldedForMatching))
        return starter.filter { !taken.contains($0.name.foldedForMatching) }
    }
}

// MARK: Modelos

/// Os modelos que o Lume pode escolher para um agente e o do próprio Lume (fase 4, decisão 1).
public enum ModelCatalog {
    public struct Entry: Sendable, Hashable {
        public let model: ModelRef
        public let label: String
        /// Quando usar, em uma frase: vai para o Lume e para o menu de modelo.
        public let note: String
        /// Preço de tabela, lido em 02/12/2026. Serve à estimativa de custo em Modelos.
        public let price: ModelPrice
    }

    public static let entries: [Entry] = [
        Entry(model: ModelRef(provider: .anthropic, model: "claude-haiku-5-5"), label: "Haiku 5.5",
              note: "rápido e barato, para quem roda a cada mensagem",
              price: ModelPrice(input: 0.10, output: 0.50, cacheRead: 0.1)),
        Entry(model: ModelRef(provider: .anthropic, model: "claude-sonnet-5-5"), label: "Sonnet 5.5",
              note: "intermediário, para decisões com mais contexto",
              price: ModelPrice(input: 2, output: 10, cacheRead: 0.05)),
        Entry(model: ModelRef(provider: .anthropic, model: "claude-fable-5-2"), label: "Fable 5.2",
              note: "o mais capaz, para raciocínio pesado e prompts longos",
              price: ModelPrice(input: 8, output: 40, cacheRead: 0.025)),
    ]

    /// O preço de um modelo pelo id no provedor. `nil` para modelo fora do catálogo.
    public static func price(of model: String) -> ModelPrice? {
        entries.first { $0.model.model == model }?.price
    }

    /// O nome do modelo para o texto ("Fable 5.2") pelo id no provedor. `nil` fora do catálogo.
    public static func label(of model: String) -> String? {
        entries.first { $0.model.model == model }?.label
    }

    /// O modelo do Lume: o mais capaz.
    public static let lume = ModelRef(provider: .anthropic, model: "claude-fable-5-2")
    /// A busca de nomes de planetas (pesquisa na web e escolha dos candidatos): tarefa simples,
    /// no modelo mais barato.
    public static let planetNames = ModelRef(provider: .anthropic, model: "claude-haiku-5-5")
}
