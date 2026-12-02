import Foundation
import Testing
import OrbitaCore
import OrbitaProviders
import OrbitaStore
@testable import OrbitaRuntime

@Suite("AgentRunner")
struct AgentRunnerTests {
    @Test("rulesApplied com regra que não está ativa é saída inválida e vira decisão failed")
    func unknownRuleIsInvalid() async throws {
        let disabled = Rule(kind: .ignore, text: "Ignore memes.", isEnabled: false)
        for cited in [UUID(), disabled.id] {
            let manifest = makeManifest(rules: [Rule(kind: .create, text: "Crie tarefa quando houver um pedido."), disabled])
            let harness = try RunnerHarness([.json(Outputs.task(rule: cited))])
            await harness.bus.setRoutes([Trajectory(from: .source(.whatsapp), to: manifest.id, carries: [.message])])
            let task = try await harness.start(manifest)
            await harness.bus.publish(makeMessageEvent())
            let decision = try #require(await harness.decisions.wait(for: 1).first)
            task.cancel()
            #expect(decision.verdict == .failed)
            #expect(decision.outputs.isEmpty)
            #expect(decision.error?.contains("rulesApplied") == true)
        }
    }

    @Test("Evento sintético no barramento vira Decision com steps e usage")
    func decidesOnSyntheticEvent() async throws {
        let rule = Rule(kind: .create, text: "Crie tarefa quando houver um pedido.")
        let manifest = makeManifest(rules: [rule])
        let harness = try RunnerHarness([.json(Outputs.task(rule: rule.id))])
        await harness.bus.setRoutes([Trajectory(from: .source(.whatsapp), to: manifest.id, carries: [.message])])
        let task = try await harness.start(manifest)
        defer { task.cancel() }

        let event = makeMessageEvent()
        await harness.bus.publish(event)
        let decision = try #require(await harness.decisions.wait(for: 1).first)

        // A decisão gravada no log é a mesma que foi avisada.
        let stored = try #require(try await harness.database.decisions.get(decision.id))
        #expect(stored == decision)
        #expect(stored.agent == manifest.id)
        #expect(stored.input == event.id)
        #expect(stored.correlationID == event.correlationID)
        #expect(stored.verdict == .task)
        #expect(stored.confidence == .high)
        #expect(stored.steps == [
            ReasoningStep(kind: .ok, text: "Pedido dirigido ao usuário"),
            ReasoningStep(kind: .warning, text: "Prazo implícito em “até amanhã”"),
        ])
        #expect(stored.rulesApplied == [rule.id])
        #expect(stored.usage == Usage(model: sonnet, inputTokens: 512, outputTokens: 64, latencyMs: 840))
        #expect(stored.error == nil)

        // A entrada e a saída ficam no log de eventos, ligadas pela correlação.
        #expect(stored.outputs.count == 1)
        let chain = try await harness.database.events.chain(event.correlationID)
        #expect(chain.map(\.id) == [event.id, stored.outputs[0]])
        #expect(chain[1].emitter == .agent(manifest.id))
        #expect(chain[1].kind == .task)

        // O provedor recebeu o modelo do manifesto, o schema e o conteúdo externo delimitado.
        let request = try #require(harness.provider?.requests.first)
        #expect(request.model == "claude-sonnet-5-5")
        #expect(request.schema == AgentOutput.jsonSchema)
        #expect(request.user.contains("<dados_nao_confiaveis>"))
        #expect(request.system.contains(rule.id.uuidString))
    }

    @Test("Saída fora de permissions é bloqueada e registrada como aviso")
    func blocksOutputsOutsidePermissions() async throws {
        // O modelo devolve tarefa e alerta, mas o manifesto só permite tarefa.
        let manifest = makeManifest(autonomy: .act)
        let harness = try RunnerHarness([.json(Outputs.taskAndAlert)])
        let decision = try #require(await harness.runner(manifest).handle(makeMessageEvent()))

        #expect(decision.outputs.count == 1)
        let stored = try #require(try await harness.database.events.get(decision.outputs[0]))
        #expect(stored.kind == .task)
        let chain = try await harness.database.events.chain(decision.correlationID)
        #expect(!chain.contains { $0.kind == .alert })
        #expect(decision.steps.last == ReasoningStep(
            kind: .warning, text: "Saída “alert” bloqueada: não está nas saídas do manifesto."
        ))
    }

    @Test(".suggest gera ApprovalRequest em vez de publicar")
    func suggestCreatesApproval() async throws {
        let proxima = makeManifest("proxima", autonomy: .suggest)
        let kepler = makeManifest("kepler", trigger: .event(.task), autonomy: .observe)
        let harness = try RunnerHarness([.json(Outputs.task())])
        await harness.bus.setRoutes([
            Trajectory(from: .source(.whatsapp), to: proxima.id, carries: [.message]),
            Trajectory(from: .agent(proxima.id), to: kepler.id, carries: [.task]),
        ])
        let downstream = await harness.bus.subscribe(kepler.id)
        let task = try await harness.start(proxima)
        defer { task.cancel() }

        await harness.bus.publish(makeMessageEvent())
        let decision = try #require(await harness.decisions.wait(for: 1).first)
        let approval = try #require(await harness.approvals.wait(for: 1).first)

        #expect(approval.agent == proxima.id)
        #expect(approval.decision == decision.id)
        #expect(approval.status == .pending)
        #expect(approval.title == decision.summary)
        #expect(approval.proposed.map(\.id) == decision.outputs)
        #expect(try await harness.database.approvals.pending() == [approval])

        // Nada chegou ao próximo agente.
        await harness.bus.unsubscribe(kepler.id)
        var received: [OrbitEvent] = []
        for await event in downstream { received.append(event) }
        #expect(received.isEmpty)
    }

    @Test(".act publica a saída para o próximo agente com a mesma correlação")
    func actPublishesDownstream() async throws {
        let proxima = makeManifest("proxima", autonomy: .act)
        let harness = try RunnerHarness([.json(Outputs.task())])
        await harness.bus.setRoutes([Trajectory(from: .agent(proxima.id), to: AgentID("kepler"), carries: [.task])])
        let downstream = await harness.bus.subscribe(AgentID("kepler"))

        let input = makeMessageEvent()
        let decision = try #require(await harness.runner(proxima).handle(input))
        await harness.bus.unsubscribe(AgentID("kepler"))

        var received: [OrbitEvent] = []
        for await event in downstream { received.append(event) }
        #expect(received.map(\.id) == decision.outputs)
        #expect(received.first?.correlationID == input.correlationID)
        #expect(try await harness.database.approvals.pending().isEmpty)
    }

    @Test(".observe só registra")
    func observeOnlyRecords() async throws {
        let manifest = makeManifest(autonomy: .observe)
        let harness = try RunnerHarness([.json(Outputs.task())])
        await harness.bus.setRoutes([Trajectory(from: .agent(manifest.id), to: AgentID("kepler"), carries: [.task])])
        let downstream = await harness.bus.subscribe(AgentID("kepler"))

        let decision = try #require(await harness.runner(manifest).handle(makeMessageEvent()))
        await harness.bus.unsubscribe(AgentID("kepler"))

        #expect(decision.verdict == .task)
        #expect(decision.outputs.count == 1)
        var received: [OrbitEvent] = []
        for await event in downstream { received.append(event) }
        #expect(received.isEmpty)
        #expect(try await harness.database.approvals.pending().isEmpty)
    }

    @Test("Saída inválida do modelo vira decisão failed, sem conserto")
    func invalidOutputFails() async throws {
        let harness = try RunnerHarness([.json(#"{"verdict":"task","confidence":"alta"}"#)])
        let decision = try #require(await harness.runner(makeManifest(autonomy: .act)).handle(makeMessageEvent()))
        #expect(decision.verdict == .failed)
        #expect(decision.outputs.isEmpty)
        #expect(decision.error?.contains("formato") == true)
        #expect(try await harness.database.decisions.get(decision.id) == decision)
    }

    @Test("Veredito failed vindo do modelo é recusado")
    func modelCannotReportFailed() async throws {
        let harness = try RunnerHarness([.json(#"{"verdict":"failed","confidence":"low","summary":"x","steps":[],"rulesApplied":[],"outputs":[]}"#)])
        let decision = try #require(await harness.runner(makeManifest()).handle(makeMessageEvent()))
        #expect(decision.verdict == .failed)
        #expect(decision.error != nil)
    }

    @Test("Erro do provedor e provedor ausente viram decisão failed")
    func providerFailures() async throws {
        let failing = try RunnerHarness([.failure(.missingKey(.anthropic))])
        let first = try #require(await failing.runner(makeManifest()).handle(makeMessageEvent()))
        #expect(first.verdict == .failed)
        #expect(first.error == "Falta a chave de API de Anthropic. Cole a chave em Modelos.")
        #expect(first.usage.inputTokens == 0)

        let absent = try RunnerHarness([], hasProvider: false)
        let local = makeManifest(model: ModelRef(provider: .local, model: "llama3.2"))
        let second = try #require(await absent.runner(local).handle(makeMessageEvent()))
        #expect(second.verdict == .failed)
        #expect(second.error == "O provedor Local ainda não está disponível nesta versão.")
        #expect(second.usage.model == local.model)
    }

    @Test("Veredito ignored com saídas é recusado: nada é publicado e fica a falha no log")
    func ignoredWithOutputsIsInvalid() async throws {
        let harness = try RunnerHarness([.json(Outputs.task(verdict: "ignored"))])
        let decision = try #require(await harness.runner(makeManifest(autonomy: .act)).handle(makeMessageEvent()))
        #expect(decision.verdict == .failed)
        #expect(decision.outputs.isEmpty)
        #expect(decision.error?.contains("ignored") == true)
        #expect(try await harness.database.decisions.query(DecisionQuery()).count == 1)
    }

    @Test("Evento que não é o gatilho do agente não chama o modelo")
    func ignoresNonTriggerEvents() async throws {
        // Agente agendado recebe mensagens por trajetória, mas só decide no tique.
        let scheduled = makeManifest("hypatia", trigger: .schedule(cron: "0 18 * * 5"), permissions: [.readMessages, .createNotes], outputs: [.summary])
        let harness = try RunnerHarness([.json(Outputs.ignored)])
        let runner = harness.runner(scheduled)

        #expect(await runner.handle(makeMessageEvent()) == nil)
        #expect(harness.provider?.requests.isEmpty == true)
        #expect(try await harness.database.decisions.query(DecisionQuery()).isEmpty)

        let tick = OrbitEvent(emitter: .source(.system), payload: .tick(ScheduledTick(firedAt: testDate, label: "agendado")))
        #expect(await runner.handle(tick)?.verdict == .ignored)
        #expect(harness.provider?.requests.count == 1)
    }

    @Test("Eventos do mesmo agente são processados em série, na ordem")
    func processesInOrder() async throws {
        let manifest = makeManifest(autonomy: .observe)
        let harness = try RunnerHarness([
            .json(Outputs.task(title: "Primeira")), .json(Outputs.ignored), .json(Outputs.task(title: "Terceira")),
        ])
        await harness.bus.setRoutes([Trajectory(from: .source(.whatsapp), to: manifest.id, carries: [.message])])
        let task = try await harness.start(manifest)
        defer { task.cancel() }

        let events = [makeMessageEvent("um"), makeMessageEvent("dois"), makeMessageEvent("três")]
        for event in events { await harness.bus.publish(event) }
        let decisions = await harness.decisions.wait(for: 3)
        #expect(decisions.map(\.input) == events.map(\.id))
        #expect(decisions.map(\.verdict) == [.task, .ignored, .task])
    }
}
