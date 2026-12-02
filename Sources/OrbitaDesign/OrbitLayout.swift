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
    }

    /// Espaço que o texto de um planeta precisa para não ser cortado.
    static let labelRoom: CGFloat = 220

    /// Curvatura das linhas: quase retas a partir das fontes, em arco entre agentes.
    public static let sourceBend: CGFloat = 0.1
    public static let trajectoryBend: CGFloat = 0.3
    /// Quanto o texto ao lado de um planeta sobe em relação ao centro dele (mais com o arco de "pede você").
    public static let labelLift: CGFloat = -12
    public static let labelLiftWaiting: CGFloat = -25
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

    /// Estrela fixa de cada fonte: WhatsApp no alto à esquerda, Sistema embaixo.
    public func sourceAnchor(_ source: SourceID) -> CGPoint {
        switch source {
        case .system: CGPoint(x: 71, y: size.height - 89)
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
