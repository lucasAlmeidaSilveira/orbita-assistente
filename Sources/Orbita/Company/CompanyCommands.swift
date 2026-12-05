import Foundation
import Observation
import OrbitaCore
import OrbitaDesign

/// O que um comando da empresa faz. Todos são resolvidos em código, sem chamar o modelo: só
/// "Pedir ao Lume" leva um texto à conversa com ele, que é onde o Lume já trabalha.
enum CompanyCommand: Hashable, Sendable {
    case go(CompanyRoute)
    case setShift(Bool)
    /// A mesma resposta do cartão da proposta.
    case answer(UUID, approve: Bool)
    case askLume(String)
}

/// Os comandos do painel ⌥Espaço e do ⌘K na empresa. Função pura: recebe o estado que a janela
/// já tem e devolve a lista, sem pedir nada a ninguém.
enum CompanyCommandCatalog {
    struct Input: Sendable {
        var agents: [Agent] = []
        var activity: [AgentID: AgentActivity] = [:]
        var shiftIsOn = false
        var held = 0
        var proposals: [Proposal] = []
        var demands: [Demand] = []
        /// As conversas de equipe, da mais recente para a mais antiga.
        var conversations: [Conversation] = []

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
                return false
            }
        }
    }

    /// Todos os comandos que valem agora, na ordem em que aparecem sem busca. Aprovar e recusar
    /// ficam por último: no empate da busca (o nome de um agente, por exemplo), o Enter abre uma
    /// tela, e não responde a uma proposta.
    static func commands(_ input: Input) -> [Command] {
        navigation(input) + [shift(input)] + agents(input) + demands(input) + conversations(input) + proposals(input)
    }

    private static func navigation(_ input: Input) -> [Command] {
        let waiting = input.proposals.count
        return [
            Command(id: "ir:lume", kind: .navigate, title: "Lume", detail: "Criar e ajustar agentes e o manual", keywords: ["recepção", "estrela", "novo", "agente"], action: .company(.go(.lume))),
            Command(id: "ir:demandas", kind: .navigate, title: "Demandas", detail: plural(input.demands.count, "aberta", "abertas"), keywords: ["quadro", "trabalho", "tarefas"], action: .company(.go(.demands))),
            Command(
                id: "ir:propostas", kind: .navigate, title: "Propostas",
                detail: waiting == 0 ? "Nenhuma espera você" : waiting == 1 ? "1 espera você" : "\(waiting) esperam você",
                keywords: ["aprovar", "pedidos", "cartões"], action: .company(.go(.proposals))
            ),
            Command(id: "ir:nova-conversa", kind: .navigate, title: "Nova conversa", detail: "Um tema e quem você chama", keywords: ["equipe", "abrir", "tema"], action: .company(.go(.newConversation))),
            Command(id: "ir:ajustes", kind: .navigate, title: "Ajustes", detail: "Claude Code, limites do plano, WhatsApp e o manual", keywords: ["configurar", "conexão", "manual", "consumo"], action: .company(.go(.settings))),
        ]
    }

    private static func shift(_ input: Input) -> Command {
        if input.shiftIsOn {
            return Command(
                id: "expediente:desligar", kind: .shift, title: "Desligar o expediente",
                detail: "A equipe só responde a você na conversa direta; o resto fica guardado", keywords: ["pausar", "parar", "chave"],
                action: .company(.setShift(false))
            )
        }
        return Command(
            id: "expediente:ligar", kind: .shift, title: "Ligar o expediente",
            detail: input.held == 0 ? "A equipe volta a trabalhar" : "A equipe volta a trabalhar · \(plural(input.held, "guardada", "guardadas"))",
            keywords: ["retomar", "começar", "chave"], action: .company(.setShift(true))
        )
    }

    private static func proposals(_ input: Input) -> [Command] {
        input.proposals.flatMap { proposal -> [Command] in
            let author = CompanyPresentation.origin(proposal.author) { id in input.agents.first { $0.id == id }?.planet }
            let detail = "\(author) pede"
            return [
                Command(id: "proposta:\(proposal.id):aprovar", kind: .proposal, title: "Aprovar: \(proposal.title)", detail: detail, action: .company(.answer(proposal.id, approve: true))),
                Command(id: "proposta:\(proposal.id):recusar", kind: .proposal, title: "Recusar: \(proposal.title)", detail: detail, action: .company(.answer(proposal.id, approve: false))),
            ]
        }
    }

    private static func agents(_ input: Input) -> [Command] {
        input.agents.flatMap { agent -> [Command] in
            let key = "agente:\(agent.id.rawValue)"
            let state = CompanyPresentation.spokenActivity(input.activity[agent.id] ?? .idle)
            return [
                Command(id: "\(key):conversar", kind: .agent, title: "Conversar com \(agent.planet)", detail: "\(agent.role) · \(state)", keywords: ["chat", "falar", "direta", "planeta"], action: .company(.go(.agent(agent.id, .chat)))),
                Command(id: "\(key):ficha", kind: .agent, title: "Ficha de \(agent.planet)", detail: "Contexto, habilidades, escuta, rotina e memória", keywords: ["editar", "configurar", "contexto", "prompt"], action: .company(.go(.agent(agent.id, .ficha)))),
            ]
        }
    }

    private static func demands(_ input: Input) -> [Command] {
        input.demands.map { demand in
            let owner = demand.assignee.flatMap { id in input.agents.first { $0.id == id }?.planet } ?? "sem responsável"
            return Command(
                id: "demanda:\(demand.id)", kind: .demand, title: demand.title,
                detail: "\(demand.ref) · \(demand.priority.label) · \(demand.state.label) · \(owner)", keywords: ["abrir", demand.ref],
                action: .company(.go(.conversation(demand.conversationID)))
            )
        }
    }

    /// As conversas de equipe que não são de uma demanda (essas já entram pela demanda).
    private static func conversations(_ input: Input) -> [Command] {
        input.conversations.filter { $0.demandID == nil }.map { conversation in
            Command(
                id: "conversa:\(conversation.id)", kind: .conversation, title: conversation.topic ?? "Conversa",
                detail: conversation.state == .paused ? "Pausada pela trava" : "Conversa de equipe", keywords: ["abrir", "equipe"],
                action: .company(.go(.conversation(conversation.id)))
            )
        }
    }

    private static func plural(_ count: Int, _ one: String, _ many: String) -> String {
        "\(count) \(count == 1 ? one : many)"
    }

    /// O que o painel mostra para o texto digitado: os que casam e, por último, "Pedir ao Lume".
    static func results(for query: String, in commands: [Command]) -> [Command] {
        CommandCatalog.results(for: query, in: commands, lume: lume)
    }

    static func lume(_ text: String) -> Command {
        Command(id: "lume", kind: .lume, title: "Pedir ao Lume: “\(text)”", detail: "Manda esta mensagem na conversa com o Lume", action: .company(.askLume(text)))
    }
}

/// O painel de comando da empresa: o texto, os resultados, a linha escolhida e a execução.
/// É o mesmo modelo no painel ⌥Espaço (fora da janela) e no ⌘K (dentro dela). Buscar e escolher
/// não pedem nada a ninguém: os comandos saem do estado que a janela já tem.
@Observable
@MainActor
final class CompanyCommandModel: CommandPalette {
    var query = "" {
        didSet {
            guard query != oldValue else { return }
            selection = 0
            problem = nil
        }
    }

    private(set) var selection = 0
    private(set) var problem: String?
    private(set) var isRunning = false
    private(set) var openings = 0
    /// `true` quando o sistema recusou o registro do ⌥Espaço: o painel segue abrindo pela barra
    /// de menus, e a linha de lá avisa.
    var shortcutUnavailable = false

    @ObservationIgnored let company: CompanyModel
    /// Leva a janela a uma tela (abrindo a janela, se preciso).
    @ObservationIgnored var navigate: @MainActor (AppDestination) -> Void
    @ObservationIgnored var close: @MainActor () -> Void = {}

    init(company: CompanyModel, navigate: @escaping @MainActor (AppDestination) -> Void = { _ in }) {
        self.company = company
        self.navigate = navigate
    }

    var commands: [Command] { CompanyCommandCatalog.commands(.init(company.snapshot)) }
    var results: [Command] { CompanyCommandCatalog.results(for: query, in: commands) }

    var selected: Command? {
        let list = results
        return list.indices.contains(selection) ? list[selection] : list.first
    }

    var isOnline: Bool { company.isConnected }

    func opened() async {
        query = ""
        selection = 0
        problem = nil
        openings += 1
    }

    /// ↑ e ↓: anda pela lista e dá a volta nas pontas.
    func move(_ delta: Int) {
        let count = results.count
        guard count > 0 else { return }
        selection = ((selection + delta) % count + count) % count
    }

    /// Enter: executa a linha escolhida (ou a que foi clicada). Fecha o painel quando dá certo.
    func run(_ command: Command? = nil) async {
        guard !isRunning, let command = command ?? selected, case .company(let action) = command.action else { return }
        isRunning = true
        defer { isRunning = false }
        problem = nil
        switch action {
        case .go(let route):
            finish(.company(route))
        case .askLume(let text):
            guard isOnline else {
                problem = "O Helper precisa estar no ar para falar com o Lume."
                return
            }
            finish(.lume([text]))
        case .setShift(let isOn):
            guard isOnline else {
                problem = "O Helper precisa estar no ar para mudar o expediente."
                return
            }
            await company.setShift(isOn)
            settle()
        case .answer(let id, let approve):
            guard let proposal = company.snapshot.proposals.first(where: { $0.id == id }) else {
                problem = "Essa proposta já foi respondida."
                return
            }
            await company.answer(proposal, with: approve ? .approve : .reject)
            settle()
        }
    }

    private func finish(_ destination: AppDestination) {
        close()
        navigate(destination)
    }

    /// Depois de um comando que muda a empresa sem trocar de tela: o motivo, se o Helper recusou.
    private func settle() {
        if let notice = company.notice {
            problem = notice
        } else {
            close()
        }
    }
}
