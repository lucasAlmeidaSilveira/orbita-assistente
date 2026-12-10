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

        await meter.record(UsageTotals(calls: 1, inputTokens: 500, outputTokens: 100), account: proxima, purpose: .chat, model: haiku)
        await meter.record(UsageTotals(calls: 1, inputTokens: 100, cacheReadTokens: 300, outputTokens: 100), account: proxima, purpose: .lume, model: haiku)
        // Muito acima do que era o limite padrão (200.000): a conta só soma.
        await meter.record(UsageTotals(calls: 1, inputTokens: 5_000_000), account: proxima, purpose: .chat, model: haiku)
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
        await first.record(UsageTotals(calls: 1, inputTokens: 700, outputTokens: 100), account: proxima, purpose: .chat, model: haiku)
        await first.record(UsageTotals(calls: 1, inputTokens: 300, outputTokens: 50), account: proxima, purpose: .chat, model: haiku)

        let second = makeMeter(database, hands)
        let line = await second.line(for: proxima)
        #expect(line.tokens == 1_150 && line.calls == 2)

        let rows = try await database.usage.rows(day: "2026-12-02")
        #expect(rows == [UsageStore.Row(
            account: proxima, purpose: .chat, model: haiku,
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
            account: proxima, purpose: .chat, model: haiku
        )
        // Haiku 5.5: 0,10 de entrada + 0,01 lido do cache + 0,125 gravado no cache + 0,50 de saída.
        let cost = try #require(await meter.line(for: proxima).costUSD)
        #expect(abs(cost - 0.735) < 0.000_001)

        // Modelo fora do catálogo: sem preço, sem estimativa.
        await meter.record(UsageTotals(calls: 1, inputTokens: 10), account: proxima, purpose: .chat, model: "modelo-desconhecido")
        #expect(await meter.line(for: proxima).costUSD == nil)
    }

    @Test("O dia é o do fuso do Mac, não o de UTC")
    func dayInLocalTime() throws {
        let late = try #require(OrbitaJSON.parseDate("2026-12-03T02:30:00Z"))
        #expect(UsageMeter.dayKey(late, calendar: saoPaulo) == "2026-12-02")
        #expect(UsageMeter.dayKey(late.addingTimeInterval(1800), calendar: saoPaulo) == "2026-12-03")
    }

    @Test("O que sai pela reserva entra na conta de quem chamou e também à parte, com o custo estimado, e sobrevive a reabrir")
    func reserveUsage() async throws {
        let database = try OrbitaDatabase.inMemory()
        let hands = Hands()
        let meter = makeMeter(database, hands)
        #expect(await meter.reserveLine() == nil)

        struct Reply: Decodable, Sendable { let ok: Bool }
        let request = CompletionRequest(model: haiku, system: "", user: "oi")
        let plan = MeteredProvider(base: FixtureProvider([.json(#"{"ok":true}"#)]), meter: meter, account: proxima, purpose: .chat)
        _ = try await plan.complete(request, returning: Reply.self)
        #expect(await meter.reserveLine() == nil)

        let reserved = MeteredProvider(base: ReserveProvider(), meter: meter, account: proxima, purpose: .chat)
        _ = try await reserved.complete(request, returning: Reply.self)
        let line = try #require(await meter.reserveLine())
        #expect(line.tokens == 576 && line.calls == 1)
        let price = try #require(ModelCatalog.price(of: haiku))
        #expect(line.costUSD == price.cost(of: UsageTotals(calls: 1, inputTokens: 512, outputTokens: 64)))
        #expect(await meter.line(for: proxima).calls == 2)

        // Outro medidor no mesmo banco (o Helper reaberto) lê o dia de novo.
        #expect(await makeMeter(database, hands).reserveLine() == line)
        // No outro dia, começa do zero, e a faxina leva os dias velhos da reserva também.
        hands.advance(untilTomorrow)
        #expect(await meter.reserveLine() == nil)
        try await database.usage.purge(before: UsageMeter.dayKey(hands.now, calendar: saoPaulo))
        #expect(try await database.usage.reserveRows(day: UsageMeter.dayKey(testDate, calendar: saoPaulo)).isEmpty)
    }

    @Test("Toda chamada passa pelo medidor: a resposta boa e a cortada entram na conta; a falha sem resposta, não; a execução com ferramentas conta uma chamada")
    func meteredProvider() async throws {
        let meter = makeMeter(try OrbitaDatabase.inMemory(), Hands())
        let base = FixtureProvider([
            .json(#"{"ok":true}"#), .billedFailure(.invalidOutput("cortada")), .failure(.network("fora do ar")), .json(#"{"ok":true}"#),
        ])
        let metered = MeteredProvider(base: base, meter: meter, account: proxima, purpose: .chat)
        struct Reply: Decodable, Sendable { let ok: Bool }
        let request = CompletionRequest(model: haiku, system: "", user: "oi")

        _ = try await metered.complete(request, returning: Reply.self)
        #expect(await meter.line(for: proxima).tokens == 576)
        await #expect(throws: ProviderError.self) { _ = try await metered.complete(request, returning: Reply.self) }
        #expect(await meter.line(for: proxima).tokens == 1_152)
        await #expect(throws: ProviderError.self) { _ = try await metered.complete(request, returning: Reply.self) }
        let line = await meter.line(for: proxima)
        #expect(line.tokens == 1_152 && line.calls == 2)

        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("orbita-medidor-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let tools = ToolRunRequest(model: haiku, system: "", user: "oi", schema: "{}", workingDirectory: folder, access: ToolRunAccess(), timeout: 60)
        _ = try await metered.runTools(tools, returning: Reply.self)
        let after = await meter.line(for: proxima)
        #expect(after.tokens == 1_152 + 2_304 && after.calls == 3)
    }
}

/// Um provedor que responde como o Claude Code pela reserva: marca a chamada e devolve 512 + 64 tokens.
private struct ReserveProvider: LLMProvider {
    let id = ProviderID.anthropic

    func complete<Output: Decodable & Sendable>(_ request: CompletionRequest, returning: Output.Type) async throws -> Completion<Output> {
        BilledUsage.current?.markReserve()
        let output = try OrbitaJSON.decode(Output.self, from: #"{"ok":true}"#)
        return Completion(output: output, model: request.model, inputTokens: 512, outputTokens: 64, latencyMs: 10)
    }
}
