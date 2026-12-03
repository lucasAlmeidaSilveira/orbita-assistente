import CoreGraphics
import Foundation
import Testing
import OrbitaCore
@testable import OrbitaDesign

private func agent(_ planet: String, orbit: Orbit, order: Int) -> AgentManifest {
    let created = Date(timeIntervalSince1970: TimeInterval(order))
    return AgentManifest(
        id: AgentID(planet: planet), planet: planet, planetMeaning: "", role: "Função", summary: "", orbit: orbit,
        trigger: .event(.message), model: ModelRef(provider: .anthropic, model: "claude-haiku-5-5"), outputs: [.task],
        createdAt: created, updatedAt: created
    )
}

/// Três planetas na Comunicação (Proxima, Draugr e Hypatia, da esquerda para a direita), dois em
/// Projetos (Galileo à esquerda, Kepler à direita) e um na Máquina (Vega).
private let agents = [
    agent("Proxima", orbit: .comunicacao, order: 1), agent("Hypatia", orbit: .comunicacao, order: 4),
    agent("Draugr", orbit: .comunicacao, order: 5), agent("Kepler", orbit: .projetos, order: 2),
    agent("Galileo", orbit: .projetos, order: 3), agent("Vega", orbit: .maquina, order: 6),
]

private func id(_ name: String) -> AgentID { AgentID(name) }

/// Todos os planetas a que se chega com as setas, saindo de um.
private func reachable(from start: AgentID, step: (AgentID, GraphDirection) -> AgentID?) -> Set<AgentID> {
    var seen: Set<AgentID> = [start]
    var queue = [start]
    while let current = queue.popLast() {
        for direction in GraphDirection.allCases {
            if let next = step(current, direction), seen.insert(next).inserted { queue.append(next) }
        }
    }
    return seen
}

@Suite("Teclado no grafo · Órbitas")
struct OrbitNavigationTests {
    private func go(_ from: String?, _ direction: GraphDirection, among list: [AgentManifest] = agents) -> String? {
        OrbitLayout.neighbor(of: from.map(id), toward: direction, among: list)?.rawValue
    }

    @Test("Sem seleção, qualquer seta escolhe o primeiro planeta: órbita de dentro, mais à esquerda", arguments: GraphDirection.allCases)
    func firstPlanet(direction: GraphDirection) {
        #expect(go(nil, direction) == "proxima")
        // Seleção que não existe mais (agente apagado) vale como nenhuma.
        #expect(go("sumiu", direction) == "proxima")
        #expect(go(nil, direction, among: []) == nil)
    }

    @Test("← → andam na mesma órbita, pela posição na tela, e dão a volta no fim")
    func sameOrbit() {
        #expect(go("proxima", .right) == "draugr")
        #expect(go("draugr", .right) == "hypatia")
        #expect(go("hypatia", .right) == "proxima")
        #expect(go("proxima", .left) == "hypatia")
        #expect(go("hypatia", .left) == "draugr")
        #expect(go("galileo", .right) == "kepler")
        #expect(go("kepler", .right) == "galileo")
        // Sozinho na órbita, fica onde está.
        #expect(go("vega", .left) == "vega")
        #expect(go("vega", .right) == "vega")
    }

    @Test("→ e ← são o inverso um do outro, e a volta completa passa por todos uma vez")
    func ringIsACycle() {
        for start in agents {
            let next = OrbitLayout.neighbor(of: start.id, toward: .right, among: agents)
            #expect(OrbitLayout.neighbor(of: next, toward: .left, among: agents) == start.id)

            let members = agents.filter { $0.orbit == start.orbit }
            var visited: [AgentID] = []
            var current: AgentID? = start.id
            for _ in members {
                current = OrbitLayout.neighbor(of: current, toward: .right, among: agents)
                if let current { visited.append(current) }
            }
            #expect(Set(visited) == Set(members.map(\.id)))
            #expect(visited.last == start.id)
        }
    }

    @Test("↑ sobe para a órbita de fora e ↓ desce para a de dentro, no planeta mais perto na tela")
    func betweenOrbits() {
        #expect(go("proxima", .up) == "galileo")
        #expect(go("hypatia", .up) == "kepler")
        #expect(go("draugr", .up) == "galileo")
        #expect(go("galileo", .up) == "vega")
        #expect(go("kepler", .up) == "vega")
        #expect(go("vega", .down) == "galileo")
        #expect(go("galileo", .down) == "proxima")
        #expect(go("kepler", .down) == "hypatia")
    }

    @Test("Na última órbita com planeta, ↑ e ↓ param")
    func stopsAtTheEdge() {
        #expect(go("vega", .up) == "vega")
        #expect(go("proxima", .down) == "proxima")
        #expect(go("draugr", .down) == "draugr")
    }

    @Test("Órbita vazia é pulada")
    func skipsEmptyOrbit() {
        let two = [agents[0], agents[5]]
        #expect(go("proxima", .up, among: two) == "vega")
        #expect(go("vega", .down, among: two) == "proxima")
    }

    @Test("De qualquer planeta se chega a todos os outros só com as setas")
    func everyPlanetIsReachable() {
        for start in agents {
            let found = reachable(from: start.id) { OrbitLayout.neighbor(of: $0, toward: $1, among: agents) }
            #expect(found == Set(agents.map(\.id)))
        }
    }

    @Test("Muitos planetas na mesma órbita: a volta ainda passa por todos")
    func crowdedRing() {
        let crowd = (1...9).map { agent("Planeta\($0)", orbit: .projetos, order: $0) }
        var visited: Set<AgentID> = []
        var current = OrbitLayout.neighbor(of: nil, toward: .right, among: crowd)
        for _ in crowd {
            if let current { visited.insert(current) }
            current = OrbitLayout.neighbor(of: current, toward: .right, among: crowd)
        }
        #expect(visited.count == 9)
    }
}

@Suite("Teclado no grafo · Fluxo")
struct FlowNavigationTests {
    /// Comunicação: Proxima, Hypatia e Draugr empilhados na primeira coluna. Projetos: Kepler na
    /// segunda coluna e Galileo na terceira. Máquina: Vega na primeira coluna, embaixo.
    private let layout = FlowGraphLayout(.init(agents: agents, trajectories: [
        Trajectory(from: .source(.whatsapp), to: id("proxima"), carries: [.message]),
        Trajectory(from: .agent(id("proxima")), to: id("kepler"), carries: [.task]),
        Trajectory(from: .agent(id("kepler")), to: id("galileo"), carries: [.task]),
        Trajectory(from: .source(.whatsapp), to: id("hypatia"), carries: [.message]),
        Trajectory(from: .source(.whatsapp), to: id("draugr"), carries: [.message]),
    ]))

    private func go(_ from: String?, _ direction: GraphDirection) -> String? {
        layout.neighbor(of: from.map(id), toward: direction)?.rawValue
    }

    @Test("Os cartões saem de cima para baixo e da esquerda para a direita; fonte e saída não são cartão")
    func cardsInReadingOrder() {
        #expect(layout.cards.map(\.id.rawValue) == ["proxima", "hypatia", "draugr", "kepler", "galileo", "vega"])
    }

    @Test("Sem seleção, qualquer seta escolhe o primeiro cartão", arguments: GraphDirection.allCases)
    func firstCard(direction: GraphDirection) {
        #expect(go(nil, direction) == "proxima")
        #expect(go("sumiu", direction) == "proxima")
        #expect(FlowGraphLayout(.init(agents: [], trajectories: [])).neighbor(of: nil, toward: direction) == nil)
    }

    @Test("↑ ↓ andam na coluna antes de trocar de coluna")
    func alongTheColumn() {
        #expect(go("proxima", .down) == "hypatia")
        #expect(go("hypatia", .down) == "draugr")
        #expect(go("draugr", .down) == "vega")
        #expect(go("vega", .up) == "draugr")
        #expect(go("draugr", .up) == "hypatia")
        #expect(go("hypatia", .up) == "proxima")
    }

    @Test("← → levam ao cartão mais perto naquele sentido")
    func acrossColumns() {
        #expect(go("proxima", .right) == "kepler")
        #expect(go("draugr", .right) == "kepler")
        #expect(go("vega", .right) == "kepler")
        #expect(go("kepler", .right) == "galileo")
        #expect(go("galileo", .left) == "kepler")
        #expect(go("kepler", .left) == "draugr")
        #expect(go("kepler", .up) == "draugr")
        #expect(go("kepler", .down) == "vega")
    }

    @Test("Sem cartão naquele sentido, a seleção fica onde está")
    func staysAtTheEdge() {
        #expect(go("proxima", .up) == "proxima")
        #expect(go("proxima", .left) == "proxima")
        #expect(go("galileo", .right) == "galileo")
        #expect(go("vega", .down) == "vega")
        // Kepler e Galileo estão na mesma linha: um não fica "acima" do outro.
        #expect(go("galileo", .up) != "kepler")
    }

    @Test("De qualquer cartão se chega a todos os outros só com as setas")
    func everyCardIsReachable() {
        for card in layout.cards {
            let found = reachable(from: card.id) { layout.neighbor(of: $0, toward: $1) }
            #expect(found == Set(agents.map(\.id)))
        }
    }

    @Test("Cartão mudado de lugar: a seta segue a posição nova")
    func followsPinnedPosition() {
        // O Vega arrastado para a direita do Galileo.
        let moved = FlowGraphLayout(.init(agents: agents, trajectories: [], pinned: [id("vega"): CGPoint(x: 980, y: 362)]))
        let galileo = moved.cards.first { $0.id == id("galileo") }
        let vega = moved.cards.first { $0.id == id("vega") }
        if let galileo, let vega, vega.frame.minX > galileo.frame.maxX, abs(vega.frame.midY - galileo.frame.midY) < 1 {
            #expect(moved.neighbor(of: id("galileo"), toward: .right) == id("vega"))
            #expect(moved.neighbor(of: id("vega"), toward: .left) == id("galileo"))
        }
        for card in moved.cards {
            let found = reachable(from: card.id) { moved.neighbor(of: $0, toward: $1) }
            #expect(found.count == moved.cards.count)
        }
    }
}
