import Foundation
import Testing
import OrbitaConnectors
import OrbitaCore
import OrbitaProviders
import OrbitaStore
@testable import OrbitaRuntime

/// Relógio que o teste adianta à mão.
private final class Clock: @unchecked Sendable {
    private let lock = NSLock()
    private var current: Date

    init(_ start: Date) { current = start }

    var now: Date { lock.withLock { current } }
    func set(_ date: Date) { lock.withLock { current = date } }
}

/// O Kepler organiza; quem mais responder devolve uma tarefa, citando a regra que o teste pedir.
private func replies(rule: UUID? = nil) -> @Sendable (CompletionRequest) -> FixtureProvider.Reply? {
    { request in
        if request.system.contains("Você é o Kepler") {
            return .json("""
                { "verdict": "task", "confidence": "high", "summary": "Kepler: tarefa no lugar",
                  "steps": [{ "kind": "ok", "text": "Caixa geral" }], "rulesApplied": [],
                  "outputs": [{ "kind": "task", "task": { "title": "Ver atraso", "projectHint": null, "due": null, "needsCode": false, "urgency": null, "sourceMessageIDs": [], "replaces": [] } }] }
                """)
        }
        return .json(Outputs.task(title: "Ver atraso", rule: rule))
    }
}

private struct Harness {
    let database: OrbitaDatabase
    let provider: FixtureProvider
    let clock: Clock
    let service: RuntimeService

    /// 09:03 em São Paulo (12:03 UTC): a próxima marca de 15 min é 12:15 UTC.
    static let start = testDate.addingTimeInterval(180)
    static let mark = testDate.addingTimeInterval(900)

    init(database: OrbitaDatabase? = nil, clock: Clock = Clock(Harness.start), rule: UUID? = nil) throws {
        self.database = try database ?? OrbitaDatabase.inMemory()
        self.clock = clock
        provider = FixtureProvider([], route: replies(rule: rule))
        service = RuntimeService(
            database: self.database, providers: [provider], keyring: ProviderKeyring(store: InMemorySecretStore()),
            assembler: testAssembler, now: { clock.now }
        )
    }

    func start(_ trajectories: [Trajectory]) async throws {
        try await service.start(seed: SeedData(manifests: [draugr, kepler], trajectories: trajectories))
    }

    func decisions(of agent: String) async throws -> [Decision] {
        try await database.decisions.query(DecisionQuery(agents: [AgentID(agent)]))
    }

    func activity() async throws -> FlowActivity {
        guard case .flowActivity(let activity) = await service.handle(.flowActivity) else {
            throw ProviderError.invalidOutput("flowActivity")
        }
        return activity
    }

    func set(_ trajectories: [Trajectory]) async {
        #expect(isOK(await service.handle(.setTrajectories(trajectories))))
    }

    /// Dá tempo a um agente que não devia receber nada de decidir errado.
    func settle() async throws {
        try await Task.sleep(for: .milliseconds(100))
    }
}

private let draugr: AgentManifest = {
    var manifest = makeManifest("draugr", autonomy: .act, permissions: [.readMessages, .createTasks, .notify], outputs: [.task, .alert])
    manifest.planet = "Draugr"
    return manifest
}()

private let kepler: AgentManifest = {
    var manifest = makeManifest("kepler", trigger: .event(.task), autonomy: .act, permissions: [.createTasks], isNative: true)
    manifest.sources = []
    manifest.filters = []
    return manifest
}()

private func batched(_ seconds: Int = 900) -> Trajectory {
    Trajectory(from: .source(.whatsapp), to: draugr.id, carries: [.message], delivery: .batched(everySeconds: seconds))
}

@Suite("Ligações no runtime: condição, entrega agrupada e atividade do dia")
struct FlowRuntimeTests {
    // MARK: Condição

    @Test("A condição fecha o SYSTEM num bloco à parte, em uma linha, com o id; desligada não vai")
    func conditionInPrompt() throws {
        let rule = Rule(kind: .condition, text: "Só quando citar\nentrega")
        let condition = TrajectoryCondition(rule: rule, origin: "WhatsApp")
        let prompt = testAssembler.assemble(
            manifest: draugr, event: makeMessageEvent(), context: PromptContext(condition: condition), now: testDate
        )
        // O trecho que se repete (e vai para o cache de prompt) é igual com e sem condição.
        #expect(prompt.system == testAssembler.system(for: draugr))
        #expect(!prompt.system.contains("condicao_da_trajetoria"))
        let suffix = try #require(prompt.systemSuffix)
        #expect(suffix.hasPrefix("<condicao_da_trajetoria>") && suffix.hasSuffix("</condicao_da_trajetoria>"))
        #expect(suffix.contains("vinda de WhatsApp"))
        #expect(suffix.contains("id=\(rule.id.uuidString) kind=condition texto: Só quando citar entrega"))
        #expect(prompt.fullSystem == prompt.system + "\n\n" + suffix)

        var off = rule
        off.isEnabled = false
        #expect(testAssembler.conditionSection(TrajectoryCondition(rule: off, origin: "WhatsApp")) == nil)
        #expect(testAssembler.conditionSection(nil) == nil)
    }

    @Test("O evento que chega pela trajetória com condição leva a condição; citar o id dela vale")
    func conditionReachesAgent() async throws {
        let rule = Rule(kind: .condition, text: "Só quando citar entrega")
        let harness = try Harness(rule: rule.id)
        try await harness.start([Trajectory(from: .source(.whatsapp), to: draugr.id, carries: [.message], condition: rule)])
        await harness.service.publish(makeMessageEvent("A entrega vai atrasar"))
        try await eventually { try await !harness.decisions(of: "draugr").isEmpty }

        let request = try #require(harness.provider.requests.last { $0.system.contains("Você é Draugr") })
        #expect(request.systemSuffix?.contains("Só quando citar entrega") == true)
        #expect(!request.system.contains("Só quando citar entrega"))
        let decision = try #require(try await harness.decisions(of: "draugr").first)
        #expect(decision.verdict == .task)
        #expect(decision.rulesApplied == [rule.id])
        await harness.service.stop()
    }

    @Test("A condição vai só com o evento da trajetória dela, não com o que chega ao mesmo destino por outra")
    func conditionOnlyForItsRoute() async throws {
        let rule = Rule(kind: .condition, text: "Só quando citar entrega")
        let harness = try Harness()
        let proxima = makeManifest("proxima", autonomy: .act)
        try await harness.service.start(seed: SeedData(manifests: [draugr, kepler, proxima], trajectories: [
            Trajectory(from: .source(.whatsapp), to: draugr.id, carries: [.message]),
            Trajectory(from: .source(.whatsapp), to: proxima.id, carries: [.message]),
            Trajectory(from: .agent(draugr.id), to: kepler.id, carries: [.task], condition: rule),
            Trajectory(from: .agent(proxima.id), to: kepler.id, carries: [.task]),
        ]))
        await harness.service.publish(makeMessageEvent("A entrega vai atrasar"))
        try await eventually { try await harness.decisions(of: "kepler").count == 2 }

        let toKepler = harness.provider.requests.filter { $0.system.contains("Você é o Kepler") }
        #expect(toKepler.count == 2)
        #expect(toKepler.filter { $0.fullSystem.contains("Só quando citar entrega") }.count == 1)
        await harness.service.stop()
    }

    @Test("Citar a condição de outra trajetória é saída inválida")
    func conditionIDOnlyWhereItApplies() async throws {
        let rule = Rule(kind: .condition, text: "Só quando citar entrega")
        let harness = try Harness(rule: rule.id)
        // A trajetória não tem condição: o id que o modelo cita não existe para este evento.
        try await harness.start([Trajectory(from: .source(.whatsapp), to: draugr.id, carries: [.message])])
        await harness.service.publish(makeMessageEvent("A entrega vai atrasar"))
        try await eventually { try await !harness.decisions(of: "draugr").isEmpty }
        #expect(try await harness.decisions(of: "draugr").first?.verdict == .failed)
        await harness.service.stop()
    }

    // MARK: Entrega agrupada

    @Test("A marca do relógio vem da meia-noite e não passa do dia")
    func deliveryMarks() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try #require(TimeZone(identifier: "America/Sao_Paulo"))
        let day = try #require(calendar.date(from: DateComponents(year: 2026, month: 12, day: 2)))
        func at(_ hour: Int, _ minute: Int, _ second: Int = 0) -> Date {
            day.addingTimeInterval(Double(hour * 3600 + minute * 60 + second))
        }
        #expect(RuntimeService.deliveryTime(after: at(9, 3), every: 900, calendar: calendar) == at(9, 15))
        // Exatamente na marca: a próxima.
        #expect(RuntimeService.deliveryTime(after: at(9, 15), every: 900, calendar: calendar) == at(9, 30))
        #expect(RuntimeService.deliveryTime(after: at(9, 59, 59), every: 3600, calendar: calendar) == at(10, 0))
        #expect(RuntimeService.deliveryTime(after: at(23, 50), every: 900, calendar: calendar) == at(24, 0))
        // Intervalo que não divide o dia: a última entrega é à meia-noite.
        #expect(RuntimeService.deliveryTime(after: at(23, 59), every: 7 * 3600, calendar: calendar) == at(24, 0))
        // Menos de 1 minuto vira 1 minuto.
        #expect(RuntimeService.deliveryTime(after: at(9, 3, 10), every: 5, calendar: calendar) == at(9, 4))
    }

    @Test("Agrupada segura até a marca e entrega tudo junto, na ordem")
    func batchedWaitsForMark() async throws {
        let harness = try Harness()
        let route = batched()
        try await harness.start([route])
        await harness.service.publish(makeMessageEvent("Primeira"))
        await harness.service.publish(makeMessageEvent("Segunda"))

        let pending = try #require(try await harness.activity().pending[route.id])
        #expect(pending.count == 2)
        #expect(pending.deliverAt == Harness.mark)
        try await harness.settle()
        #expect(try await harness.decisions(of: "draugr").isEmpty)

        // Antes da hora, nada sai.
        await harness.service.deliverDue()
        try await harness.settle()
        #expect(try await harness.decisions(of: "draugr").isEmpty)

        harness.clock.set(Harness.mark)
        await harness.service.deliverDue()
        try await eventually { try await harness.decisions(of: "draugr").count == 2 }
        // Mais nova primeiro no log: invertida, é a ordem em que o Draugr decidiu.
        var texts: [String] = []
        for decision in try await harness.decisions(of: "draugr").reversed() {
            if case .message(let message) = try await harness.database.events.get(decision.input)?.payload { texts.append(message.text) }
        }
        #expect(texts == ["Primeira", "Segunda"])
        #expect(try await harness.activity().pending.isEmpty)
        await harness.service.stop()
    }

    @Test("O timer entrega a fila da vez e deixa outro agendado para a próxima, sem cancelar a si mesmo")
    func timerReschedules() async throws {
        let harness = try Harness()
        let proxima = makeManifest("proxima", autonomy: .act)
        let early = batched()   // marca às 12:15
        let late = Trajectory(from: .source(.whatsapp), to: proxima.id, carries: [.message], delivery: .batched(everySeconds: 1800))   // 12:30
        try await harness.service.start(seed: SeedData(manifests: [draugr, proxima], trajectories: [early, late]))
        await harness.service.publish(makeMessageEvent("Primeira"))
        #expect(try await harness.activity().pending.count == 2)

        // Na marca da primeira, quem entrega é o timer, como no app.
        harness.clock.set(Harness.mark)
        await harness.service.scheduleDeliveries()
        let firing = try #require(await harness.service.deliveryTimer)
        try await eventually { try await harness.decisions(of: "draugr").count == 1 }
        try await eventually {
            guard let timer = await harness.service.deliveryTimer else { return false }
            return timer != firing
        }
        let pending = try await harness.activity().pending
        #expect(pending[early.id] == nil)
        #expect(pending[late.id]?.deliverAt == testDate.addingTimeInterval(1800))
        #expect(try await harness.decisions(of: "proxima").isEmpty)
        await harness.service.stop()
    }

    @Test("Sessão encerrada pelo telefone leva junto o texto que esperava a entrega agrupada")
    func sessionEndedDiscardsHeldMessages() async throws {
        let harness = try Harness()
        try await harness.start([batched()])
        await harness.service.publish(makeMessageEvent("Segredo à espera"))
        #expect(try await harness.database.deliveries.pending().count == 1)

        await harness.service.receive(.sessionEnded)
        #expect(try await harness.database.deliveries.pending().isEmpty)
        #expect(try await harness.database.messages.count() == 0)
        await harness.service.stop()
    }

    @Test("Evento que chega para uma trajetória já removida não fica na fila")
    func holdAfterRemoval() async throws {
        let harness = try Harness()
        let route = batched()
        try await harness.start([route])
        await harness.set([])
        // O barramento ainda tinha a rota antiga quando o evento saiu.
        await harness.service.hold(makeMessageEvent("Atrasado"), on: route)
        #expect(try await harness.database.deliveries.pending().isEmpty)
        await harness.service.stop()
    }

    @Test("Na entrega agrupada, filtro e Nunca ler valem de novo: o contato bloqueado enquanto esperava não chega")
    func batchedRechecksFilter() async throws {
        let harness = try Harness()
        try await harness.start([batched()])
        await harness.service.publish(makeMessageEvent("Segredo à espera"))
        #expect(try await harness.database.deliveries.pending().count == 1)

        var blocking = draugr
        blocking.filters.append(.never("5511900000001@s.whatsapp.net"))
        #expect(isOK(await harness.service.handle(.upsertManifest(blocking))))
        harness.clock.set(Harness.mark)
        await harness.service.deliverDue()
        try await harness.settle()
        #expect(try await harness.decisions(of: "draugr").isEmpty)
        #expect(!harness.provider.requests.contains { $0.user.contains("Segredo à espera") })
        await harness.service.stop()
    }

    @Test("A fila fica no banco: reiniciar depois da hora entrega o que esperava")
    func queueSurvivesRestart() async throws {
        let database = try OrbitaDatabase.inMemory()
        let clock = Clock(Harness.start)
        let route = batched()
        let first = try Harness(database: database, clock: clock)
        try await first.start([route])
        await first.service.publish(makeMessageEvent("Antes de parar"))
        await first.service.stop()
        #expect(try await database.deliveries.pending().map(\.count) == [1])

        clock.set(Harness.mark.addingTimeInterval(60))
        let second = try Harness(database: database, clock: clock)
        try await second.start([route])
        try await eventually { try await second.decisions(of: "draugr").count == 1 }
        #expect(try await database.deliveries.pending().isEmpty)
        await second.service.stop()
    }

    @Test("Voltar a Imediata entrega na hora; pausar guarda a fila; remover a descarta")
    func editingTheQueue() async throws {
        let harness = try Harness()
        var route = batched()
        try await harness.start([route])
        await harness.service.publish(makeMessageEvent("Uma"))

        // Pausada, mesmo depois da hora, a fila espera.
        route.isPaused = true
        await harness.set([route])
        harness.clock.set(Harness.mark)
        await harness.service.deliverDue()
        try await harness.settle()
        #expect(try await harness.decisions(of: "draugr").isEmpty)
        #expect(try await harness.activity().pending[route.id]?.count == 1)

        // Retomada, entrega o que passou da hora.
        route.isPaused = false
        await harness.set([route])
        try await eventually { try await harness.decisions(of: "draugr").count == 1 }

        // Imediata: o que esperava sai sem esperar a marca.
        await harness.service.publish(makeMessageEvent("Duas"))
        #expect(try await harness.activity().pending[route.id]?.count == 1)
        route.delivery = .immediate
        await harness.set([route])
        try await eventually { try await harness.decisions(of: "draugr").count == 2 }

        // Removida: a fila vai junto e nada chega.
        route.delivery = .batched(everySeconds: 900)
        await harness.set([route])
        await harness.service.publish(makeMessageEvent("Três"))
        #expect(try await harness.database.deliveries.pending().count == 1)
        await harness.set([])
        #expect(try await harness.database.deliveries.pending().isEmpty)
        harness.clock.set(Harness.mark.addingTimeInterval(900))
        await harness.service.deliverDue()
        try await harness.settle()
        #expect(try await harness.decisions(of: "draugr").count == 2)
        await harness.service.stop()
    }

    // MARK: Atividade do dia

    @Test("Saída de agente em Observar fica gravada com a decisão, mas não conta como publicada")
    func observedOutputsDoNotCount() async throws {
        let harness = try Harness()
        var observer = draugr
        observer.autonomy = .observe
        try await harness.service.start(seed: SeedData(
            manifests: [observer],
            trajectories: [Trajectory(from: .source(.whatsapp), to: observer.id, carries: [.message])]
        ))
        await harness.service.publish(makeMessageEvent("O lote vai atrasar"))
        try await eventually { try await harness.decisions(of: "draugr").count == 1 }
        try await harness.settle()

        let decision = try #require(try await harness.decisions(of: "draugr").first)
        #expect(decision.verdict == .task)
        #expect(try await harness.activity().outputs[observer.id] == nil)
        #expect(try await harness.database.events.published(.task, since: Harness.start.addingTimeInterval(-3600), limit: 20).isEmpty)
        await harness.service.stop()
    }

    @Test("Contagem de hoje por trajetória e por saída; o que passou mostra o resumo do destino")
    func todayActivity() async throws {
        let harness = try Harness()
        let fromWhatsApp = Trajectory(from: .source(.whatsapp), to: draugr.id, carries: [.message])
        let toKepler = Trajectory(from: .agent(draugr.id), to: kepler.id, carries: [.task])
        try await harness.start([fromWhatsApp, toKepler])
        await harness.service.publish(makeMessageEvent("O lote vai atrasar"))
        try await eventually { try await harness.decisions(of: "kepler").count == 1 }
        try await eventually { try await harness.activity().outputs[kepler.id]?[.task] == 1 }

        let activity = try await harness.activity()
        #expect(activity.trajectories[fromWhatsApp.id] == 1)
        #expect(activity.trajectories[toKepler.id] == 1)
        #expect(activity.outputs[draugr.id] == [.task: 1])
        #expect(activity.pending.isEmpty)

        guard case .trajectoryActivity(let passages) = await harness.service.handle(.trajectoryActivity(toKepler.id)) else {
            Issue.record("sem atividade"); return
        }
        #expect(passages.map(\.text) == ["Kepler: tarefa no lugar"])
        #expect(passages.first?.at == Harness.start)
        guard case .trajectoryActivity(let fromSource) = await harness.service.handle(.trajectoryActivity(fromWhatsApp.id)) else {
            Issue.record("sem atividade"); return
        }
        #expect(fromSource.map(\.text) == ["Tarefa criada: Ver atraso"])
        guard case .failure = await harness.service.handle(.trajectoryActivity(UUID())) else {
            Issue.record("esperava recusa"); return
        }

        // No dia seguinte, a contagem recomeça.
        harness.clock.set(Harness.start.addingTimeInterval(86_400))
        let tomorrow = try await harness.activity()
        #expect(tomorrow.trajectories[toKepler.id] == 0)
        #expect(tomorrow.outputs.isEmpty)
        await harness.service.stop()
    }
}
