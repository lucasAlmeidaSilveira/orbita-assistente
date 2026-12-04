import Foundation
import Testing
import OrbitaCore
import OrbitaProviders
import OrbitaStore
@testable import OrbitaRuntime

/// O Kepler organiza; o Draugr (e quem mais não for o Kepler) devolve uma tarefa por mensagem.
private let draugrOrKepler: @Sendable (CompletionRequest) -> FixtureProvider.Reply? = { request in
    if request.system.contains("Você é o Kepler") {
        return .json("""
            { "verdict": "task", "confidence": "high", "summary": "Tarefa organizada",
              "steps": [{ "kind": "ok", "text": "Caixa geral" }], "rulesApplied": [],
              "outputs": [{ "kind": "task", "task": { "title": "Ver atraso", "projectHint": null, "due": null, "needsCode": false, "urgency": "urgent", "sourceMessageIDs": [], "replaces": [] } }] }
            """)
    }
    return .json(Outputs.task(title: "Ver atraso"))
}

private func agent(_ id: String, trigger: Trigger, whatsapp: Bool, outputs: Set<PayloadKind>) -> AgentManifest {
    var manifest = makeManifest(
        id, trigger: trigger, autonomy: .act,
        permissions: whatsapp ? [.readMessages, .createTasks, .notify] : [.createTasks], outputs: outputs,
        isNative: id == "kepler"
    )
    if !whatsapp {
        manifest.sources = []
        manifest.filters = []
    }
    return manifest
}

@Suite("Ligações: ligar e desligar trajetórias")
struct TrajectoryEditingTests {
    private let draugr = agent("draugr", trigger: .event(.message), whatsapp: true, outputs: [.task, .alert])
    private let kepler = agent("kepler", trigger: .event(.task), whatsapp: false, outputs: [.task])
    private let vesta = agent("vesta", trigger: .event(.task), whatsapp: false, outputs: [.task])
    private let fromWhatsApp = Trajectory(from: .source(.whatsapp), to: AgentID("draugr"), carries: [.message])

    private func start(_ harness: FlowHarness) async throws {
        try await harness.service.start(seed: SeedData(manifests: [draugr, kepler, vesta], trajectories: [fromWhatsApp]))
    }

    private func current(_ harness: FlowHarness) async throws -> [Trajectory] {
        guard case .snapshot(let snapshot) = await harness.service.handle(.snapshot) else { throw ProviderError.invalidOutput("snapshot") }
        return snapshot.trajectories
    }

    @Test("Ligar o Draugr ao Kepler faz a tarefa dele chegar ao Kepler; desligar faz parar")
    func connectChangesRouting() async throws {
        let harness = try FlowHarness(route: draugrOrKepler)
        try await start(harness)

        // Sem a ligação, a tarefa do Draugr não vai a ninguém.
        await harness.service.publish(makeMessageEvent("A impressora parou"))
        try await eventually { try await harness.allTasks().count == 1 }
        try await Task.sleep(for: .milliseconds(100))
        #expect(try await harness.decisions(of: "kepler").isEmpty)

        let link = Trajectory(from: .agent(draugr.id), to: kepler.id, carries: [.task])
        #expect(isOK(await harness.service.handle(.setTrajectories(try await current(harness) + [link]))))
        await harness.service.publish(makeMessageEvent("O lote vai atrasar"))
        try await harness.waitForDecision(of: "kepler")
        #expect(try await harness.decisions(of: "kepler").count == 1)

        // Desligar: o barramento deixa de entregar.
        #expect(isOK(await harness.service.handle(.setTrajectories([fromWhatsApp]))))
        await harness.service.publish(makeMessageEvent("O cliente está cobrando"))
        try await harness.waitForDecision(of: "draugr", count: 3)
        try await eventually { try await harness.allTasks().count >= 3 }
        try await Task.sleep(for: .milliseconds(100))
        #expect(try await harness.decisions(of: "kepler").count == 1)
        await harness.service.stop()
    }

    @Test("Ligação incompatível é recusada com a explicação e nada muda")
    func incompatibleRefused() async throws {
        let harness = try FlowHarness(route: draugrOrKepler)
        try await start(harness)
        let wrong = Trajectory(from: .agent(kepler.id), to: draugr.id, carries: [.task])
        guard case .failure(let reason) = await harness.service.handle(.setTrajectories([fromWhatsApp, wrong])) else {
            Issue.record("esperava recusa"); return
        }
        #expect(reason == "Kepler produz tarefa; Draugr só recebe mensagem.")
        #expect(try await current(harness) == [fromWhatsApp])
        #expect(try await harness.database.trajectories.all() == [fromWhatsApp])
        await harness.service.stop()
    }

    @Test("Ciclo e ligação repetida são recusados")
    func cycleAndDuplicateRefused() async throws {
        let harness = try FlowHarness(route: draugrOrKepler)
        try await start(harness)
        let forward = Trajectory(from: .agent(kepler.id), to: vesta.id, carries: [.task])
        #expect(isOK(await harness.service.handle(.setTrajectories([fromWhatsApp, forward]))))

        let back = Trajectory(from: .agent(vesta.id), to: kepler.id, carries: [.task])
        guard case .failure(let cycle) = await harness.service.handle(.setTrajectories([fromWhatsApp, forward, back])) else {
            Issue.record("esperava recusa do ciclo"); return
        }
        #expect(cycle.hasPrefix("Isso fecharia o ciclo Vesta → Kepler → Vesta."))

        let again = Trajectory(from: .agent(kepler.id), to: vesta.id, carries: [.task])
        guard case .failure(let duplicate) = await harness.service.handle(.setTrajectories([fromWhatsApp, forward, again])) else {
            Issue.record("esperava recusa da repetida"); return
        }
        #expect(duplicate == "Kepler já alimenta Vesta.")
        #expect(try await current(harness) == [fromWhatsApp, forward])
        await harness.service.stop()
    }

    @Test("Pausar, pôr condição e trocar a entrega de uma trajetória gravada passa")
    func editingKeepsLegacy() async throws {
        let harness = try FlowHarness(route: draugrOrKepler)
        try await start(harness)
        var edited = fromWhatsApp
        edited.isPaused = true
        edited.condition = Rule(kind: .condition, text: "Só mensagens que me mencionam")
        edited.delivery = .batched(everySeconds: 900)
        #expect(isOK(await harness.service.handle(.setTrajectories([edited]))))
        #expect(try await current(harness) == [edited])
        await harness.service.stop()
    }
}
