import CoreGraphics
import Foundation
import Observation
import OrbitaCore
import OrbitaDesign

/// Estado do modo Fluxo (fase 5, etapa 6): layout calculado fora da main thread, trajetória
/// selecionada, arraste para ligar, remover com Desfazer, pausar, condição, entrega, zoom e a
/// atividade do dia. Toda mudança vai ao Helper com `setTrajectories` e só aparece depois do `.ok`.
@Observable
@MainActor
final class FlowModel {
    /// Arraste de uma porta de saída, em coordenadas do layout.
    struct Connection: Equatable {
        let origin: EmitterID
        var point: CGPoint
        /// O cartão sob o cursor.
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

    private(set) var layout: FlowGraphLayout?
    private(set) var activity = FlowActivity.empty
    private(set) var passages: [TrajectoryPassage] = []
    private(set) var connection: Connection?
    private(set) var refusal: Refusal?
    private(set) var removal: Removal?
    private(set) var isSending = false
    /// Motivo da última mudança que o Helper recusou (inspetor).
    var notice: String?
    /// Desligado, some com os agentes pausados e as linhas deles.
    var showsEclipse = true
    private(set) var zoom = 100
    private(set) var pinned: [AgentID: CGPoint]

    var selectedTrajectory: Trajectory.ID? {
        didSet {
            guard selectedTrajectory != oldValue else { return }
            passages = []
            notice = nil
            if selectedTrajectory != nil { Task { await loadPassages() } }
        }
    }

    @ObservationIgnored let system: SystemModel
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let activityInterval: Duration
    @ObservationIgnored private var lastActivity: ContinuousClock.Instant?
    @ObservationIgnored private var pendingActivity: Task<Void, Never>?
    @ObservationIgnored private var refusalExpiry: Task<Void, Never>?
    @ObservationIgnored private var removalExpiry: Task<Void, Never>?

    static let zoomRange = 50...200
    static let zoomStep = 10
    static let batchSeconds = 900
    static let refusalWindow: Duration = .seconds(4)
    static let undoWindow: Duration = .seconds(30)
    static let positionsKey = "fluxo.posicoes"

    init(system: SystemModel, defaults: UserDefaults = .standard, activityInterval: Duration = .seconds(2)) {
        self.system = system
        self.defaults = defaults
        self.activityInterval = activityInterval
        self.pinned = Self.loadPositions(from: defaults)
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

    /// O que entra no layout. A tela passa a largura visível já dividida pelo zoom.
    func layoutInput(width: CGFloat) -> FlowGraphLayout.Input {
        let agents = showsEclipse ? system.agents : system.agents.filter(\.isEnabled)
        return FlowGraphLayout.Input(agents: agents, trajectories: trajectories, counts: counts, pinned: pinned, width: width)
    }

    /// Contagem do dia por linha (decisão 4). A ligação até uma saída conta só os tipos dela: o
    /// que uma trajetória leva adiante tem a própria linha.
    var counts: [FlowEdgeID: Int] {
        var result: [FlowEdgeID: Int] = [:]
        for trajectory in trajectories {
            result[.trajectory(trajectory.id)] = activity.trajectories[trajectory.id] ?? 0
        }
        for (agent, kinds) in activity.outputs {
            let carried = trajectories.filter { $0.from == .agent(agent) }.reduce(into: Set<PayloadKind>()) { $0.formUnion($1.carries) }
            for (kind, count) in kinds where !carried.contains(kind) {
                guard let output = FlowOutput(kind: kind) else { continue }
                result[.output(agent, output), default: 0] += count
            }
        }
        return result
    }

    /// O que chegou hoje a uma saída, pelas ligações que aparecem.
    func count(of output: FlowOutput) -> Int {
        guard let layout else { return 0 }
        return layout.edges.filter { $0.to == .output(output) }.reduce(0) { total, edge in
            guard case .output(let agent, _) = edge.id else { return total }
            return total + (counts[.output(agent, output)] ?? 0)
        }
    }

    // MARK: Layout

    /// Calcula o layout fora da main thread e aplica o resultado se a entrada ainda vale.
    func relayout(_ input: FlowGraphLayout.Input) async {
        let result = await Task.detached(priority: .userInitiated) { FlowGraphLayout(input) }.value
        guard !Task.isCancelled else { return }
        layout = result
    }

    // MARK: Seleção

    func select(agent id: AgentID) {
        selectedTrajectory = nil
        system.selection = id
    }

    func select(trajectory id: Trajectory.ID) {
        selectedTrajectory = id
    }

    // MARK: Ligar

    /// Agentes que aceitariam uma ligação nova desta origem: tipo em comum, sem repetir nem fechar ciclo.
    func compatibleTargets(for origin: EmitterID) -> Set<AgentID> {
        let current = trajectories
        let rules = self.rules
        return Set(system.agents.compactMap { agent in
            let carries = rules.carries(from: origin, to: agent.id)
            guard !carries.isEmpty else { return nil }
            let candidate = Trajectory(from: origin, to: agent.id, carries: carries)
            return rules.refusal(for: current + [candidate], current: current) == nil ? agent.id : nil
        })
    }

    /// O balão do arraste: o que o cartão sob o cursor aceita.
    var connectionHint: (title: String, detail: String?)? {
        guard let connection else { return nil }
        let target = connection.target
        return FlowText.dropHint(destination: target.map { rules.name(of: $0) }, accepts: target.map { rules.receives($0) } ?? [])
    }

    func drag(from origin: EmitterID, to point: CGPoint) {
        dismissRefusal()
        connection = Connection(origin: origin, point: point, target: card(at: point))
    }

    /// Soltou: numa entrada compatível, liga; numa incompatível, explica; fora de um cartão, nada.
    func drop(at point: CGPoint) async {
        guard let origin = connection?.origin else { return }
        connection = nil
        guard let target = card(at: point) else { return }
        await connect(origin, to: target, at: point)
    }

    func cancelDrag() {
        connection = nil
    }

    func connect(_ origin: EmitterID, to target: AgentID, at point: CGPoint = .zero) async {
        if let reason = await link(origin, to: target) { showRefusal(reason, at: point) }
    }

    /// Liga a origem ao destino, levando tudo o que um produz e o outro recebe. Devolve o motivo
    /// quando não dá, ou `nil` se ligou. É o que o arraste e o comando "Ligar" do painel usam.
    func link(_ origin: EmitterID, to target: AgentID) async -> String? {
        let current = trajectories
        let carries = rules.carries(from: origin, to: target)
        guard !carries.isEmpty else {
            // Sem tipo em comum: a recusa de uma ligação sozinha diz o que cada lado produz e recebe.
            let produced = rules.produces(origin)
            let probe = Trajectory(from: origin, to: target, carries: produced.isEmpty ? [.tick] : produced)
            return rules.refusal(for: probe) ?? "Esses dois não se ligam."
        }
        let candidate = Trajectory(from: origin, to: target, carries: carries)
        if let reason = rules.refusal(for: current + [candidate], current: current) { return reason }
        return await send(current + [candidate])
    }

    /// O cartão cujo corpo (ou a entrada, um pouco à esquerda) está sob o ponto.
    func card(at point: CGPoint) -> AgentID? {
        guard let layout else { return nil }
        let slack = Tokens.Size.flowPort
        for node in layout.nodes {
            guard case .agent(let id) = node.id else { continue }
            if node.frame.insetBy(dx: -slack, dy: 0).contains(point) { return id }
        }
        return nil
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
        refusal = nil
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

    // MARK: Cartões, zoom e eclipse

    /// Arrastou um cartão: a posição vale na hora; vai para o disco quando solta.
    func move(_ id: AgentID, to origin: CGPoint, isFinal: Bool = false) {
        pinned[id] = CGPoint(x: max(0, origin.x.rounded()), y: max(0, origin.y.rounded()))
        if isFinal { savePositions() }
    }

    func autoArrange() {
        pinned = [:]
        savePositions()
    }

    var canZoomIn: Bool { zoom < Self.zoomRange.upperBound }
    var canZoomOut: Bool { zoom > Self.zoomRange.lowerBound }

    func zoomIn() {
        zoom = min(zoom + Self.zoomStep, Self.zoomRange.upperBound)
    }

    func zoomOut() {
        zoom = max(zoom - Self.zoomStep, Self.zoomRange.lowerBound)
    }

    private func savePositions() {
        let plain = pinned.reduce(into: [String: [Double]]()) { $0[$1.key.rawValue] = [Double($1.value.x), Double($1.value.y)] }
        defaults.set(plain, forKey: Self.positionsKey)
    }

    private static func loadPositions(from defaults: UserDefaults) -> [AgentID: CGPoint] {
        guard let plain = defaults.dictionary(forKey: positionsKey) as? [String: [Double]] else { return [:] }
        return plain.reduce(into: [:]) { result, entry in
            guard entry.value.count == 2 else { return }
            result[AgentID(entry.key)] = CGPoint(x: entry.value[0], y: entry.value[1])
        }
    }

    // MARK: Atividade do dia

    /// Fica ouvindo os avisos enquanto o Fluxo está aberto: cada decisão recarrega a atividade,
    /// com pelo menos 2 s entre uma carga e outra.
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
        activity.pending[id].map { FlowText.pending($0) }
    }
}
