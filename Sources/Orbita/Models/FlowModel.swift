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

    /// "Ligar a…" aberto pelo teclado (L): o cartão de origem e os destinos que aceitam a ligação.
    struct Linking: Equatable {
        let origin: AgentID
        let targets: [AgentID]
        var index = 0

        var target: AgentID { targets[index] }
    }

    private(set) var layout: FlowGraphLayout?
    private(set) var linking: Linking?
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
    /// Os limites do Claude Code: com a fonte conectada, o nó dela aparece no Fluxo.
    @ObservationIgnored let plan: PlanUsageModel?
    /// As preferências desta sessão (as de verdade, ou as descartáveis da demonstração).
    @ObservationIgnored let defaults: UserDefaults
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

    init(system: SystemModel, plan: PlanUsageModel? = nil, defaults: UserDefaults = .standard, activityInterval: Duration = .seconds(2)) {
        self.system = system
        self.plan = plan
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

    /// Fontes conectadas além do WhatsApp (que aparece sempre): o Claude Code, com a fonte ligada.
    var connectedSources: [SourceID] {
        plan?.state.isConnected == true ? [.claudeCode] : []
    }

    /// O que entra no layout. A tela passa a largura visível já dividida pelo zoom.
    func layoutInput(width: CGFloat) -> FlowGraphLayout.Input {
        let agents = showsEclipse ? system.agents : system.agents.filter(\.isEnabled)
        return FlowGraphLayout.Input(
            agents: agents, trajectories: trajectories, counts: counts, pinned: pinned, width: width, sources: connectedSources
        )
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
        linking = nil
        selectedTrajectory = nil
        system.selection = id
    }

    func select(trajectory id: Trajectory.ID) {
        linking = nil
        selectedTrajectory = id
    }

    // MARK: Teclado (fase 6)

    /// A seta: a seleção vai para o cartão vizinho, pela posição (`FlowGraphLayout.neighbor`).
    func move(toward direction: GraphDirection) {
        guard let layout, let next = layout.neighbor(of: system.selection, toward: direction) else { return }
        select(agent: next)
    }

    /// Espaço: pausa ou retoma a trajetória selecionada; sem trajetória, o agente do cartão.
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

    /// As trajetórias do cartão selecionado: primeiro as que saem dele, depois as que chegam.
    var trajectoriesOfSelection: [Trajectory] {
        guard let id = system.selection else { return [] }
        return trajectories.filter { $0.from == .agent(id) } + trajectories.filter { $0.to == id && $0.from != .agent(id) }
    }

    /// T: passa pelas trajetórias do cartão selecionado; depois da última, volta ao cartão.
    func cycleTrajectory() {
        linking = nil
        let list = trajectoriesOfSelection
        guard !list.isEmpty else { return }
        guard let current = list.firstIndex(where: { $0.id == selectedTrajectory }) else {
            selectedTrajectory = list[0].id
            return
        }
        selectedTrajectory = current + 1 < list.count ? list[current + 1].id : nil
    }

    /// Esc: fecha o "Ligar a…"; sem ele, sai da trajetória e volta ao cartão.
    func cancelKeyboard() {
        if linking != nil {
            linking = nil
        } else if refusal != nil {
            dismissRefusal()
        } else {
            selectedTrajectory = nil
        }
    }

    /// L: abre "Ligar a…" no cartão selecionado, com os destinos na ordem em que aparecem na tela.
    /// Sem destino possível, o balão de recusa diz por quê.
    func beginLinking() {
        guard let id = system.selection, let origin = agent(id), system.connection == .connected else { return }
        // A lista abre ao lado do cartão. Com ele escondido ("Mostrar em eclipse" desligado) não há
        // onde mostrá-la, e o Enter ligaria sem você ver a quê.
        guard layout?.node(.agent(id)) != nil else { return }
        dismissRefusal()
        let compatible = compatibleTargets(for: .agent(id))
        let shown = layout?.cards.map(\.id) ?? []
        // Os que estão escondidos ("Mostrar em eclipse" desligado) vêm depois, na ordem do sistema.
        let order = shown + system.agents.map(\.id).filter { !shown.contains($0) }
        let targets = order.filter(compatible.contains)
        guard !targets.isEmpty else {
            showRefusal("Nenhum agente aceita uma ligação nova de \(origin.planet).", at: portPoint(of: id))
            return
        }
        linking = Linking(origin: id, targets: targets)
    }

    /// ↑ ↓ no "Ligar a…": para na primeira e na última linha.
    func moveLinking(_ delta: Int) {
        guard var linking else { return }
        linking.index = min(max(linking.index + delta, 0), linking.targets.count - 1)
        self.linking = linking
    }

    /// Enter (ou o clique numa linha) no "Ligar a…": liga e deixa a trajetória nova selecionada.
    func confirmLinking(_ target: AgentID? = nil) async {
        guard let linking else { return }
        self.linking = nil
        await connectAndSelect(.agent(linking.origin), to: target ?? linking.target)
    }

    /// Liga sem arrastar (teclado e ações do VoiceOver): a trajetória nova fica selecionada, e a
    /// recusa aparece no balão, na porta de saída da origem.
    func connectAndSelect(_ origin: EmitterID, to target: AgentID) async {
        guard let reason = await linkAndSelect(origin, to: target) else { return }
        let node: FlowNodeID? = switch origin {
        case .agent(let id): .agent(id)
        case .source(let source): .source(source)
        case .lume, .user: nil
        }
        showRefusal(reason, at: node.flatMap { layout?.node($0)?.outPort } ?? .zero)
    }

    /// Os agentes que aceitam uma ligação nova desta origem, na ordem do sistema. É a lista das
    /// ações "Ligar a…" que cada cartão oferece ao VoiceOver.
    func linkTargets(for origin: EmitterID) -> [AgentManifest] {
        let compatible = compatibleTargets(for: origin)
        return system.agents.filter { compatible.contains($0.id) }
    }

    /// O que a ligação levaria: "tarefa", "mensagem e tarefa".
    func carriesText(from origin: AgentID, to target: AgentID) -> String {
        TrajectoryRules.list(rules.carries(from: .agent(origin), to: target))
    }

    /// Liga e seleciona a trajetória nova. Devolve o motivo quando não dá.
    func linkAndSelect(_ origin: EmitterID, to target: AgentID) async -> String? {
        if let reason = await link(origin, to: target) { return reason }
        if let made = trajectories.first(where: { $0.from == origin && $0.to == target }) { select(trajectory: made.id) }
        return nil
    }

    /// A porta de saída do cartão, em coordenadas do layout: onde o balão de recusa aparece.
    private func portPoint(of id: AgentID) -> CGPoint {
        layout?.node(.agent(id))?.outPort ?? .zero
    }

    // MARK: Ligar

    /// Agentes que aceitariam uma ligação nova desta origem: tipo em comum, sem repetir nem fechar ciclo.
    func compatibleTargets(for origin: EmitterID) -> Set<AgentID> {
        let current = trajectories
        let rules = self.rules
        return Set(system.agents.compactMap { agent in
            guard let candidate = rules.newTrajectory(from: origin, to: agent.id) else { return nil }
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

    /// Liga a origem ao destino, levando tudo o que um produz e o outro recebe (e, saindo do Claude
    /// Code, com a condição de 90%). Devolve o motivo quando não dá, ou `nil` se ligou. É o que o
    /// arraste e o comando "Ligar" do painel usam.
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
