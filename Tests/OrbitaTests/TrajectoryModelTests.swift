import CoreGraphics
import Foundation
import Testing
import OrbitaCore
import OrbitaDesign
@testable import Orbita

private let draugr = AgentID("draugr")
private let galileo = AgentID("galileo")
private let hypatia = AgentID("hypatia")

/// A demonstração com o Draugr ligado ao WhatsApp e ao Kepler, já conectada.
@MainActor
private func makeLinks(activityInterval: Duration = .milliseconds(60)) async -> (TrajectoryModel, StagedClient) {
    let client = StagedClient(DemoRuntimeClient(sample: .linked))
    let system = SystemModel(client: client, retryDelay: .milliseconds(20))
    system.start()
    await eventually { system.connection == .connected && !system.snapshot.trajectories.isEmpty }
    return (TrajectoryModel(system: system, activityInterval: activityInterval), client)
}

@MainActor
private func link(_ links: TrajectoryModel, _ from: AgentID, _ to: AgentID) throws -> Trajectory {
    try #require(links.trajectories.first { $0.from == .agent(from) && $0.to == to })
}

@MainActor
@Suite("Ligações no Sistema · modelo")
struct TrajectoryModelTests {
    @Test("Com a fonte Claude Code conectada, o ⌘K pode ligá-la; ligar já grava Só quando passar de 90%")
    func claudeCodeSource() async throws {
        var sample = DemoSystem.linked.withClaudeCodeWatch()
        sample.trajectories.removeAll { $0.from == .source(.claudeCode) }
        let client = StagedClient(DemoRuntimeClient(sample: sample))
        let system = SystemModel(client: client, retryDelay: .milliseconds(20))
        let plan = PlanUsageModel(system: system)
        plan.start()
        system.start()
        await eventually { system.connection == .connected && plan.state.isConnected && !system.snapshot.trajectories.isEmpty }
        let links = TrajectoryModel(system: system, plan: plan)

        #expect(links.connectedSources == [.claudeCode])
        #expect(links.compatibleTargets(for: .source(.claudeCode)) == [AgentID("cassini")])

        #expect(await links.linkAndSelect(.source(.claudeCode), to: AgentID("cassini")) == nil)
        let added = try #require(client.sentTrajectories.last?.last)
        #expect(added.from == .source(.claudeCode) && added.carries == [.metric])
        #expect(added.condition?.text == ConditionPreset.above90.rawValue)
        #expect(links.selected?.id == added.id)
        // Na ligação de uma fonte, o planeta selecionado é o destino.
        #expect(system.selection == AgentID("cassini"))

        // Desconectada, a fonte sai da lista do ⌘K.
        await plan.disconnect()
        await links.remove(added.id)
        await eventually { !links.trajectories.contains { $0.from == .source(.claudeCode) } }
        #expect(links.connectedSources.isEmpty)
        system.stop()
    }

    @Test("Ligar manda a lista inteira com a trajetória nova e a seleciona; a tela muda depois do ok")
    func connectSendsList() async throws {
        let (links, client) = await makeLinks()
        let before = links.trajectories
        let targets = links.compatibleTargets(for: .agent(draugr))
        #expect(targets.contains(galileo))
        #expect(!targets.contains(kepler), "o Draugr já alimenta o Kepler")
        #expect(!targets.contains(proxima), "a Proxima só recebe mensagem")
        #expect(links.linkTargets(for: .agent(draugr)).map(\.id) == links.system.agents.map(\.id).filter(targets.contains))

        await links.connect(.agent(draugr), to: galileo)

        let sent = try #require(client.sentTrajectories.last)
        #expect(client.sentTrajectories.count == 1)
        #expect(Array(sent.prefix(before.count)) == before)
        let added = try #require(sent.last)
        #expect(added.from == .agent(draugr) && added.to == galileo && added.carries == [.task])
        #expect(added.delivery == .immediate && added.condition == nil && !added.isPaused)
        #expect(links.trajectories == sent)
        #expect(links.selected?.id == added.id)
        #expect(links.system.selection == draugr)
        #expect(links.refusal == nil)
        links.system.stop()
    }

    @Test("Ligação sem tipo em comum ou repetida mostra o motivo e não manda nada")
    func refusalsStayLocal() async throws {
        let (links, client) = await makeLinks()
        await links.connect(.agent(galileo), to: proxima, at: CGPoint(x: 10, y: 20))
        #expect(links.refusal == TrajectoryModel.Refusal(text: "Galileo produz prompt; Proxima só recebe mensagem.", point: CGPoint(x: 10, y: 20)))

        await links.connect(.agent(draugr), to: kepler)
        #expect(links.refusal?.text == "Draugr já alimenta Kepler.")
        #expect(client.sentTrajectories.isEmpty)
        #expect(links.selectedTrajectory == nil)

        links.dismissRefusal()
        #expect(links.refusal == nil)
        links.system.stop()
    }

    @Test("Recusa do Helper aparece no balão e a lista fica como estava")
    func helperRefusal() async throws {
        let (links, client) = await makeLinks()
        let before = links.trajectories
        client.refusesTrajectories = true
        await links.connect(.agent(draugr), to: galileo)
        #expect(links.refusal?.text == "Trajetórias recusadas no teste.")
        #expect(links.trajectories == before)
        #expect(links.selectedTrajectory == nil)
        links.system.stop()
    }

    @Test("Arrastar um planeta até outro liga e seleciona; soltar no vazio ou nele mesmo não faz nada")
    func dragAndDrop() async throws {
        let (links, client) = await makeLinks()
        let empty = CGPoint(x: 12, y: 700)

        links.drag(from: draugr, to: empty, over: nil)
        #expect(links.connection == TrajectoryModel.Connection(origin: draugr, point: empty, target: nil))
        #expect(links.litTargets == links.compatibleTargets(for: .agent(draugr)))
        #expect(links.connectionHint?.title == "Solte num planeta para ligar")
        #expect(links.connectionHint?.detail == nil)
        await links.drop(at: empty, on: nil)
        #expect(links.connection == nil)
        #expect(links.litTargets.isEmpty)

        // Sobre o próprio planeta não há destino.
        links.drag(from: draugr, to: CGPoint(x: 300, y: 300), over: draugr)
        #expect(links.connection?.target == nil)
        await links.drop(at: CGPoint(x: 300, y: 300), on: draugr)
        #expect(client.sentTrajectories.isEmpty)
        #expect(links.refusal == nil)

        let point = CGPoint(x: 640, y: 210)
        links.drag(from: draugr, to: point, over: galileo)
        #expect(links.connection?.target == galileo)
        #expect(links.connectionHint?.detail == "Galileo aceita: tarefa")
        await links.drop(at: point, on: galileo)
        #expect(links.connection == nil)
        #expect(links.litTargets.isEmpty)
        let added = try link(links, draugr, galileo)
        #expect(links.selectedTrajectory == added.id)
        #expect(client.sentTrajectories.count == 1)
        links.system.stop()
    }

    @Test("Soltar num planeta que não aceita diz por quê, onde soltou")
    func dropOnIncompatible() async throws {
        let (links, client) = await makeLinks()
        let point = CGPoint(x: 480, y: 520)
        links.drag(from: draugr, to: point, over: proxima)
        #expect(!links.litTargets.contains(proxima))
        #expect(links.connectionHint?.detail == "Proxima aceita: mensagem")
        await links.drop(at: point, on: proxima)
        #expect(links.refusal == TrajectoryModel.Refusal(text: "Draugr produz tarefa e alerta; Proxima só recebe mensagem.", point: point))
        #expect(client.sentTrajectories.isEmpty)

        // Começar outro arraste fecha o balão.
        links.drag(from: draugr, to: point, over: nil)
        #expect(links.refusal == nil)
        links.cancelDrag()
        #expect(links.connection == nil)
        links.system.stop()
    }

    @Test("Planeta sem destino possível: o balão diz isso logo que o arraste começa")
    func dragWithoutTargets() async throws {
        let (links, _) = await makeLinks()
        // A Hypatia produz resumo, que ninguém recebe.
        links.drag(from: hypatia, to: CGPoint(x: 100, y: 100), over: nil)
        #expect(links.litTargets.isEmpty)
        #expect(links.connectionHint?.title == "Nenhum planeta aceita uma ligação nova de Hypatia")
        #expect(links.linkTargets(for: .agent(hypatia)).isEmpty)
        links.cancelDrag()
        links.system.stop()
    }

    @Test("Clicar numa ligação deixa selecionada uma ponta dela: a que já estava, a origem ou, numa fonte, o destino")
    func selectingKeepsAnEnd() async throws {
        let (links, _) = await makeLinks()
        let route = try link(links, draugr, kepler)
        let whatsapp = try #require(links.trajectories.first { $0.from == .source(.whatsapp) && $0.to == draugr })

        links.system.selection = kepler
        links.select(trajectory: route.id)
        #expect(links.selected == route)
        #expect(links.system.selection == kepler)

        links.system.selection = galileo
        links.select(trajectory: route.id)
        #expect(links.system.selection == draugr)

        links.system.selection = nil
        links.select(trajectory: whatsapp.id)
        #expect(links.system.selection == draugr)

        links.select(agent: kepler)
        #expect(links.selectedTrajectory == nil)
        #expect(links.system.selection == kepler)

        // Fora do Sistema, a ligação fica solta e o arraste termina sem ligar.
        links.select(trajectory: route.id)
        links.drag(from: draugr, to: .zero, over: nil)
        links.leave()
        #expect(links.selectedTrajectory == nil)
        #expect(links.connection == nil)
        links.system.stop()
    }

    @Test("Remover apaga na hora; Desfazer devolve a mesma trajetória, com a condição")
    func removeAndUndo() async throws {
        let (links, _) = await makeLinks()
        let removed = try link(links, draugr, kepler)
        links.select(trajectory: removed.id)

        await links.remove(removed.id)
        #expect(!links.trajectories.contains { $0.id == removed.id })
        #expect(links.selectedTrajectory == nil)
        #expect(links.removal != nil)

        // Uma ligação feita nesses 30 s continua depois do Desfazer.
        await links.connect(.agent(draugr), to: galileo)
        let added = try link(links, draugr, galileo)

        await links.undoRemoval()
        #expect(links.trajectories.first { $0.id == removed.id } == removed)
        #expect(links.trajectories.contains { $0.id == added.id })
        #expect(links.removal == nil)
        links.system.stop()
    }

    @Test("Condição, entrega e pausa mudam a trajetória; o que não muda não vai ao Helper")
    func editTrajectory() async throws {
        let (links, client) = await makeLinks()
        let original = try link(links, draugr, kepler)
        let rule = try #require(original.condition)

        await links.setCondition(original.id, "Só tarefas com prazo")
        var current = try link(links, draugr, kepler)
        #expect(current.condition?.text == "Só tarefas com prazo")
        #expect(current.condition?.id == rule.id, "trocar o texto mantém o id da regra")
        #expect(current.condition?.kind == .condition)

        await links.setCondition(original.id, nil)
        #expect(try link(links, draugr, kepler).condition == nil)

        await links.setCondition(original.id, "Só tarefas que exigem código")
        current = try link(links, draugr, kepler)
        #expect(current.condition?.text == "Só tarefas que exigem código")
        #expect(current.condition?.kind == .condition)

        await links.setBatched(original.id, true)
        #expect(try link(links, draugr, kepler).delivery == .batched(everySeconds: 900))
        await links.setBatched(original.id, false)
        #expect(try link(links, draugr, kepler).delivery == .immediate)

        await links.setPaused(original.id, true)
        #expect(try link(links, draugr, kepler).isPaused)
        #expect(client.sentTrajectories.count == 6)

        await links.setPaused(original.id, true)
        #expect(client.sentTrajectories.count == 6)
        #expect(links.notice == nil)
        links.system.stop()
    }

    @Test("O inspetor mostra o que passou pela ligação selecionada hoje; trocar para um planeta limpa")
    func passages() async throws {
        let (links, _) = await makeLinks()
        await links.loadActivity()
        let route = try link(links, draugr, kepler)

        links.select(trajectory: route.id)
        await eventually { links.passages.count == 2 }
        #expect(links.passages.first?.text == "Impressora 2 parou → tarefa em Loja")
        #expect(links.pendingLine(for: route.id) == nil, "a entrega é imediata: não há fila")

        links.select(agent: kepler)
        #expect(links.selectedTrajectory == nil)
        #expect(links.passages.isEmpty)
        links.system.stop()
    }

    @Test("Avisos em sequência recarregam a atividade uma vez, respeitando o intervalo")
    func activityThrottle() async throws {
        // Intervalo folgado: com a máquina ocupada, os cinco avisos têm de caber dentro dele.
        let (links, client) = await makeLinks(activityInterval: .milliseconds(400))
        let listening = Task { await links.run() }
        defer { listening.cancel() }
        await eventually { client.activityLoads == 1 }

        for _ in 0..<5 { links.system.apply(.snapshot(links.system.snapshot)) }
        await eventually { client.activityLoads == 2 }
        try await Task.sleep(for: .milliseconds(200))
        #expect(client.activityLoads == 2)
        links.system.stop()
    }
}
