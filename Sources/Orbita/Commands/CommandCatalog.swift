import Foundation
import OrbitaCore
import OrbitaDesign

/// O que um comando faz. Todos são resolvidos em código, sem chamar o modelo: só
/// "Pedir ao Lume" leva um texto à conversa com ele, que é onde o Lume já trabalha.
enum CommandAction: Hashable, Sendable {
    case go(CompanyRoute)
    /// Uma conversa pelo id: a janela acha a tela dela (a direta abre na página do agente, escolhida na lista).
    case open(UUID)
    case setShift(Bool)
    /// Claude ou Kaggle nos turnos que vão começar.
    case selectEngine(usesKaggle: Bool)
    /// A mesma resposta do cartão da proposta.
    case answer(UUID, approve: Bool)
    case askLume(String)
    case switchOrbit(OrbitID)
    case newOrbit
}

/// Uma linha do painel de comando.
struct Command: Identifiable, Hashable, Sendable {
    /// O assunto do comando: é o rótulo à esquerda da linha.
    enum Kind: String, Sendable {
        case navigate = "Ir para"
        case agent = "Agente"
        case lume = "Lume"
        case shift = "Equipe"
        case proposal = "Proposta"
        case demand = "Demanda"
        case conversation = "Conversa"
        case orbit = "Órbita"
        case engine = "Modelo"
    }

    /// Estável entre uma busca e outra: "ir:demandas", "agente:io:ficha".
    let id: String
    let kind: Kind
    let title: String
    var detail: String?
    /// Palavras que também acham o comando, além do título e do detalhe.
    var keywords: [String] = []
    let action: CommandAction

    /// O que o VoiceOver lê: "Ir para Demandas, 5 abertas".
    var spokenLabel: String {
        let plain: Set<Kind> = [.agent, .lume, .shift, .proposal, .engine]
        let head = plain.contains(kind) ? title : "\(kind.rawValue) \(title)"
        return [head, detail].compactMap { $0 }.joined(separator: ", ")
    }
}

/// Os comandos do painel ⌥Espaço e do ⌘K, e a busca neles. Função pura: recebe o estado que a janela
/// já tem e devolve a lista, sem pedir nada a ninguém.
enum CommandCatalog {
    struct Input: Sendable {
        var agents: [Agent] = []
        var activity: [AgentID: AgentActivity] = [:]
        var shiftIsOn = false
        var held = 0
        var proposals: [Proposal] = []
        var demands: [Demand] = []
        /// As conversas de equipe e as diretas de assunto que já têm título, da mais recente para a mais antiga.
        var conversations: [Conversation] = []
        /// As outras órbitas, com a linha de estado de cada uma. `nil` onde só há uma empresa.
        var otherOrbits: [(orbit: Orbit, line: String)]?
        /// O notebook do Kaggle; `nil` antes de o Helper dizer.
        var kaggle: KaggleStatus?

        init() {}

        init(_ snapshot: CompanySnapshot) {
            agents = snapshot.agents
            activity = snapshot.activity
            shiftIsOn = snapshot.shiftIsOn
            held = snapshot.heldCount
            proposals = snapshot.proposals
            demands = snapshot.demands
            conversations = snapshot.conversations.map(\.conversation).filter { conversation in
                if case .team = conversation.kind { return true }
                return conversation.isDirectTopic && conversation.title != nil
            }
        }
    }

    /// Todos os comandos que valem agora, na ordem em que aparecem sem busca. Aprovar e recusar
    /// ficam por último: no empate da busca (o nome de um agente, por exemplo), o Enter abre uma
    /// tela, e não responde a uma proposta.
    static func commands(_ input: Input) -> [Command] {
        navigation(input) + [shift(input)] + engine(input) + orbits(input) + agents(input) + demands(input) + conversations(input) + proposals(input)
    }

    private static func navigation(_ input: Input) -> [Command] {
        let waiting = input.proposals.count
        return [
            Command(id: "ir:lume", kind: .navigate, title: "Lume", detail: "Pedir algo à equipe, criar e ajustar agentes e o manual", keywords: ["recepção", "estrela", "novo", "agente", "pedir"], action: .go(.lume)),
            Command(
                id: "ir:ceu", kind: .navigate, title: "Céu", detail: "A equipe nos anéis e quem fala com quem",
                keywords: ["anéis", "planetas", "ligações", "relação", "mapa", "grafo", "sinais"], action: .go(.sky)
            ),
            Command(id: "ir:demandas", kind: .navigate, title: "Demandas", detail: plural(input.demands.count, "aberta", "abertas"), keywords: ["quadro", "trabalho", "tarefas"], action: .go(.demands)),
            Command(
                id: "ir:propostas", kind: .navigate, title: "Propostas",
                detail: waiting == 0 ? "Nenhuma espera você" : waiting == 1 ? "1 espera você" : "\(waiting) esperam você",
                keywords: ["aprovar", "pedidos", "cartões"], action: .go(.proposals)
            ),
            Command(
                id: "ir:aprendizados", kind: .navigate, title: "Aprendizados", detail: "O que a equipe aprendeu resolvendo pedidos",
                keywords: ["conhecimento", "lições", "como fazer", "ensinar", "memória"], action: .go(.lessons)
            ),
            Command(id: "ir:nova-conversa", kind: .navigate, title: "Nova conversa", detail: "Um tema e quem você chama", keywords: ["equipe", "abrir", "tema"], action: .go(.newConversation)),
            Command(id: "ir:ajustes", kind: .navigate, title: "Ajustes", detail: "Claude Code, Kaggle, limites do plano, WhatsApp e o manual", keywords: ["configurar", "conexão", "manual", "consumo", "notebook"], action: .go(.settings)),
        ]
    }

    private static func shift(_ input: Input) -> Command {
        if input.shiftIsOn {
            return Command(
                id: "expediente:desligar", kind: .shift, title: "Desligar o expediente",
                detail: "A equipe só responde a você na conversa direta; o resto fica guardado", keywords: ["pausar", "parar", "chave"],
                action: .setShift(false)
            )
        }
        return Command(
            id: "expediente:ligar", kind: .shift, title: "Ligar o expediente",
            detail: input.held == 0 ? "A equipe volta a trabalhar" : "A equipe volta a trabalhar · \(plural(input.held, "guardada", "guardadas"))",
            keywords: ["retomar", "começar", "chave"], action: .setShift(true)
        )
    }

    /// Trocar quem responde. Sem o notebook configurado não há o que trocar: os Ajustes acham por "kaggle".
    private static func engine(_ input: Input) -> [Command] {
        guard let kaggle = input.kaggle, kaggle.isConfigured || kaggle.isSelected else { return [] }
        if kaggle.isSelected {
            return [Command(
                id: "modelo:claude", kind: .engine, title: "Usar o Claude",
                detail: kaggle.isInUse ? "Agora quem responde é o \(kaggle.model), no Kaggle" : "O Kaggle está fora do ar, e os turnos já saem pelo Claude",
                keywords: ["kaggle", "trocar", "plano", "motor"], action: .selectEngine(usesKaggle: false)
            )]
        }
        return [Command(
            id: "modelo:kaggle", kind: .engine, title: "Usar o Kaggle", detail: "\(kaggle.model), no seu notebook · \(kaggle.text.lowercased())",
            keywords: ["claude", "trocar", "notebook", "ollama", "motor"], action: .selectEngine(usesKaggle: true)
        )]
    }

    /// Trocar de órbita, criar uma e a tela de todas.
    private static func orbits(_ input: Input) -> [Command] {
        guard let others = input.otherOrbits else { return [] }
        return others.map { other in
            Command(
                id: "orbita:\(other.orbit.id)", kind: .orbit, title: other.orbit.name, detail: "Trocar para esta órbita · \(other.line)",
                keywords: ["trocar", "mudar", "ambiente", "empresa"], action: .switchOrbit(other.orbit.id)
            )
        } + [
            Command(
                id: "ir:orbitas", kind: .navigate, title: "Órbitas", detail: "Todas as órbitas: abrir, editar, apagar",
                keywords: ["ambientes", "empresas", "gerenciar", "trocar"], action: .go(.orbits)
            ),
            Command(
                id: "orbita:nova", kind: .orbit, title: "Nova órbita", detail: "Outra equipe, com conversas e demandas separadas",
                keywords: ["criar", "ambiente", "empresa", "projetos"], action: .newOrbit
            ),
        ]
    }

    private static func proposals(_ input: Input) -> [Command] {
        input.proposals.flatMap { proposal -> [Command] in
            let author = CompanyPresentation.origin(proposal.author) { id in input.agents.first { $0.id == id }?.planet }
            let detail = "\(author) pede"
            return [
                Command(id: "proposta:\(proposal.id):aprovar", kind: .proposal, title: "Aprovar: \(proposal.title)", detail: detail, action: .answer(proposal.id, approve: true)),
                Command(id: "proposta:\(proposal.id):recusar", kind: .proposal, title: "Recusar: \(proposal.title)", detail: detail, action: .answer(proposal.id, approve: false)),
            ]
        }
    }

    private static func agents(_ input: Input) -> [Command] {
        input.agents.flatMap { agent -> [Command] in
            let key = "agente:\(agent.id.rawValue)"
            let state = CompanyPresentation.spokenActivity(input.activity[agent.id] ?? .idle)
            return [
                Command(id: "\(key):conversar", kind: .agent, title: "Conversar com \(agent.planet)", detail: "\(agent.role) · \(state)", keywords: ["chat", "falar", "direta", "planeta"], action: .go(.agent(agent.id, .chat))),
                Command(id: "\(key):ficha", kind: .agent, title: "Ficha de \(agent.planet)", detail: "Contexto, habilidades, escuta, rotina e memória", keywords: ["editar", "configurar", "contexto", "prompt"], action: .go(.agent(agent.id, .ficha))),
            ]
        }
    }

    private static func demands(_ input: Input) -> [Command] {
        input.demands.map { demand in
            let owner = demand.assignee.flatMap { id in input.agents.first { $0.id == id }?.planet } ?? "sem responsável"
            return Command(
                id: "demanda:\(demand.id)", kind: .demand, title: demand.title,
                detail: "\(demand.ref) · \(demand.priority.label) · \(demand.state.label) · \(owner)", keywords: ["abrir", demand.ref],
                action: .go(.conversation(demand.conversationID))
            )
        }
    }

    /// As conversas de equipe que não são de uma demanda (essas já entram pela demanda) e as diretas
    /// de assunto com título.
    private static func conversations(_ input: Input) -> [Command] {
        input.conversations.filter { $0.demandID == nil }.map { conversation in
            if let agent = conversation.agent {
                let planet = input.agents.first { $0.id == agent }?.planet ?? agent.rawValue
                return Command(
                    id: "conversa:\(conversation.id)", kind: .conversation, title: conversation.title ?? "Conversa",
                    detail: "Conversa com \(planet)", keywords: ["abrir", "direta", planet], action: .open(conversation.id)
                )
            }
            return Command(
                id: "conversa:\(conversation.id)", kind: .conversation, title: conversation.topic ?? "Conversa",
                detail: conversation.state == .paused ? "Pausada pela trava" : "Conversa de equipe", keywords: ["abrir", "equipe"],
                action: .go(.conversation(conversation.id))
            )
        }
    }

    private static func plural(_ count: Int, _ one: String, _ many: String) -> String {
        "\(count) \(count == 1 ? one : many)"
    }

    /// Linhas do painel, contando a do Lume.
    static let limit = 8

    // MARK: Busca

    /// O que o painel mostra para o texto digitado. Sem texto, os primeiros comandos da lista.
    /// Com texto, os que casam (começo de palavra vale mais que meio) e, por último, sempre
    /// "Pedir ao Lume": se nada casar, ela é a única linha.
    static func results(for query: String, in commands: [Command], limit: Int = limit) -> [Command] {
        let text = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return Array(commands.prefix(limit)) }
        let terms = words(text)
        var matches: [(score: Int, index: Int)] = []
        for (index, command) in commands.enumerated() {
            if let score = score(command, terms: terms) { matches.append((score, index)) }
        }
        matches.sort { $0.score == $1.score ? $0.index < $1.index : $0.score > $1.score }
        return matches.prefix(max(0, limit - 1)).map { commands[$0.index] } + [lume(text)]
    }

    static func lume(_ text: String) -> Command {
        Command(id: "lume", kind: .lume, title: "Pedir ao Lume: “\(text)”", detail: "Manda esta mensagem na conversa com o Lume", action: .askLume(text))
    }

    /// Palavras para comparar: sem acento, sem maiúsculas, separadas pelo que não é letra nem número.
    static func words(_ text: String) -> [String] {
        text.foldedForMatching.split { !$0.isLetter && !$0.isNumber }.map(String.init)
    }

    /// Pontos do comando para a busca, ou `nil` se algum termo não aparece nele.
    /// Por termo: palavra inteira do título 6, começo de palavra do título 4, começo de palavra
    /// do assunto 3 ("proposta" acha primeiro as propostas), de uma palavra-chave 2,
    /// do detalhe 1, e meio de palavra do título 1.
    static func score(_ command: Command, terms: [String]) -> Int? {
        guard !terms.isEmpty else { return nil }
        let title = words(command.title)
        let kind = words(command.kind.rawValue)
        let extra = command.keywords.flatMap(words)
        let detail = command.detail.map(words) ?? []
        var total = 0
        for term in terms {
            let points: Int
            if title.contains(term) {
                points = 6
            } else if title.contains(where: { $0.hasPrefix(term) }) {
                points = 4
            } else if kind.contains(where: { $0.hasPrefix(term) }) {
                points = 3
            } else if extra.contains(where: { $0.hasPrefix(term) }) {
                points = 2
            } else if detail.contains(where: { $0.hasPrefix(term) }) {
                points = 1
            } else if term.count > 1, title.contains(where: { $0.contains(term) }) {
                points = 1
            } else {
                return nil
            }
            total += points
        }
        return total
    }
}
