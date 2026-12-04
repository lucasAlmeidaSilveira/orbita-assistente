import Foundation
import Observation
import OrbitaCore
import OrbitaDesign

/// Reparte os avisos do Helper entre as telas. Há uma assinatura só (a do `SystemModel`);
/// as outras telas ouvem daqui.
@MainActor
final class UpdateHub {
    private var sinks: [UUID: AsyncStream<RuntimeUpdate>.Continuation] = [:]

    func stream() -> AsyncStream<RuntimeUpdate> {
        let id = UUID()
        let (stream, sink) = AsyncStream.makeStream(of: RuntimeUpdate.self, bufferingPolicy: .bufferingNewest(200))
        sinks[id] = sink
        sink.onTermination = { [weak self] _ in
            Task { @MainActor in self?.sinks[id] = nil }
        }
        return stream
    }

    func send(_ update: RuntimeUpdate) {
        sinks.values.forEach { $0.yield(update) }
    }
}

/// Os dois modos da tela Sistema.
enum SystemMode: Hashable, Sendable {
    case orbitas, fluxo
}

/// Estado da tela Sistema: os agentes, a conexão com o Helper, o planeta selecionado
/// e as ações do inspetor. Tudo que muda passa pelo Helper e volta por aviso.
@Observable
@MainActor
final class SystemModel {
    enum Connection: Equatable {
        case connecting
        case connected
        case unavailable(String)
    }

    private(set) var snapshot = SystemSnapshot.empty
    private(set) var connection = Connection.connecting
    private(set) var recentDecisions: [Decision] = []
    private(set) var providers: [ProviderStatus] = []
    /// Agentes com uma alteração a caminho do Helper.
    private(set) var busy: Set<AgentID> = []
    /// Mensagem curta da última ação que não deu certo.
    var notice: String?
    /// Órbitas ou Fluxo. A seleção do agente é a mesma nos dois.
    var mode = SystemMode.orbitas

    /// O agente que acabou de entrar em órbita e o texto do aviso com Desfazer (fase 4, etapa 3).
    struct UndoOffer: Equatable {
        let agent: AgentID
        let planet: String
        let detail: String
    }

    /// Lançados nesta sessão que ainda não decidiram nada. Soma-se ao que o Helper diz pelo log
    /// (`SystemSnapshot.fresh`), que é o que mantém o `● NOVO` depois de reabrir o app.
    private(set) var newAgents: Set<AgentID> = []
    /// Quem já decidiu nesta sessão: um estado pedido antes da decisão e chegado depois não o faz novo de novo.
    private var decided: Set<AgentID> = []
    private(set) var undo: UndoOffer?
    @ObservationIgnored private var undoExpiry: Task<Void, Never>?
    static let undoWindow: Duration = .seconds(30)

    var selection: AgentID? {
        didSet {
            guard selection != oldValue else { return }
            // Escolher outro planeta encerra o Desfazer.
            if let undo, selection != undo.agent { dismissUndo() }
            recentDecisions = []
            Task { await loadDecisions() }
        }
    }

    /// Avisos do Helper para as outras telas (configuração, tarefas, log).
    @ObservationIgnored let hub = UpdateHub()
    @ObservationIgnored let client: any RuntimeClient
    @ObservationIgnored private let registerHelper: @MainActor () async -> String?
    @ObservationIgnored private let repairHelper: (@MainActor () async -> Void)?
    /// Já tentou consertar o registro desde a última conexão que deu certo.
    @ObservationIgnored private var didRepair = false
    @ObservationIgnored private let retryDelay: Duration
    @ObservationIgnored private var loop: Task<Void, Never>?
    /// Quem precisa pedir o próprio estado a cada conexão com o Helper (o que não vem no
    /// snapshot, como os limites do Claude Code). Roda sem segurar os avisos.
    @ObservationIgnored private var connectHandlers: [@MainActor () async -> Void] = []

    static let recentLimit = 5

    init(
        client: any RuntimeClient,
        registerHelper: @escaping @MainActor () async -> String? = { nil },
        repairHelper: (@MainActor () async -> Void)? = nil,
        retryDelay: Duration = .seconds(2)
    ) {
        self.client = client
        self.registerHelper = registerHelper
        self.repairHelper = repairHelper
        self.retryDelay = retryDelay
    }

    // MARK: Leitura

    var agents: [AgentManifest] { snapshot.agents }

    var selectedAgent: AgentManifest? {
        snapshot.agents.first { $0.id == selection }
    }

    func status(of id: AgentID) -> AgentStatus {
        snapshot.agentStatus[id] ?? .eclipse
    }

    func agents(in orbit: Orbit) -> [AgentManifest] {
        snapshot.agents.filter { $0.orbit == orbit }
    }

    /// Agentes que este agente alimenta, pelas trajetórias.
    func feeds(of id: AgentID) -> [AgentManifest] {
        let targets = snapshot.trajectories.filter { $0.from == .agent(id) }.map(\.to)
        return snapshot.agents.filter { targets.contains($0.id) }
    }

    func isProviderAvailable(_ provider: ProviderID) -> Bool {
        providers.first { $0.provider == provider }?.isAvailable ?? true
    }

    /// Os modelos do catálogo cujo provedor tem adaptador nesta versão: os do menu de modelo.
    var modelChoices: [ModelCatalog.Entry] {
        ModelCatalog.entries.filter { isProviderAvailable($0.model.provider) }
    }

    /// "Falta a chave da Anthropic" ou "O Claude Code não está pronto": o acesso escolhido para o
    /// provedor não está pronto. `nil` pronto, ou antes de o Helper dizer.
    func accessWarning(for provider: ProviderID) -> String? {
        providers.first { $0.provider == provider }?.accessWarning
    }

    /// Linha de estado do cabeçalho: "LUME ONLINE · 3 EM ÓRBITA · 1 EM ECLIPSE"; com alguém parado
    /// pelo orçamento do dia, "… · 1 SEM ORÇAMENTO".
    var statusLine: String {
        switch connection {
        case .connecting:
            return "CONECTANDO AO HELPER"
        case .unavailable:
            return "HELPER INDISPONÍVEL"
        case .connected:
            let counts = orbitCounts
            var parts = ["LUME ONLINE", "\(counts.active) EM ÓRBITA"]
            if counts.paused > 0 { parts.append("\(counts.paused) EM ECLIPSE") }
            if counts.stopped > 0 { parts.append("\(counts.stopped) SEM ORÇAMENTO") }
            return parts.joined(separator: " · ")
        }
    }

    /// Quantos agentes estão em órbita, em eclipse e parados pelo orçamento do dia.
    var orbitCounts: (active: Int, paused: Int, stopped: Int) {
        let paused = snapshot.agents.filter { !$0.isEnabled }.count
        // Quem gastou os tokens do dia está ligado, mas parado até a meia-noite.
        let stopped = snapshot.agentStatus.values.filter { $0 == .budgetExceeded }.count
        return (snapshot.agents.count - paused - stopped, paused, stopped)
    }

    // MARK: Conexão

    /// Liga ao Helper e fica ouvindo os avisos; se a conexão cair, tenta de novo com espera crescente.
    func start() {
        guard loop == nil else { return }
        loop = Task { [weak self] in
            var attempt = 0
            while !Task.isCancelled {
                guard let self else { return }
                let connected = await self.session()
                attempt = connected ? 0 : attempt + 1
                let wait = self.retryDelay * min(1 << min(attempt, 4), 15)
                try? await Task.sleep(for: wait)
            }
        }
    }

    func stop() {
        loop?.cancel()
        loop = nil
    }

    /// Roda `handler` a cada conexão com o Helper, e já agora se estiver conectado.
    func onConnect(_ handler: @escaping @MainActor () async -> Void) {
        connectHandlers.append(handler)
        if connection == .connected { Task { await handler() } }
    }

    /// Uma conexão do começo ao fim. Devolve se chegou a conectar.
    private func session() async -> Bool {
        if let problem = await registerHelper() {
            connection = .unavailable(problem)
            return false
        }
        do {
            // Assina antes de pedir o estado, para não perder mudança entre um e outro.
            let updates = try await client.subscribe()
            try await refresh()
            connection = .connected
            didRepair = false
            for handler in connectHandlers { Task { await handler() } }
            await loadProviders()
            await loadDecisions()
            for await update in updates {
                apply(update)
            }
            connection = .unavailable("A conexão com o Helper caiu. Tentando de novo.")
            return true
        } catch {
            connection = .unavailable(error.localizedDescription)
            // Registrado e sem resposta: conserta o registro uma vez e tenta de novo na hora.
            if let repairHelper, !didRepair {
                didRepair = true
                await repairHelper()
                return await session()
            }
            return false
        }
    }

    /// Pede o estado de novo: o aviso do Helper costuma chegar antes, isto cobre a conexão sem assinatura.
    func reload() async {
        try? await refresh()
    }

    private func refresh() async throws {
        guard case .snapshot(let fresh) = try await client.send(.snapshot) else {
            throw RuntimeClientError.badReply
        }
        adopt(fresh)
    }

    private func adopt(_ fresh: SystemSnapshot) {
        snapshot = fresh
        newAgents.formIntersection(fresh.agents.map(\.id))
        if let undo, !fresh.agents.contains(where: { $0.id == undo.agent }) { dismissUndo() }
        if selection == nil || !fresh.agents.contains(where: { $0.id == selection }) {
            selection = fresh.agents.first?.id
        }
    }

    func apply(_ update: RuntimeUpdate) {
        hub.send(update)
        switch update {
        case .snapshot(let fresh):
            adopt(fresh)
        case .decisionAppended(let decision):
            decided.insert(decision.agent)
            newAgents.remove(decision.agent)
            guard decision.agent == selection else { return }
            recentDecisions = Array(([decision] + recentDecisions).prefix(Self.recentLimit))
        case .providers(let fresh):
            // O acesso do Claude Code mudou numa chamada: o aviso do menu de modelo do inspetor acompanha.
            providers = fresh
        case .approvalChanged, .taskChanged, .taskRemoved, .projectsChanged, .lumeMessage, .whatsapp, .alertRaised,
             .planUsage:
            // Aprovações chegam dentro do snapshot; o resto é de quem cuida de cada assunto
            // (as telas, as notificações e, para os limites do Claude Code, o modelo deles).
            break
        }
    }

    // MARK: Ações

    /// `● NOVO`: lançado e ainda sem nenhuma decisão.
    func isNew(_ id: AgentID) -> Bool {
        !decided.contains(id) && (newAgents.contains(id) || snapshot.fresh.contains(id))
    }

    /// O Lançar terminou: o planeta novo fica selecionado e o Desfazer vale por 30 s.
    func didLaunch(_ agent: AgentManifest, detail: String, window: Duration = SystemModel.undoWindow) async {
        // Um nome reaproveitado é um agente novo: o que o antigo decidiu nesta sessão não conta.
        decided.remove(agent.id)
        newAgents.insert(agent.id)
        // O aviso do Helper costuma chegar antes; sem ele, a seleção cairia no primeiro planeta.
        if !snapshot.agents.contains(where: { $0.id == agent.id }) { try? await refresh() }
        undo = nil
        selection = agent.id
        undo = UndoOffer(agent: agent.id, planet: agent.planet, detail: detail)
        undoExpiry?.cancel()
        undoExpiry = Task { [weak self] in
            try? await Task.sleep(for: window)
            guard !Task.isCancelled else { return }
            self?.dismissUndo()
        }
    }

    func dismissUndo() {
        undoExpiry?.cancel()
        undoExpiry = nil
        undo = nil
    }

    /// Desfazer: apaga o agente e as trajetórias dele. As decisões ficam no log.
    func undoLaunch() async {
        guard let offer = undo else { return }
        // Se o Helper recusou, o aviso fica para tentar de novo (o motivo aparece no inspetor).
        guard await deleteAgent(offer.agent) else { return }
        dismissUndo()
        newAgents.remove(offer.agent)
    }

    /// Apaga o planeta de vez (fase 9), predefinido ou não, depois da confirmação na tela. O Helper
    /// para o runner, tira as ligações dele e expira os pedidos dele em "Aguardando você"; as
    /// decisões ficam no log. Devolve se o planeta saiu; recusado, o motivo fica em `notice`.
    @discardableResult
    func deleteAgent(_ id: AgentID) async -> Bool {
        guard await perform(on: id, .deleteAgent(id)) else { return false }
        return !snapshot.agents.contains { $0.id == id }
    }

    /// Liga ou pausa um agente. O estado na tela só muda quando o Helper confirma e avisa.
    func setEnabled(_ id: AgentID, _ isEnabled: Bool) async {
        await perform(on: id, .setEnabled(id, isEnabled))
    }

    // MARK: Teclado no grafo (fase 6)

    /// A seta no Órbitas: a seleção vai para o planeta vizinho (`OrbitLayout.neighbor`).
    func move(toward direction: GraphDirection) {
        if let next = OrbitLayout.neighbor(of: selection, toward: direction, among: agents) { selection = next }
    }

    /// Espaço: pausa ou retoma o planeta selecionado. É o mesmo pedido do interruptor do inspetor.
    func toggleSelected() async {
        guard let agent = selectedAgent, !busy.contains(agent.id) else { return }
        await setEnabled(agent.id, !agent.isEnabled)
    }

    func setAutonomy(_ id: AgentID, _ autonomy: Autonomy) async {
        guard var manifest = snapshot.agents.first(where: { $0.id == id }), manifest.autonomy != autonomy else { return }
        manifest.autonomy = autonomy
        await perform(on: id, .upsertManifest(manifest))
    }

    /// Troca o modelo do agente (tela Modelos). Vale a partir do próximo evento, sem reiniciar nada.
    /// O esforço escolhido continua valendo no modelo novo.
    func setModel(_ id: AgentID, _ model: ModelRef) async {
        guard var manifest = snapshot.agents.first(where: { $0.id == id }), !manifest.model.isSameModel(as: model) else { return }
        manifest.model = ModelRef(provider: model.provider, model: model.model, effort: manifest.model.effort)
        await perform(on: id, .upsertManifest(manifest))
    }

    /// Quanto o modelo raciocina nas decisões do agente. `nil` volta ao padrão.
    func setEffort(_ id: AgentID, _ effort: Effort?) async {
        guard var manifest = snapshot.agents.first(where: { $0.id == id }), manifest.model.effort != effort else { return }
        manifest.model.effort = effort
        await perform(on: id, .upsertManifest(manifest))
    }

    /// Os limites do agente: tokens por dia e chamadas por minuto. Devolve se o Helper aceitou.
    @discardableResult
    func setBudget(_ id: AgentID, _ budget: Budget) async -> Bool {
        guard var manifest = snapshot.agents.first(where: { $0.id == id }) else { return false }
        guard manifest.budget != budget else { return true }
        manifest.budget = budget
        await perform(on: id, .upsertManifest(manifest))
        return snapshot.agents.first { $0.id == id }?.budget == budget
    }

    /// Quando volta e quantos eventos ficaram sem decisão, para quem parou pelo orçamento.
    func budgetPause(of id: AgentID) -> BudgetPause? {
        snapshot.budgetPauses[id]
    }

    func resolve(_ approval: ApprovalRequest, approve: Bool) async {
        await perform(on: approval.agent, .resolveApproval(approval.id, approve: approve))
    }

    /// Manda o pedido de um agente, um por vez. Devolve se o Helper aceitou.
    @discardableResult
    private func perform(on id: AgentID, _ request: RuntimeRequest) async -> Bool {
        guard !busy.contains(id) else { return false }
        busy.insert(id)
        defer { busy.remove(id) }
        do {
            switch try await client.send(request) {
            case .ok:
                notice = nil
                // O aviso do Helper costuma chegar antes; isto cobre a conexão sem assinatura.
                try await refresh()
                return true
            case .invalid(let issues):
                notice = issues.map(\.message).joined(separator: " ")
            case .failure(let message):
                notice = message
            default:
                notice = RuntimeClientError.badReply.errorDescription
            }
        } catch {
            notice = error.localizedDescription
        }
        return false
    }

    private func loadDecisions() async {
        guard let agent = selection, connection == .connected else { return }
        let query = DecisionQuery(agents: [agent], limit: Self.recentLimit)
        guard case .decisions(let decisions)? = try? await client.send(.decisions(query)), agent == selection else { return }
        recentDecisions = decisions
    }

    /// O estado dos provedores. Ao conectar e ao abrir o Sistema: a chave e o acesso mudam em
    /// Modelos, por pedido da tela, e o Helper não avisa a outra. Só lê, não chama o modelo.
    func loadProviders() async {
        guard case .providers(let fresh)? = try? await client.send(.providerStatus) else { return }
        providers = fresh
    }
}
