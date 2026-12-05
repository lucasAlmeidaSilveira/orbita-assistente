import CoreGraphics
import OrbitaCore

/// Geometria da tela Órbitas: o Lume no centro, três anéis e os planetas neles. Desenhada em
/// 856×848 (a área do céu numa janela de 1440×900) e escalada com a área disponível. Pura, sem
/// SwiftUI, para ser testável.
public struct OrbitLayout: Sendable, Equatable {
    public static let designSize = CGSize(width: 856, height: 848)
    /// A altura do Lume na área.
    static let centerHeight: CGFloat = 0.5

    /// Semieixos de cada anel, de dentro para fora (rx/ry ≈ 2,1).
    static let ringRadii = [CGSize(width: 150, height: 70), CGSize(width: 270, height: 128), CGSize(width: 390, height: 186)]
    /// Quantos planetas cada anel recebe antes de o seguinte começar.
    static let ringCapacity = [2, 3, 4]
    /// Ângulos de cada vaga, em graus no sentido horário a partir da direita. Os opostos vêm
    /// primeiro, para o anel não pesar de um lado só, e nenhum nome cai em cima de outro.
    static let ringSlots: [[Double]] = [[200, 20], [305, 185, 65], [140, 320, 230, 50]]

    public static var ringCount: Int { ringRadii.count }

    /// Curvatura da linha entre dois planetas, em fração do comprimento; a maior é a da linha que
    /// passaria por cima do Lume.
    static let bend: CGFloat = 0.18
    static let bendAroundLume: CGFloat = 0.5
    /// Até que distância do Lume uma linha reta conta como "por cima dele".
    static let lumeClearance: CGFloat = 64

    public let size: CGSize
    public let scale: CGFloat
    public let center: CGPoint

    public init(size: CGSize) {
        self.size = size
        let fit = min(size.width / Self.designSize.width, size.height / Self.designSize.height)
        scale = min(max(fit, 0.6), 1.4)
        center = CGPoint(x: size.width / 2, y: size.height * Self.centerHeight)
    }

    public func radii(ofRing ring: Int) -> CGSize {
        let base = Self.ringRadii[min(max(ring, 0), Self.ringCount - 1)]
        return CGSize(width: base.width * scale, height: base.height * scale)
    }

    public func ringRect(_ ring: Int) -> CGRect {
        let radii = radii(ofRing: ring)
        return CGRect(x: center.x - radii.width, y: center.y - radii.height, width: radii.width * 2, height: radii.height * 2)
    }

    /// Quantos planetas vão em cada anel. Até nove, os anéis enchem de dentro para fora (2, 3 e
    /// 4), e quem já estava não muda de anel quando chega mais um. Acima disso, os que sobram se
    /// repartem na mesma proporção.
    public static func ringCounts(for count: Int) -> [Int] {
        var counts = [Int](repeating: 0, count: ringCount)
        var left = max(count, 0)
        for ring in 0..<ringCount {
            counts[ring] = min(left, ringCapacity[ring])
            left -= counts[ring]
        }
        while left > 0 {
            // O anel mais vazio em relação ao que comporta; no empate, o de fora.
            let ring = (0..<ringCount).min {
                let a = Double(counts[$0]) / Double(ringCapacity[$0]), b = Double(counts[$1]) / Double(ringCapacity[$1])
                return a == b ? $0 > $1 : a < b
            } ?? ringCount - 1
            counts[ring] += 1
            left -= 1
        }
        return counts
    }

    /// O ângulo do planeta de índice `index` entre `count` do mesmo anel. Dentro do que o anel
    /// comporta, cada um tem a sua vaga; acima, a distribuição é uniforme a partir da primeira.
    public static func angle(ring: Int, index: Int, count: Int) -> Double {
        let slots = ringSlots[ring]
        if count <= slots.count { return slots[index] }
        return (slots[0] + Double(index) * 360 / Double(count)).truncatingRemainder(dividingBy: 360)
    }

    public func position(ring: Int, index: Int, count: Int) -> CGPoint {
        let radians = Self.angle(ring: ring, index: index, count: count) * .pi / 180
        let radii = radii(ofRing: ring)
        return CGPoint(x: center.x + radii.width * cos(radians), y: center.y + radii.height * sin(radians))
    }

    /// Onde fica cada agente, na ordem da equipe (a de criação).
    public func positions(for agents: [AgentID]) -> [AgentID: CGPoint] {
        let counts = Self.ringCounts(for: agents.count)
        var result: [AgentID: CGPoint] = [:]
        var next = 0
        for ring in 0..<Self.ringCount {
            for index in 0..<counts[ring] {
                result[agents[next]] = position(ring: ring, index: index, count: counts[ring])
                next += 1
            }
        }
        return result
    }

    /// Ponto de controle da curva entre dois planetas, afastado do Lume. A linha que passaria por
    /// cima da estrela faz uma volta maior, por cima dela (o nome do Lume fica embaixo).
    public func control(from start: CGPoint, to end: CGPoint) -> CGPoint {
        let middle = CGPoint(x: (start.x + end.x) / 2, y: (start.y + end.y) / 2)
        let dx = end.x - start.x, dy = end.y - start.y
        let length = max(hypot(dx, dy), 1)
        let normal = CGPoint(x: -dy / length, y: dx / length)
        let crossesLume = distanceToCenter(from: start, to: end) < Self.lumeClearance * scale
        let offset = length * (crossesLume ? Self.bendAroundLume : Self.bend)
        let one = CGPoint(x: middle.x + normal.x * offset, y: middle.y + normal.y * offset)
        let other = CGPoint(x: middle.x - normal.x * offset, y: middle.y - normal.y * offset)
        let far = { (point: CGPoint) in hypot(point.x - center.x, point.y - center.y) }
        if abs(far(one) - far(other)) < 1 { return one.y <= other.y ? one : other }
        return far(one) > far(other) ? one : other
    }

    /// A menor distância do Lume ao segmento reto entre os dois pontos.
    private func distanceToCenter(from start: CGPoint, to end: CGPoint) -> CGFloat {
        let dx = end.x - start.x, dy = end.y - start.y
        let squared = dx * dx + dy * dy
        guard squared > 0 else { return hypot(start.x - center.x, start.y - center.y) }
        let along = min(max(((center.x - start.x) * dx + (center.y - start.y) * dy) / squared, 0), 1)
        return hypot(start.x + along * dx - center.x, start.y + along * dy - center.y)
    }

    // MARK: Textos

    /// Onde o texto de um planeta fica em relação à esfera.
    public enum LabelSide: Sendable, Equatable {
        case below, above
    }

    /// Uma curva do céu, para saber por onde os textos não devem passar.
    public struct Curve: Sendable, Equatable {
        public let start: CGPoint
        public let end: CGPoint
        public let control: CGPoint

        public init(start: CGPoint, end: CGPoint, control: CGPoint) {
            self.start = start
            self.end = end
            self.control = control
        }
    }

    /// Distância do centro da esfera ao começo do texto.
    public static let labelDrop = Tokens.Size.planetGraphSelected / 2 + Tokens.Space.s4
    /// Em quantos pontos cada curva é conferida contra o texto.
    static let curveSamples = 32

    /// O retângulo do texto de um planeta em `point`, centrado embaixo ou em cima da esfera.
    public func labelRect(_ side: LabelSide, at point: CGPoint, size label: CGSize) -> CGRect {
        let y = side == .below ? point.y + Self.labelDrop : point.y - Self.labelDrop - label.height
        return CGRect(x: point.x - label.width / 2, y: y, width: label.width, height: label.height)
    }

    /// De que lado da esfera vai o texto de cada planeta: embaixo, a não ser que em cima ele cruze
    /// menos coisa (uma linha, outra esfera, o Lume, outro texto já posto, a borda da área). Os
    /// planetas são resolvidos na ordem dada, e o empate fica embaixo.
    public func labelSides(
        for order: [AgentID], at positions: [AgentID: CGPoint], sizes: [AgentID: CGSize], curves: [Curve]
    ) -> [AgentID: LabelSide] {
        let area = CGRect(origin: .zero, size: size)
        let lume = CGRect(
            x: center.x - Tokens.Size.coronaInner / 2, y: center.y - Tokens.Size.coronaInner / 2,
            width: Tokens.Size.coronaInner, height: Tokens.Size.coronaInner + Tokens.Size.planetNameLine
        )
        let samples = curves.map { curve in
            (0...Self.curveSamples).map { Self.point(from: curve.start, to: curve.end, control: curve.control, at: CGFloat($0) / CGFloat(Self.curveSamples)) }
        }
        var placed: [CGRect] = []
        var sides: [AgentID: LabelSide] = [:]
        for id in order {
            guard let point = positions[id], let label = sizes[id] else { continue }
            func cost(_ side: LabelSide) -> Int {
                let rect = labelRect(side, at: point, size: label)
                var cost = samples.filter { $0.contains(where: rect.contains) }.count
                if !area.contains(rect) { cost += 3 }
                if rect.intersects(lume) { cost += 2 }
                cost += 2 * placed.filter(rect.intersects).count
                for (other, center) in positions where other != id {
                    let radius = Tokens.Size.planetGraph / 2
                    if rect.intersects(CGRect(x: center.x - radius, y: center.y - radius, width: radius * 2, height: radius * 2)) { cost += 2 }
                }
                return cost
            }
            let side: LabelSide = cost(.above) < cost(.below) ? .above : .below
            sides[id] = side
            placed.append(labelRect(side, at: point, size: label))
        }
        return sides
    }

    /// Um ponto da curva de `start` a `end`, com `progress` de 0 a 1.
    public static func point(from start: CGPoint, to end: CGPoint, control: CGPoint, at progress: CGFloat) -> CGPoint {
        let rest = 1 - progress
        return CGPoint(
            x: rest * rest * start.x + 2 * rest * progress * control.x + progress * progress * end.x,
            y: rest * rest * start.y + 2 * rest * progress * control.y + progress * progress * end.y
        )
    }

    /// Poeira de estrelas do fundo, em coordenadas do desenho: (x, y, raio).
    static let starDust: [(CGFloat, CGFloat, CGFloat)] = [
        (40, 60, 1), (590, 30, 0.8), (470, 70, 1.2), (700, 40, 0.8), (830, 150, 1),
        (160, 250, 0.8), (760, 280, 0.8), (840, 560, 1), (60, 640, 1), (250, 700, 0.8),
        (640, 690, 1.2), (30, 420, 0.8), (820, 420, 0.8), (380, 160, 0.8), (560, 620, 0.8),
    ]

    /// A poeira, espalhada pela área atual.
    public var dust: [(center: CGPoint, radius: CGFloat)] {
        Self.starDust.map { x, y, radius in
            (CGPoint(x: x * size.width / Self.designSize.width, y: y * size.height / Self.designSize.height), radius)
        }
    }
}
