import Foundation
import Testing
import OrbitaCore
import OrbitaProviders
import OrbitaStore
@testable import OrbitaRuntime

/// Relógio que o teste adianta à mão. A espera de mentira também o adianta, sem dormir.
private final class Hands: @unchecked Sendable {
    private let lock = NSLock()
    private var current: Date
    private var naps: [Duration] = []

    init(_ start: Date = testDate) { current = start }

    var now: Date { lock.withLock { current } }
    var sleeps: [Duration] { lock.withLock { naps } }
    func advance(_ seconds: TimeInterval) { lock.withLock { current += seconds } }

    func sleep(_ duration: Duration) {
        lock.withLock {
            naps.append(duration)
            current += Double(duration.components.seconds) + Double(duration.components.attoseconds) / 1e18
        }
    }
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

private func makeMeter(_ database: OrbitaDatabase, _ hands: Hands) -> BudgetMeter {
    BudgetMeter(store: database.usage, calendar: saoPaulo, now: { hands.now }, sleep: { hands.sleep($0) })
}

@Suite("Orçamento · medidor")
struct BudgetMeterTests {
    @Test("A 21ª chamada do minuto espera a janela abrir; nenhuma se perde e outra conta não espera")
    func waitsForTheMinute() async throws {
        let hands = Hands()
        let meter = makeMeter(try OrbitaDatabase.inMemory(), hands)
        let budget = Budget(maxTokensPerDay: 1_000_000, maxCallsPerMinute: 20)
        for _ in 1...20 {
            try await meter.admit(proxima, budget: budget)
            hands.advance(1)
        }
        #expect(hands.sleeps.isEmpty)

        // A primeira chamada saiu há 20 s: a vaga abre em 40 s.
        try await meter.admit(proxima, budget: budget)
        #expect(hands.sleeps == [.seconds(40)])

        try await meter.admit(AgentID("kepler"), budget: budget)
        #expect(hands.sleeps.count == 1)
    }

    @Test("Passou dos tokens do dia, a conta fecha com o motivo; à meia-noite do fuso do Mac ela abre zerada")
    func closesForTheDay() async throws {
        let hands = Hands()
        let meter = makeMeter(try OrbitaDatabase.inMemory(), hands)
        let budget = Budget(maxTokensPerDay: 1_000, maxCallsPerMinute: 20)

        await meter.record(UsageTotals(calls: 1, inputTokens: 500, outputTokens: 100), account: proxima, purpose: .decision, model: haiku)
        try await meter.ensureOpen(proxima, budget: budget)
        #expect(await !meter.isExhausted(proxima, budget: budget))

        // A conferência é antes da chamada: o dia fecha uma chamada acima do limite.
        await meter.record(UsageTotals(calls: 1, inputTokens: 100, cacheReadTokens: 300, outputTokens: 100), account: proxima, purpose: .preview, model: haiku)
        #expect(await meter.isExhausted(proxima, budget: budget))
        await #expect(throws: BudgetError(limit: 1_000)) { try await meter.admit(proxima, budget: budget) }
        #expect(BudgetError(limit: 200_000).localizedDescription == "Orçamento do dia esgotado: 200.000 tokens. Volta à meia-noite.")
        // Outra conta segue aberta, e subir o limite libera na hora.
        try await meter.ensureOpen(AgentID("kepler"), budget: budget)
        try await meter.ensureOpen(proxima, budget: Budget(maxTokensPerDay: 5_000, maxCallsPerMinute: 20))

        #expect(await meter.resetsAt() == testDate.addingTimeInterval(15 * 3600))
        hands.advance(untilTomorrow)
        try await meter.ensureOpen(proxima, budget: budget)
        let line = await meter.line(for: proxima, budget: budget)
        #expect(line.tokens == 0 && line.calls == 0 && !line.isExhausted)
    }

    @Test("O consumo fica no banco: outro medidor sobre o mesmo banco continua de onde parou")
    func survivesRestart() async throws {
        let database = try OrbitaDatabase.inMemory()
        let hands = Hands()
        let budget = Budget(maxTokensPerDay: 1_000, maxCallsPerMinute: 20)
        let first = makeMeter(database, hands)
        await first.record(UsageTotals(calls: 1, inputTokens: 700, outputTokens: 100), account: proxima, purpose: .decision, model: haiku)
        await first.record(UsageTotals(calls: 1, inputTokens: 300, outputTokens: 50), account: proxima, purpose: .decision, model: haiku)

        let second = makeMeter(database, hands)
        #expect(await second.isExhausted(proxima, budget: budget))
        let line = await second.line(for: proxima, budget: budget)
        #expect(line.tokens == 1_150 && line.calls == 2 && line.isExhausted)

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

    @Test("Com a conta fechada, o primeiro evento é o do log e os outros são contados; ao abrir, a conta sai")
    func gateCountsWhatWasMissed() async throws {
        let hands = Hands()
        let meter = makeMeter(try OrbitaDatabase.inMemory(), hands)
        let budget = Budget(maxTokensPerDay: 1_000, maxCallsPerMinute: 20)
        #expect(await meter.gate(proxima, budget: budget) == .open(missed: 0))

        await meter.record(UsageTotals(calls: 1, inputTokens: 1_200), account: proxima, purpose: .decision, model: haiku)
        #expect(await meter.gate(proxima, budget: budget) == .closed(isFirst: true))
        #expect(await meter.gate(proxima, budget: budget) == .closed(isFirst: false))
        #expect(await meter.gate(proxima, budget: budget) == .closed(isFirst: false))
        #expect(await meter.missedCount(proxima) == 3)
        // Continua fechada: nada a devolver.
        #expect(await meter.reopen(proxima, budget: budget) == nil)

        hands.advance(untilTomorrow)
        #expect(await meter.reopen(proxima, budget: budget) == 3)
        #expect(await meter.reopen(proxima, budget: budget) == nil)
        #expect(await meter.gate(proxima, budget: budget) == .open(missed: 0))
    }

    @Test("O custo estimado usa o preço de cada modelo e cobra o cache pela fração dele")
    func estimatesCost() async throws {
        let meter = makeMeter(try OrbitaDatabase.inMemory(), Hands())
        let budget = Budget()
        await meter.record(
            UsageTotals(calls: 1, inputTokens: 1_000_000, cacheReadTokens: 1_000_000, cacheWriteTokens: 1_000_000, outputTokens: 1_000_000),
            account: proxima, purpose: .decision, model: haiku
        )
        // Haiku 5.5: 0,10 de entrada + 0,01 lido do cache + 0,125 gravado no cache + 0,50 de saída.
        let cost = try #require(await meter.line(for: proxima, budget: budget).costUSD)
        #expect(abs(cost - 0.735) < 0.000_001)

        // Modelo fora do catálogo: sem preço, sem estimativa.
        await meter.record(UsageTotals(calls: 1, inputTokens: 10), account: proxima, purpose: .decision, model: "modelo-desconhecido")
        #expect(await meter.line(for: proxima, budget: budget).costUSD == nil)
    }

    @Test("O dia é o do fuso do Mac, não o de UTC")
    func dayInLocalTime() throws {
        let late = try #require(OrbitaJSON.parseDate("2026-12-03T02:30:00Z"))
        #expect(BudgetMeter.dayKey(late, calendar: saoPaulo) == "2026-12-02")
        #expect(BudgetMeter.dayKey(late.addingTimeInterval(1800), calendar: saoPaulo) == "2026-12-03")
    }

    @Test("Os limites do orçamento têm faixa: zero ou negativo não passa")
    func budgetRange() {
        #expect(Budget().problem == nil)
        #expect(Budget.lume.problem == nil)
        #expect(Budget(maxTokensPerDay: 0, maxCallsPerMinute: 20).problem != nil)
        #expect(Budget(maxTokensPerDay: 200_000, maxCallsPerMinute: 0).problem != nil)
    }
}

/// O runtime com um agente só, relógio à mão e provedor de fixture. Cada chamada gasta 576 tokens.
private struct BudgetHarness {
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
            assembler: testAssembler, now: { hands.now }, sleep: { hands.sleep($0) }
        )
    }

    func start(_ budget: Budget) async throws {
        var manifest = makeManifest("proxima", autonomy: .act)
        manifest.budget = budget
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

    func status() async -> (AgentStatus?, BudgetPause?) {
        let snapshot = await service.snapshot()
        return (snapshot.agentStatus[proxima], snapshot.budgetPauses[proxima])
    }

    func agent() async -> AgentManifest {
        await service.snapshot().agents[0]
    }
}

@Suite("Orçamento · no runtime")
struct BudgetRuntimeTests {
    private let small = Budget(maxTokensPerDay: 1_000, maxCallsPerMinute: 20)

    @Test("O agente que estoura o orçamento para, o log mostra o motivo e ele volta quando o limite sobe")
    func exceedsAndComesBack() async throws {
        let harness = try BudgetHarness()
        try await harness.start(small)
        try await harness.send("bom dia", expecting: 1)
        let updates = await harness.service.updates()
        try await harness.send("tudo bem?", expecting: 2)
        // 1.152 tokens gastos, limite de 1.000: a conta fechou, mas ninguém bateu nela ainda.
        // O app é avisado na hora: a decisão que fechou a conta terminou bem e não avisaria sozinha.
        let pushed = await firstUpdate(in: updates) { update -> Bool? in
            if case .snapshot(let snapshot) = update, snapshot.agentStatus[proxima] == .budgetExceeded { return true }
            return nil
        }
        #expect(pushed == true)
        #expect(await harness.status().0 == .budgetExceeded)
        #expect(await harness.status().1?.missed == 0)

        try await harness.send("consegue ver isso?", expecting: 3)
        let failed = try #require(try await harness.decisions().last)
        #expect(failed.verdict == .failed)
        #expect(failed.error == "Orçamento do dia esgotado: 1.000 tokens. Volta à meia-noite.")
        #expect(failed.usage.inputTokens == 0)
        // O modelo não foi chamado para o evento que bateu no limite.
        #expect(harness.provider.requests.count == 2)
        let (status, pause) = await harness.status()
        #expect(status == .budgetExceeded)
        #expect(pause == BudgetPause(resumesAt: testDate.addingTimeInterval(15 * 3600), missed: 1))

        // Os seguintes saem sem decisão e sem chamada; a mensagem continua guardada, como contexto.
        await harness.service.publish(makeMessageEvent("e aí?"))
        try await eventually { await harness.status().1?.missed == 2 }
        #expect(try await harness.decisions().count == 3)
        #expect(harness.provider.requests.count == 2)
        #expect(try await harness.database.messages.messages(in: ["5511900000001@s.whatsapp.net"], since: .distantPast, limit: 10).count == 4)

        guard case .usage(let report) = await harness.service.handle(.usage) else {
            Issue.record("sem relatório"); return
        }
        #expect(report.lines.map(\.account) == [.lume, proxima])
        let line = try #require(report.line(for: proxima))
        #expect(line.tokens == 1_152 && line.calls == 2 && line.isExhausted)
        #expect(line.budget == small)
        #expect(report.line(for: .lume)?.budget == .lume)

        // Subiu o limite em Modelos: o agente volta na hora e o log diz quantos ficaram de fora.
        var raised = await harness.agent()
        raised.budget = Budget(maxTokensPerDay: 100_000, maxCallsPerMinute: 20)
        #expect(isOK(await harness.service.handle(.upsertManifest(raised))))
        try await eventually { try await harness.decisions().count == 4 }
        let notice = try #require(try await harness.decisions().last)
        #expect(notice.verdict == .ignored)
        #expect(notice.summary == "2 eventos ficaram sem decisão enquanto o orçamento estava esgotado.")
        #expect(notice.usage.inputTokens == 0 && notice.usage.outputTokens == 0)
        // A falha foi do orçamento, não do agente: ele não fica "falhando".
        #expect(await harness.status().0 == .orbiting)
        #expect(await harness.status().1 == nil)
        // O aviso é do Órbita, não uma decisão do agente: só aceita confirmação e não vira exemplo no prompt dele.
        guard case .decisionDetail(let detail) = await harness.service.handle(.decisionDetail(notice.id)) else {
            Issue.record("sem o detalhe do aviso"); return
        }
        #expect(detail.mode == .confirmOnly)
        #expect(failureMessage(await harness.service.handle(.correct(Correction(decision: notice.id, expected: .task), rule: nil))) != nil)
        #expect(isOK(await harness.service.handle(.correct(Correction(decision: notice.id, expected: .ignored), rule: nil))))
        let context = await RuntimeService.promptContext(for: await harness.agent(), event: makeMessageEvent(), database: harness.database)
        #expect(context.examples.isEmpty)

        try await harness.send("agora vai", expecting: 5)
        #expect(harness.provider.requests.count == 3)
        await harness.service.stop()
    }

    @Test("Resposta cortada é cobrada: a falha entra na conta e o orçamento fecha do mesmo jeito")
    func billedFailuresCount() async throws {
        let harness = try BudgetHarness(reply: .billedFailure(.truncated))
        try await harness.start(small)
        try await harness.send("um", expecting: 1)
        try await harness.send("dois", expecting: 2)
        // Duas respostas cortadas: nenhuma decisão útil e 1.152 tokens gastos.
        #expect(try await harness.decisions().allSatisfy { $0.verdict == .failed })
        let rows = try await harness.database.usage.rows(day: "2026-12-02")
        #expect(rows.count == 1)
        #expect(rows.first?.totals == UsageTotals(calls: 2, inputTokens: 1_024, outputTokens: 128))
        #expect(await harness.status().0 == .budgetExceeded)

        // O agente que só falha não gasta sem fim: o terceiro evento já não chama o modelo.
        try await harness.send("três", expecting: 3)
        #expect(try await harness.decisions().last?.error == "Orçamento do dia esgotado: 1.000 tokens. Volta à meia-noite.")
        #expect(harness.provider.requests.count == 2)
        await harness.service.stop()
    }

    @Test("Falha sem resposta do modelo não gasta do orçamento")
    func unbilledFailuresAreFree() async throws {
        let harness = try BudgetHarness(reply: .failure(.http(status: 400, type: "invalid_request_error", message: "pedido recusado")))
        try await harness.start(small)
        try await harness.send("um", expecting: 1)
        try await harness.send("dois", expecting: 2)
        try await harness.send("três", expecting: 3)
        #expect(try await harness.database.usage.rows(day: "2026-12-02").isEmpty)
        #expect(harness.provider.requests.count == 3)
        if case .failing = await harness.status().0 {} else { Issue.record("deveria estar falhando, não sem orçamento") }
        await harness.service.stop()
    }

    @Test("À meia-noite o agente volta sozinho e o log ganha o que ficou sem decisão")
    func comesBackAtMidnight() async throws {
        let harness = try BudgetHarness()
        try await harness.start(small)
        try await harness.send("um", expecting: 1)
        try await harness.send("dois", expecting: 2)
        try await harness.send("três", expecting: 3)
        #expect(await harness.status().0 == .budgetExceeded)

        harness.hands.advance(untilTomorrow)
        await harness.service.budgetDayChanged()
        #expect(await harness.status().0 == .orbiting)
        let notice = try #require(try await harness.decisions().last)
        #expect(notice.summary == "1 evento ficou sem decisão enquanto o orçamento estava esgotado.")
        #expect(try await harness.decisions().count == 4)

        // Sem nada perdido, a virada do dia não escreve no log.
        await harness.service.budgetDayChanged()
        #expect(try await harness.decisions().count == 4)
        await harness.service.stop()
    }

    @Test("No limite de chamadas por minuto o agente espera a vez: todas as mensagens são decididas")
    func waitsInsteadOfLosing() async throws {
        let harness = try BudgetHarness()
        try await harness.start(Budget(maxTokensPerDay: 1_000_000, maxCallsPerMinute: 2))
        for text in ["um", "dois", "três"] {
            await harness.service.publish(makeMessageEvent(text))
        }
        try await eventually { try await harness.decisions().count == 3 }
        #expect(try await harness.decisions().allSatisfy { $0.verdict == .ignored })
        #expect(harness.provider.requests.count == 3)
        // A terceira esperou a janela de 60 s; o agente segue em órbita.
        #expect(harness.hands.sleeps == [.seconds(60)])
        #expect(await harness.status().0 == .orbiting)
        await harness.service.stop()
    }

    @Test("Prévia gasta da conta do agente; com o orçamento esgotado ela responde o motivo sem chamar o modelo")
    func previewUsesTheAgentBudget() async throws {
        let harness = try BudgetHarness()
        try await harness.start(Budget(maxTokensPerDay: 1_500, maxCallsPerMinute: 20))
        try await harness.send("bom dia", expecting: 1)

        // A prévia roda sobre a mensagem de hoje e gasta mais 576 tokens da mesma conta.
        let draft = await harness.agent()
        guard case .preview(let preview) = await harness.service.handle(.previewRules(draft, refresh: true)), case let items = preview.items else {
            Issue.record("sem prévia"); return
        }
        #expect(items.count == 1)
        let rows = try await harness.database.usage.rows(day: "2026-12-02")
        #expect(rows.map(\.purpose) == [.decision, .preview])
        #expect(rows.allSatisfy { $0.account == proxima && $0.totals.calls == 1 && $0.totals.tokens == 576 })

        // Mais uma decisão fecha a conta (1.728 de 1.500). Mudou a regra: a prévia teria de chamar o modelo.
        try await harness.send("tudo bem?", expecting: 2)
        var changed = draft
        changed.rules = [Rule(kind: .ignore, text: "Ignore cumprimentos.")]
        let calls = harness.provider.requests.count
        // Abrir a tela não gasta nada, então responde mesmo com a conta fechada: diz o que falta.
        guard case .preview(let stale) = await harness.service.handle(.previewRules(changed, refresh: false)) else {
            Issue.record("sem prévia"); return
        }
        #expect(stale.items.isEmpty && stale.pending == 2)
        // O botão é que esbarra no orçamento, com o motivo.
        let message = failureMessage(await harness.service.handle(.previewRules(changed, refresh: true)))
        #expect(message == "Orçamento do dia esgotado: 1.500 tokens. Volta à meia-noite.")
        #expect(harness.provider.requests.count == calls)
        await harness.service.stop()
    }

    @Test("Orçamento fora da faixa não é gravado, nem no agente nem no Lume")
    func rejectsBadBudgets() async throws {
        let harness = try BudgetHarness()
        try await harness.start(small)
        var broken = await harness.agent()
        broken.budget = Budget(maxTokensPerDay: 0, maxCallsPerMinute: 20)
        #expect(failureMessage(await harness.service.handle(.upsertManifest(broken)))?.contains("tokens por dia") == true)
        #expect(await harness.agent().budget == small)

        #expect(failureMessage(await harness.service.handle(.setLumeBudget(Budget(maxTokensPerDay: 300_000, maxCallsPerMinute: 0)))) != nil)
        let lume = Budget(maxTokensPerDay: 50_000, maxCallsPerMinute: 5)
        #expect(isOK(await harness.service.handle(.setLumeBudget(lume))))
        guard case .usage(let report) = await harness.service.handle(.usage) else {
            Issue.record("sem relatório"); return
        }
        #expect(report.line(for: .lume)?.budget == lume)
        await harness.service.stop()
    }
}

@Suite("Orçamento · Lume e fila cheia")
struct BudgetLumeAndQueueTests {
    @Test("A conversa com o Lume e o teste do rascunho gastam da conta do Lume; esgotada, ele diz o motivo")
    func lumeHasItsOwnBudget() async throws {
        let harness = try await LumeHarness([
            lumeTurn("Pronto. Vou testar nas mensagens da semana.", draft: draugrDraft(), tool: "testOnHistory"),
        ], route: { request in
            request.system.contains("Você é Draugr, um agente do Órbita") ? .json(Outputs.ignored) : nil
        })
        // 1.000 tokens: a rodada do Lume e o teste (576 cada) passam do limite.
        #expect(isOK(await harness.service.handle(.setLumeBudget(Budget(maxTokensPerDay: 1_000, maxCallsPerMinute: 10)))))

        let first = try await harness.send("Quero um agente que me avise de atraso no grupo Produção")
        #expect(first.error == nil)
        let rows = try await harness.database.usage.rows(day: "2026-12-02")
        #expect(rows.allSatisfy { $0.account == .lume })
        #expect(rows.map(\.purpose) == [.lume, .test])
        // O resumo do teste sai do código: uma rodada do Lume só.
        #expect(rows.first { $0.purpose == .lume }?.totals.calls == 1)
        #expect(rows.first { $0.purpose == .lume }?.model == "claude-fable-5-2")
        #expect(rows.first { $0.purpose == .test }?.totals.calls == 1)

        let calls = harness.provider.requests.count
        let second = try await harness.send("Troca o modelo")
        #expect(second.error?.contains("Orçamento do dia esgotado: 1.000 tokens") == true)
        #expect(harness.provider.requests.count == calls)
        await harness.service.stop()
    }

    @Test("A caixa de entrada cheia conta o que descartou, e o agente registra no log quantos ficaram sem decisão")
    func fullInboxIsLogged() async throws {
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
        // O agente ainda não está lendo a caixa: 203 eventos chegam e ela guarda 200.
        let inbox = await bus.subscribe(manifest.id)
        for index in 1...(EventBus.inboxLimit + 3) {
            await bus.publish(makeMessageEvent("mensagem \(index)"))
        }

        let task = Task { await runner.run(inbox: inbox) }
        let notice = try #require(await notices.wait(for: 1).first)
        task.cancel()
        #expect(notice.verdict == .ignored)
        #expect(notice.summary == "3 eventos ficaram sem decisão: chegaram mais rápido que o limite de 20 chamadas por minuto.")
        #expect(notice.steps.map(\.text) == ["Registrado pelo Órbita, sem chamar o modelo."])
        // A conta zera depois de registrada.
        #expect(await bus.takeDropped(manifest.id) == 0)
    }
}
