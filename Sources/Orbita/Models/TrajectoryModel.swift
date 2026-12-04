import CoreGraphics
import Foundation
import Observation
import OrbitaCore
import OrbitaDesign

/// As ligações entre planetas no Sistema (Órbitas): arrastar um planeta até outro liga, clicar numa
/// ligação abre o inspetor da trajetória (condição, entrega, pausar, remover com Desfazer) e mostra o
/// que passou por ela hoje. Toda mudança vai ao Helper com `setTrajectories` e só aparece depois do
/// `.ok`. Uma fonte não se liga por aqui: pelo ⌘K, pelo editor do planeta e pela conversa com o Lume.
@Observable
@MainActor
final class TrajectoryModel {
    /// Arraste de um planeta até outro, em coordenadas do céu.
    struct Connection: Equatable {
        let origin: AgentID
        var point: CGPoint
        /// O planeta sob o cursor, sem contar o de origem.
        var target: AgentID?
    }

    /// Balão com o motivo de uma recusa, por 4 s.
    struct Refusal: Equatable {
        let text: String
        let point: CGPoint
    }

    /// Trajetória removida há pouco e onde ela estava na lista, para o Desfazer.
    struct Removal: Equatable {
        let trajectory: Trajectory
        let index: Int
    }

    private(set) var connection: Connection?
    /// Os planetas que aceitam a ligação do arraste em curso, calculados quando ele começa.
    private(set) var litTargets: Set<AgentID> = []
    private(set) var refusal: Refusal?
    private(set) var removal: Removal?
    private(set) var isSending = false
    /// A atividade do dia; o inspetor usa a fila agrupada ("3 esperando a entrega das 16:30").
    private(set) var activity = FlowActivity.empty
    private(set) var passages: [TrajectoryPassage] = []
    /// Motivo da última mudança que o Helper recusou (inspetor).
    var notice: String?

    var selectedTrajectory: Trajectory.ID? {
        didSet {
            guard selectedTrajectory != oldValue else { return }
            passages = []
            notice = nil
            if selectedTrajectory != nil { Task { await loadPassages() } }
        }
    }

    @ObservationIgnored let system: SystemModel
    /// Os limites do Claude Code: com a fonte conectada, o ⌘K oferece ligá-la a um planeta.
    @ObservationIgnored let plan: PlanUsageModel?
    @ObservationIgnored private let activityInterval: Duration
    @ObservationIgnored private var lastActivity: ContinuousClock.Instant?
    @ObservationIgnored private var pendingActivity: Task<Void, Never>?
    @ObservationIgnored private var refusalExpiry: Task<Void, Never>?
    @ObservationIgnored private var removalExpiry: Task<Void, Never>?

    static let batchSeconds = 900
    static let refusalWindow: Duration = .seconds(4)
    static let undoWindow: Duration = .seconds(30)

    init(system: SystemModel, plan: PlanUsageModel? = nil, activityInterval: Duration = .seconds(2)) {
        self.system = system
        self.plan = plan
        self.activityInterval = activityInterval
    }

    // MARK: Leitura

    var trajectories: [Trajectory] { system.snapshot.trajectories }

    var selected: Trajectory? {
        trajectories.first { $0.id == selectedTrajectory }
    }

    private var rules: TrajectoryRules { TrajectoryRules(agents: system.agents) }

    func agent(_ id: AgentID) -> AgentManifest? {
        system.agents.first { $0.id == id }
    }

    func name(of emitter: EmitterID) -> String {
        rules.name(of: emitter)
    }

    /// Fontes conectadas além do WhatsApp: o Claude Code, com a fonte ligada. O ⌘K oferece ligá-las.
    var connectedSources: [SourceID] {
        plan?.state.isConnected == true ? [.claudeCode] : []
    }

    // MARK: Seleção

    /// O clique no planeta: solta a trajetória e seleciona o planeta.
    func select(agent id: AgentID) {
        selectedTrajectory = nil
        system.selection = id
    }

    /// O clique numa ligação. O planeta selecionado passa a ser uma ponta dela (a origem; numa
    /// ligação de fonte, o destino), se já não for: é para ele que o Esc volta e é dele que o T
    /// percorre as ligações.
    func select(trajectory id: Trajectory.ID) {
        selectedTrajectory = id
        guard let trajectory = trajectories.first(where: { $0.id == id }) else { return }
        var ends = [trajectory.to]
        if case .agent(let origin) = trajectory.from { ends.insert(origin, at: 0) }
        if let current = system.selection, ends.contains(current) { return }
        system.selection = ends.first
    }

    /// Saiu do Sistema: a trajetória fica solta e o arraste, se houver, termina sem ligar.
    func leave() {
        selectedTrajectory = nil
        cancelDrag()
    }

    // MARK: Teclado

    /// A seta: solta a trajetória e anda pelos planetas (`OrbitLayout.neighbor`).
    func move(toward direction: GraphDirection) {
        selectedTrajectory = nil
        system.move(toward: direction)
    }

    /// Espaço: pausa ou retoma a trajetória selecionada; sem trajetória, o planeta selecionado.
    func toggleSelected() async {
        if let trajectory = selected {
            await setPaused(trajectory.id, !trajectory.isPaused)
        } else {
            await system.toggleSelected()
        }
    }

    /// ⌫: remove a trajetória selecionada. O Desfazer aparece por 30 s, como no botão Remover.
    func removeSelected() async {
        if let id = selectedTrajectory { await remove(id) }
    }

    /// As trajetórias do planeta selecionado: primeiro as que saem dele, depois as que chegam.
    var trajectoriesOfSelection: [Trajectory] {
        guard let id = system.selection else { return [] }
        return trajectories.filter { $0.from == .agent(id) } + trajectories.filter { $0.to == id && $0.from != .agent(id) }
    }

    /// T: passa pelas trajetórias do planeta selecionado; depois da última, volta ao planeta.
    func cycleTrajectory() {
        let list = trajectoriesOfSelection
        guard !list.isEmpty else { return }
        guard let current = list.firstIndex(where: { $0.id == selectedTrajectory }) else {
            selectedTrajectory = list[0].id
            return
        }
        selectedTrajectory = current + 1 < list.count ? list[current + 1].id : nil
    }

    /// Esc: fecha o balão de recusa; sem ele, solta a trajetória e volta ao planeta. Devolve se
    /// fez alguma coisa (senão a tecla segue adiante).
    @discardableResult
    func cancelKeyboard() -> Bool {
        if refusal != nil {
            dismissRefusal()
            return true
        }
        guard selectedTrajectory != nil else { return false }
        selectedTrajectory = nil
        return true
    }

    // MARK: Ligar

    /// Planetas que aceitariam uma ligação nova desta origem: tipo em comum, sem repetir nem fechar ciclo.
    func compatibleTargets(for origin: EmitterID) -> Set<AgentID> {
        let current = trajectories
        let rules = self.rules
        return Set(system.agents.compactMap { agent in
            guard let candidate = rules.newTrajectory(from: origin, to: agent.id) else { return nil }
            return rules.refusal(for: current + [candidate], current: current) == nil ? agent.id : nil
        })
    }

    /// Os planetas que aceitam uma ligação nova desta origem, na ordem do sistema. São as ações
    /// "Ligar a…" que cada planeta oferece ao VoiceOver: o caminho sem arrastar.
    func linkTargets(for origin: EmitterID) -> [AgentManifest] {
        let compatible = compatibleTargets(for: origin)
        return system.agents.filter { compatible.contains($0.id) }
    }

    /// O balão do arraste: o que o planeta sob o cursor aceita. Sem planeta que aceite a ligação,
    /// diz isso logo, antes de soltar.
    var connectionHint: (title: String, detail: String?)? {
        guard let connection else { return nil }
        if litTargets.isEmpty, connection.target == nil {
            return ("Nenhum planeta aceita uma ligação nova de \(rules.name(of: connection.origin))", nil)
        }
        let target = connection.target
        return TrajectoryText.dropHint(destination: target.map { rules.name(of: $0) }, accepts: target.map { rules.receives($0) } ?? [])
    }

    /// O arraste saiu de um planeta e está em `point`; `target` é o planeta sob o cursor.
    func drag(from origin: AgentID, to point: CGPoint, over target: AgentID?) {
        if connection?.origin != origin {
            dismissRefusal()
            litTargets = compatibleTargets(for: .agent(origin))
        }
        connection = Connection(origin: origin, point: point, target: target == origin ? nil : target)
    }

    /// Soltou: num planeta que aceita, liga e seleciona a ligação nova; num que não aceita, o
    /// balão diz por quê; fora de um planeta (ou no de origem), nada.
    func drop(at point: CGPoint, on target: AgentID?) async {
        guard let origin = connection?.origin else { return }
        cancelDrag()
        guard let target, target != origin else { return }
        await connect(.agent(origin), to: target, at: point)
    }

    func cancelDrag() {
        guard connection != nil else { return }
        connection = nil
        litTargets = []
    }

    /// Liga e seleciona a trajetória nova (o arraste e as ações do VoiceOver). A recusa aparece no
    /// balão, em `point`.
    func connect(_ origin: EmitterID, to target: AgentID, at point: CGPoint = .zero) async {
        if let reason = await linkAndSelect(origin, to: target) { showRefusal(reason, at: point) }
    }

    /// Liga e seleciona a trajetória nova. Devolve o motivo quando não dá. É o que o "Ligar" do
    /// ⌘K usa, que mostra o motivo no próprio painel.
    func linkAndSelect(_ origin: EmitterID, to target: AgentID) async -> String? {
        if let reason = await link(origin, to: target) { return reason }
        if let made = trajectories.first(where: { $0.from == origin && $0.to == target }) { select(trajectory: made.id) }
        return nil
    }

    /// Liga a origem ao destino, levando tudo o que um produz e o outro recebe (e, saindo do Claude
    /// Code, com a condição de 90%). Devolve o motivo quando não dá, ou `nil` se ligou.
    func link(_ origin: EmitterID, to target: AgentID) async -> String? {
        let current = trajectories
        guard let candidate = rules.newTrajectory(from: origin, to: target) else {
            // Sem tipo em comum: a recusa de uma ligação sozinha diz o que cada lado produz e recebe.
            let produced = rules.produces(origin)
            let probe = Trajectory(from: origin, to: target, carries: produced.isEmpty ? [.tick] : produced)
            return rules.refusal(for: probe) ?? "Esses dois não se ligam."
        }
        if let reason = rules.refusal(for: current + [candidate], current: current) { return reason }
        return await send(current + [candidate])
    }

    private func showRefusal(_ text: String, at point: CGPoint) {
        refusal = Refusal(text: text, point: point)
        refusalExpiry?.cancel()
        refusalExpiry = Task { [weak self, window = Self.refusalWindow] in
            try? await Task.sleep(for: window)
            guard !Task.isCancelled else { return }
            self?.refusal = nil
        }
    }

    func dismissRefusal() {
        refusalExpiry?.cancel()
        if refusal != nil { refusal = nil }
    }

    // MARK: Mudar uma trajetória

    func setPaused(_ id: Trajectory.ID, _ isPaused: Bool) async {
        await update(id) { $0.isPaused = isPaused }
    }

    /// `nil` tira a condição. O texto vira uma regra `condition`; mudar o texto mantém o id dela.
    func setCondition(_ id: Trajectory.ID, _ text: String?) async {
        await update(id) { trajectory in
            guard let text, !text.isEmpty else { trajectory.condition = nil; return }
            if var rule = trajectory.condition {
                rule.text = text
                rule.isEnabled = true
                trajectory.condition = rule
            } else {
                trajectory.condition = Rule(kind: .condition, text: text)
            }
        }
    }

    func setBatched(_ id: Trajectory.ID, _ isBatched: Bool) async {
        await update(id) { $0.delivery = isBatched ? .batched(everySeconds: Self.batchSeconds) : .immediate }
    }

    /// Uma mudança por vez: a lista vem do snapshot, e a segunda, montada antes de a primeira
    /// voltar, a desfaria.
    private func update(_ id: Trajectory.ID, _ change: (inout Trajectory) -> Void) async {
        guard !isSending else { return }
        var list = trajectories
        guard let index = list.firstIndex(where: { $0.id == id }) else { return }
        change(&list[index])
        guard list[index] != trajectories[index] else { return }
        notice = await send(list)
        await loadActivity()
    }

    /// Apaga na hora; por 30 s, o Desfazer põe a mesma trajetória de volta no lugar dela.
    func remove(_ id: Trajectory.ID) async {
        let previous = trajectories
        guard !isSending, let index = previous.firstIndex(where: { $0.id == id }) else { return }
        if let reason = await send(previous.filter { $0.id != id }) {
            notice = reason
            return
        }
        selectedTrajectory = nil
        removal = Removal(trajectory: previous[index], index: index)
        removalExpiry?.cancel()
        removalExpiry = Task { [weak self, window = Self.undoWindow] in
            try? await Task.sleep(for: window)
            guard !Task.isCancelled else { return }
            self?.removal = nil
        }
    }

    /// Recoloca só a removida, na lista de agora: o que mudou nesses 30 s fica.
    func undoRemoval() async {
        guard let removal, !isSending else { return }
        var list = trajectories
        if !list.contains(where: { $0.id == removal.trajectory.id }) {
            list.insert(removal.trajectory, at: min(removal.index, list.count))
        }
        if let reason = await send(list) {
            system.notice = reason
            return
        }
        removalExpiry?.cancel()
        self.removal = nil
    }

    /// Manda a lista inteira; devolve o motivo da recusa, ou `nil` se o Helper aceitou.
    private func send(_ list: [Trajectory]) async -> String? {
        isSending = true
        defer { isSending = false }
        do {
            switch try await system.client.send(.setTrajectories(list)) {
            case .ok:
                await system.reload()
                return nil
            case .failure(let message):
                return message
            case .invalid(let issues):
                return issues.map(\.message).joined(separator: " ")
            default:
                return RuntimeClientError.badReply.errorDescription
            }
        } catch {
            return error.localizedDescription
        }
    }

    // MARK: Atividade do dia

    /// Enquanto o inspetor da trajetória está aberto: cada decisão recarrega a fila agrupada e o que
    /// passou pela selecionada, com pelo menos 2 s entre uma carga e outra. Fechado, nada roda.
    func run() async {
        // Assina antes da primeira carga, para não perder decisão entre uma e outra.
        let updates = system.hub.stream()
        await loadActivity()
        for await update in updates {
            switch update {
            case .decisionAppended, .snapshot: scheduleActivity()
            default: break
            }
        }
        pendingActivity?.cancel()
        pendingActivity = nil
    }

    private func scheduleActivity() {
        guard pendingActivity == nil else { return }
        let elapsed = lastActivity.map { ContinuousClock.now - $0 } ?? activityInterval
        let wait = max(.zero, activityInterval - elapsed)
        pendingActivity = Task { [weak self] in
            if wait > .zero { try? await Task.sleep(for: wait) }
            guard !Task.isCancelled, let self else { return }
            self.pendingActivity = nil
            await self.loadActivity()
        }
    }

    func loadActivity() async {
        lastActivity = .now
        guard case .flowActivity(let fresh)? = try? await system.client.send(.flowActivity) else { return }
        activity = fresh
        await loadPassages()
    }

    private func loadPassages() async {
        guard let id = selectedTrajectory else { return }
        guard case .trajectoryActivity(let list)? = try? await system.client.send(.trajectoryActivity(id)), id == selectedTrajectory else { return }
        passages = list
    }

    /// "3 esperando a entrega das 16:30", quando a trajetória agrupada tem fila.
    func pendingLine(for id: Trajectory.ID) -> String? {
        activity.pending[id].map { TrajectoryText.pending($0) }
    }
}
