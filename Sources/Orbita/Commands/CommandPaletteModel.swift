import Foundation
import Observation
import OrbitaCore

/// O painel de comando: o texto, os resultados, a linha escolhida e a execução.
/// É o mesmo modelo no painel ⌥Espaço (fora da janela) e no ⌘K (dentro dela).
///
/// Buscar e escolher não pedem nada ao modelo: os comandos saem do estado que o app já tem
/// (`CommandCatalog`). Abrir o painel relê as tarefas abertas, um pedido ao Helper.
@Observable
@MainActor
final class CommandPaletteModel: CommandPalette {
    var query = "" {
        didSet {
            guard query != oldValue else { return }
            selection = 0
            problem = nil
        }
    }

    /// A linha escolhida, dentro de `results`.
    private(set) var selection = 0
    private(set) var tasks: [TaskItem] = []
    /// Por que o último comando não deu certo. O painel fica aberto para você ler.
    private(set) var problem: String?
    /// Um comando em andamento (pausar, aprovar, ligar): Enter não dispara outro.
    private(set) var isRunning = false
    /// Sobe a cada abertura: a view põe o foco no campo.
    private(set) var openings = 0

    @ObservationIgnored let system: SystemModel
    /// As ligações: o "Ligar" liga e deixa a ligação nova selecionada no Sistema.
    @ObservationIgnored let links: TrajectoryModel
    /// Leva a janela a uma tela (abrindo a janela, se preciso).
    @ObservationIgnored var navigate: @MainActor (AppDestination) -> Void
    /// Fecha o painel.
    @ObservationIgnored var close: @MainActor () -> Void = {}

    init(system: SystemModel, links: TrajectoryModel, navigate: @escaping @MainActor (AppDestination) -> Void = { _ in }) {
        self.system = system
        self.links = links
        self.navigate = navigate
    }

    // MARK: Leitura

    var commands: [Command] {
        CommandCatalog.commands(CommandCatalog.Input(
            agents: system.agents, statuses: system.snapshot.agentStatus, trajectories: system.snapshot.trajectories,
            approvals: system.snapshot.pendingApprovals, tasks: tasks, sources: links.connectedSources
        ))
    }

    var results: [Command] {
        CommandCatalog.results(for: query, in: commands)
    }

    var selected: Command? {
        let list = results
        return list.indices.contains(selection) ? list[selection] : list.first
    }

    var isOnline: Bool { system.connection == .connected }

    // MARK: Abrir e escolher

    /// O painel abriu: campo limpo e as tarefas abertas de agora.
    func opened() async {
        query = ""
        selection = 0
        problem = nil
        openings += 1
        guard isOnline else { return }
        let open = TaskQuery(status: TaskStatus.allCases.filter { $0 != .done })
        if case .tasks(let list)? = try? await system.client.send(.tasks(open)) { tasks = list }
    }

    /// ↑ e ↓: anda pela lista e dá a volta nas pontas.
    func move(_ delta: Int) {
        let count = results.count
        guard count > 0 else { return }
        selection = ((selection + delta) % count + count) % count
    }

    func select(_ command: Command) {
        if let index = results.firstIndex(of: command) { selection = index }
    }

    // MARK: Executar

    /// Enter: executa a linha escolhida (ou a que foi clicada). Fecha o painel quando dá certo.
    func run(_ command: Command? = nil) async {
        guard !isRunning, let command = command ?? selected else { return }
        isRunning = true
        defer { isRunning = false }
        problem = nil
        switch command.action {
        case .go(let route):
            finish(.route(route))
        case .log(let agent):
            finish(.log(agent))
        case .openAgent(let id):
            system.selection = id
            finish(.route(.sistema))
        case .configure(let id):
            finish(.config(id))
        case .chat(let id):
            guard isOnline else {
                problem = "O Helper precisa estar no ar para conversar com um agente."
                return
            }
            finish(.chat(id))
        case .openTask(let id):
            finish(.task(id))
        case .launch:
            talkToLume(.launch([]))
        case .askLume(let text):
            talkToLume(.lume([text]))
        case .setEnabled(let id, let isEnabled):
            guard !isBusy(id) else { return }
            await system.setEnabled(id, isEnabled)
            settle()
        case .resolve(let id, let approve):
            guard let approval = system.snapshot.pendingApprovals.first(where: { $0.id == id }) else {
                problem = "Esse pedido já foi resolvido."
                return
            }
            guard !isBusy(approval.agent) else { return }
            await system.resolve(approval, approve: approve)
            settle()
        case .connect(let origin, let target):
            // Mostra a ligação nova no Sistema, já selecionada, com o inspetor dela aberto.
            if let reason = await links.linkAndSelect(origin, to: target) {
                problem = reason
                return
            }
            finish(.route(.sistema))
        case .company:
            // Os comandos da empresa são do `CompanyCommandModel`.
            break
        }
    }

    /// O agente ainda termina outro comando (pausar, aprovar): o modelo do sistema não aceita o
    /// segundo, e fechar o painel aqui daria a entender que ele foi feito.
    private func isBusy(_ id: AgentID) -> Bool {
        guard system.busy.contains(id) else { return false }
        let planet = system.agents.first { $0.id == id }?.planet ?? "Esse agente"
        problem = "\(planet) ainda está terminando outro comando. Tente de novo."
        return true
    }

    /// Lançar ou a conversa com o Lume: as duas precisam do Helper.
    private func talkToLume(_ destination: AppDestination) {
        guard isOnline else {
            problem = "O Helper precisa estar no ar para falar com o Lume."
            return
        }
        finish(destination)
    }

    private func finish(_ destination: AppDestination) {
        close()
        navigate(destination)
    }

    /// Depois de um comando que muda o sistema sem trocar de tela: o motivo, se o Helper recusou.
    private func settle() {
        if let notice = system.notice {
            problem = notice
        } else {
            close()
        }
    }
}
