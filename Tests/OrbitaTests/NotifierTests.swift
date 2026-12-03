import Foundation
import Testing
import OrbitaCore
@testable import Orbita

/// Central de notificações de mentira: guarda o que foi publicado e o que foi retirado.
@MainActor
private final class FakeNotificationCenter: NotificationCenterClient {
    var isAllowed = true
    private(set) var authorizationRequests = 0
    private(set) var posted: [OrbitaNotification] = []
    private(set) var removed: [String] = []

    /// O que está na Central agora.
    var showing: [String] { posted.map(\.id).filter { !removed.contains($0) } }

    func requestAuthorization() async -> Bool {
        authorizationRequests += 1
        return isAllowed
    }

    func post(_ notification: OrbitaNotification) { posted.append(notification) }
    func remove(_ ids: [String]) { removed.append(contentsOf: ids) }
}

@MainActor
@Suite("Notificações · pedidos e alertas urgentes")
struct NotifierTests {
    private final class Trace {
        var destinations: [AppDestination] = []
    }

    private struct Setup {
        let notifier: Notifier
        let center: FakeNotificationCenter
        let system: SystemModel
        let client: StagedClient
        let trace: Trace
    }

    private func setup(_ sample: DemoSystem = .design, connect: Bool = true) async -> Setup {
        let client = StagedClient(DemoRuntimeClient(sample: sample))
        let system = SystemModel(client: client, retryDelay: .milliseconds(20))
        let center = FakeNotificationCenter()
        let trace = Trace()
        let notifier = Notifier(system: system, center: center, connectTimeout: .milliseconds(400)) { trace.destinations.append($0) }
        if connect {
            system.start()
            await eventually { system.connection == .connected }
        }
        notifier.start()
        await eventually { center.authorizationRequests == 1 }
        return Setup(notifier: notifier, center: center, system: system, client: client, trace: trace)
    }

    /// O sistema de agora com mais um pedido, como o Helper avisaria.
    private func push(_ title: String, agent: AgentID = kepler, notice: String? = nil, to system: SystemModel) -> ApprovalRequest {
        let current = system.snapshot
        let approval = ApprovalRequest(agent: agent, decision: UUID(), title: title, proposed: [], notice: notice)
        system.apply(.snapshot(SystemSnapshot(
            agents: current.agents, trajectories: current.trajectories, agentStatus: current.agentStatus,
            pendingApprovals: current.pendingApprovals + [approval], budgetPauses: current.budgetPauses
        )))
        return approval
    }

    private func alert(_ title: String, _ level: Urgency, agent: AgentID? = AgentID("draugr")) -> AlertNotice {
        AlertNotice(id: UUID(), agent: agent, title: title, level: level, correlationID: UUID(), createdAt: Date())
    }

    @Test("Pede a permissão ao começar; o pedido que já esperava quando o app abriu não notifica")
    func startsQuiet() async {
        let test = await setup()
        #expect(test.system.snapshot.pendingApprovals.count == 1)
        #expect(test.center.authorizationRequests == 1)
        #expect(test.center.posted.isEmpty)
        test.notifier.stop()
        test.system.stop()
    }

    @Test("Pedido novo vira notificação com o planeta, o título e o aviso do que sai junto")
    func newApprovalNotifies() async {
        let test = await setup()
        let approval = push("Mesclar “Banner” em “Banner novo da home”", notice: "O prompt de “Banner” sai junto.", to: test.system)
        await eventually { test.center.posted.count == 1 }
        let notification = test.center.posted[0]
        #expect(notification.id == "pedido:\(approval.id.uuidString)")
        #expect(notification.category == .approval)
        #expect(notification.title == "Kepler pede")
        #expect(notification.body == "Mesclar “Banner” em “Banner novo da home”\nO prompt de “Banner” sai junto.")
        #expect(!notification.hasSound)

        // O mesmo snapshot de novo não notifica outra vez.
        test.system.apply(.snapshot(test.system.snapshot))
        try? await Task.sleep(for: .milliseconds(60))
        #expect(test.center.posted.count == 1)
        test.notifier.stop()
        test.system.stop()
    }

    @Test("Critério de aceite: Aprovar pela notificação manda o mesmo `resolveApproval` do botão do app")
    func approveFromNotification() async throws {
        let test = await setup()
        let existing = try #require(test.system.snapshot.pendingApprovals.first)
        #expect(test.system.status(of: kepler) == .waitingForYou)

        await test.notifier.respond(to: OrbitaNotification.id(of: existing.id), action: .approve)
        #expect(test.client.resolved.map(\.id) == [existing.id])
        #expect(test.client.resolved.map(\.approve) == [true])
        await eventually { test.system.snapshot.pendingApprovals.isEmpty }
        #expect(test.system.status(of: kepler) == .orbiting)
        // Deu certo: nada de abrir a janela.
        #expect(test.trace.destinations.isEmpty)

        // Pelo botão do app, o pedido que sai é o mesmo.
        let other = await setup()
        let same = try #require(other.system.snapshot.pendingApprovals.first)
        await other.system.resolve(same, approve: true)
        #expect(other.client.resolved.map(\.approve) == test.client.resolved.map(\.approve))
        test.notifier.stop()
        test.system.stop()
        other.notifier.stop()
        other.system.stop()
    }

    @Test("Recusar pela notificação manda `resolveApproval` com `approve: false`")
    func rejectFromNotification() async throws {
        let test = await setup()
        let existing = try #require(test.system.snapshot.pendingApprovals.first)
        await test.notifier.respond(to: OrbitaNotification.id(of: existing.id), action: .reject)
        #expect(test.client.resolved.map(\.approve) == [false])
        await eventually { test.system.snapshot.pendingApprovals.isEmpty }
        test.notifier.stop()
        test.system.stop()
    }

    @Test("Pedido resolvido em outro lugar tira a notificação")
    func resolvedElsewhereRemoves() async throws {
        let test = await setup()
        let approval = push("Mover 1 tarefa para “Site novo”", to: test.system)
        await eventually { test.center.posted.count == 1 }
        #expect(test.center.showing == ["pedido:\(approval.id.uuidString)"])

        // Resolvido pelo botão da janela (ou da barra de menus): o snapshot volta sem ele.
        let current = test.system.snapshot
        test.system.apply(.snapshot(SystemSnapshot(
            agents: current.agents, trajectories: current.trajectories, agentStatus: current.agentStatus,
            pendingApprovals: current.pendingApprovals.filter { $0.id != approval.id }, budgetPauses: current.budgetPauses
        )))
        await eventually { test.center.removed == ["pedido:\(approval.id.uuidString)"] }
        #expect(test.center.showing.isEmpty)

        // Responder à notificação de um pedido que já não existe não manda nada ao Helper.
        await test.notifier.respond(to: "pedido:\(approval.id.uuidString)", action: .approve)
        #expect(test.client.resolved.isEmpty)
        test.notifier.stop()
        test.system.stop()
    }

    @Test("Só o alerta URGENTE notifica; ATENÇÃO fica no log. O texto é o título, com som")
    func onlyUrgentAlerts() async {
        let test = await setup()
        let urgent = alert("Cliente cobrando o orçamento", .urgent)
        test.system.apply(.alertRaised(alert("Prazo perto", .attention)))
        test.system.apply(.alertRaised(urgent))
        await eventually { test.center.posted.count == 1 }
        try? await Task.sleep(for: .milliseconds(60))
        #expect(test.center.posted.count == 1)

        let notification = test.center.posted[0]
        #expect(notification.id == "alerta:\(urgent.id.uuidString)")
        #expect(notification.category == .alert)
        #expect(notification.title == "Draugr · urgente")
        #expect(notification.body == "Cliente cobrando o orçamento")
        #expect(notification.hasSound)
        #expect(notification.info == ["agente": "draugr", "correlacao": urgent.correlationID.uuidString])
        test.notifier.stop()
        test.system.stop()
    }

    @Test("Clicar no corpo abre “Aguardando você” no pedido e o log, na decisão, no alerta")
    func openFromBody() async throws {
        let test = await setup()
        let existing = try #require(test.system.snapshot.pendingApprovals.first)
        await test.notifier.respond(to: OrbitaNotification.id(of: existing.id), action: .open)
        #expect(test.trace.destinations == [.route(.aguardando)])
        #expect(test.client.resolved.isEmpty)

        let urgent = alert("Cliente cobrando", .urgent)
        let notification = test.notifier.notification(for: urgent)
        await test.notifier.respond(to: notification.id, action: .open, info: notification.info)
        #expect(test.trace.destinations.last == .decision(agent: AgentID("draugr"), correlation: urgent.correlationID))
        // Alerta não tem Aprovar: uma ação que não é dele não faz nada.
        await test.notifier.respond(to: notification.id, action: .approve, info: notification.info)
        #expect(test.trace.destinations.count == 2)
        test.notifier.stop()
        test.system.stop()
    }

    @Test("Resposta com o Helper fora do ar: não manda nada, tira a notificação e abre a janela nos pedidos")
    func respondOffline() async {
        let system = SystemModel(client: DeadRuntimeClient(), retryDelay: .seconds(60))
        let center = FakeNotificationCenter()
        let trace = Trace()
        let notifier = Notifier(system: system, center: center, connectTimeout: .milliseconds(100)) { trace.destinations.append($0) }
        notifier.start()
        let id = UUID()
        await notifier.respond(to: "pedido:\(id.uuidString)", action: .approve)
        #expect(center.removed == ["pedido:\(id.uuidString)"])
        #expect(trace.destinations == [.route(.aguardando)])
        #expect(center.posted.isEmpty)
        notifier.stop()
    }

    @Test("Helper que recusa a aprovação: o pedido continua, e a janela abre nele com o motivo")
    func refusedByHelper() async throws {
        let test = await setup()
        let existing = try #require(test.system.snapshot.pendingApprovals.first)
        // O pedido some no Helper sem o app saber: a resposta volta com o motivo.
        _ = await test.client.base.send(.resolveApproval(existing.id, approve: false))
        // O snapshot do app ainda tem o pedido; a demonstração avisou, então espera assentar e repõe.
        await eventually { test.system.snapshot.pendingApprovals.isEmpty }
        let current = test.system.snapshot
        test.system.apply(.snapshot(SystemSnapshot(
            agents: current.agents, trajectories: current.trajectories, agentStatus: current.agentStatus,
            pendingApprovals: [existing], budgetPauses: current.budgetPauses
        )))
        await test.notifier.respond(to: OrbitaNotification.id(of: existing.id), action: .approve)
        #expect(test.system.notice == "Esse pedido não existe ou já foi resolvido.")
        #expect(test.trace.destinations == [.route(.aguardando)])
        test.notifier.stop()
        test.system.stop()
    }
}
