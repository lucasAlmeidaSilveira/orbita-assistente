import CoreGraphics
import Foundation
import Testing
import OrbitaCore
import OrbitaDesign
@testable import Orbita

private let draugr = AgentID("draugr")
private let galileo = AgentID("galileo")
private let hypatia = AgentID("hypatia")

@MainActor
private func makeSystem(_ sample: DemoSystem = .flow) async -> (SystemModel, StagedClient) {
    let client = StagedClient(DemoRuntimeClient(sample: sample))
    let system = SystemModel(client: client, retryDelay: .milliseconds(20))
    system.start()
    await eventually { system.connection == .connected && !system.agents.isEmpty }
    return (system, client)
}

/// O Fluxo da demonstração (Draugr ligado ao Kepler), conectado e com o layout calculado.
@MainActor
private func makeFlow() async -> (FlowModel, StagedClient) {
    let (system, client) = await makeSystem()
    let store = UserDefaults(suiteName: "orbita-tests-\(UUID().uuidString)")!
    let flow = FlowModel(system: system, defaults: store, activityInterval: .milliseconds(60))
    await flow.relayout(flow.layoutInput(width: FlowGraphLayout.designWidth))
    return (flow, client)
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
@Suite("Teclado no grafo · Fluxo, pelo modelo")
struct FlowKeyboardTests {
    @Test("As setas andam pelos cartões e saem da trajetória selecionada")
    func arrowsMoveBetweenCards() async throws {
        let (flow, _) = await makeFlow()
        let layout = try #require(flow.layout)
        flow.system.selection = nil
        flow.move(toward: .down)
        #expect(flow.system.selection == layout.cards.first?.id)

        let trajectory = try #require(flow.trajectories.first)
        flow.select(trajectory: trajectory.id)
        flow.move(toward: .right)
        #expect(flow.selectedTrajectory == nil)
        #expect(flow.system.selection == layout.neighbor(of: layout.cards.first?.id, toward: .right))
        flow.system.stop()
    }

    @Test("L abre “Ligar a…” com os destinos compatíveis, na ordem da tela; Enter liga e seleciona a trajetória nova")
    func linkFromKeyboard() async throws {
        let (flow, client) = await makeFlow()
        flow.select(agent: draugr)
        flow.beginLinking()
        let linking = try #require(flow.linking)
        #expect(linking.origin == draugr)
        #expect(Set(linking.targets) == flow.compatibleTargets(for: .agent(draugr)))
        #expect(linking.targets.contains(galileo))
        #expect(!linking.targets.contains(kepler), "o Draugr já alimenta o Kepler")
        #expect(linking.index == 0)

        // ↑ na primeira linha e ↓ na última param.
        flow.moveLinking(-1)
        #expect(flow.linking?.index == 0)
        flow.moveLinking(linking.targets.count + 3)
        #expect(flow.linking?.index == linking.targets.count - 1)
        flow.moveLinking(-(linking.targets.count + 3))

        let target = try #require(flow.linking?.target)
        await flow.confirmLinking()
        #expect(flow.linking == nil)
        let sent = try #require(client.sentTrajectories.last?.last)
        #expect(sent.from == .agent(draugr) && sent.to == target)
        #expect(flow.selected?.from == .agent(draugr))
        #expect(flow.selected?.to == target)
        #expect(flow.refusal == nil)
        flow.system.stop()
    }

    @Test("L num cartão sem destino possível mostra o motivo e não abre a lista")
    func linkWithoutTargets() async throws {
        let (flow, client) = await makeFlow()
        // A Hypatia produz resumo, que ninguém recebe.
        #expect(flow.compatibleTargets(for: .agent(hypatia)).isEmpty)
        flow.select(agent: hypatia)
        flow.beginLinking()
        #expect(flow.linking == nil)
        #expect(flow.refusal?.text == "Nenhum agente aceita uma ligação nova de Hypatia.")
        #expect(client.sentTrajectories.isEmpty)

        // Sem cartão selecionado, L não faz nada.
        flow.dismissRefusal()
        flow.system.selection = nil
        flow.beginLinking()
        #expect(flow.linking == nil && flow.refusal == nil)
        flow.system.stop()
    }

    @Test("L com o cartão selecionado escondido (em eclipse, fora da tela) não abre a lista nem liga")
    func linkFromAHiddenCard() async throws {
        let (flow, client) = await makeFlow()
        await flow.system.setEnabled(draugr, false)
        await eventually { flow.system.status(of: draugr) == .eclipse }
        flow.showsEclipse = false
        await flow.relayout(flow.layoutInput(width: FlowGraphLayout.designWidth))
        #expect(flow.layout?.node(.agent(draugr)) == nil)

        // A seleção é a mesma do Órbitas: o Draugr continua selecionado, sem cartão no Fluxo.
        flow.system.selection = draugr
        flow.beginLinking()
        #expect(flow.linking == nil)
        #expect(flow.refusal == nil)
        await flow.confirmLinking()
        #expect(client.sentTrajectories.isEmpty)

        // De volta à tela, o L abre a lista.
        flow.showsEclipse = true
        await flow.relayout(flow.layoutInput(width: FlowGraphLayout.designWidth))
        flow.beginLinking()
        #expect(flow.linking?.origin == draugr)
        flow.system.stop()
    }

    @Test("Esc fecha o “Ligar a…” sem ligar; outra vez, sai da trajetória e volta ao cartão")
    func escape() async throws {
        let (flow, client) = await makeFlow()
        flow.select(agent: draugr)
        let trajectory = try #require(flow.trajectoriesOfSelection.first)
        flow.select(trajectory: trajectory.id)
        flow.beginLinking()
        #expect(flow.linking != nil)

        flow.cancelKeyboard()
        #expect(flow.linking == nil)
        #expect(flow.selectedTrajectory == trajectory.id)
        flow.cancelKeyboard()
        #expect(flow.selectedTrajectory == nil)
        #expect(flow.system.selection == draugr)
        #expect(client.sentTrajectories.isEmpty)
        flow.system.stop()
    }

    @Test("T passa pelas trajetórias do cartão (as que saem, depois as que chegam) e volta ao cartão")
    func cycleTrajectories() async throws {
        let (flow, _) = await makeFlow()
        flow.select(agent: kepler)
        let list = flow.trajectoriesOfSelection
        #expect(list.count >= 2)
        let outgoing = list.prefix { $0.from == .agent(kepler) }
        #expect(!outgoing.isEmpty)
        #expect(list.dropFirst(outgoing.count).allSatisfy { $0.to == kepler })

        for trajectory in list {
            flow.cycleTrajectory()
            #expect(flow.selectedTrajectory == trajectory.id)
            #expect(flow.system.selection == kepler)
        }
        flow.cycleTrajectory()
        #expect(flow.selectedTrajectory == nil)

        // Cartão sem trajetória: T não faz nada.
        flow.system.selection = nil
        flow.cycleTrajectory()
        #expect(flow.selectedTrajectory == nil)
        flow.system.stop()
    }

    @Test("⌫ remove a trajetória selecionada e oferece o Desfazer; sem trajetória, não remove nada")
    func deleteRemoves() async throws {
        let (flow, client) = await makeFlow()
        flow.select(agent: draugr)
        await flow.removeSelected()
        #expect(client.sentTrajectories.isEmpty)

        let before = flow.trajectories
        flow.cycleTrajectory()
        let id = try #require(flow.selectedTrajectory)
        await flow.removeSelected()
        #expect(flow.trajectories == before.filter { $0.id != id })
        #expect(flow.removal?.trajectory.id == id)
        #expect(flow.selectedTrajectory == nil)

        await flow.undoRemoval()
        #expect(flow.trajectories == before)
        #expect(flow.removal == nil)
        flow.system.stop()
    }

    @Test("Espaço pausa a trajetória selecionada; sem trajetória, pausa o agente do cartão")
    func spaceToggles() async throws {
        let (flow, client) = await makeFlow()
        flow.select(agent: draugr)
        flow.cycleTrajectory()
        let id = try #require(flow.selectedTrajectory)
        await flow.toggleSelected()
        #expect(flow.trajectories.first { $0.id == id }?.isPaused == true)
        #expect(client.enabled.isEmpty)
        await flow.toggleSelected()
        #expect(flow.trajectories.first { $0.id == id }?.isPaused == false)

        flow.cancelKeyboard()
        await flow.toggleSelected()
        #expect(client.enabled.map(\.agent) == [draugr])
        #expect(client.enabled.map(\.isEnabled) == [false])
        flow.system.stop()
    }
}
