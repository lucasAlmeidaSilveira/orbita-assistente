import Foundation
import Testing
import OrbitaCore
import OrbitaProviders
import OrbitaStore
@testable import OrbitaRuntime

private let proxima = AgentID("proxima")
/// 15:00 em São Paulo no dia dos testes: o plano volta seis horas depois de `testDate` (09:00).
private let returnTime = testDate.addingTimeInterval(6 * 3600)
private let exhausted = ProviderPause(error: .planExhausted(resetsAt: returnTime), until: returnTime)

/// O texto que o agente grava, calculado como o erro o calcula (com o relógio do Mac).
private var exhaustedText: String {
    ProviderError.planExhausted(resetsAt: returnTime).errorDescription ?? ""
}

/// O runtime com um agente só e o provedor de fixture, que para quando o teste manda.
private struct PlanStopHarness {
    let database: OrbitaDatabase
    let provider: FixtureProvider
    let service: RuntimeService

    init(_ replies: [FixtureProvider.Reply]? = nil) throws {
        database = try OrbitaDatabase.inMemory()
        provider = replies.map { FixtureProvider($0) } ?? FixtureProvider([], route: { _ in .json(Outputs.ignored) })
        service = RuntimeService(
            database: database, providers: [provider], keyring: ProviderKeyring(store: InMemorySecretStore()),
            assembler: testAssembler, now: { testDate.addingTimeInterval(180) }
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

    func send(_ text: String, expecting count: Int) async throws {
        await service.publish(makeMessageEvent(text))
        try await eventually { try await decisions().count == count }
    }

    func status() async -> AgentStatus? {
        await service.snapshot().agentStatus[proxima]
    }
}

/// O plano do Claude Code esgotado no runtime (fase 8, etapa 4): o padrão do orçamento.
@Suite("Acesso pelo Claude Code · plano esgotado no runtime")
struct PlanExhaustedRuntimeTests {
    @Test("O agente grava a falha uma vez e conta o resto; na volta, o log diz quantos ficaram de fora e ele sai do falhando")
    func agentStopsAndComesBack() async throws {
        let harness = try PlanStopHarness()
        try await harness.start()
        try await harness.send("bom dia", expecting: 1)
        harness.provider.setPause(exhausted)

        try await harness.send("tudo bem?", expecting: 2)
        let failed = try #require(try await harness.decisions().last)
        #expect(failed.verdict == .failed)
        #expect(failed.error == exhaustedText)
        #expect(failed.usage.inputTokens == 0)
        #expect(await harness.status() == .failing(exhaustedText))
        #expect(harness.provider.requests.count == 1)

        // Os seguintes são contados, sem decisão e sem chamada.
        await harness.service.publish(makeMessageEvent("e aí?"))
        await harness.service.publish(makeMessageEvent("alô?"))
        try await eventually { await harness.service.planMissed(proxima) == 2 }
        #expect(try await harness.decisions().count == 2)
        #expect(harness.provider.requests.count == 1)
        #expect(await harness.status() == .failing(exhaustedText))

        // Antes da hora nada muda.
        await harness.service.planResumed()
        #expect(try await harness.decisions().count == 2)
        #expect(await harness.service.planMissed(proxima) == 2)

        // Na hora de volta: o aviso no log e o agente de volta à órbita.
        harness.provider.setPause(nil)
        await harness.service.planResumed()
        let notice = try #require(try await harness.decisions().last)
        #expect(notice.verdict == .ignored)
        #expect(notice.summary == "2 eventos ficaram sem decisão enquanto o plano do Claude Code estava esgotado.")
        #expect(notice.usage.inputTokens == 0 && notice.usage.outputTokens == 0)
        #expect(await harness.status() == .orbiting)
        #expect(await harness.service.planMissed(proxima) == nil)

        try await harness.send("voltou?", expecting: 4)
        #expect(harness.provider.requests.count == 2)
        await harness.service.stop()
    }

    @Test("A chamada que acha o plano esgotado é a que vai ao log, e o runtime acorda na hora de volta")
    func callFindsTheLimit() async throws {
        let harness = try PlanStopHarness([.json(Outputs.ignored), .exhausted(exhausted), .json(Outputs.ignored)])
        try await harness.start()
        try await harness.send("um", expecting: 1)
        try await harness.send("dois", expecting: 2)
        #expect(try await harness.decisions().last?.error == exhaustedText)
        #expect(harness.provider.requests.count == 2)
        #expect(await harness.service.planResumeAt == returnTime)

        await harness.service.publish(makeMessageEvent("três"))
        try await eventually { await harness.service.planMissed(proxima) == 1 }
        #expect(harness.provider.requests.count == 2)

        harness.provider.setPause(nil)
        await harness.service.planResumed()
        #expect(try await harness.decisions().last?.summary == "1 evento ficou sem decisão enquanto o plano do Claude Code estava esgotado.")
        #expect(await harness.service.planResumeAt == nil)
        #expect(await harness.status() == .orbiting)
        await harness.service.stop()
    }

    @Test("Se o bloqueio foi estendido, o agente continua parado e o despertador espera a hora nova")
    func extendedBlock() async throws {
        let harness = try PlanStopHarness()
        try await harness.start()
        harness.provider.setPause(exhausted)
        try await harness.send("um", expecting: 1)
        #expect(await harness.service.planResumeAt == returnTime)

        let later = returnTime.addingTimeInterval(3600)
        harness.provider.setPause(ProviderPause(error: .planExhausted(resetsAt: later), until: later))
        await harness.service.planResumed()
        #expect(await harness.service.planResumeAt == later)
        #expect(await harness.service.planMissed(proxima) == 0)
        #expect(await harness.status() == .failing(exhaustedText))

        harness.provider.setPause(nil)
        await harness.service.planResumed()
        #expect(await harness.service.planResumeAt == nil)
        #expect(await harness.status() == .orbiting)
        await harness.service.stop()
    }

    @Test("Sem nada perdido, a volta só tira o falhando, sem escrever no log")
    func comesBackWithoutMissed() async throws {
        let harness = try PlanStopHarness()
        try await harness.start()
        harness.provider.setPause(exhausted)
        try await harness.send("um", expecting: 1)
        #expect(await harness.status() == .failing(exhaustedText))

        harness.provider.setPause(nil)
        await harness.service.planResumed()
        #expect(try await harness.decisions().count == 1)
        #expect(await harness.status() == .orbiting)
        await harness.service.stop()
    }

    @Test("Com o plano esgotado, a prévia e o teste no histórico respondem o motivo sem chamar o modelo")
    func previewAndTestSayWhy() async throws {
        let harness = try PlanStopHarness()
        try await harness.start()
        try await harness.send("bom dia", expecting: 1)
        harness.provider.setPause(exhausted)
        let draft = await harness.service.snapshot().agents[0]
        var changed = draft
        changed.rules = [Rule(kind: .ignore, text: "Ignore cumprimentos.")]

        // Abrir a tela não chama nada e responde: diz o que falta.
        guard case .preview(let stale) = await harness.service.handle(.previewRules(changed, refresh: false)) else {
            Issue.record("sem prévia"); return
        }
        #expect(stale.pending == 1)
        #expect(failureMessage(await harness.service.handle(.previewRules(changed, refresh: true))) == exhaustedText)
        #expect(failureMessage(await harness.service.handle(.testOnHistory(changed, days: 7))) == exhaustedText)
        #expect(harness.provider.requests.count == 1)
        await harness.service.stop()
    }

    @Test("O Lume diz até quando parou, e sem a hora diz só que o limite foi atingido")
    func lumeSaysUntilWhen() async throws {
        let harness = try await LumeHarness([lumeTurn("Oi.")])
        harness.provider.setPause(exhausted)
        let message = try await harness.send("Quero um agente novo")
        #expect(message.error == "O Lume parou até 15:00: limite do plano do Claude Code.")
        #expect(harness.provider.requests.isEmpty)

        harness.provider.setPause(ProviderPause(error: .planExhausted(resetsAt: nil), until: returnTime))
        let again = try await harness.send("E agora?")
        #expect(again.error == "O Lume parou: limite do plano do Claude Code atingido.")
        #expect(harness.provider.requests.isEmpty)
        await harness.service.stop()
    }
}
