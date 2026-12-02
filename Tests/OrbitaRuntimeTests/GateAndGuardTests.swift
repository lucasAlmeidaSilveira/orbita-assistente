import Foundation
import Testing
import OrbitaCore
import OrbitaStore
@testable import OrbitaRuntime

private func output(_ payload: EventPayload, from agent: String = "proxima") -> OrbitEvent {
    OrbitEvent(emitter: .agent(AgentID(agent)), payload: payload, createdAt: testDate)
}

private let taskPayload = EventPayload.task(TaskDraft(title: "Enviar orçamento"))
private let alertPayload = EventPayload.alert(AlertPayload(title: "Cobrança", body: "Ana", level: .urgent))
private let summaryPayload = EventPayload.summary(SummaryPayload(title: "Semana", bullets: [], periodStart: testDate, periodEnd: testDate))
private let metricPayload = EventPayload.metric(MetricSample(name: "ram", value: 70, unit: "%", at: testDate))

@Suite("PermissionGuard")
struct PermissionGuardTests {
    private let guardian = PermissionGuard()

    @Test("Libera o que está nas saídas e nas permissões")
    func allows() {
        let manifest = makeManifest(permissions: [.createTasks, .notify], outputs: [.task, .alert, .metric])
        let outputs = [output(taskPayload), output(alertPayload), output(metricPayload)]
        let result = guardian.check(outputs, manifest: manifest)
        #expect(result.allowed == outputs)
        #expect(result.blocked.isEmpty)
    }

    @Test("Bloqueia saída sem a permissão correspondente", arguments: [
        (PayloadKind.task, Permission.createTasks), (.alert, .notify), (.summary, .createNotes),
    ])
    func blocksMissingPermission(kind: PayloadKind, permission: Permission) {
        // O manifesto lista a saída, mas não tem a permissão: o código recusa mesmo assim.
        let manifest = makeManifest(permissions: [.readMessages], outputs: [kind])
        let payload: EventPayload = switch kind {
        case .task: taskPayload
        case .alert: alertPayload
        default: summaryPayload
        }
        let result = guardian.check([output(payload)], manifest: manifest)
        #expect(result.allowed.isEmpty)
        #expect(result.blocked.map(\.reason) == ["Saída “\(kind.rawValue)” bloqueada: falta a permissão “\(permission.rawValue)”."])
    }

    @Test("Bloqueia saída que o manifesto não lista, mesmo com a permissão")
    func blocksUnlistedOutput() {
        let manifest = makeManifest(permissions: [.createTasks, .notify], outputs: [.task])
        let result = guardian.check([output(taskPayload), output(alertPayload)], manifest: manifest)
        #expect(result.allowed.map(\.kind) == [.task])
        #expect(result.blocked.map(\.event.kind) == [.alert])
    }

    @Test("Bloqueia evento em nome de outro emissor e tipos que agente não emite")
    func blocksForgedEvents() {
        let manifest = makeManifest(permissions: [.createTasks], outputs: [.task, .message, .tick])
        let forged = output(taskPayload, from: "kepler")
        let tick = output(.tick(ScheduledTick(firedAt: testDate, label: "x")))
        let result = guardian.check([forged, tick], manifest: manifest)
        #expect(result.allowed.isEmpty)
        #expect(result.blocked.count == 2)
    }
}

@Suite("AutonomyGate")
struct AutonomyGateTests {
    private func decision(_ verdict: Verdict = .task, _ confidence: Confidence = .high) -> Decision {
        Decision(
            agent: AgentID("proxima"), input: UUID(), correlationID: UUID(), verdict: verdict,
            confidence: confidence, summary: "Mover 2 tarefas para “Loja”", steps: [], rulesApplied: [],
            usage: Usage(model: sonnet, inputTokens: 1, outputTokens: 1, latencyMs: 1), outputs: [], createdAt: testDate
        )
    }

    private func release(
        autonomy: Autonomy, sensitivity: Sensitivity = .balanced, verdict: Verdict = .task,
        confidence: Confidence = .high, outputs: [OrbitEvent]? = nil
    ) async throws -> (AutonomyGate.Outcome, [ApprovalRequest]) {
        let database = try OrbitaDatabase.inMemory()
        let gate = AutonomyGate(approvals: database.approvals, now: { testDate })
        let outcome = try await gate.release(
            outputs ?? [output(taskPayload)], decision: decision(verdict, confidence),
            manifest: makeManifest(autonomy: autonomy, sensitivity: sensitivity)
        )
        return (outcome, try await database.approvals.pending())
    }

    @Test(".observe não publica nem pede aprovação")
    func observe() async throws {
        let (outcome, pending) = try await release(autonomy: .observe, verdict: .needsApproval, confidence: .low)
        #expect(outcome.published.isEmpty)
        #expect(outcome.approval == nil)
        #expect(pending.isEmpty)
    }

    @Test(".suggest transforma as saídas em pedido pendente")
    func suggest() async throws {
        let outputs = [output(taskPayload)]
        let (outcome, pending) = try await release(autonomy: .suggest, outputs: outputs)
        let approval = try #require(outcome.approval)
        #expect(outcome.published.isEmpty)
        #expect(approval.proposed == outputs)
        #expect(approval.title == "Mover 2 tarefas para “Loja”")
        #expect(approval.status == .pending)
        #expect(pending == [approval])
    }

    @Test(".suggest sem saídas não abre pedido")
    func suggestWithoutOutputs() async throws {
        let (outcome, pending) = try await release(autonomy: .suggest, verdict: .ignored, outputs: [])
        #expect(outcome.approval == nil)
        #expect(pending.isEmpty)
    }

    @Test(".act publica com confiança alta ou média")
    func act() async throws {
        for confidence in [Confidence.high, .medium] {
            let outputs = [output(taskPayload)]
            let (outcome, pending) = try await release(autonomy: .act, confidence: confidence, outputs: outputs)
            #expect(outcome.published == outputs)
            #expect(outcome.approval == nil)
            #expect(pending.isEmpty)
        }
    }

    @Test(".act com confiança baixa e sensibilidade equilibrada pede aprovação")
    func actLowConfidenceBalanced() async throws {
        let (outcome, pending) = try await release(autonomy: .act, sensitivity: .balanced, confidence: .low)
        #expect(outcome.published.isEmpty)
        #expect(outcome.approval != nil)
        #expect(pending.count == 1)
    }

    @Test(".act com confiança baixa fora da sensibilidade equilibrada publica", arguments: [Sensitivity.conservative, .attentive])
    func actLowConfidenceOtherSensitivities(sensitivity: Sensitivity) async throws {
        let (outcome, pending) = try await release(autonomy: .act, sensitivity: sensitivity, confidence: .low)
        #expect(outcome.published.count == 1)
        #expect(pending.isEmpty)
    }

    @Test("needsApproval pede aprovação mesmo em .act e sem saídas")
    func needsApproval() async throws {
        let (outcome, pending) = try await release(autonomy: .act, verdict: .needsApproval, outputs: [])
        #expect(outcome.published.isEmpty)
        #expect(outcome.approval?.proposed.isEmpty == true)
        #expect(pending.count == 1)
    }
}

@Suite("EventBus")
struct EventBusTests {
    private func drain(_ stream: AsyncStream<OrbitEvent>) async -> [OrbitEvent] {
        var events: [OrbitEvent] = []
        for await event in stream { events.append(event) }
        return events
    }

    @Test("Entrega só aos agentes cujas trajetórias aceitam o evento")
    func routing() async {
        let bus = EventBus()
        let proxima = await bus.subscribe(AgentID("proxima"))
        let kepler = await bus.subscribe(AgentID("kepler"))
        let janssen = await bus.subscribe(AgentID("janssen"))
        await bus.setRoutes([
            Trajectory(from: .source(.whatsapp), to: AgentID("proxima"), carries: [.message]),
            Trajectory(from: .agent(AgentID("proxima")), to: AgentID("kepler"), carries: [.task]),
            Trajectory(from: .source(.whatsapp), to: AgentID("janssen"), carries: [.message], isPaused: true),
        ])

        let message = makeMessageEvent()
        let task = OrbitEvent(emitter: .agent(AgentID("proxima")), payload: .task(TaskDraft(title: "x")))
        await bus.publish(message)
        await bus.publish(task)
        for id in ["proxima", "kepler", "janssen"] { await bus.unsubscribe(AgentID(id)) }

        #expect(await drain(proxima) == [message])
        #expect(await drain(kepler) == [task])
        #expect(await drain(janssen).isEmpty)
    }

    @Test("Duas trajetórias para o mesmo agente entregam o evento uma vez")
    func deduplicates() async {
        let bus = EventBus()
        let inbox = await bus.subscribe(AgentID("proxima"))
        await bus.setRoutes([
            Trajectory(from: .source(.whatsapp), to: AgentID("proxima"), carries: [.message]),
            Trajectory(from: .source(.whatsapp), to: AgentID("proxima"), carries: [.message, .alert]),
        ])
        await bus.publish(makeMessageEvent())
        await bus.unsubscribe(AgentID("proxima"))
        #expect(await drain(inbox).count == 1)
    }

    @Test("Sem assinatura o evento é descartado; entrega direta ignora trajetórias")
    func unsubscribedAndDirect() async {
        let bus = EventBus()
        await bus.setRoutes([Trajectory(from: .source(.whatsapp), to: AgentID("proxima"), carries: [.message])])
        await bus.publish(makeMessageEvent()) // ninguém ouvindo

        let inbox = await bus.subscribe(AgentID("hypatia"))
        let tick = OrbitEvent(emitter: .source(.system), payload: .tick(ScheduledTick(firedAt: testDate, label: "x")))
        await bus.deliver(tick, to: AgentID("hypatia"))
        await bus.unsubscribe(AgentID("hypatia"))
        #expect(await drain(inbox) == [tick])
        #expect(await bus.isSubscribed(AgentID("hypatia")) == false)
    }
}
