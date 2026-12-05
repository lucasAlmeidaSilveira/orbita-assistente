import Foundation
import OrbitaCore
import OrbitaDesign

/// O que um comando faz. Todos são resolvidos em código, sem chamar o modelo: só "Pedir ao Lume"
/// leva um texto para a conversa do Lançar, que é onde o Lume já trabalha.
enum CommandAction: Hashable, Sendable {
    case go(Route)
    /// O log de decisões; com um agente, já filtrado nele.
    case log(AgentID?)
    case launch
    /// O Sistema com o planeta selecionado.
    case openAgent(AgentID)
    case setEnabled(AgentID, Bool)
    case configure(AgentID)
    /// O chat do agente.
    case chat(AgentID)
    case resolve(ApprovalRequest.ID, approve: Bool)
    case openTask(TaskItem.ID)
    case connect(from: EmitterID, to: AgentID)
    case askLume(String)
    /// Um comando da empresa (`CompanyCommandModel`).
    case company(CompanyCommand)
}

/// Uma linha do painel de comando.
struct Command: Identifiable, Hashable, Sendable {
    /// O assunto do comando: é o rótulo à esquerda da linha.
    enum Kind: String, Sendable {
        case navigate = "Ir para"
        case agent = "Agente"
        case approval = "Pedido"
        case task = "Tarefa"
        case connect = "Ligar"
        case lume = "Lume"
        case shift = "Equipe"
        case proposal = "Proposta"
        case demand = "Demanda"
        case conversation = "Conversa"
    }

    /// Estável entre uma busca e outra: "ir:tarefas", "agente:proxima:pausar".
    let id: String
    let kind: Kind
    let title: String
    var detail: String?
    /// Palavras que também acham o comando, além do título e do detalhe.
    var keywords: [String] = []
    let action: CommandAction

    /// O que o VoiceOver lê: "Ligar WhatsApp → Hypatia, leva mensagem".
    var spokenLabel: String {
        let plain: Set<Kind> = [.agent, .approval, .lume, .shift, .proposal]
        let head = plain.contains(kind) ? title : "\(kind.rawValue) \(title)"
        return [head, detail].compactMap { $0 }.joined(separator: ", ")
    }
}

/// Os comandos do painel ⌥Espaço e do ⌘K, e a busca neles. Função pura: recebe o estado do
/// sistema e devolve a lista, sem pedir nada a ninguém.
enum CommandCatalog {
    struct Input: Sendable {
        var agents: [AgentManifest] = []
        var statuses: [AgentID: AgentStatus] = [:]
        var trajectories: [Trajectory] = []
        var approvals: [ApprovalRequest] = []
        /// As tarefas abertas.
        var tasks: [TaskItem] = []
        /// Fontes conectadas além do WhatsApp: o Claude Code, com a fonte ligada.
        var sources: [SourceID] = []
    }

    /// Linhas do painel, contando a do Lume.
    static let limit = 8

    // MARK: Lista

    /// Todos os comandos que valem agora, na ordem em que aparecem sem busca.
    static func commands(_ input: Input) -> [Command] {
        navigation(input) + approvals(input) + agents(input) + tasks(input) + connections(input)
    }

    private static func navigation(_ input: Input) -> [Command] {
        let pending = input.approvals.count
        return [
            Command(id: "ir:sistema", kind: .navigate, title: "Sistema", detail: "Os planetas em volta do Lume", keywords: ["órbitas", "planetas", "ligações", "trajetórias", "grafo"], action: .go(.sistema)),
            Command(id: "ir:planetas", kind: .navigate, title: "Planetas", detail: "Editar e apagar cada planeta", keywords: ["agentes", "lista", "manifesto"], action: .go(.planetas)),
            Command(id: "ir:tarefas", kind: .navigate, title: "Tarefas", detail: plural(input.tasks.count, "aberta", "abertas"), action: .go(.tarefas)),
            Command(
                id: "ir:aguardando", kind: .navigate, title: "Aguardando você",
                detail: pending == 0 ? "Nenhum pedido" : plural(pending, "pedido", "pedidos"), keywords: ["aprovações", "pedidos"],
                action: .go(.aguardando)
            ),
            Command(id: "ir:fontes", kind: .navigate, title: "Fontes", detail: "Claude Code e WhatsApp", keywords: ["conexão", "plano", "uso"], action: .go(.fontes)),
            Command(id: "ir:modelos", kind: .navigate, title: "Modelos", detail: "Chave, modelo e consumo de cada agente", keywords: ["provedores", "consumo", "custo", "tokens"], action: .go(.modelos)),
            Command(id: "ir:log", kind: .navigate, title: "Log de decisões", detail: "O que cada agente decidiu, e por quê", keywords: ["raciocínio", "histórico"], action: .log(nil)),
            Command(id: "ir:lancar", kind: .navigate, title: "Lançar agente", detail: "Criar um agente conversando com o Lume", keywords: ["novo", "criar"], action: .launch),
        ]
    }

    private static func approvals(_ input: Input) -> [Command] {
        input.approvals.flatMap { approval -> [Command] in
            let planet = input.agents.first { $0.id == approval.agent }?.planet ?? approval.agent.rawValue.capitalized
            let detail = [("\(planet) pede"), approval.notice].compactMap { $0 }.joined(separator: " · ")
            return [
                Command(id: "pedido:\(approval.id):aprovar", kind: .approval, title: "Aprovar: \(approval.title)", detail: detail, action: .resolve(approval.id, approve: true)),
                Command(id: "pedido:\(approval.id):recusar", kind: .approval, title: "Recusar: \(approval.title)", detail: detail, action: .resolve(approval.id, approve: false)),
            ]
        }
    }

    private static func agents(_ input: Input) -> [Command] {
        input.agents.flatMap { agent -> [Command] in
            let key = "agente:\(agent.id.rawValue)"
            let status = input.statuses[agent.id] ?? (agent.isEnabled ? .orbiting : .eclipse)
            var list = [
                Command(id: "\(key):abrir", kind: .agent, title: "Abrir \(agent.planet)", detail: "\(agent.role) · \(status.spokenLabel)", keywords: ["planeta", "inspetor"], action: .openAgent(agent.id)),
                agent.isEnabled
                    ? Command(id: "\(key):pausar", kind: .agent, title: "Pausar \(agent.planet)", detail: "Entra em eclipse e para de decidir", keywords: ["eclipse", "desligar"], action: .setEnabled(agent.id, false))
                    : Command(id: "\(key):retomar", kind: .agent, title: "Retomar \(agent.planet)", detail: "Volta à órbita", keywords: ["ligar", "órbita"], action: .setEnabled(agent.id, true)),
            ]
            list.append(Command(id: "\(key):editar", kind: .agent, title: "Editar \(agent.planet)", detail: "Nome, função, instruções, entradas e saídas", keywords: ["configurar", "manifesto", "instruções"], action: .configure(agent.id)))
            list.append(Command(id: "\(key):conversar", kind: .agent, title: "Conversar com \(agent.planet)", detail: "Perguntar, pedir uma ação ou mudar como ele pensa", keywords: ["chat", "falar", "pedir"], action: .chat(agent.id)))
            list.append(Command(id: "\(key):log", kind: .agent, title: "Ver o log de \(agent.planet)", detail: "As decisões dele", keywords: ["decisões"], action: .log(agent.id)))
            return list
        }
    }

    private static func tasks(_ input: Input) -> [Command] {
        input.tasks.filter { $0.status != .done }.map { task in
            Command(id: "tarefa:\(task.id)", kind: .task, title: task.title, detail: task.needsCode ? "Abrir a tarefa · código" : "Abrir a tarefa", keywords: ["abrir"], action: .openTask(task.id))
        }
    }

    /// "Ligar": só os pares que `TrajectoryRules` aceita agora (tipo em comum, sem repetir uma
    /// ligação e sem fechar ciclo). É o caminho sem mouse do arraste no Sistema, e o único por aqui
    /// para ligar uma fonte: o WhatsApp sempre; o Claude Code conectado ou já ligado, com a
    /// condição de 90%.
    private static func connections(_ input: Input) -> [Command] {
        let rules = TrajectoryRules(agents: input.agents)
        var sources: [SourceID] = [.whatsapp]
        let linked = input.trajectories.compactMap { trajectory -> SourceID? in
            if case .source(let source) = trajectory.from { return source }
            return nil
        }
        for source in input.sources + linked where source != .system && !sources.contains(source) { sources.append(source) }
        let origins: [EmitterID] = sources.map { .source($0) } + input.agents.map { .agent($0.id) }
        var list: [Command] = []
        for origin in origins {
            for target in input.agents {
                guard let candidate = rules.newTrajectory(from: origin, to: target.id),
                      rules.refusal(for: input.trajectories + [candidate], current: input.trajectories) == nil
                else { continue }
                let from: String = switch origin {
                case .agent(let id): id.rawValue
                case .source(let source): source.rawValue
                case .lume: "lume"
                case .user: "voce"
                }
                var detail = "leva \(TrajectoryRules.list(candidate.carries))"
                if let condition = candidate.condition?.text { detail += " · \(condition)" }
                list.append(Command(
                    id: "ligar:\(from)>\(target.id.rawValue)", kind: .connect,
                    title: "\(rules.name(of: origin)) → \(target.planet)", detail: detail,
                    keywords: ["conectar", "trajetória"], action: .connect(from: origin, to: target.id)
                ))
            }
        }
        return list
    }

    private static func plural(_ count: Int, _ one: String, _ many: String) -> String {
        "\(count) \(count == 1 ? one : many)"
    }

    // MARK: Busca

    /// O que o painel mostra para o texto digitado. Sem texto, os primeiros comandos da lista.
    /// Com texto, os que casam (começo de palavra vale mais que meio) e, por último, sempre
    /// "Pedir ao Lume": se nada casar, ela é a única linha.
    static func results(
        for query: String, in commands: [Command], limit: Int = limit, lume: (String) -> Command = CommandCatalog.lume
    ) -> [Command] {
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
        Command(id: "lume", kind: .lume, title: "Pedir ao Lume: “\(text)”", detail: "Abre a conversa com o Lume com esta mensagem", action: .askLume(text))
    }

    /// Palavras para comparar: sem acento, sem maiúsculas, separadas pelo que não é letra nem número.
    static func words(_ text: String) -> [String] {
        text.foldedForMatching.split { !$0.isLetter && !$0.isNumber }.map(String.init)
    }

    /// Pontos do comando para a busca, ou `nil` se algum termo não aparece nele.
    /// Por termo: palavra inteira do título 6, começo de palavra do título 4, começo de palavra
    /// do assunto 3 ("ligar" acha primeiro os comandos de ligar), de uma palavra-chave 2,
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
