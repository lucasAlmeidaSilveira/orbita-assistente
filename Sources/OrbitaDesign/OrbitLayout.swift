import CoreGraphics
import OrbitaCore

/// Geometria da visão de Órbitas. Os valores vêm de `Orbital.dc.html`, desenhado em 880×848,
/// e escalam com a área disponível. Pura, sem SwiftUI, para ser testável.
public struct OrbitLayout: Sendable, Equatable {
    /// Tamanho da área principal no design (janela de 1440×900 sem cabeçalho, navegação e inspetor).
    public static let designSize = CGSize(width: 855, height: 848)
    /// Largura do desenho original, usada só para espalhar a poeira de estrelas.
    static let artboardWidth: CGFloat = 880
    static let designCenter = CGPoint(x: 440, y: 380)

    public let size: CGSize
    public let scale: CGFloat
    public let center: CGPoint

    public init(size: CGSize) {
        self.size = size
        let fit = min(size.width / Self.designSize.width, size.height / Self.designSize.height)
        self.scale = min(max(fit, 0.6), 1.5)
        self.center = CGPoint(
            x: size.width / 2,
            y: size.height * Self.designCenter.y / Self.designSize.height
        )
    }

    /// Semieixos da elipse de cada órbita (rx/ry ≈ 2,1).
    public func radii(for orbit: Orbit) -> CGSize {
        let base: CGSize = switch orbit {
        case .comunicacao: CGSize(width: 150, height: 70)
        case .projetos: CGSize(width: 270, height: 128)
        case .maquina: CGSize(width: 390, height: 186)
        }
        return CGSize(width: base.width * scale, height: base.height * scale)
    }

    public func ringRect(for orbit: Orbit) -> CGRect {
        let radii = radii(for: orbit)
        return CGRect(x: center.x - radii.width, y: center.y - radii.height, width: radii.width * 2, height: radii.height * 2)
    }

    /// Base do nome da órbita, logo acima do topo do anel.
    public func ringLabelAnchor(for orbit: Orbit) -> CGPoint {
        CGPoint(x: center.x, y: center.y - radii(for: orbit).height - 5)
    }

    /// Onde o texto de um planeta fica em relação à esfera.
    public enum LabelSide: Sendable, Equatable {
        /// À direita da esfera.
        case trailing
        /// À esquerda da esfera, quando falta espaço à direita.
        case leading
        /// Embaixo da mira, alinhado à direita (como o Proxima no design).
        case belowTrailing
        /// Embaixo da mira, alinhado à esquerda, quando o planeta está colado na borda esquerda.
        case belowLeading
        /// Em cima da esfera, alinhado à direita: quando os lados e embaixo cruzam outro texto.
        case aboveTrailing
        /// Em cima da esfera, alinhado à esquerda.
        case aboveLeading
    }

    /// Espaço que o texto de um planeta precisa para não ser cortado.
    static let labelRoom: CGFloat = 220

    /// Curvatura das linhas: quase retas a partir das fontes, em arco entre agentes.
    public static let sourceBend: CGFloat = 0.1
    public static let trajectoryBend: CGFloat = 0.3
    /// Quanto o texto ao lado de um planeta sobe em relação ao centro dele (mais com o arco de "pede você").
    public static let labelLift: CGFloat = -12
    public static let labelLiftWaiting: CGFloat = -25
    /// Tamanho do texto de um planeta quando não vem medido (`PlanetLabelMetrics`): o de uma linha
    /// de estado longa, como "● REDATOR DE PROMPTS · CLAUDE" (192 pt).
    static let labelEstimate = CGSize(width: 190, height: 34)
    /// Quanto o texto embaixo ou em cima passa da esfera para o lado em que se alinha.
    public static let labelShift: CGFloat = Tokens.Space.s24
    /// Busca de lados: quantas tentativas no máximo antes de ficar com a melhor achada.
    static let labelSearchBudget = 20_000

    /// Distância do centro do planeta ao texto ao lado (mais com o arco de "pede você").
    public static func labelReach(isWaiting: Bool) -> CGFloat {
        isWaiting ? Tokens.Size.flare.width / 2 + Tokens.Space.s10 + 1 : Tokens.Size.planetGraph / 2 + Tokens.Space.s8 + 1
    }

    /// Vão entre o centro do planeta e o texto embaixo ou em cima: além da mira no selecionado.
    public static func labelGap(isSelected: Bool) -> CGFloat {
        (isSelected ? Tokens.Size.reticle : Tokens.Size.planetGraph) / 2 + Tokens.Space.s6
    }

    /// Luas do planeta selecionado: ângulo da primeira e passo entre elas, em graus.
    public static let moonStart: Double = -35.5
    public static let moonStep: Double = 38

    /// Ao lado da esfera; embaixo quando o planeta está selecionado (a mira ocupa os lados).
    public func labelSide(for point: CGPoint, isSelected: Bool) -> LabelSide {
        if isSelected {
            return point.x < Self.labelRoom ? .belowLeading : .belowTrailing
        }
        if point.x > size.width - Self.labelRoom { return .leading }
        // Sem espaço à esquerda, o texto vai embaixo do planeta em vez de sair da área.
        let hasRoomBefore = point.x >= Self.labelRoom
        // À esquerda do Lume e na altura dele, o texto à direita passaria por cima da estrela.
        let clearance = Self.lumeClearance
        let crossesLume = point.x < center.x
            && point.x + Self.labelRoom > center.x - clearance.width
            && abs(point.y - center.y) < clearance.height
        guard crossesLume else { return .trailing }
        return hasRoomBefore ? .leading : .belowLeading
    }

    /// Onde fica o texto de um planeta em `point`, com o tamanho dado (por padrão, o estimado).
    func labelRect(
        _ side: LabelSide, at point: CGPoint, isSelected: Bool = false, isWaiting: Bool = false,
        size label: CGSize = Self.labelEstimate
    ) -> CGRect {
        let reach = Self.labelReach(isWaiting: isWaiting)
        let lift = isWaiting ? Self.labelLiftWaiting : Self.labelLift
        let gap = Self.labelGap(isSelected: isSelected)
        let origin: CGPoint = switch side {
        case .trailing: CGPoint(x: point.x + reach, y: point.y + lift)
        case .leading: CGPoint(x: point.x - reach - label.width, y: point.y + lift)
        case .belowTrailing: CGPoint(x: point.x + Self.labelShift - label.width, y: point.y + gap)
        case .belowLeading: CGPoint(x: point.x - Self.labelShift, y: point.y + gap)
        case .aboveTrailing: CGPoint(x: point.x + Self.labelShift - label.width, y: point.y - gap - label.height)
        case .aboveLeading: CGPoint(x: point.x - Self.labelShift, y: point.y - gap - label.height)
        }
        return CGRect(origin: origin, size: label)
    }

    /// O que o texto de um planeta não deve cobrir: a esfera (com o arco de "pede você" ou a mira).
    func planetBox(at point: CGPoint, isSelected: Bool = false, isWaiting: Bool = false) -> CGRect {
        let size: CGSize = if isSelected {
            CGSize(width: Tokens.Size.reticle, height: Tokens.Size.reticle)
        } else if isWaiting {
            CGSize(width: Tokens.Size.flare.width, height: Tokens.Size.planetGraph)
        } else {
            CGSize(width: Tokens.Size.planetGraph, height: Tokens.Size.planetGraph)
        }
        return CGRect(x: point.x - size.width / 2, y: point.y - size.height / 2, width: size.width, height: size.height)
    }

    /// Área do nome de cada anel, desenhado com a base em `ringLabelAnchor`.
    var ringLabelBoxes: [CGRect] {
        Orbit.allCases.compactMap { orbit in
            guard let size = PlanetLabelMetrics.ringLabelSizes[orbit] else { return nil }
            let anchor = ringLabelAnchor(for: orbit)
            return CGRect(x: anchor.x - size.width / 2, y: anchor.y - size.height, width: size.width, height: size.height)
        }
    }

    /// Área do Lume que nenhum texto cruza: a coroa e, embaixo dela, o nome.
    var lumeBox: CGRect {
        let radius = Tokens.Size.coronaOuter / 2
        return CGRect(x: center.x - radius, y: center.y - radius, width: radius * 2, height: radius * 2 + Tokens.Size.planetNameLine)
    }

    /// Tamanho do texto de um planeta com a linha de estado inteira ("● ESCUTA WHATSAPP · CLAUDE")
    /// e com ela curta ("● EM ÓRBITA").
    public struct LabelSizes: Sendable, Equatable {
        public let full: CGSize
        public let compact: CGSize

        public init(full: CGSize, compact: CGSize) {
            self.full = full
            self.compact = compact
        }
    }

    /// O texto de cada planeta: o lado e as órbitas em que a linha de estado vai curta.
    public struct PlanetLabels: Sendable, Equatable {
        public let sides: [AgentID: LabelSide]
        /// Órbitas cheias demais para o texto inteiro: a linha mostra só o estado, sem a função.
        public let compactOrbits: Set<Orbit>
    }

    /// Lado e tamanho do texto de cada planeta. Se o texto inteiro cruza, a linha de estado fica
    /// curta numa órbita de cada vez, da mais cheia para a menos cheia (no empate, a de dentro),
    /// até nada cruzar. A escolha das órbitas não olha a seleção: clicar num planeta não muda o
    /// texto dos outros. Sem cruzamento com o texto inteiro, nada muda (a composição do design).
    public func planetLabels(
        for positions: [AgentID: CGPoint], orbits: [AgentID: Orbit], sizes: [AgentID: LabelSizes],
        selected: AgentID? = nil, waiting: Set<AgentID> = []
    ) -> PlanetLabels {
        let crowded = Orbit.allCases
            .map { orbit in (orbit, orbits.values.filter { $0 == orbit }.count) }
            .filter { $0.1 > 0 }
            .sorted { $0.1 != $1.1 ? $0.1 > $1.1 : (Orbit.allCases.firstIndex(of: $0.0) ?? 0) < (Orbit.allCases.firstIndex(of: $1.0) ?? 0) }
            .map(\.0)
        func measured(_ compact: Set<Orbit>) -> [AgentID: CGSize] {
            sizes.reduce(into: [:]) { result, entry in
                let isCompact = orbits[entry.key].map(compact.contains) ?? false
                result[entry.key] = isCompact ? entry.value.compact : entry.value.full
            }
        }
        var chosen: (compact: Set<Orbit>, crossings: Int)?
        for count in 0...crowded.count {
            let compact = Set(crowded.prefix(count))
            let crossings = search(positions, sizes: measured(compact), selected: nil, waiting: waiting).crossings
            if chosen == nil || crossings < chosen!.crossings { chosen = (compact, crossings) }
            if crossings == 0 { break }
        }
        let compact = chosen?.compact ?? []
        let sides = search(positions, sizes: measured(compact), selected: selected, waiting: waiting).sides
        return PlanetLabels(sides: sides, compactOrbits: compact)
    }

    /// Lado do texto de cada planeta sem um texto cruzar outro, uma esfera, o Lume ou o nome de um
    /// anel, nem sair da área. A primeira escolha é a de `labelSide` (a composição do design); se ela cruza, tenta o
    /// outro lado e depois embaixo e em cima, voltando atrás quando preciso. O selecionado fica
    /// embaixo da mira, de um lado ou do outro; em cima só quando embaixo cobre uma esfera, o
    /// Lume, o nome de um anel ou sai da área. Com planetas demais para caber, fica a escolha com
    /// menos cruzamentos.
    /// - Parameter sizes: o tamanho medido de cada texto; sem medida, vale `labelEstimate`.
    public func labelSides(
        for positions: [AgentID: CGPoint], sizes: [AgentID: CGSize] = [:],
        selected: AgentID? = nil, waiting: Set<AgentID> = []
    ) -> [AgentID: LabelSide] {
        search(positions, sizes: sizes, selected: selected, waiting: waiting).sides
    }

    private func search(
        _ positions: [AgentID: CGPoint], sizes: [AgentID: CGSize], selected: AgentID?, waiting: Set<AgentID>
    ) -> (sides: [AgentID: LabelSide], crossings: Int) {
        let boxes = positions.map { id, point in
            (id, planetBox(at: point, isSelected: id == selected, isWaiting: waiting.contains(id)))
        }
        // O selecionado primeiro, depois os de dentro: são os mais apertados.
        let order = positions.keys.sorted {
            let a = $0 == selected ? -1 : hypot(positions[$0]!.x - center.x, positions[$0]!.y - center.y)
            let b = $1 == selected ? -1 : hypot(positions[$1]!.x - center.x, positions[$1]!.y - center.y)
            return (a, $0.rawValue) < (b, $1.rawValue)
        }
        let area = CGRect(origin: .zero, size: size)
        let lume = lumeBox
        let rings = ringLabelBoxes
        // Cada opção já com o que cruza sozinha (sair da área, o Lume, as esferas): isso não muda
        // com a escolha dos outros, então é contado uma vez. Na busca só falta comparar os textos.
        let options: [[Option]] = order.map { id in
            let point = positions[id]!
            let isSelected = id == selected
            let sides: [LabelSide] = if isSelected {
                labelSide(for: point, isSelected: true) == .belowTrailing
                    ? [.belowTrailing, .belowLeading, .aboveTrailing, .aboveLeading]
                    : [.belowLeading, .belowTrailing, .aboveLeading, .aboveTrailing]
            } else {
                labelPreferences(for: point)
            }
            let options = sides.map { side in
                let rect = labelRect(
                    side, at: point, isSelected: isSelected, isWaiting: waiting.contains(id),
                    size: sizes[id] ?? Self.labelEstimate
                )
                var cost = area.contains(rect) ? 0 : 1
                if lume.overlaps(rect) { cost += 1 }
                cost += rings.filter { $0.overlaps(rect) }.count
                for (other, box) in boxes where other != id && box.overlaps(rect) { cost += 1 }
                return Option(side: side, rect: rect, cost: cost)
            }
            guard isSelected else { return options }
            // Em cima da mira só quando embaixo já cruza sozinho: o que não cruza vem antes, na
            // ordem do design.
            return options.enumerated()
                .sorted { ($0.element.cost, $0.offset) < ($1.element.cost, $1.offset) }
                .map(\.element)
        }

        var chosen = [Int](repeating: 0, count: order.count)
        var rects = [CGRect](repeating: .zero, count: order.count)
        var best: (choice: [Int], crossings: Int)?
        var budget = Self.labelSearchBudget
        func search(_ index: Int, _ total: Int) {
            budget -= 1
            if let best, total >= best.crossings { return }
            if index == order.count {
                best = (chosen, total)
                return
            }
            for (number, option) in options[index].enumerated() {
                guard budget > 0 || best == nil else { return }
                var cost = total + option.cost
                if let best, cost >= best.crossings { continue }
                for placed in 0..<index where rects[placed].overlaps(option.rect) { cost += 1 }
                chosen[index] = number
                rects[index] = option.rect
                search(index + 1, cost)
                if best?.crossings == 0 { return }
            }
        }
        search(0, 0)
        var result: [AgentID: LabelSide] = [:]
        for (index, id) in order.enumerated() {
            result[id] = options[index][best?.choice[index] ?? 0].side
        }
        return (result, best?.crossings ?? 0)
    }

    private struct Option {
        let side: LabelSide
        let rect: CGRect
        let cost: Int
    }

    /// Ordem de preferência dos lados para o texto de um planeta fora da seleção.
    private func labelPreferences(for point: CGPoint) -> [LabelSide] {
        let first = labelSide(for: point, isSelected: false)
        let isRight = point.x >= center.x
        let below: [LabelSide] = isRight ? [.belowTrailing, .belowLeading] : [.belowLeading, .belowTrailing]
        let above: [LabelSide] = isRight ? [.aboveTrailing, .aboveLeading] : [.aboveLeading, .aboveTrailing]
        let vertical = point.y >= center.y ? below + above : above + below
        let rest = [first == .trailing ? LabelSide.leading : .trailing] + vertical
        return [first] + rest.filter { $0 != first }
    }

    /// Meia largura e meia altura da área do Lume (coroa e nome) que o texto de um planeta não cruza.
    static let lumeClearance = CGSize(
        width: Tokens.Size.coronaOuter / 2,
        height: Tokens.Size.coronaOuter / 2 + Tokens.Size.planetNameLine
    )

    /// Ângulo (graus, sentido horário a partir da direita) do planeta de índice `index` entre `count` da mesma órbita.
    /// Os ângulos de partida reproduzem a composição do design; até cinco planetas os passos fixos
    /// espalham sem sobrepor, e acima disso a distribuição é uniforme.
    public static func angle(orbit: Orbit, index: Int, count: Int) -> Double {
        let start: Double = switch orbit {
        case .comunicacao: 182
        case .projetos: 305
        case .maquina: 145
        }
        guard count <= 5 else { return (start + Double(index) * 360 / Double(count)).truncatingRemainder(dividingBy: 360) }
        // Comunicação: o terceiro vai embaixo do Lume (o Draugr de `lancar-3.png`). Projetos: o
        // segundo (o Galileo) sobe para o alto à esquerda, longe do primeiro planeta da órbita Máquina.
        let offsets: [Double] = orbit == .projetos ? [0, 300, 212, 106, 160] : [0, 212, 268, 106, 320]
        return (start + offsets[index]).truncatingRemainder(dividingBy: 360)
    }

    public func position(orbit: Orbit, index: Int, count: Int) -> CGPoint {
        let radians = Self.angle(orbit: orbit, index: index, count: count) * .pi / 180
        let radii = radii(for: orbit)
        return CGPoint(x: center.x + radii.width * cos(radians), y: center.y + radii.height * sin(radians))
    }

    /// Posição de cada agente. Dentro de uma órbita a ordem é a de criação, para o planeta
    /// não mudar de lugar quando o manifesto é editado.
    public func positions(for agents: [AgentManifest]) -> [AgentID: CGPoint] {
        var result: [AgentID: CGPoint] = [:]
        for orbit in Orbit.allCases {
            let members = agents
                .filter { $0.orbit == orbit }
                .sorted { ($0.createdAt, $0.id.rawValue) < ($1.createdAt, $1.id.rawValue) }
            for (index, agent) in members.enumerated() {
                result[agent.id] = position(orbit: orbit, index: index, count: members.count)
            }
        }
        return result
    }

    /// Estrela fixa de cada fonte: WhatsApp no alto à esquerda; Claude Code (fase 7) embaixo, no
    /// canto que era do Sistema (`Orbital.dc.html`), livre desde que essa fonte saiu na fase 5.
    public func sourceAnchor(_ source: SourceID) -> CGPoint {
        switch source {
        case .claudeCode, .system: CGPoint(x: 71, y: size.height - 89)
        default: CGPoint(x: 69, y: 101)
        }
    }

    /// Ponto de controle da curva entre dois pontos, afastado do Lume em `bend` × comprimento.
    public func control(from start: CGPoint, to end: CGPoint, bend: CGFloat) -> CGPoint {
        let middle = CGPoint(x: (start.x + end.x) / 2, y: (start.y + end.y) / 2)
        let dx = end.x - start.x
        let dy = end.y - start.y
        let length = max(hypot(dx, dy), 1)
        let normal = CGPoint(x: -dy / length, y: dx / length)
        let offset = length * bend
        let candidate = CGPoint(x: middle.x + normal.x * offset, y: middle.y + normal.y * offset)
        let opposite = CGPoint(x: middle.x - normal.x * offset, y: middle.y - normal.y * offset)
        let distance = { (point: CGPoint) in hypot(point.x - center.x, point.y - center.y) }
        return distance(candidate) >= distance(opposite) ? candidate : opposite
    }

    /// Poeira de estrelas do fundo, em coordenadas do design: (x, y, raio).
    static let starDust: [(CGFloat, CGFloat, CGFloat)] = [
        (40, 60, 1), (220, 30, 0.8), (470, 70, 1.2), (700, 40, 0.8), (850, 150, 1),
        (160, 250, 0.8), (760, 280, 0.8), (860, 560, 1), (60, 640, 1), (250, 700, 0.8),
        (640, 690, 1.2), (30, 420, 0.8), (820, 420, 0.8), (380, 160, 0.8), (560, 620, 0.8),
    ]

    /// Poeira escalada para a área atual.
    public var dust: [(center: CGPoint, radius: CGFloat)] {
        Self.starDust.map { x, y, radius in
            (CGPoint(x: x * size.width / Self.artboardWidth, y: y * size.height / Self.designSize.height), radius)
        }
    }
}

private extension CGRect {
    /// Cruza com área: encostar na borda não conta.
    func overlaps(_ other: CGRect) -> Bool {
        minX < other.maxX && other.minX < maxX && minY < other.maxY && other.minY < maxY
    }
}
