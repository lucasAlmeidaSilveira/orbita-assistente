import CoreGraphics
import Foundation
import Testing
import OrbitaCore
import OrbitaDesign
@testable import Orbita

private let draugr = AgentID("draugr")
private let galileo = AgentID("galileo")
private let hypatia = AgentID("hypatia")

/// O Fluxo da demonstração (Draugr ligado ao Kepler), já conectado.
@MainActor
private func makeFlow(
    defaults: UserDefaults? = nil, activityInterval: Duration = .milliseconds(60)
) async -> (FlowModel, StagedClient) {
    let client = StagedClient(DemoRuntimeClient(sample: .flow))
    let system = SystemModel(client: client, retryDelay: .milliseconds(20))
    system.start()
    await eventually { system.connection == .connected && !system.snapshot.trajectories.isEmpty }
    let store = defaults ?? UserDefaults(suiteName: "orbita-tests-\(UUID().uuidString)")!
    return (FlowModel(system: system, defaults: store, activityInterval: activityInterval), client)
}

@MainActor
private func link(_ flow: FlowModel, _ from: AgentID, _ to: AgentID) throws -> Trajectory {
    try #require(flow.trajectories.first { $0.from == .agent(from) && $0.to == to })
}

@MainActor
@Suite("Fluxo · modelo da tela")
struct FlowModelTests {
    @Test("O nó do Claude Code aparece com a fonte conectada; ligar já grava Só quando passar de 90%")
    func claudeCodeNode() async throws {
        var sample = DemoSystem.flow.withClaudeCodeWatch()
        sample.trajectories.removeAll { $0.from == .source(.claudeCode) }
        let client = StagedClient(DemoRuntimeClient(sample: sample))
        let system = SystemModel(client: client, retryDelay: .milliseconds(20))
        let plan = PlanUsageModel(system: system)
        plan.start()
        system.start()
        await eventually { system.connection == .connected && plan.state.isConnected && !system.snapshot.trajectories.isEmpty }
        let flow = FlowModel(system: system, plan: plan, defaults: UserDefaults(suiteName: "orbita-tests-\(UUID().uuidString)")!)

        #expect(flow.connectedSources == [.claudeCode])
        let layout = FlowGraphLayout(flow.layoutInput(width: FlowGraphLayout.designWidth))
        let node = try #require(layout.node(.source(.claudeCode)))
        let whatsapp = try #require(layout.node(.source(.whatsapp)))
        #expect(!node.frame.intersects(whatsapp.frame))
        #expect(flow.compatibleTargets(for: .source(.claudeCode)) == [AgentID("cassini")])

        await flow.connect(.source(.claudeCode), to: AgentID("cassini"))
        let added = try #require(client.sentTrajectories.last?.last)
        #expect(added.from == .source(.claudeCode) && added.carries == [.metric])
        #expect(added.condition?.text == ConditionPreset.above90.rawValue)
        #expect(flow.refusal == nil)

        // Desconectada e sem ligação, o nó some.
        await plan.disconnect()
        await flow.remove(added.id)
        await eventually { !flow.trajectories.contains { $0.from == .source(.claudeCode) } }
        #expect(flow.connectedSources.isEmpty)
        #expect(FlowGraphLayout(flow.layoutInput(width: FlowGraphLayout.designWidth)).node(.source(.claudeCode)) == nil)
        system.stop()
    }

    @Test("Ligar manda a lista inteira com a trajetória nova; a tela muda depois do ok")
    func connectSendsList() async throws {
        let (flow, client) = await makeFlow()
        let before = flow.trajectories
        let targets = flow.compatibleTargets(for: .agent(draugr))
        #expect(targets.contains(galileo))
        #expect(!targets.contains(kepler), "o Draugr já alimenta o Kepler")
        #expect(!targets.contains(proxima), "a Proxima só recebe mensagem")

        await flow.connect(.agent(draugr), to: galileo)

        let sent = try #require(client.sentTrajectories.last)
        #expect(client.sentTrajectories.count == 1)
        #expect(Array(sent.prefix(before.count)) == before)
        let added = try #require(sent.last)
        #expect(added.from == .agent(draugr) && added.to == galileo && added.carries == [.task])
        #expect(added.delivery == .immediate && added.condition == nil && !added.isPaused)
        #expect(flow.trajectories == sent)
        #expect(flow.refusal == nil)
    }

    @Test("Ligação sem tipo em comum ou repetida mostra o motivo e não manda nada")
    func refusalsStayLocal() async throws {
        let (flow, client) = await makeFlow()
        await flow.connect(.agent(galileo), to: proxima, at: CGPoint(x: 10, y: 20))
        #expect(flow.refusal == FlowModel.Refusal(text: "Galileo produz prompt; Proxima só recebe mensagem.", point: CGPoint(x: 10, y: 20)))

        await flow.connect(.agent(draugr), to: kepler)
        #expect(flow.refusal?.text == "Draugr já alimenta Kepler.")
        #expect(client.sentTrajectories.isEmpty)

        flow.dismissRefusal()
        #expect(flow.refusal == nil)
    }

    @Test("Recusa do Helper aparece no balão e a lista fica como estava")
    func helperRefusal() async throws {
        let (flow, client) = await makeFlow()
        let before = flow.trajectories
        client.refusesTrajectories = true
        await flow.connect(.agent(draugr), to: galileo)
        #expect(flow.refusal?.text == "Trajetórias recusadas no teste.")
        #expect(flow.trajectories == before)
    }

    @Test("Arrastar da porta e soltar na entrada liga; soltar no vazio não faz nada")
    func dragAndDrop() async throws {
        let (flow, client) = await makeFlow()
        await flow.relayout(flow.layoutInput(width: FlowGraphLayout.designWidth))
        let layout = try #require(flow.layout)
        let target = try #require(layout.node(.agent(galileo)))
        let port = CGPoint(x: target.inPort.x - 2, y: target.inPort.y)

        flow.drag(from: .agent(draugr), to: CGPoint(x: 10, y: layout.size.height - 2))
        #expect(flow.connection?.target == nil)
        #expect(flow.connectionHint?.title == "Solte numa entrada para conectar")
        await flow.drop(at: CGPoint(x: 10, y: layout.size.height - 2))
        #expect(flow.connection == nil)
        #expect(client.sentTrajectories.isEmpty)

        flow.drag(from: .agent(draugr), to: port)
        #expect(flow.connection?.target == galileo)
        #expect(flow.connectionHint?.detail == "Galileo aceita: tarefa")
        await flow.drop(at: port)
        #expect(flow.connection == nil)
        #expect(flow.trajectories.contains { $0.from == .agent(draugr) && $0.to == galileo })
    }

    @Test("Remover apaga na hora; Desfazer devolve a mesma trajetória, com a condição")
    func removeAndUndo() async throws {
        let (flow, _) = await makeFlow()
        let removed = try link(flow, draugr, kepler)
        flow.select(trajectory: removed.id)

        await flow.remove(removed.id)
        #expect(!flow.trajectories.contains { $0.id == removed.id })
        #expect(flow.selectedTrajectory == nil)
        #expect(flow.removal != nil)

        // Uma ligação feita nesses 30 s continua depois do Desfazer.
        await flow.connect(.agent(draugr), to: galileo)
        let added = try link(flow, draugr, galileo)

        await flow.undoRemoval()
        #expect(flow.trajectories.first { $0.id == removed.id } == removed)
        #expect(flow.trajectories.contains { $0.id == added.id })
        #expect(flow.removal == nil)
    }

    @Test("Condição, entrega e pausa mudam a trajetória; o que não muda não vai ao Helper")
    func editTrajectory() async throws {
        let (flow, client) = await makeFlow()
        let original = try link(flow, draugr, kepler)
        let rule = try #require(original.condition)

        await flow.setCondition(original.id, "Só tarefas com prazo")
        var current = try link(flow, draugr, kepler)
        #expect(current.condition?.text == "Só tarefas com prazo")
        #expect(current.condition?.id == rule.id, "trocar o texto mantém o id da regra")
        #expect(current.condition?.kind == .condition)

        await flow.setCondition(original.id, nil)
        #expect(try link(flow, draugr, kepler).condition == nil)

        await flow.setCondition(original.id, "Só tarefas que exigem código")
        current = try link(flow, draugr, kepler)
        #expect(current.condition?.text == "Só tarefas que exigem código")
        #expect(current.condition?.kind == .condition)

        await flow.setBatched(original.id, true)
        #expect(try link(flow, draugr, kepler).delivery == .batched(everySeconds: 900))
        await flow.setBatched(original.id, false)
        #expect(try link(flow, draugr, kepler).delivery == .immediate)

        await flow.setPaused(original.id, true)
        #expect(try link(flow, draugr, kepler).isPaused)
        #expect(client.sentTrajectories.count == 6)

        await flow.setPaused(original.id, true)
        #expect(client.sentTrajectories.count == 6)
        #expect(flow.notice == nil)
    }

    @Test("Atividade do dia: contagem por linha e por saída, e o que passou pela selecionada")
    func activity() async throws {
        let (flow, _) = await makeFlow()
        await flow.loadActivity()
        let route = try link(flow, draugr, kepler)
        #expect(flow.counts[.trajectory(route.id)] == 2)
        #expect(flow.counts[.output(draugr, .notifications)] == 2)
        // As tarefas do Draugr vão ao Kepler pela trajetória: não contam numa ligação até Tarefas.
        #expect(flow.counts[.output(draugr, .tasks)] == nil)
        #expect(flow.counts[.output(AgentID("galileo"), .tasks)] == 1)

        flow.select(trajectory: route.id)
        await eventually { flow.passages.count == 2 }
        #expect(flow.passages.first?.text == "Impressora 2 parou → tarefa em Loja")

        flow.select(agent: kepler)
        #expect(flow.selectedTrajectory == nil)
        #expect(flow.passages.isEmpty)
    }

    @Test("Avisos em sequência recarregam a atividade uma vez, respeitando o intervalo")
    func activityThrottle() async throws {
        // Intervalo folgado: com a máquina ocupada, os cinco avisos têm de caber dentro dele.
        let (flow, client) = await makeFlow(activityInterval: .milliseconds(400))
        let listening = Task { await flow.run() }
        defer { listening.cancel() }
        await eventually { client.activityLoads == 1 }

        for _ in 0..<5 { flow.system.apply(.snapshot(flow.system.snapshot)) }
        await eventually { client.activityLoads == 2 }
        try await Task.sleep(for: .milliseconds(200))
        #expect(client.activityLoads == 2)
    }

    @Test("Posições arrastadas ficam guardadas; Auto-organizar as apaga")
    func positions() async throws {
        let defaults = UserDefaults(suiteName: "orbita-tests-\(UUID().uuidString)")!
        let (flow, _) = await makeFlow(defaults: defaults)
        flow.move(draugr, to: CGPoint(x: 300.4, y: 120.6))
        #expect(flow.pinned[draugr] == CGPoint(x: 300, y: 121))

        flow.move(draugr, to: CGPoint(x: 310, y: 130), isFinal: true)
        #expect(FlowModel(system: flow.system, defaults: defaults).pinned[draugr] == CGPoint(x: 310, y: 130))

        flow.autoArrange()
        #expect(flow.pinned.isEmpty)
        #expect(FlowModel(system: flow.system, defaults: defaults).pinned.isEmpty)
    }

    @Test("Zoom de 50% a 200%, de 10 em 10; sem eclipse, o agente pausado some do layout")
    func zoomAndEclipse() async throws {
        let (flow, _) = await makeFlow()
        for _ in 0..<20 { flow.zoomIn() }
        #expect(flow.zoom == 200 && !flow.canZoomIn)
        for _ in 0..<30 { flow.zoomOut() }
        #expect(flow.zoom == 50 && !flow.canZoomOut)

        #expect(flow.layoutInput(width: 880).agents.contains { $0.id == hypatia })
        flow.showsEclipse = false
        #expect(!flow.layoutInput(width: 880).agents.contains { $0.id == hypatia })
    }
}
