import CoreGraphics
import Foundation
import Testing
import OrbitaCore
import OrbitaDesign
@testable import Orbita

private let draugr = AgentID("draugr")
private let galileo = AgentID("galileo")

@MainActor
private func makeSystem(_ sample: DemoSystem = .linked) async -> (SystemModel, StagedClient) {
    let client = StagedClient(DemoRuntimeClient(sample: sample))
    let system = SystemModel(client: client, retryDelay: .milliseconds(20))
    system.start()
    await eventually { system.connection == .connected && !system.agents.isEmpty }
    return (system, client)
}

/// As ligações da demonstração (Draugr ligado ao WhatsApp e ao Kepler), conectadas.
@MainActor
private func makeLinks() async -> (TrajectoryModel, StagedClient) {
    let (system, client) = await makeSystem()
    await eventually { !system.snapshot.trajectories.isEmpty }
    return (TrajectoryModel(system: system, activityInterval: .milliseconds(60)), client)
}

@MainActor
@Suite("Teclado no grafo · Órbitas, pelo modelo")
struct OrbitKeyboardTests {
    @Test("A primeira seta escolhe um planeta; as seguintes andam para o vizinho")
    func arrowsMoveSelection() async {
        let (system, _) = await makeSystem()
        system.selection = nil
        system.move(toward: .right)
        let first = system.selection
        #expect(first == OrbitLayout.neighbor(of: nil, toward: .right, among: system.agents))

        system.move(toward: .right)
        #expect(system.selection == OrbitLayout.neighbor(of: first, toward: .right, among: system.agents))
        system.move(toward: .up)
        #expect(system.selectedAgent?.orbit != system.agents.first { $0.id == first }?.orbit)
        system.stop()
    }

    @Test("Espaço pausa o planeta selecionado e retoma o que está em eclipse: o mesmo `setEnabled` do inspetor")
    func spaceToggles() async {
        let (system, client) = await makeSystem()
        system.selection = proxima
        await system.toggleSelected()
        #expect(client.enabled.map(\.agent) == [proxima])
        #expect(client.enabled.map(\.isEnabled) == [false])
        await eventually { system.status(of: proxima) == .eclipse }

        await system.toggleSelected()
        #expect(client.enabled.map(\.isEnabled) == [false, true])
        await eventually { system.status(of: proxima) == .orbiting }

        // Sem planeta selecionado, nada sai.
        system.selection = nil
        await system.toggleSelected()
        #expect(client.enabled.count == 2)
        system.stop()
    }
}

@MainActor
@Suite("Teclado no grafo · ligações nas Órbitas, pelo modelo")
struct TrajectoryKeyboardTests {
    @Test("As setas saem da ligação selecionada e andam pelos planetas")
    func arrowsLeaveTrajectory() async throws {
        let (links, _) = await makeLinks()
        links.select(agent: draugr)
        links.cycleTrajectory()
        #expect(links.selected != nil)

        links.move(toward: .right)
        #expect(links.selectedTrajectory == nil)
        #expect(links.system.selection == OrbitLayout.neighbor(of: draugr, toward: .right, among: links.system.agents))
        links.system.stop()
    }

    @Test("T passa pelas ligações do planeta (as que saem, depois as que chegam) e volta ao planeta")
    func cycleTrajectories() async throws {
        let (links, _) = await makeLinks()
        links.select(agent: kepler)
        let list = links.trajectoriesOfSelection
        #expect(list.count >= 2)
        let outgoing = list.prefix { $0.from == .agent(kepler) }
        #expect(!outgoing.isEmpty)
        #expect(list.dropFirst(outgoing.count).allSatisfy { $0.to == kepler })

        for trajectory in list {
            links.cycleTrajectory()
            #expect(links.selectedTrajectory == trajectory.id)
            #expect(links.system.selection == kepler)
        }
        links.cycleTrajectory()
        #expect(links.selectedTrajectory == nil)

        // Sem planeta selecionado, T não faz nada.
        links.system.selection = nil
        links.cycleTrajectory()
        #expect(links.selectedTrajectory == nil)
        links.system.stop()
    }

    @Test("⌫ remove a ligação selecionada e oferece o Desfazer; sem ligação, não remove nada")
    func deleteRemoves() async throws {
        let (links, client) = await makeLinks()
        links.select(agent: draugr)
        await links.removeSelected()
        #expect(client.sentTrajectories.isEmpty)

        let before = links.trajectories
        links.cycleTrajectory()
        let id = try #require(links.selectedTrajectory)
        await links.removeSelected()
        #expect(links.trajectories == before.filter { $0.id != id })
        #expect(links.removal?.trajectory.id == id)
        #expect(links.selectedTrajectory == nil)
        #expect(links.system.selection == draugr)

        await links.undoRemoval()
        #expect(links.trajectories == before)
        #expect(links.removal == nil)
        links.system.stop()
    }

    @Test("Espaço pausa a ligação selecionada; sem ligação, pausa o planeta")
    func spaceToggles() async throws {
        let (links, client) = await makeLinks()
        links.select(agent: draugr)
        links.cycleTrajectory()
        let id = try #require(links.selectedTrajectory)
        await links.toggleSelected()
        #expect(links.trajectories.first { $0.id == id }?.isPaused == true)
        #expect(client.enabled.isEmpty)
        await links.toggleSelected()
        #expect(links.trajectories.first { $0.id == id }?.isPaused == false)

        links.cancelKeyboard()
        await links.toggleSelected()
        #expect(client.enabled.map(\.agent) == [draugr])
        #expect(client.enabled.map(\.isEnabled) == [false])
        links.system.stop()
    }

    @Test("Esc fecha o balão da recusa; depois solta a ligação e volta ao planeta; sem nada, deixa a tecla passar")
    func escape() async throws {
        let (links, client) = await makeLinks()
        links.select(agent: draugr)
        let trajectory = try #require(links.trajectoriesOfSelection.first)
        links.select(trajectory: trajectory.id)
        await links.connect(.agent(galileo), to: proxima)
        #expect(links.refusal != nil)

        #expect(links.cancelKeyboard())
        #expect(links.refusal == nil)
        #expect(links.selectedTrajectory == trajectory.id)
        #expect(links.cancelKeyboard())
        #expect(links.selectedTrajectory == nil)
        #expect(links.system.selection == draugr)
        #expect(!links.cancelKeyboard())
        #expect(client.sentTrajectories.isEmpty)
        links.system.stop()
    }
}
