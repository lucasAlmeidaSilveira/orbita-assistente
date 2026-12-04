import CoreGraphics
import Foundation
import OrbitaCore

/// Saídas fixas do Fluxo. Não são agentes: o runtime as consome por dentro (fase 5, decisão 3).
public enum FlowOutput: String, CaseIterable, Sendable, Hashable {
    case tasks, notifications, notes, widgets

    public init?(kind: PayloadKind) {
        switch kind {
        case .task, .codePrompt: self = .tasks
        case .alert: self = .notifications
        case .summary: self = .notes
        case .metric: self = .widgets
        case .message, .tick: return nil
        }
    }

    public var title: String {
        switch self {
        case .tasks: "Tarefas"
        case .notifications: "Notificações"
        case .notes: "Notas"
        case .widgets: "Widgets"
        }
    }
}

public enum FlowNodeID: Hashable, Sendable {
    case source(SourceID)
    case agent(AgentID)
    case output(FlowOutput)
}

public enum FlowEdgeID: Hashable, Sendable {
    case trajectory(Trajectory.ID)
    case output(AgentID, FlowOutput)
}

/// Geometria do modo Fluxo: uma faixa por órbita, colunas Fontes → agentes por profundidade → Saídas
/// (fase 5, decisões 3, 6 e 7). Os valores vêm de `Fluxo.dc.html`. Pura e `Sendable`: a tela roda
/// fora da main thread e só aplica o resultado.
public struct FlowGraphLayout: Sendable, Equatable {
    public struct Input: Sendable, Equatable {
        /// Os agentes que aparecem (sem os em eclipse quando "Mostrar em eclipse" está desligado).
        public var agents: [AgentManifest]
        /// Todas as trajetórias: as que ligam a um agente escondido somem, mas ainda contam para
        /// decidir se um tipo segue adiante ou vai a uma saída.
        public var trajectories: [Trajectory]
        /// Contagem do dia por linha (decisão 4).
        public var counts: [FlowEdgeID: Int]
        /// Canto superior esquerdo dos cartões que o usuário arrastou.
        public var pinned: [AgentID: CGPoint]
        /// Largura visível, já dividida pelo zoom.
        public var width: CGFloat
        /// Fontes conectadas, que aparecem mesmo sem trajetória: é delas que se arrasta (o Claude
        /// Code, na fase 7). O WhatsApp aparece sempre.
        public var sources: [SourceID]

        public init(
            agents: [AgentManifest], trajectories: [Trajectory], counts: [FlowEdgeID: Int] = [:],
            pinned: [AgentID: CGPoint] = [:], width: CGFloat = FlowGraphLayout.designWidth, sources: [SourceID] = []
        ) {
            self.agents = agents
            self.trajectories = trajectories
            self.counts = counts
            self.pinned = pinned
            self.width = width
            self.sources = sources
        }
    }

    public struct Lane: Sendable, Equatable {
        public let orbit: Orbit
        public let frame: CGRect
        public var isCollapsed: Bool { frame.height <= Tokens.Size.flowLaneCollapsed }
    }

    public struct Node: Sendable, Equatable, Identifiable {
        public let id: FlowNodeID
        public let orbit: Orbit
        public let frame: CGRect
        /// Coluna: 0 é Fontes; de 1 a `depth`, agentes; depois, Saídas.
        public let column: Int

        public var inPort: CGPoint { CGPoint(x: frame.minX, y: frame.midY) }
        public var outPort: CGPoint { CGPoint(x: frame.maxX, y: frame.midY) }
    }

    /// Curva de Bézier cúbica de uma porta de saída a uma de entrada.
    public struct Curve: Sendable, Equatable {
        public let start: CGPoint
        public let control1: CGPoint
        public let control2: CGPoint
        public let end: CGPoint

        public init(start: CGPoint, control1: CGPoint, control2: CGPoint, end: CGPoint) {
            self.start = start
            self.control1 = control1
            self.control2 = control2
            self.end = end
        }

        /// A mesma curva com todos os pontos multiplicados (o zoom da tela).
        public func scaled(by factor: CGFloat) -> Curve {
            func point(_ p: CGPoint) -> CGPoint { CGPoint(x: p.x * factor, y: p.y * factor) }
            return Curve(start: point(start), control1: point(control1), control2: point(control2), end: point(end))
        }

        public func point(at t: CGFloat) -> CGPoint {
            let u = 1 - t
            let a = u * u * u, b = 3 * u * u * t, c = 3 * u * t * t, d = t * t * t
            return CGPoint(
                x: a * start.x + b * control1.x + c * control2.x + d * end.x,
                y: a * start.y + b * control1.y + c * control2.y + d * end.y
            )
        }
    }

    public struct Edge: Sendable, Equatable, Identifiable {
        public let id: FlowEdgeID
        public let from: FlowNodeID
        public let to: FlowNodeID
        public let kinds: Set<PayloadKind>
        public let curve: Curve
        /// "tarefa · 2"; sem contagem quando a linha só leva dado (WhatsApp → Hypatia).
        public let label: String
        /// A contagem do rótulo, quando há.
        public let count: Int?
        public let labelFrame: CGRect
        /// Como no design: a linha da fonte não tem rótulo (é sempre mensagem), e a ligação curta a
        /// uma saída também não (não cabe). Entre agentes, sempre.
        public let showsLabel: Bool
        /// Trajetória pausada, ou um dos agentes em eclipse: tracejado cinza parado.
        public let isPaused: Bool
    }

    public struct Column: Sendable, Equatable {
        public let title: String
        public let centerX: CGFloat
    }

    public let lanes: [Lane]
    public let nodes: [Node]
    public let edges: [Edge]
    public let columns: [Column]
    /// Linha dos títulos das colunas, embaixo da última faixa.
    public let columnTitleY: CGFloat
    public let size: CGSize

    public func node(_ id: FlowNodeID) -> Node? {
        nodes.first { $0.id == id }
    }

    public func edge(_ id: FlowEdgeID) -> Edge? {
        edges.first { $0.id == id }
    }

    // MARK: Medidas do design (880 de largura)

    public static let designWidth: CGFloat = 880
    static let sourceX: CGFloat = 24
    static let firstAgentX: CGFloat = 200
    static let agentPitch: CGFloat = 260
    static let outputGap: CGFloat = 52
    static let trailing: CGFloat = 28
    /// Distância entre cartões numa coluna: 64 de cartão e 24 de respiro.
    static let rowPitch: CGFloat = 88
    static let outputPitch: CGFloat = 56
    static let laneMinimum: CGFloat = 148
    /// Respiro em cima e embaixo da pilha mais alta da faixa (3 cartões dão os 312 do design).
    static let lanePadding: CGFloat = 36
    static let laneGap: CGFloat = 8
    static let titleGap: CGFloat = 8
    static let titleHeight: CGFloat = 14
    static let bottom: CGFloat = 24
    /// Largura de um caractere mono de 10 pt com 0,04 em de espaçamento, e o respiro da pílula.
    static let labelCharacter: CGFloat = 6.4
    static let labelPadding: CGFloat = 16
    /// Folga de cada lado do rótulo numa ligação a uma saída.
    static let labelRoom: CGFloat = 12

    // MARK: Cálculo

    public init(_ input: Input) {
        let agents = input.agents.sorted { ($0.createdAt, $0.id.rawValue) < ($1.createdAt, $1.id.rawValue) }
        let byID = Dictionary(agents.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let visible = Set(byID.keys)

        // Fontes: o WhatsApp sempre (é de onde se arrasta); outra se estiver conectada ou se alguma
        // trajetória sair dela.
        var sources: [SourceID] = [.whatsapp]
        for source in input.sources where source != .system && !sources.contains(source) { sources.append(source) }
        for trajectory in input.trajectories {
            if case .source(let source) = trajectory.from, source != .system, !sources.contains(source) { sources.append(source) }
        }

        let routes = input.trajectories.filter { trajectory in
            guard visible.contains(trajectory.to) else { return false }
            switch trajectory.from {
            case .source(let source): return sources.contains(source)
            case .agent(let id): return visible.contains(id)
            case .lume, .user: return false
            }
        }

        // Profundidade: 1 + a maior entre a dos agentes que alimentam. Ciclo antigo não trava.
        var depth: [AgentID: Int] = [:]
        func depthOf(_ id: AgentID, visiting: Set<AgentID>) -> Int {
            if let known = depth[id] { return known }
            var value = 1
            for route in routes where route.to == id {
                guard case .agent(let feeder) = route.from, !visiting.contains(feeder), feeder != id else { continue }
                value = max(value, depthOf(feeder, visiting: visiting.union([id])) + 1)
            }
            depth[id] = value
            return value
        }
        for agent in agents { _ = depthOf(agent.id, visiting: []) }
        let maxDepth = depth.values.max() ?? 1

        // Saídas: o tipo que o agente produz e que nenhuma trajetória dele leva adiante.
        var outputLinks: [(agent: AgentID, output: FlowOutput, kinds: Set<PayloadKind>)] = []
        for agent in agents {
            let carried = input.trajectories.filter { $0.from == .agent(agent.id) }.reduce(into: Set<PayloadKind>()) { $0.formUnion($1.carries) }
            var grouped: [FlowOutput: Set<PayloadKind>] = [:]
            for kind in agent.outputs where !carried.contains(kind) {
                if let output = FlowOutput(kind: kind) { grouped[output, default: []].insert(kind) }
            }
            for output in FlowOutput.allCases {
                if let kinds = grouped[output] { outputLinks.append((agent.id, output, kinds)) }
            }
        }
        let outputs = FlowOutput.allCases.filter { output in outputLinks.contains { $0.output == output } }

        // Faixa de cada nó: agente pela órbita; fonte pela do primeiro que ela alimenta; saída pela
        // do primeiro que a alimenta. Sem ninguém, a primeira faixa com agente: uma faixa sem
        // agente encolhe (decisão 6), mesmo com o WhatsApp sem ligação.
        let laneOrder = Orbit.allCases
        func rank(_ orbit: Orbit) -> Int { laneOrder.firstIndex(of: orbit) ?? 0 }
        func firstOrbit(_ ids: [AgentID]) -> Orbit? {
            ids.compactMap { byID[$0]?.orbit }.min { rank($0) < rank($1) }
        }
        let fallbackLane = laneOrder.first { orbit in agents.contains { $0.orbit == orbit } } ?? .comunicacao
        var sourceLane: [SourceID: Orbit] = [:]
        for source in sources {
            let consumers = routes.filter { $0.from == .source(source) }.map(\.to)
            sourceLane[source] = firstOrbit(consumers) ?? fallbackLane
        }
        var outputLane: [FlowOutput: Orbit] = [:]
        for output in outputs {
            outputLane[output] = firstOrbit(outputLinks.filter { $0.output == output }.map(\.agent)) ?? fallbackLane
        }

        // Altura das faixas: a maior pilha da faixa, centrada, com respiro; vazia encolhe.
        var laneFrames: [Orbit: CGRect] = [:]
        var y: CGFloat = 0
        for orbit in laneOrder {
            let members = agents.filter { $0.orbit == orbit }
            let tallestColumn = (1...maxDepth).map { column in members.filter { depth[$0.id] == column }.count }.max() ?? 0
            let sourceCount = sources.filter { sourceLane[$0] == orbit }.count
            let outputCount = outputs.filter { outputLane[$0] == orbit }.count
            let stacks = [
                Self.stack(tallestColumn, size: Tokens.Size.flowCard.height, pitch: Self.rowPitch),
                Self.stack(sourceCount, size: Tokens.Size.flowSource.height, pitch: Self.rowPitch),
                Self.stack(outputCount, size: Tokens.Size.flowOutput.height, pitch: Self.outputPitch),
            ]
            let isEmpty = tallestColumn + sourceCount + outputCount == 0
            let height = isEmpty ? Tokens.Size.flowLaneCollapsed : max(Self.laneMinimum, (stacks.max() ?? 0) + 2 * Self.lanePadding)
            laneFrames[orbit] = CGRect(x: 0, y: y, width: 0, height: height)
            y += height + Self.laneGap
        }
        let lanesBottom = y - Self.laneGap

        // Colunas de x.
        let outputX = max(
            Self.firstAgentX + CGFloat(maxDepth - 1) * Self.agentPitch + Tokens.Size.flowCard.width + Self.outputGap,
            input.width - Self.trailing - Tokens.Size.flowOutput.width
        )
        let width = max(input.width, outputX + Tokens.Size.flowOutput.width + Self.trailing)

        // Fontes, primeiro empilhadas no meio da faixa (base para ordenar a primeira coluna).
        var centers: [FlowNodeID: CGFloat] = [:]
        for orbit in laneOrder {
            guard let lane = laneFrames[orbit] else { continue }
            let members = sources.filter { sourceLane[$0] == orbit }
            for (index, source) in members.enumerated() {
                centers[.source(source)] = Self.slot(index, count: members.count, in: lane, size: Tokens.Size.flowSource.height, pitch: Self.rowPitch)
            }
        }

        // Agentes, coluna por coluna: a média de quem alimenta (menos cruzamentos), depois a criação.
        let createdOrder = Dictionary(agents.enumerated().map { ($1.id, $0) }, uniquingKeysWith: { first, _ in first })
        for column in 1...maxDepth {
            for orbit in laneOrder {
                guard let lane = laneFrames[orbit] else { continue }
                let members = agents.filter { $0.orbit == orbit && depth[$0.id] == column }
                let keyed = members.map { agent -> (AgentManifest, CGFloat) in
                    let feeders = routes.filter { $0.to == agent.id }.compactMap { route -> CGFloat? in
                        switch route.from {
                        case .agent(let id): centers[.agent(id)]
                        case .source(let source): centers[.source(source)]
                        case .lume, .user: nil
                        }
                    }
                    return (agent, feeders.isEmpty ? .greatestFiniteMagnitude : feeders.reduce(0, +) / CGFloat(feeders.count))
                }
                let ordered = keyed.sorted { ($0.1, createdOrder[$0.0.id] ?? 0) < ($1.1, createdOrder[$1.0.id] ?? 0) }
                for (index, entry) in ordered.enumerated() {
                    centers[.agent(entry.0.id)] = Self.slot(index, count: ordered.count, in: lane, size: Tokens.Size.flowCard.height, pitch: Self.rowPitch)
                }
            }
        }

        // Fonte e saída se alinham com a média de quem elas ligam na mesma faixa, sem se sobrepor.
        for orbit in laneOrder {
            guard let lane = laneFrames[orbit] else { continue }
            let laneSources = sources.filter { sourceLane[$0] == orbit }
            let wanted = laneSources.map { source -> (FlowNodeID, CGFloat) in
                let ys = routes.filter { $0.from == .source(source) && byID[$0.to]?.orbit == orbit }.compactMap { centers[.agent($0.to)] }
                return (.source(source), ys.isEmpty ? centers[.source(source)] ?? lane.midY : ys.reduce(0, +) / CGFloat(ys.count))
            }
            for (id, center) in Self.spread(wanted, in: lane, size: Tokens.Size.flowSource.height, pitch: Self.rowPitch) { centers[id] = center }

            let laneOutputs = outputs.filter { outputLane[$0] == orbit }
            let targets = laneOutputs.map { output -> (FlowNodeID, CGFloat) in
                let ys = outputLinks.filter { $0.output == output && byID[$0.agent]?.orbit == orbit }.compactMap { centers[.agent($0.agent)] }
                return (.output(output), ys.isEmpty ? lane.midY : ys.reduce(0, +) / CGFloat(ys.count))
            }
            for (id, center) in Self.spread(targets, in: lane, size: Tokens.Size.flowOutput.height, pitch: Self.outputPitch) { centers[id] = center }
        }

        // Nós.
        var nodes: [Node] = []
        for source in sources {
            let size = Tokens.Size.flowSource
            let center = centers[.source(source)] ?? 0
            nodes.append(Node(id: .source(source), orbit: sourceLane[source] ?? .comunicacao,
                              frame: CGRect(x: Self.sourceX, y: center - size.height / 2, width: size.width, height: size.height), column: 0))
        }
        for agent in agents {
            let size = Tokens.Size.flowCard
            let column = depth[agent.id] ?? 1
            let origin = input.pinned[agent.id] ?? CGPoint(
                x: Self.firstAgentX + CGFloat(column - 1) * Self.agentPitch, y: (centers[.agent(agent.id)] ?? 0) - size.height / 2
            )
            nodes.append(Node(id: .agent(agent.id), orbit: agent.orbit, frame: CGRect(origin: origin, size: size), column: column))
        }
        for output in outputs {
            let size = Tokens.Size.flowOutput
            let center = centers[.output(output)] ?? 0
            nodes.append(Node(id: .output(output), orbit: outputLane[output] ?? .comunicacao,
                              frame: CGRect(x: outputX, y: center - size.height / 2, width: size.width, height: size.height), column: maxDepth + 1))
        }
        let frames = Dictionary(nodes.map { ($0.id, $0.frame) }, uniquingKeysWith: { first, _ in first })

        // Linhas: trajetórias na ordem de quem sai e de quem chega, depois as ligações às saídas.
        func position(_ id: FlowNodeID) -> (CGFloat, CGFloat) {
            let frame = frames[id] ?? .zero
            return (frame.minX, frame.minY)
        }
        func emitterNode(_ emitter: EmitterID) -> FlowNodeID? {
            switch emitter {
            case .source(let source): .source(source)
            case .agent(let id): .agent(id)
            case .lume, .user: nil
            }
        }
        struct Pending { let id: FlowEdgeID; let from: FlowNodeID; let to: FlowNodeID; let kinds: Set<PayloadKind>; let count: Int?; let isPaused: Bool }
        var pending: [Pending] = []
        for route in routes {
            guard let from = emitterNode(route.from) else { continue }
            let destination = byID[route.to]
            // Só dado: o destino não dispara pelo que a linha leva (a Hypatia lê as mensagens às sextas).
            let triggers = route.carries.contains { kind in destination?.trigger == .event(kind) }
            var paused = route.isPaused || destination?.isEnabled == false
            if case .agent(let origin) = route.from, byID[origin]?.isEnabled == false { paused = true }
            pending.append(Pending(
                id: .trajectory(route.id), from: from, to: .agent(route.to), kinds: route.carries,
                count: triggers ? input.counts[.trajectory(route.id)] : nil, isPaused: paused
            ))
        }
        pending.sort { lhs, rhs in
            let (l1, l2) = (position(lhs.from), position(lhs.to))
            let (r1, r2) = (position(rhs.from), position(rhs.to))
            return (l1.0, l1.1, l2.0, l2.1) < (r1.0, r1.1, r2.0, r2.1)
        }
        for link in outputLinks {
            pending.append(Pending(
                id: .output(link.agent, link.output), from: .agent(link.agent), to: .output(link.output), kinds: link.kinds,
                count: input.counts[.output(link.agent, link.output)], isPaused: byID[link.agent]?.isEnabled == false
            ))
        }

        var labels: [CGRect] = []
        let obstacles = Array(frames.values)
        var edges: [Edge] = []
        for link in pending {
            guard let start = frames[link.from], let end = frames[link.to] else { continue }
            let curve = Self.curve(from: CGPoint(x: start.maxX, y: start.midY), to: CGPoint(x: end.minX, y: end.midY))
            let text = Self.label(link.kinds, count: link.count)
            let size = CGSize(width: CGFloat(text.count) * Self.labelCharacter + Self.labelPadding, height: Tokens.Size.flowLabel)
            let shows: Bool = switch link.from {
            case .source: false
            // Para uma saída: só com folga, e não quando a linha está parada (agente em eclipse).
            case .agent: if case .output = link.to { !link.isPaused && curve.end.x - curve.start.x >= size.width + 2 * Self.labelRoom } else { true }
            case .output: false
            }
            let frame = Self.labelFrame(on: curve, size: size, avoiding: shows ? labels : [], obstacles: obstacles)
            if shows { labels.append(frame) }
            edges.append(Edge(
                id: link.id, from: link.from, to: link.to, kinds: link.kinds, curve: curve, label: text, count: link.count, labelFrame: frame,
                showsLabel: shows, isPaused: link.isPaused
            ))
        }

        // Tamanho: o que foi calculado mais um cartão arrastado para longe.
        let farthest = nodes.reduce(CGPoint(x: width, y: lanesBottom)) { point, node in
            CGPoint(x: max(point.x, node.frame.maxX + Self.trailing), y: max(point.y, node.frame.maxY))
        }
        let titleY = farthest.y + Self.titleGap
        self.lanes = laneOrder.compactMap { orbit in
            laneFrames[orbit].map { Lane(orbit: orbit, frame: CGRect(x: 0, y: $0.minY, width: farthest.x, height: $0.height)) }
        }
        self.nodes = nodes
        self.edges = edges
        self.columns = [Column(title: "FONTES", centerX: Self.sourceX + Tokens.Size.flowSource.width / 2)]
            + (1...maxDepth).map { Column(title: "AGENTES", centerX: Self.firstAgentX + CGFloat($0 - 1) * Self.agentPitch + Tokens.Size.flowCard.width / 2) }
            + (outputs.isEmpty ? [] : [Column(title: "SAÍDAS", centerX: outputX + Tokens.Size.flowOutput.width / 2)])
        self.columnTitleY = titleY
        self.size = CGSize(width: farthest.x, height: titleY + Self.titleHeight + Self.bottom)
    }

    // MARK: Peças

    /// "tarefa · 2", "tarefa, alerta · 1"; sem contagem, só os tipos.
    public static func label(_ kinds: Set<PayloadKind>, count: Int?) -> String {
        let names = PayloadKind.allCases.filter(kinds.contains).map(\.singularName).joined(separator: ", ")
        guard let count else { return names }
        return "\(names) · \(count)"
    }

    /// Ponto da tela (no espaço da área do grafo, já com o zoom) para o espaço do layout.
    public static func layoutPoint(_ point: CGPoint, zoom: Int) -> CGPoint {
        let scale = CGFloat(max(zoom, 1)) / 100
        return CGPoint(x: point.x / scale, y: point.y / scale)
    }

    /// Curva que sai na horizontal e chega na horizontal. Para trás (cartão arrastado), dá a volta.
    public static func curve(from start: CGPoint, to end: CGPoint) -> Curve {
        let dx = end.x - start.x
        let reach = dx >= 0 ? max(dx / 2, 28) : max(-dx / 2, 60)
        return Curve(
            start: start, control1: CGPoint(x: start.x + reach, y: start.y),
            control2: CGPoint(x: end.x - reach, y: end.y), end: end
        )
    }

    private static func stack(_ count: Int, size: CGFloat, pitch: CGFloat) -> CGFloat {
        count == 0 ? 0 : CGFloat(count - 1) * pitch + size
    }

    /// Centro do item `index` de uma pilha centrada na faixa.
    private static func slot(_ index: Int, count: Int, in lane: CGRect, size: CGFloat, pitch: CGFloat) -> CGFloat {
        let top = lane.midY - stack(count, size: size, pitch: pitch) / 2
        return top + size / 2 + CGFloat(index) * pitch
    }

    /// Põe cada item o mais perto possível do centro pedido, sem sobrepor e dentro da faixa.
    private static func spread(_ wanted: [(FlowNodeID, CGFloat)], in lane: CGRect, size: CGFloat, pitch: CGFloat) -> [(FlowNodeID, CGFloat)] {
        guard !wanted.isEmpty else { return [] }
        let low = lane.minY + lanePadding + size / 2
        let high = lane.maxY - lanePadding - size / 2
        var placed = wanted.sorted { $0.1 < $1.1 }.map { ($0.0, min(max($0.1, low), max(high, low))) }
        for index in placed.indices.dropFirst() where placed[index].1 < placed[index - 1].1 + pitch {
            placed[index].1 = placed[index - 1].1 + pitch
        }
        // Passou do fundo: sobe tudo o que falta, sem passar do topo.
        if let last = placed.last, last.1 > high {
            let lift = min(last.1 - high, (placed.first?.1 ?? low) - low)
            placed = placed.map { ($0.0, $0.1 - max(lift, 0)) }
        }
        return placed
    }

    /// O meio da curva; se o rótulo bater em outro ou num nó, tenta mais perto das pontas.
    private static func labelFrame(on curve: Curve, size: CGSize, avoiding placed: [CGRect], obstacles: [CGRect]) -> CGRect {
        func frame(at t: CGFloat) -> CGRect {
            let point = curve.point(at: t)
            return CGRect(x: point.x - size.width / 2, y: point.y - size.height / 2, width: size.width, height: size.height)
        }
        for t: CGFloat in [0.5, 0.4, 0.6, 0.3, 0.7] {
            let candidate = frame(at: t)
            let clear = !placed.contains { $0.intersects(candidate) } && !obstacles.contains { $0.intersects(candidate) }
            if clear { return candidate }
        }
        return frame(at: 0.5)
    }
}
