import Foundation
import Testing
import OrbitaCore
import OrbitaProviders
import OrbitaStore
@testable import OrbitaRuntime

/// Relógio que o teste adianta à mão.
private final class Hands: @unchecked Sendable {
    private let lock = NSLock()
    private var current: Date

    init(_ start: Date = testDate) { current = start }

    var now: Date { lock.withLock { current } }
    func advance(_ seconds: TimeInterval) { lock.withLock { current += seconds } }
}

private let saoPaulo: Calendar = {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone(identifier: "America/Sao_Paulo")!
    return calendar
}()

private let proxima = AgentID("proxima")
private let haiku = "claude-haiku-5-5"
/// Da hora dos testes (09:00 em São Paulo) até um segundo depois da meia-noite.
private let untilTomorrow: TimeInterval = 15 * 3600 + 1

private func makeMeter(_ database: OrbitaDatabase, _ hands: Hands) -> UsageMeter {
    UsageMeter(store: database.usage, calendar: saoPaulo, now: { hands.now })
}

@Suite("Consumo · medidor")
struct UsageMeterTests {
    @Test("O consumo soma por conta, sem teto; à meia-noite do fuso do Mac o dia começa zerado")
    func sumsWithoutLimit() async throws {
        let hands = Hands()
        let meter = makeMeter(try OrbitaDatabase.inMemory(), hands)

        await meter.record(UsageTotals(calls: 1, inputTokens: 500, outputTokens: 100), account: proxima, purpose: .decision, model: haiku)
        await meter.record(UsageTotals(calls: 1, inputTokens: 100, cacheReadTokens: 300, outputTokens: 100), account: proxima, purpose: .preview, model: haiku)
        // Muito acima do que era o limite padrão (200.000): a conta só soma.
        await meter.record(UsageTotals(calls: 1, inputTokens: 5_000_000), account: proxima, purpose: .decision, model: haiku)
        let line = await meter.line(for: proxima)
        #expect(line.tokens == 5_001_100 && line.calls == 3)
        #expect(await meter.line(for: AgentID("kepler")).tokens == 0)

        hands.advance(untilTomorrow)
        let tomorrow = await meter.line(for: proxima)
        #expect(tomorrow.tokens == 0 && tomorrow.calls == 0)
    }

    @Test("O consumo fica no banco: outro medidor sobre o mesmo banco continua de onde parou")
    func survivesRestart() async throws {
        let database = try OrbitaDatabase.inMemory()
        let hands = Hands()
        let first = makeMeter(database, hands)
        await first.record(UsageTotals(calls: 1, inputTokens: 700, outputTokens: 100), account: proxima, purpose: .decision, model: haiku)
        await first.record(UsageTotals(calls: 1, inputTokens: 300, outputTokens: 50), account: proxima, purpose: .decision, model: haiku)

        let second = makeMeter(database, hands)
        let line = await second.line(for: proxima)
        #expect(line.tokens == 1_150 && line.calls == 2)

        let rows = try await database.usage.rows(day: "2026-12-02")
        #expect(rows == [UsageStore.Row(
            account: proxima, purpose: .decision, model: haiku,
            totals: UsageTotals(calls: 2, inputTokens: 1_000, outputTokens: 150)
        )])
        // A limpeza apaga só os dias anteriores ao dado.
        try await database.usage.purge(before: "2026-12-02")
        #expect(try await database.usage.rows(day: "2026-12-02").count == 1)
        try await database.usage.purge(before: "2026-12-03")
        #expect(try await database.usage.rows(day: "2026-12-02").isEmpty)
    }

    @Test("O custo estimado usa o preço de cada modelo e cobra o cache pela fração dele")
    func estimatesCost() async throws {
        let meter = makeMeter(try OrbitaDatabase.inMemory(), Hands())
        await meter.record(
            UsageTotals(calls: 1, inputTokens: 1_000_000, cacheReadTokens: 1_000_000, cacheWriteTokens: 1_000_000, outputTokens: 1_000_000),
            account: proxima, purpose: .decision, model: haiku
        )
        // Haiku 5.5: 0,10 de entrada + 0,01 lido do cache + 0,125 gravado no cache + 0,50 de saída.
        let cost = try #require(await meter.line(for: proxima).costUSD)
        #expect(abs(cost - 0.735) < 0.000_001)

        // Modelo fora do catálogo: sem preço, sem estimativa.
        await meter.record(UsageTotals(calls: 1, inputTokens: 10), account: proxima, purpose: .decision, model: "modelo-desconhecido")
        #expect(await meter.line(for: proxima).costUSD == nil)
    }

    @Test("O dia é o do fuso do Mac, não o de UTC")
    func dayInLocalTime() throws {
        let late = try #require(OrbitaJSON.parseDate("2026-12-03T02:30:00Z"))
        #expect(UsageMeter.dayKey(late, calendar: saoPaulo) == "2026-12-02")
        #expect(UsageMeter.dayKey(late.addingTimeInterval(1800), calendar: saoPaulo) == "2026-12-03")
    }

    @Test("O manifesto gravado com o orçamento antigo ainda abre, e o estado antigo vira em órbita")
    func readsTheOldShape() throws {
        let manifest = makeManifest("proxima")
        var json = try #require(try JSONSerialization.jsonObject(with: OrbitaJSON.encode(manifest)) as? [String: Any])
        #expect(json["budget"] == nil)
        json["budget"] = ["maxTokensPerDay": 200_000, "maxCallsPerMinute": 20]
        let old = try JSONSerialization.data(withJSONObject: json)
        #expect(try OrbitaJSON.decode(AgentManifest.self, from: old) == manifest)
        // Um Helper de antes ainda pode mandar o estado que saiu.
        #expect(try OrbitaJSON.decode(AgentStatus.self, from: Data(#""budgetExceeded""#.utf8)) == .orbiting)
    }
}

/// O runtime com um agente só, relógio à mão e provedor de fixture. Cada chamada gasta 576 tokens.
private struct UsageHarness {
    let database: OrbitaDatabase
    let provider: FixtureProvider
    let hands = Hands(testDate.addingTimeInterval(180))
    let service: RuntimeService

    init(reply: FixtureProvider.Reply = .json(Outputs.ignored)) throws {
        database = try OrbitaDatabase.inMemory()
        provider = FixtureProvider([], route: { _ in reply })
        let hands = self.hands
        service = RuntimeService(
            database: database, providers: [provider], keyring: ProviderKeyring(store: InMemorySecretStore()),
            assembler: testAssembler, now: { hands.now }
        )
    }

    func start() async throws {
        let manifest = makeManifest("proxima", autonomy: .act)
        try await service.start(seed: SeedData(
            manifests: [manifest],
            trajectories: [Trajectory(from: .source(.whatsapp), to: manifest.id, carries: [.message])]
        ))
    }

    func decisions() async throws -> [Decision] {
        try await database.decisions.query(DecisionQuery()).reversed()
    }

    /// Publica uma mensagem e espera o log chegar a `count` decisões.
    func send(_ text: String, expecting count: Int) async throws {
        await service.publish(makeMessageEvent(text))
        try await eventually { try await decisions().count == count }
    }

    func status() async -> AgentStatus? {
        await service.snapshot().agentStatus[proxima]
    }

    func agent() async -> AgentManifest {
        await service.snapshot().agents[0]
    }
}

@Suite("Consumo · no runtime, sem limite")
struct UsageRuntimeTests {
    @Test("Nada para o agente: muitas mensagens seguidas são todas decididas, sem espera, e o consumo só soma")
    func neverStops() async throws {
        let harness = try UsageHarness()
        try await harness.start()
        let texts = (1...30).map { "mensagem \($0)" }
        for text in texts {
            await harness.service.publish(makeMessageEvent(text))
        }
        try await eventually { try await harness.decisions().count == texts.count }
        #expect(try await harness.decisions().allSatisfy { $0.verdict == .ignored })
        #expect(harness.provider.requests.count == texts.count)
        #expect(await harness.status() == .orbiting)

        guard case .usage(let report) = await harness.service.handle(.usage) else {
            Issue.record("sem relatório"); return
        }
        #expect(report.lines.map(\.account) == [.lume, proxima])
        let line = try #require(report.line(for: proxima))
        #expect(line.tokens == 576 * texts.count && line.calls == texts.count)
        await harness.service.stop()
    }

    @Test("Resposta cortada é cobrada: a falha entra no consumo, e o agente segue chamando o modelo")
    func billedFailuresCount() async throws {
        let harness = try UsageHarness(reply: .billedFailure(.truncated))
        try await harness.start()
        try await harness.send("um", expecting: 1)
        try await harness.send("dois", expecting: 2)
        try await harness.send("três", expecting: 3)
        #expect(try await harness.decisions().allSatisfy { $0.verdict == .failed })
        let rows = try await harness.database.usage.rows(day: "2026-12-02")
        #expect(rows.count == 1)
        #expect(rows.first?.totals == UsageTotals(calls: 3, inputTokens: 1_536, outputTokens: 192))
        #expect(harness.provider.requests.count == 3)
        if case .failing = await harness.status() {} else { Issue.record("deveria estar falhando") }
        await harness.service.stop()
    }

    @Test("Falha sem resposta do modelo não entra no consumo")
    func unbilledFailuresAreFree() async throws {
        let harness = try UsageHarness(reply: .failure(.http(status: 400, type: "invalid_request_error", message: "pedido recusado")))
        try await harness.start()
        try await harness.send("um", expecting: 1)
        try await harness.send("dois", expecting: 2)
        #expect(try await harness.database.usage.rows(day: "2026-12-02").isEmpty)
        #expect(harness.provider.requests.count == 2)
        if case .failing = await harness.status() {} else { Issue.record("deveria estar falhando") }
        await harness.service.stop()
    }

    @Test("A prévia conta no consumo do agente, com a finalidade dela")
    func previewCountsOnTheAgent() async throws {
        let harness = try UsageHarness()
        try await harness.start()
        try await harness.send("bom dia", expecting: 1)

        let draft = await harness.agent()
        guard case .preview(let preview) = await harness.service.handle(.previewRules(draft, refresh: true)) else {
            Issue.record("sem prévia"); return
        }
        #expect(preview.items.count == 1)
        let rows = try await harness.database.usage.rows(day: "2026-12-02")
        #expect(rows.map(\.purpose) == [.decision, .preview])
        #expect(rows.allSatisfy { $0.account == proxima && $0.totals.calls == 1 && $0.totals.tokens == 576 })
        await harness.service.stop()
    }
}

@Suite("Consumo · Lume e caixa de entrada")
struct UsageLumeAndInboxTests {
    @Test("A conversa com o Lume e o teste do rascunho contam no consumo do Lume")
    func lumeHasItsOwnAccount() async throws {
        let harness = try await LumeHarness([
            lumeTurn("Pronto. Vou testar nas mensagens da semana.", draft: draugrDraft(), tool: "testOnHistory"),
            lumeTurn("Troquei."),
        ], route: { request in
            request.system.contains("Você é Draugr, um agente do Órbita") ? .json(Outputs.ignored) : nil
        })

        let first = try await harness.send("Quero um agente que me avise de atraso no grupo Produção")
        #expect(first.error == nil)
        let rows = try await harness.database.usage.rows(day: "2026-12-02")
        #expect(rows.allSatisfy { $0.account == .lume })
        #expect(rows.map(\.purpose) == [.lume, .test])
        // O resumo do teste sai do código: uma rodada do Lume só.
        #expect(rows.first { $0.purpose == .lume }?.totals.calls == 1)
        #expect(rows.first { $0.purpose == .lume }?.model == "claude-fable-5-2")
        #expect(rows.first { $0.purpose == .test }?.totals.calls == 1)

        // A conversa segue: nada a fecha por consumo.
        let second = try await harness.send("Troca o modelo")
        #expect(second.error == nil)
        await harness.service.stop()
    }

    @Test("A caixa de entrada não tem teto: o que chega antes de o agente ler é todo decidido")
    func inboxKeepsEverything() async throws {
        let database = try OrbitaDatabase.inMemory()
        let bus = EventBus()
        let manifest = makeManifest(autonomy: .act)
        let notices = Collector<Decision>()
        let runner = AgentRunner(
            manifest: manifest, provider: FixtureProvider([], route: { _ in .json(Outputs.ignored) }), bus: bus,
            events: database.events, decisions: database.decisions,
            gate: AutonomyGate(now: { testDate }), assembler: testAssembler, now: { testDate },
            onNotice: { await notices.add($0) }
        )
        await bus.setRoutes([Trajectory(from: .source(.whatsapp), to: manifest.id, carries: [.message])])
        // O agente ainda não está lendo a caixa: chegam 250 eventos, mais que os 200 de antes.
        let inbox = await bus.subscribe(manifest.id)
        let count = 250
        for index in 1...count {
            await bus.publish(makeMessageEvent("mensagem \(index)"))
        }

        let task = Task { await runner.run(inbox: inbox) }
        try await eventually(timeout: .seconds(20)) {
            try await database.decisions.query(DecisionQuery(limit: 1_000)).count == count
        }
        task.cancel()
        // Nenhum aviso de fila cheia: nada foi descartado.
        #expect(await notices.all.isEmpty)
    }
}
