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

@Suite("Arraste de ligar · planeta sob o cursor")
struct PlanetHitTests {
    private let positions = OrbitLayout(size: OrbitLayout.designSize).positions(for: agents)

    @Test("Perto do centro de um planeta, é ele; longe de todos, nenhum")
    func nearestWithinReach() throws {
        let kepler = try #require(positions[id("kepler")])
        #expect(OrbitLayout.planet(at: kepler, in: positions) == id("kepler"))
        #expect(OrbitLayout.planet(at: CGPoint(x: kepler.x + 20, y: kepler.y - 18), in: positions) == id("kepler"))
        #expect(OrbitLayout.planet(at: CGPoint(x: kepler.x + Tokens.Size.linkDropReach + 1, y: kepler.y), in: positions) == nil)
        #expect(OrbitLayout.planet(at: .zero, in: positions) == nil)
        #expect(OrbitLayout.planet(at: kepler, in: [:]) == nil)
    }

    @Test("Entre dois planetas ao alcance, fica o mais perto")
    func closestWins() {
        let close: [AgentID: CGPoint] = [id("a"): CGPoint(x: 100, y: 100), id("b"): CGPoint(x: 130, y: 100)]
        #expect(OrbitLayout.planet(at: CGPoint(x: 112, y: 100), in: close) == id("a"))
        #expect(OrbitLayout.planet(at: CGPoint(x: 118, y: 100), in: close) == id("b"))
        // Empate: a ordem do id decide, e a resposta não muda de uma chamada para outra.
        #expect(OrbitLayout.planet(at: CGPoint(x: 115, y: 100), in: close) == id("a"))
    }
}
