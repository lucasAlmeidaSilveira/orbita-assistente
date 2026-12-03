import Foundation
import Testing
import OrbitaCore
import OrbitaProviders
import OrbitaStore
@testable import OrbitaRuntime

private let draugr = AgentID("draugr")

private let alertOutput = """
    {
      "verdict": "alert", "confidence": "high", "summary": "Cliente cobrando",
      "steps": [{ "kind": "ok", "text": "Cobrança com prazo hoje" }],
      "rulesApplied": [],
      "outputs": [
        { "kind": "alert", "alert": { "title": "Cliente cobrando o orçamento", "body": "Ana pediu até amanhã, com o valor de R$ 4.200", "level": "urgent", "relatedMessageID": "MSG1" } }
      ]
    }
    """

/// Os avisos de alerta que chegaram ao app.
private func alerts(_ updates: [RuntimeUpdate]) -> [AlertNotice] {
    updates.compactMap { update in
        if case .alertRaised(let notice) = update { return notice }
        return nil
    }
}

@Suite("Avisos de alerta · o que o Helper conta ao app")
struct AlertNoticeTests {
    private func service(_ replies: [FixtureProvider.Reply] = []) throws -> (RuntimeService, OrbitaDatabase) {
        let database = try OrbitaDatabase.inMemory()
        let service = RuntimeService(
            database: database, providers: [FixtureProvider(replies)], keyring: ProviderKeyring(store: InMemorySecretStore()),
            assembler: testAssembler, now: { testDate.addingTimeInterval(3600) }
        )
        return (service, database)
    }

    private func collect(_ service: RuntimeService) async -> (Collector<RuntimeUpdate>, Task<Void, Never>) {
        let updates = await service.updates()
        let collector = Collector<RuntimeUpdate>()
        let task = Task {
            for await update in updates { await collector.add(update) }
        }
        return (collector, task)
    }

    @Test("Todo alerta publicado vira um aviso com título, nível e correlação, sem o corpo")
    func publishedAlertIsAnnounced() async throws {
        let (service, _) = try service()
        try await service.start(seed: SeedData.load(from: repositoryRoot.appendingPathComponent("Resources")))
        let (collector, listening) = await collect(service)

        let urgent = OrbitEvent(
            emitter: .agent(draugr),
            payload: .alert(AlertPayload(title: "Cliente cobrando", body: "Ana pediu hoje, R$ 4.200", level: .urgent)),
            createdAt: testDate
        )
        let attention = OrbitEvent(
            emitter: .agent(draugr),
            payload: .alert(AlertPayload(title: "Prazo perto", body: "Vence na sexta", level: .attention)),
            createdAt: testDate
        )
        await service.publish(urgent)
        await service.publish(attention)
        try await eventually { alerts(await collector.all).count == 2 }

        let notices = alerts(await collector.all)
        #expect(notices.map(\.title) == ["Cliente cobrando", "Prazo perto"])
        #expect(notices.map(\.level) == [.urgent, .attention])
        #expect(notices.map(\.id) == [urgent.id, attention.id])
        #expect(notices.map(\.agent) == [draugr, draugr])
        #expect(notices.map(\.correlationID) == [urgent.correlationID, attention.correlationID])
        // O corpo do alerta não sai do Helper por este aviso.
        let wire = try OrbitaJSON.encode(RuntimeUpdate.alertRaised(notices[0]))
        #expect(!String(decoding: wire, as: UTF8.self).contains("4.200"))

        listening.cancel()
        await service.stop()
    }

    @Test("Com o agente em Sugerir, o alerta só é avisado depois de aprovado")
    func suggestedAlertWaitsForApproval() async throws {
        let (service, database) = try service([.json(alertOutput)])
        try await service.start(seed: SeedData.load(from: repositoryRoot.appendingPathComponent("Resources")))
        let watcher = makeManifest("draugr", autonomy: .suggest, permissions: [.readMessages, .notify], outputs: [.alert], isNative: false)
        #expect(isOK(await service.handle(.upsertManifest(watcher))))
        // Só o Draugr escuta o WhatsApp neste teste.
        #expect(isOK(await service.handle(.setTrajectories([Trajectory(from: .source(.whatsapp), to: draugr, carries: [.message])]))))
        let (collector, listening) = await collect(service)

        await service.publish(makeMessageEvent())
        try await eventually { try await database.approvals.pending().count == 1 }
        #expect(alerts(await collector.all).isEmpty)

        let pending = try #require(try await database.approvals.pending().first)
        #expect(pending.agent == draugr)
        #expect(isOK(await service.handle(.resolveApproval(pending.id, approve: true))))
        try await eventually { alerts(await collector.all).count == 1 }
        let notice = try #require(alerts(await collector.all).first)
        #expect(notice.title == "Cliente cobrando o orçamento")
        #expect(notice.level == .urgent)
        #expect(notice.agent == draugr)

        listening.cancel()
        await service.stop()
    }

    @Test("Pedido recusado não avisa alerta nenhum")
    func rejectedAlertIsSilent() async throws {
        let (service, database) = try service([.json(alertOutput)])
        try await service.start(seed: SeedData.load(from: repositoryRoot.appendingPathComponent("Resources")))
        let watcher = makeManifest("draugr", autonomy: .suggest, permissions: [.readMessages, .notify], outputs: [.alert], isNative: false)
        #expect(isOK(await service.handle(.upsertManifest(watcher))))
        #expect(isOK(await service.handle(.setTrajectories([Trajectory(from: .source(.whatsapp), to: draugr, carries: [.message])]))))
        let (collector, listening) = await collect(service)

        await service.publish(makeMessageEvent())
        try await eventually { try await database.approvals.pending().count == 1 }
        let pending = try #require(try await database.approvals.pending().first)
        #expect(isOK(await service.handle(.resolveApproval(pending.id, approve: false))))
        try await eventually { try await database.approvals.pending().isEmpty }
        // O aviso da recusa (o pedido mudou) chegou; alerta, nenhum.
        try await eventually {
            await collector.all.contains { update in
                if case .approvalChanged(let changed) = update { return changed.id == pending.id && changed.status != .pending }
                return false
            }
        }
        #expect(alerts(await collector.all).isEmpty)

        listening.cancel()
        await service.stop()
    }
}
