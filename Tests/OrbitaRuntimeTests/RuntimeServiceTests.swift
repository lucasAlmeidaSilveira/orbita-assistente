import Foundation
import Testing
import OrbitaCore
import OrbitaProviders
import OrbitaStore
@testable import OrbitaRuntime

let repositoryRoot = URL(fileURLWithPath: #filePath)
    .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()

private struct ServiceHarness {
    let database: OrbitaDatabase
    let provider: FixtureProvider
    let secrets = InMemorySecretStore()
    let service: RuntimeService

    init(_ replies: [FixtureProvider.Reply] = [], latch: Latch? = nil) throws {
        database = try OrbitaDatabase.inMemory()
        provider = FixtureProvider(replies, latch: latch)
        service = RuntimeService(
            database: database, providers: [provider], keyring: ProviderKeyring(store: secrets),
            assembler: testAssembler, now: { testDate.addingTimeInterval(3600) }
        )
    }

    static func samples() throws -> SeedData {
        try SeedData.load(from: repositoryRoot.appendingPathComponent("Resources"))
    }

    func decisions(of agent: String) async throws -> [Decision] {
        try await database.decisions.query(DecisionQuery(agents: [AgentID(agent)]))
    }

    /// Publica uma mensagem e devolve o pedido de aprovação que o Proxima abre.
    func pendingApproval() async throws -> ApprovalRequest {
        let updates = await service.updates()
        await service.publish(makeMessageEvent())
        let approval = await firstUpdate(in: updates) { update -> ApprovalRequest? in
            if case .approvalChanged(let approval) = update { return approval }
            return nil
        }
        return try #require(approval)
    }

    func snapshot() async throws -> SystemSnapshot {
        guard case .snapshot(let snapshot) = await service.handle(.snapshot) else {
            throw ProviderError.invalidOutput("snapshot")
        }
        return snapshot
    }
}

func isOK(_ response: RuntimeResponse) -> Bool {
    if case .ok = response { return true }
    return false
}

func failureMessage(_ response: RuntimeResponse) -> String? {
    if case .failure(let message) = response { return message }
    return nil
}

/// Lê avisos até o predicado aceitar um, com limite de tempo.
func firstUpdate<Value: Sendable>(
    in updates: AsyncStream<RuntimeUpdate>, timeout: Duration = .seconds(5),
    where transform: @escaping @Sendable (RuntimeUpdate) -> Value?
) async -> Value? {
    await withTaskGroup(of: Value?.self) { group in
        group.addTask {
            for await update in updates {
                if let value = transform(update) { return value }
            }
            return nil
        }
        group.addTask {
            try? await Task.sleep(for: timeout)
            return nil
        }
        let first = await group.next() ?? nil
        group.cancelAll()
        return first
    }
}

@Suite("RuntimeService")
struct RuntimeServiceTests {
    @Test("Primeira execução grava os planetas de exemplo e o snapshot traz os estados")
    func seedsAndSnapshots() async throws {
        let harness = try ServiceHarness()
        try await harness.service.start(seed: try ServiceHarness.samples())
        let snapshot = try await harness.snapshot()

        #expect(Set(snapshot.agents.map(\.id.rawValue)) == ["proxima", "kepler", "galileo", "hypatia"])
        #expect(snapshot.trajectories.count == 4)
        #expect(snapshot.agentStatus == [
            AgentID("proxima"): .orbiting, AgentID("kepler"): .orbiting, AgentID("galileo"): .orbiting,
            AgentID("hypatia"): .eclipse,
        ])
        #expect(snapshot.pendingApprovals.isEmpty)
        // A Hypatia está em eclipse: o gatilho agendado dela não roda.
        #expect(await harness.service.isScheduled(AgentID("hypatia")) == false)
        await harness.service.stop()
    }

    @Test("A carga inicial acontece uma vez só")
    func seedsOnce() async throws {
        let harness = try ServiceHarness()
        try await harness.service.start(seed: try ServiceHarness.samples())
        #expect(isOK(await harness.service.handle(.deleteAgent(AgentID("hypatia")))))
        await harness.service.stop()

        let again = RuntimeService(
            database: harness.database, providers: [harness.provider],
            keyring: ProviderKeyring(store: harness.secrets), assembler: testAssembler
        )
        try await again.start(seed: try ServiceHarness.samples())
        guard case .snapshot(let snapshot) = await again.handle(.snapshot) else {
            Issue.record("sem snapshot")
            return
        }
        #expect(Set(snapshot.agents.map(\.id.rawValue)) == ["proxima", "kepler", "galileo"])
        await again.stop()
    }

    @Test("Pausar um agente grava, avisa os assinantes e vira eclipse")
    func setEnabled() async throws {
        let harness = try ServiceHarness()
        try await harness.service.start(seed: try ServiceHarness.samples())
        let updates = await harness.service.updates()

        #expect(isOK(await harness.service.handle(.setEnabled(AgentID("proxima"), false))))
        let pushed = await firstUpdate(in: updates) { update -> SystemSnapshot? in
            if case .snapshot(let snapshot) = update { return snapshot }
            return nil
        }
        #expect(pushed?.agentStatus[AgentID("proxima")] == .eclipse)

        let stored = try #require(try await harness.database.manifests.get(AgentID("proxima")))
        #expect(stored.isEnabled == false)
        #expect(stored.version == 2)
        #expect(stored.updatedAt == testDate.addingTimeInterval(3600))
        #expect(stored.createdAt == OrbitaJSON.parseDate("2026-12-02T09:00:00-03:00"))

        // Religar volta para "em órbita"; repetir o mesmo estado não cria versão nova.
        #expect(isOK(await harness.service.handle(.setEnabled(AgentID("proxima"), true))))
        #expect(isOK(await harness.service.handle(.setEnabled(AgentID("proxima"), true))))
        #expect(try await harness.snapshot().agentStatus[AgentID("proxima")] == .orbiting)
        #expect(try await harness.database.manifests.get(AgentID("proxima"))?.version == 3)
        #expect(failureMessage(await harness.service.handle(.setEnabled(AgentID("plutao"), true))) != nil)
        await harness.service.stop()
    }

    @Test("Mensagem vira pedido de aprovação; aprovar leva a tarefa ao próximo agente")
    func approvalFlow() async throws {
        let harness = try ServiceHarness([.json(Outputs.task()), .json(Outputs.ignored)])
        try await harness.service.start(seed: try ServiceHarness.samples())
        let updates = await harness.service.updates()

        await harness.service.publish(makeMessageEvent())
        let approval = await firstUpdate(in: updates) { update -> ApprovalRequest? in
            if case .approvalChanged(let approval) = update { return approval }
            return nil
        }
        let pending = try #require(approval)
        #expect(pending.agent == AgentID("proxima"))

        var snapshot = try await harness.snapshot()
        #expect(snapshot.agentStatus[AgentID("proxima")] == .waitingForYou)
        #expect(snapshot.pendingApprovals == [pending])
        // Enquanto você não aprova, o Kepler não recebeu nada.
        #expect(try await harness.database.decisions.query(DecisionQuery(agents: [AgentID("kepler")])).isEmpty)

        #expect(isOK(await harness.service.handle(.resolveApproval(pending.id, approve: true))))
        try await eventually {
            try await harness.database.decisions.query(DecisionQuery(agents: [AgentID("kepler")])).count == 1
        }
        let kepler = try #require(try await harness.database.decisions.query(DecisionQuery(agents: [AgentID("kepler")])).first)
        #expect(kepler.input == pending.proposed[0].id)
        #expect(kepler.correlationID == pending.proposed[0].correlationID)

        snapshot = try await harness.snapshot()
        #expect(snapshot.agentStatus[AgentID("proxima")] == .orbiting)
        #expect(snapshot.pendingApprovals.isEmpty)
        // Um pedido só é resolvido uma vez.
        #expect(failureMessage(await harness.service.handle(.resolveApproval(pending.id, approve: false))) != nil)

        guard case .decisions(let log) = await harness.service.handle(.decisions(DecisionQuery())) else {
            Issue.record("sem decisões")
            return
        }
        #expect(log.map(\.agent.rawValue) == ["kepler", "proxima"])
        await harness.service.stop()
    }

    @Test("Recusar o pedido não publica nada")
    func rejectApproval() async throws {
        let harness = try ServiceHarness([.json(Outputs.task())])
        try await harness.service.start(seed: try ServiceHarness.samples())
        let updates = await harness.service.updates()
        await harness.service.publish(makeMessageEvent())
        let pending = try #require(await firstUpdate(in: updates) { update -> ApprovalRequest? in
            if case .approvalChanged(let approval) = update { return approval }
            return nil
        })

        #expect(isOK(await harness.service.handle(.resolveApproval(pending.id, approve: false))))
        try await Task.sleep(for: .milliseconds(50))
        #expect(harness.provider.requests.count == 1)
        #expect(try await harness.database.approvals.get(pending.id)?.status == .rejected)
        await harness.service.stop()
    }

    @Test("Falha do provedor marca o agente como falhando até a próxima decisão boa")
    func failingStatus() async throws {
        let harness = try ServiceHarness([.failure(.missingKey(.anthropic)), .json(Outputs.ignored)])
        try await harness.service.start(seed: try ServiceHarness.samples())
        let updates = await harness.service.updates()

        await harness.service.publish(makeMessageEvent())
        let failed = await firstUpdate(in: updates) { update -> Decision? in
            if case .decisionAppended(let decision) = update { return decision }
            return nil
        }
        #expect(failed?.verdict == .failed)
        #expect(try await harness.snapshot().agentStatus[AgentID("proxima")]
            == .failing("Falta a chave de API de Anthropic. Cole a chave em Modelos."))

        await harness.service.publish(makeMessageEvent("oi"))
        try await eventually { try await harness.snapshot().agentStatus[AgentID("proxima")] == .orbiting }
        await harness.service.stop()
    }

    @Test("Agente pausado não recebe eventos")
    func pausedAgentIsDeaf() async throws {
        let harness = try ServiceHarness([.json(Outputs.task())])
        try await harness.service.start(seed: try ServiceHarness.samples())
        #expect(isOK(await harness.service.handle(.setEnabled(AgentID("proxima"), false))))
        await harness.service.publish(makeMessageEvent())
        try await Task.sleep(for: .milliseconds(50))
        #expect(harness.provider.requests.isEmpty)
        #expect(try await harness.database.decisions.query(DecisionQuery()).isEmpty)
        await harness.service.stop()
    }

    @Test("Trocar a autonomia com eventos na fila não perde nenhum")
    func editKeepsQueuedEvents() async throws {
        let latch = Latch()
        let harness = try ServiceHarness(
            [.json(Outputs.task()), .json(Outputs.ignored), .json(Outputs.ignored)], latch: latch
        )
        try await harness.service.start(seed: try ServiceHarness.samples())
        for text in ["primeira", "segunda", "terceira"] {
            await harness.service.publish(makeMessageEvent(text))
        }
        // O modelo está respondendo à primeira; as outras duas esperam na fila.
        try await eventually { harness.provider.requests.count == 1 }

        var proxima = try #require(try await harness.snapshot().agents.first { $0.id == AgentID("proxima") })
        proxima.autonomy = .act
        #expect(isOK(await harness.service.handle(.upsertManifest(proxima))))
        await latch.open()

        try await eventually { try await harness.decisions(of: "proxima").count == 3 }
        // A primeira começou em "sugerir" e termina assim: vira pedido, não é publicada.
        #expect(try await harness.snapshot().pendingApprovals.map(\.agent) == [AgentID("proxima")])
        await harness.service.stop()
    }

    @Test("Nenhum pedido muda isNative: só a carga inicial marca um agente como nativo")
    func isNativeIsKept() async throws {
        let harness = try ServiceHarness([])
        try await harness.service.start(seed: try ServiceHarness.samples())
        var proxima = try #require(try await harness.snapshot().agents.first { $0.id == AgentID("proxima") })
        #expect(proxima.isNative)
        proxima.isNative = false
        #expect(isOK(await harness.service.handle(.upsertManifest(proxima))))
        #expect(try await harness.snapshot().agents.first { $0.id == AgentID("proxima") }?.isNative == true)

        var made = makeManifest("dimidium", isNative: true)
        made.planet = "Dimidium"
        #expect(isOK(await harness.service.handle(.upsertManifest(made))))
        #expect(try await harness.snapshot().agents.first { $0.id == AgentID("dimidium") }?.isNative == false)
        await harness.service.stop()
    }

    @Test("Pausar termina o evento em andamento, descarta a fila e reativar volta a escutar")
    func pauseFinishesInFlightEvent() async throws {
        let latch = Latch()
        let harness = try ServiceHarness([.json(Outputs.ignored), .json(Outputs.ignored)], latch: latch)
        try await harness.service.start(seed: try ServiceHarness.samples())
        for text in ["primeira", "segunda", "terceira"] {
            await harness.service.publish(makeMessageEvent(text))
        }
        try await eventually { harness.provider.requests.count == 1 }

        #expect(isOK(await harness.service.handle(.setEnabled(AgentID("proxima"), false))))
        #expect(try await harness.snapshot().agentStatus[AgentID("proxima")] == .eclipse)
        await latch.open()

        // O evento que já estava no modelo vira decisão; os dois da fila não são processados.
        try await eventually { try await harness.decisions(of: "proxima").count == 1 }
        try await Task.sleep(for: .milliseconds(50))
        #expect(harness.provider.requests.count == 1)

        #expect(isOK(await harness.service.handle(.setEnabled(AgentID("proxima"), true))))
        await harness.service.publish(makeMessageEvent("depois da pausa"))
        try await eventually { try await harness.decisions(of: "proxima").count == 2 }
        await harness.service.stop()
    }

    @Test("Pedidos que se cruzam não corrompem o sistema")
    func overlappingRequests() async throws {
        let harness = try ServiceHarness()
        try await harness.service.start(seed: try ServiceHarness.samples())
        let service = harness.service
        let kepler = AgentID("kepler")

        for round in 0..<20 {
            var manifest = try #require(try await harness.snapshot().agents.first { $0.id == kepler })
            manifest.isEnabled = true
            manifest.autonomy = round.isMultiple(of: 2) ? .act : .suggest
            async let edited = service.handle(.upsertManifest(manifest))
            async let paused = service.handle(.setEnabled(kepler, false))
            _ = await (edited, paused)
            // Quem chegou por último vale, e o que roda bate com o que está gravado.
            let isEnabled = try #require(try await harness.snapshot().agents.first { $0.id == kepler }).isEnabled
            #expect(await service.isRunning(kepler) == isEnabled)
            #expect(try await harness.database.manifests.get(kepler)?.isEnabled == isEnabled)
        }

        async let deleted = service.handle(.deleteAgent(AgentID("proxima")))
        async let paused = service.handle(.setEnabled(AgentID("galileo"), false))
        let responses = await [deleted, paused]
        #expect(responses.allSatisfy(isOK))
        let snapshot = try await harness.snapshot()
        #expect(snapshot.agents.map(\.id.rawValue).sorted() == ["galileo", "hypatia", "kepler"])
        #expect(snapshot.agentStatus[AgentID("galileo")] == .eclipse)
        await harness.service.stop()
    }

    @Test("Aprovar confere de novo a permissão: sem ela o pedido expira e nada é publicado")
    func approvalRechecksPermissions() async throws {
        let harness = try ServiceHarness([.json(Outputs.task())])
        try await harness.service.start(seed: try ServiceHarness.samples())
        let pending = try await harness.pendingApproval()

        var proxima = try #require(try await harness.snapshot().agents.first { $0.id == AgentID("proxima") })
        proxima.permissions.remove(.createTasks)
        proxima.outputs.remove(.task)
        #expect(isOK(await harness.service.handle(.upsertManifest(proxima))))

        let message = failureMessage(await harness.service.handle(.resolveApproval(pending.id, approve: true)))
        #expect(message?.contains("expirou") == true)
        #expect(try await harness.database.approvals.get(pending.id)?.status == .expired)
        #expect(try await harness.snapshot().pendingApprovals.isEmpty)
        try await Task.sleep(for: .milliseconds(50))
        #expect(try await harness.decisions(of: "kepler").isEmpty)
        await harness.service.stop()
    }

    @Test("Apagar o agente expira os pedidos dele")
    func deleteExpiresApprovals() async throws {
        let harness = try ServiceHarness([.json(Outputs.task())])
        try await harness.service.start(seed: try ServiceHarness.samples())
        let pending = try await harness.pendingApproval()

        #expect(isOK(await harness.service.handle(.deleteAgent(AgentID("proxima")))))
        #expect(try await harness.database.approvals.get(pending.id)?.status == .expired)
        #expect(try await harness.snapshot().pendingApprovals.isEmpty)
        #expect(failureMessage(await harness.service.handle(.resolveApproval(pending.id, approve: true))) != nil)
        await harness.service.stop()
    }

    @Test("Gravar a chave do provedor tira o agente do estado de falha")
    func keyClearsFailure() async throws {
        let harness = try ServiceHarness([.failure(.missingKey(.anthropic))])
        try await harness.service.start(seed: try ServiceHarness.samples())
        await harness.service.publish(makeMessageEvent())
        try await eventually {
            if case .failing = try await harness.snapshot().agentStatus[AgentID("proxima")] { return true }
            return false
        }
        #expect(isOK(await harness.service.handle(.setProviderKey(.anthropic, key: "sk-ant-abc"))))
        #expect(try await harness.snapshot().agentStatus[AgentID("proxima")] == .orbiting)
        await harness.service.stop()
    }

    @Test("Manifesto inválido volta com os problemas e não é gravado")
    func upsertValidates() async throws {
        let harness = try ServiceHarness()
        try await harness.service.start(seed: try ServiceHarness.samples())
        var proxima = try #require(try await harness.database.manifests.get(AgentID("proxima")))

        proxima.outputs = [.task, .alert]
        guard case .invalid(let issues) = await harness.service.handle(.upsertManifest(proxima)) else {
            Issue.record("deveria ser inválido")
            return
        }
        #expect(issues.map(\.field) == ["outputs"])
        #expect(try await harness.database.manifests.get(AgentID("proxima"))?.outputs == [.task])

        // Nome de planeta repetido em outro agente.
        var clone = makeManifest("vulcano")
        clone.planet = "próxima"
        guard case .invalid(let planetIssues) = await harness.service.handle(.upsertManifest(clone)) else {
            Issue.record("deveria ser inválido")
            return
        }
        #expect(planetIssues.map(\.field) == ["planet"])

        proxima.outputs = [.task]
        proxima.autonomy = .act
        proxima.version = 99 // a versão é do runtime, não de quem pede
        #expect(isOK(await harness.service.handle(.upsertManifest(proxima))))
        let stored = try #require(try await harness.database.manifests.get(AgentID("proxima")))
        #expect(stored.autonomy == .act)
        #expect(stored.version == 2)

        var lume = makeManifest("lume")
        lume.permissions.insert(.editSystem)
        #expect(failureMessage(await harness.service.handle(.upsertManifest(lume))) != nil)
        await harness.service.stop()
    }

    @Test("Apagar um agente leva junto as trajetórias dele")
    func deleteAgent() async throws {
        let harness = try ServiceHarness()
        try await harness.service.start(seed: try ServiceHarness.samples())
        #expect(isOK(await harness.service.handle(.deleteAgent(AgentID("proxima")))))

        let snapshot = try await harness.snapshot()
        #expect(!snapshot.agents.contains { $0.id == AgentID("proxima") })
        #expect(snapshot.trajectories.map(\.to.rawValue) == ["galileo", "hypatia"])
        #expect(try await harness.database.trajectories.all() == snapshot.trajectories)
        #expect(failureMessage(await harness.service.handle(.deleteAgent(AgentID("proxima")))) != nil)
        await harness.service.stop()
    }

    @Test("Trajetória para agente inexistente é recusada")
    func setTrajectories() async throws {
        let harness = try ServiceHarness()
        try await harness.service.start(seed: try ServiceHarness.samples())
        let loop = Trajectory(from: .agent(AgentID("kepler")), to: AgentID("kepler"), carries: [.task])
        #expect(failureMessage(await harness.service.handle(.setTrajectories([loop])))?.contains("si mesmo") == true)
        let bad = Trajectory(from: .source(.whatsapp), to: AgentID("plutao"), carries: [.message])
        #expect(failureMessage(await harness.service.handle(.setTrajectories([bad]))) != nil)
        let badOrigin = Trajectory(from: .agent(AgentID("plutao")), to: AgentID("kepler"), carries: [.task])
        #expect(failureMessage(await harness.service.handle(.setTrajectories([badOrigin]))) != nil)
        #expect(try await harness.snapshot().trajectories.count == 4)

        let only = Trajectory(from: .source(.whatsapp), to: AgentID("proxima"), carries: [.message])
        #expect(isOK(await harness.service.handle(.setTrajectories([only]))))
        #expect(try await harness.snapshot().trajectories == [only])
        await harness.service.stop()
    }

    @Test("A chave do provedor entra pelo runtime e nunca volta")
    func providerKeys() async throws {
        let harness = try ServiceHarness()
        try await harness.service.start()

        guard case .providers(let before) = await harness.service.handle(.providerStatus) else {
            Issue.record("sem estado dos provedores")
            return
        }
        #expect(before.map(\.provider) == ProviderID.allCases)
        #expect(before.first { $0.provider == .anthropic } == ProviderStatus(provider: .anthropic, isAvailable: true, hasKey: false, access: .apiKey))
        #expect(before.first { $0.provider == .anthropic }?.isReady == false)
        #expect(before.first { $0.provider == .local }?.isAvailable == false)
        // Só a Anthropic escolhe o acesso; os outros vão pela chave.
        #expect(before.filter { $0.provider != .anthropic }.allSatisfy { $0.access == nil })

        #expect(isOK(await harness.service.handle(.setProviderKey(.anthropic, key: "sk-ant-abc"))))
        #expect(try harness.secrets.secret(for: "provider.anthropic") == "sk-ant-abc")
        guard case .providers(let after) = await harness.service.handle(.providerStatus) else {
            Issue.record("sem estado dos provedores")
            return
        }
        #expect(after.first { $0.provider == .anthropic }?.hasKey == true)
        #expect(after.first { $0.provider == .anthropic }?.isReady == true)
        // O estado codificado não carrega a chave.
        #expect(!(try OrbitaJSON.encodeString(RuntimeResponse.providers(after))).contains("sk-ant-abc"))

        #expect(isOK(await harness.service.handle(.setProviderKey(.anthropic, key: nil))))
        #expect(try harness.secrets.secret(for: "provider.anthropic") == nil)
        #expect(failureMessage(await harness.service.handle(.setProviderKey(.local, key: "x"))) != nil)
        await harness.service.stop()
    }

    @Test("Tarefas gravam e voltam pela consulta; pedidos de fases futuras respondem com aviso")
    func tasksAndFuture() async throws {
        let harness = try ServiceHarness()
        try await harness.service.start()
        let task = TaskItem(title: "Enviar orçamento", createdAt: testDate)
        #expect(isOK(await harness.service.handle(.updateTask(task))))
        guard case .tasks(let tasks) = await harness.service.handle(.tasks(TaskQuery(status: [.open]))) else {
            Issue.record("sem tarefas")
            return
        }
        #expect(tasks == [task])
        #expect(failureMessage(await harness.service.handle(.whatsappConnect)) != nil)
        #expect(failureMessage(await harness.service.handle(.launch(makeManifest("draugr"), trajectories: []))) != nil)
        // O acesso pelo Claude Code chega com o adaptador (fase 8, etapa 6).
        for request: RuntimeRequest in [.setAnthropicAccess(.claudeCode), .refreshClaudeCode, .confirmClaudeCodeAuth, .claudeCodeLogin] {
            #expect(failureMessage(await harness.service.handle(request)) == "O acesso pelo Claude Code ainda não está disponível nesta versão.")
        }
        await harness.service.stop()
    }
}
