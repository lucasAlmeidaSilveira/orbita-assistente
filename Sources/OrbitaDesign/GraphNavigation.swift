import CoreGraphics
import OrbitaCore

/// Uma seta do teclado no grafo do Sistema (fase 6).
public enum GraphDirection: String, Sendable, CaseIterable {
    case left, right, up, down
}

extension OrbitLayout {
    /// O planeta para onde a seta leva no Órbitas.
    ///
    /// - ← →: o vizinho na mesma órbita, pela posição na tela; no fim, dá a volta.
    /// - ↑: sobe para a órbita de fora; ↓: desce para a de dentro. Cai no planeta mais perto
    ///   na tela e para na última órbita com planeta.
    /// - Sem seleção, qualquer seta escolhe o primeiro planeta (órbita de dentro, mais à esquerda).
    ///
    /// A ordem não depende do tamanho da janela: tudo escala junto.
    public static func neighbor(
        of selected: AgentID?, toward direction: GraphDirection, among agents: [AgentManifest]
    ) -> AgentID? {
        let positions = OrbitLayout(size: designSize).positions(for: agents)
        // Órbitas com planeta, de dentro para fora, cada uma da esquerda para a direita.
        let rings: [[AgentID]] = Orbit.allCases.compactMap { orbit in
            let members = agents.filter { $0.orbit == orbit }.map(\.id).sorted { first, second in
                let a = positions[first] ?? .zero
                let b = positions[second] ?? .zero
                return (a.x, a.y, first.rawValue) < (b.x, b.y, second.rawValue)
            }
            return members.isEmpty ? nil : members
        }
        guard let selected, let ring = rings.firstIndex(where: { $0.contains(selected) }),
              let index = rings[ring].firstIndex(of: selected)
        else { return rings.first?.first }

        switch direction {
        case .left, .right:
            let count = rings[ring].count
            return rings[ring][(index + (direction == .right ? 1 : count - 1)) % count]
        case .up, .down:
            let target = ring + (direction == .up ? 1 : -1)
            guard rings.indices.contains(target), let origin = positions[selected] else { return selected }
            return rings[target].min { first, second in
                let a = positions[first].map { hypot($0.x - origin.x, $0.y - origin.y) } ?? .infinity
                let b = positions[second].map { hypot($0.x - origin.x, $0.y - origin.y) } ?? .infinity
                return (a, first.rawValue) < (b, second.rawValue)
            }
        }
    }
}
