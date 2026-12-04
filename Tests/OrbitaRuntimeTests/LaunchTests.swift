import Foundation
import Testing
import OrbitaCore
import OrbitaProviders
import OrbitaStore
@testable import OrbitaRuntime

/// Saída do Draugr: alerta urgente e tarefa da mesma mensagem.
private let draugrAlert = """
    {
      "verdict": "alert", "confidence": "high", "summary": "Atraso na entrega",
      "steps": [{ "kind": "warning", "text": "Fala de atraso" }], "rulesApplied": [],
      "outputs": [
        { "kind": "alert", "alert": { "title": "Entrega vai atrasar", "body": "Rita avisou", "level": "urgent", "relatedMessageID": null } }
      ]
    }
    """

/// O Draugr responde com alerta; os nativos ignoram. O Lume segue a fila.
private let byAgent: @Sendable (CompletionRequest) -> FixtureProvider.Reply? = { request in
    if request.system.contains("Você é Draugr, um agente do Órbita") { return .json(draugrAlert) }
    if request.system.contains("Você é o Lume") { return nil }
    return .json(Outputs.ignored)
}

@Suite("Lançar")
struct LaunchTests {
    private func messageFromProduction(_ text: String) -> OrbitEvent {
        OrbitEvent(
            emitter: .source(.whatsapp),
            payload: .message(IncomingMessage(
                id: "LIVE-\(text)", chat: productionChat, chatName: "Produção", isGroup: true,
                sender: "5511900000009@s.whatsapp.net", senderName: "Rita", text: text, sentAt: testDate.addingTimeInterval(3_000)
            )),
            createdAt: testDate.addingTimeInterval(3_000)
        )
    }

    @Test("Do pedido ao lançamento: testar, lançar com a conexão, decidir, mostrar a urgência e desfazer")
    func launchFlow() async throws {
        let harness = try await LumeHarness([
            lumeTurn("Pronto, vou testar.", draft: draugrDraft(), connections: keplerConnection, tool: "testOnHistory"),
        ], route: byAgent)
        let message = try await harness.send("Quero um radar de atrasos do grupo Produção")
        let tested = try #require(message.testResult)
        #expect(tested.map(\.verdict) == [.alert])
        #expect(tested.first?.message?.chat == productionChat)
        let draft = try #require(message.manifestDraft)

        // O teste não grava nada.
        #expect(try await harness.database.decisions.query(DecisionQuery(agents: [draft.id])).isEmpty)

        let response = await harness.service.handle(.launch(draft, trajectories: message.connections))
        #expect(isOK(response))
        guard case .snapshot(let snapshot) = await harness.service.handle(.snapshot) else { Issue.record("sem snapshot"); return }
        let launched = try #require(snapshot.agents.first { $0.id == draft.id })
        #expect(launched.isEnabled)
        #expect(!launched.isNative)
        #expect(launched.version == 1)
        let routes = snapshot.trajectories.filter { $0.to == draft.id || $0.from == .agent(draft.id) }
        #expect(Set(routes.map { "\($0.from.wireValue)>\($0.to.rawValue)" }) == ["source:whatsapp>draugr", "agent:draugr>kepler"])

        // Uma mensagem do grupo chega a ele, com o prompt genérico e as regras que o Lume escreveu.
        await harness.service.publish(messageFromProduction("A entrega de amanhã vai atrasar"))
        try await eventually {
            try await !harness.database.decisions.query(DecisionQuery(agents: [draft.id])).isEmpty
        }
        let request = try #require(harness.provider.requests.last { $0.system.contains("Você é Draugr") })
        #expect(request.model == "claude-haiku-5-5")
        #expect(request.system.contains("Avise só quando algo parou ou vai atrasar uma entrega."))
        guard case .decisionLog(let log) = await harness.service.handle(.decisionLog(DecisionQuery(agents: [draft.id]))) else {
            Issue.record("sem log"); return
        }
        #expect(log.first?.decision.verdict == .alert)
        #expect(log.first?.urgency == .urgent)

        // Desfazer: o agente e as trajetórias saem; a decisão fica no log.
        #expect(isOK(await harness.service.handle(.deleteAgent(draft.id))))
        guard case .snapshot(let after) = await harness.service.handle(.snapshot) else { Issue.record("sem snapshot"); return }
        #expect(!after.agents.contains { $0.id == draft.id })
        #expect(!after.trajectories.contains { $0.to == draft.id || $0.from == .agent(draft.id) })
        #expect(try await harness.database.decisions.query(DecisionQuery(agents: [draft.id])).count == 1)
    }

    @Test("● NOVO sai do log: o agente lançado é novo até decidir, também depois de o Helper subir de novo")
    func freshComesFromTheLog() async throws {
        let harness = try await LumeHarness([], route: byAgent)
        let draft = try #require(try OrbitaJSON.decode(AgentManifestDraft.self, from: draugrDraft())).manifest(now: testDate)
        @Sendable func fresh(_ service: RuntimeService) async -> Set<AgentID>? {
            guard case .snapshot(let snapshot) = await service.handle(.snapshot) else { return nil }
            return snapshot.fresh
        }
        // Os nativos nunca são novos, mesmo sem ter decidido nada.
        #expect(await fresh(harness.service) == [])

        _ = await harness.service.handle(.testOnHistory(draft, days: 7))
        #expect(isOK(await harness.service.handle(.launch(draft, trajectories: []))))
        #expect(await fresh(harness.service) == [draft.id])

        // O Helper reiniciado: outro serviço sobre o mesmo banco, sem memória do lançamento.
        func restarted() async throws -> RuntimeService {
            let keyring = ProviderKeyring(store: InMemorySecretStore())
            try keyring.setKey("sk-ant-test", for: .anthropic)
            let service = RuntimeService(
                database: harness.database, providers: [harness.provider], keyring: keyring, assembler: testAssembler,
                now: { testDate.addingTimeInterval(3600) }
            )
            try await service.start()
            return service
        }
        let second = try await restarted()
        #expect(await fresh(second) == [draft.id])
        await second.stop()

        // A primeira decisão tira o selo, para quem viu a decisão e para quem só lê o log.
        await harness.service.publish(messageFromProduction("A entrega de amanhã vai atrasar"))
        try await eventually {
            try await !harness.database.decisions.query(DecisionQuery(agents: [draft.id])).isEmpty
        }
        try await eventually { await fresh(harness.service) == [] }
        let third = try await restarted()
        #expect(await fresh(third) == [])
        await third.stop()

        // A consulta do log: só quem tem decisão, e só entre os perguntados.
        let known = try await harness.database.decisions.agentsWithDecisions(among: [draft.id, AgentID("ninguem")])
        #expect(known == [draft.id])
        #expect(try await harness.database.decisions.agentsWithDecisions(among: []).isEmpty)
    }

    @Test("Lançar sem testar, ou depois de mudar o rascunho testado, é recusado")
    func launchNeedsTest() async throws {
        let harness = try await LumeHarness([], route: byAgent)
        let draft = try #require(try OrbitaJSON.decode(AgentManifestDraft.self, from: draugrDraft())).manifest(now: testDate)
        guard case .failure(let untested) = await harness.service.handle(.launch(draft, trajectories: [])) else {
            Issue.record("esperava recusa"); return
        }
        #expect(untested == RuntimeService.untested)

        guard case .testResult = await harness.service.handle(.testOnHistory(draft, days: 7)) else { Issue.record("sem teste"); return }
        var changed = draft
        changed.role = "Outra função"
        guard case .failure = await harness.service.handle(.launch(changed, trajectories: [])) else {
            Issue.record("esperava recusa"); return
        }
        // Datas e versão não contam: o mesmo comportamento lança.
        var redated = draft
        redated.updatedAt = testDate.addingTimeInterval(999)
        #expect(isOK(await harness.service.handle(.launch(redated, trajectories: []))))
    }

    @Test("Conexão que o destino não recebe é recusada no lançamento")
    func invalidTrajectory() async throws {
        let harness = try await LumeHarness([], route: byAgent)
        let draft = try #require(try OrbitaJSON.decode(AgentManifestDraft.self, from: draugrDraft())).manifest(now: testDate)
        _ = await harness.service.handle(.testOnHistory(draft, days: 7))
        let wrong = Trajectory(from: .agent(draft.id), to: AgentID("kepler"), carries: [.alert])
        guard case .failure(let reason) = await harness.service.handle(.launch(draft, trajectories: [wrong])) else {
            Issue.record("esperava recusa"); return
        }
        // A mesma explicação das regras de ligar, com nomes, nunca o id técnico.
        #expect(reason == "Draugr produz tarefa e alerta; Kepler só recebe tarefa.")

        // Conexão com mais de um tipo: o motivo também vem em texto, com os nomes.
        let twoKinds = Trajectory(from: .agent(draft.id), to: AgentID("kepler"), carries: [.task, .alert])
        guard case .failure(let shape) = await harness.service.handle(.launch(draft, trajectories: [twoKinds])) else {
            Issue.record("esperava recusa"); return
        }
        #expect(!shape.contains("agent:"))
        #expect(shape.contains("Draugr") && shape.contains("Kepler"))
    }

    @Test("Conexões que fecham um ciclo com o Kepler são recusadas no lançamento")
    func cycleOnLaunch() async throws {
        let harness = try await LumeHarness([], route: byAgent)
        var draft = try #require(try OrbitaJSON.decode(AgentManifestDraft.self, from: draugrDraft())).manifest(now: testDate)
        // Recebe tarefas e devolve tarefas, como o Kepler.
        draft.trigger = .event(.task)
        draft.sources = []
        draft.filters = []
        draft.permissions = [.createTasks]
        draft.outputs = [.task]
        guard case .testResult = await harness.service.handle(.testOnHistory(draft, days: 7)) else { Issue.record("sem teste"); return }
        let both = [
            Trajectory(from: .agent(AgentID("kepler")), to: draft.id, carries: [.task]),
            Trajectory(from: .agent(draft.id), to: AgentID("kepler"), carries: [.task]),
        ]
        guard case .failure(let reason) = await harness.service.handle(.launch(draft, trajectories: both)) else {
            Issue.record("esperava recusa"); return
        }
        #expect(reason.contains("fecharia o ciclo"))
        guard case .snapshot(let snapshot) = await harness.service.handle(.snapshot) else { Issue.record("sem snapshot"); return }
        #expect(!snapshot.agents.contains { $0.id == draft.id })
    }

    @Test("Teste de fora de 1 a 7 dias é recusado; gatilho sem mensagens conta como feito, sem itens")
    func testRange() async throws {
        let harness = try await LumeHarness([], route: byAgent)
        var draft = try #require(try OrbitaJSON.decode(AgentManifestDraft.self, from: draugrDraft())).manifest(now: testDate)
        guard case .failure = await harness.service.handle(.testOnHistory(draft, days: 30)) else { Issue.record("esperava recusa"); return }
        draft.trigger = .manual
        guard case .testResult(let items) = await harness.service.handle(.testOnHistory(draft, days: 7)) else {
            Issue.record("sem teste"); return
        }
        #expect(items.isEmpty)
        #expect(await harness.service.testedBehaviours.contains(AgentManifestDraft(draft)))
    }
}
