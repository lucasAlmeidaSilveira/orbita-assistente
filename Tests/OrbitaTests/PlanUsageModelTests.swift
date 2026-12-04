import Foundation
import Testing
import OrbitaCore
import OrbitaDesign
@testable import Orbita

/// Esperas que ficam paradas até o teste soltar. Cancelar a tarefa solta com erro, como o
/// `Task.sleep`, e tira a espera da fila.
final class ParkedSleeper: @unchecked Sendable {
    private let lock = NSLock()
    private var parked: [(id: UUID, duration: Duration, continuation: CheckedContinuation<Void, any Error>)] = []
    private var cancelled: Set<UUID> = []

    /// As esperas paradas agora, na ordem.
    var pending: [Duration] { lock.withLock { parked.map(\.duration) } }

    func sleep(_ duration: Duration) async throws {
        let id = UUID()
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
                let isCancelled = lock.withLock { () -> Bool in
                    guard !cancelled.contains(id) else { return true }
                    parked.append((id, duration, continuation))
                    return false
                }
                if isCancelled { continuation.resume(throwing: CancellationError()) }
            }
        } onCancel: {
            let continuation = lock.withLock { () -> CheckedContinuation<Void, any Error>? in
                cancelled.insert(id)
                guard let index = parked.firstIndex(where: { $0.id == id }) else { return nil }
                return parked.remove(at: index).continuation
            }
            continuation?.resume(throwing: CancellationError())
        }
    }

    /// Solta a primeira espera com esta duração.
    func release(_ duration: Duration) {
        let continuation = lock.withLock { () -> CheckedContinuation<Void, any Error>? in
            guard let index = parked.firstIndex(where: { $0.duration == duration }) else { return nil }
            return parked.remove(at: index).continuation
        }
        continuation?.resume()
    }
}

@MainActor
final class TestClock {
    var now: Date
    init(_ now: Date) { self.now = now }
}

@MainActor
@Suite("PlanUsageModel · os limites do Claude Code no app")
struct PlanUsageModelTests {
    static let start = Date(timeIntervalSince1970: 1_796_000_000)

    struct Harness {
        let menu: MenuBarModel
        let plan: PlanUsageModel
        let client: StagedClient
        let clock: TestClock
        let sleeper: ParkedSleeper

        @MainActor func stop() {
            plan.panelDidClose()
            menu.system.stop()
        }
    }

    /// Sessão, semana e semana do Fable, com a leitura feita `age` segundos antes de `now`.
    static func reading(session: Double = 42, weekly: Double = 25, fable: Double = 46, sessionReset: TimeInterval = 2 * 3600,
                        age: TimeInterval = 60, now: Date = start, includesSession: Bool = true) -> PlanUsage {
        var limits = [
            PlanLimit(id: "weekly", kind: .weekly, usedPercent: weekly, resetsAt: now.addingTimeInterval(3 * 86_400)),
            PlanLimit(id: "weekly:fable", kind: .weeklyModel("Fable"), usedPercent: fable, resetsAt: now.addingTimeInterval(3 * 86_400)),
        ]
        if includesSession {
            limits.insert(PlanLimit(id: "session", kind: .session, usedPercent: session, resetsAt: now.addingTimeInterval(sessionReset)), at: 0)
        }
        return PlanUsage(limits: limits, plan: "max", fetchedAt: now.addingTimeInterval(-age))
    }

    static func harness(_ plan: PlanUsageState, approvals: Bool = false) async -> Harness {
        var sample = DemoSystem.design
        if !approvals { sample.approvals = [] }
        sample.plan = plan
        let client = StagedClient(DemoRuntimeClient(sample: sample))
        let system = SystemModel(client: client, retryDelay: .milliseconds(20))
        let clock = TestClock(start)
        let sleeper = ParkedSleeper()
        let model = PlanUsageModel(system: system, clock: { clock.now }, sleep: { try await sleeper.sleep($0) })
        model.start()
        system.start()
        // Com o estado desligado, o modelo já nasce igual ao esperado: espera também o pedido que a
        // conexão dispara, senão ele pode sair depois da conferência do teste.
        await eventually { system.connection == .connected && client.planRequests.contains("status") && model.state == plan }
        return Harness(menu: MenuBarModel(system: system, plan: model), plan: model, client: client, clock: clock, sleeper: sleeper)
    }

    @Test("Pede o estado a cada conexão e acompanha os avisos do Helper")
    func followsTheHelper() async {
        let connected = PlanUsageState(isConnected: true, usage: Self.reading())
        let harness = await Self.harness(connected)
        #expect(harness.client.planRequests == ["status"])
        #expect(harness.plan.state.usage?.limit(.session)?.usedPercent == 42)

        await harness.plan.disconnect()
        #expect(harness.plan.state.isConnected == false)
        #expect(harness.menu.ringFraction == nil, "desconectada, o ícone volta a ser a estrela")
        await harness.plan.connect()
        #expect(harness.plan.state.isConnected)
        #expect(harness.client.planRequests == ["status", "disconnect", "connect"])
        harness.stop()
    }

    @Test("Abrir o painel pede a leitura só quando a última passou de 30 s, e o texto anda a cada 30 s até fechar")
    func panelRefreshesWhenStale() async {
        let stale = await Self.harness(PlanUsageState(isConnected: true, usage: Self.reading(age: 31)))
        stale.plan.panelDidOpen()
        await eventually { stale.client.planRequests.contains("refresh 30") }
        // O relógio do painel: uma espera de 30 s que, solta, acerta a hora.
        await eventually { stale.sleeper.pending.contains(.seconds(30)) }
        stale.clock.now = Self.start.addingTimeInterval(30)
        stale.sleeper.release(.seconds(30))
        await eventually { stale.plan.now == Self.start.addingTimeInterval(30) }
        await eventually { stale.sleeper.pending.contains(.seconds(30)) }
        stale.plan.panelDidClose()
        await eventually { !stale.sleeper.pending.contains(.seconds(30)) }
        stale.stop()

        let fresh = await Self.harness(PlanUsageState(isConnected: true, usage: Self.reading(age: 10)))
        fresh.plan.panelDidOpen()
        await fresh.plan.refreshIfStale()
        #expect(fresh.client.planRequests == ["status"])
        fresh.stop()

        // Depois de um erro, lê mesmo com a leitura recente.
        let failed = await Self.harness(PlanUsageState(isConnected: true, usage: Self.reading(age: 10), error: .network))
        await failed.plan.refreshIfStale()
        #expect(failed.client.planRequests == ["status", "refresh 30"])
        failed.stop()

        // Desligada, nem pergunta.
        let off = await Self.harness(.disconnected)
        off.plan.panelDidOpen()
        await off.plan.refreshIfStale()
        await off.plan.refreshNow()
        #expect(off.client.planRequests == ["status"])
        off.stop()
    }

    @Test("O anel segue a sessão, a semana ou o mais alto; sem o escolhido, o mais alto")
    func ringFollowsThePreference() async {
        let harness = await Self.harness(PlanUsageState(isConnected: true, usage: Self.reading()))
        let menu = harness.menu
        #expect(menu.ringText == "42%")
        #expect(menu.ringFraction == 0.42)

        func prefer(_ metric: PlanRingMetric, showsPercent: Bool = true, usage: PlanUsage = Self.reading()) {
            harness.plan.adopt(PlanUsageState(
                isConnected: true, preferences: PlanUsagePreferences(ringMetric: metric, showsPercent: showsPercent), usage: usage
            ))
        }
        prefer(.weekly)
        #expect(menu.ringText == "25%")
        prefer(.highest)
        #expect(menu.ringText == "46%")
        // A leitura veio sem a sessão: o anel mostra o mais alto.
        prefer(.session, usage: Self.reading(includesSession: false))
        #expect(menu.ringText == "46%")
        // Sem a porcentagem ao lado, o anel continua.
        prefer(.session, showsPercent: false)
        #expect(menu.ringText == nil)
        #expect(menu.ringFraction == 0.42)
        harness.stop()
    }

    @Test("Critério de aceite: o limite vencido aparece vazio no painel e no ícone até a próxima leitura, sem relógio rodando")
    func expiredLimitEmptiesTheRing() async throws {
        let usage = Self.reading(session: 80, sessionReset: 60, age: 10)
        let harness = await Self.harness(PlanUsageState(isConnected: true, usage: usage))
        #expect(harness.menu.ringText == "80%")
        // Uma tarefa só, dormindo até a sessão zerar (e um segundo).
        #expect(harness.plan.nextResetTick == Self.start.addingTimeInterval(60))
        await eventually { harness.sleeper.pending == [.seconds(61)] }

        harness.clock.now = Self.start.addingTimeInterval(61)
        harness.sleeper.release(.seconds(61))
        await eventually { harness.menu.ringText == "0%" }
        #expect(harness.menu.ringFraction == 0)
        #expect(harness.menu.spokenStatus.contains("sessão do Claude Code 0 por cento usada"))
        let session = try #require(harness.plan.state.usage?.limit(.session))
        let row = PlanLimitPresentation(limit: session, now: harness.plan.now)
        #expect(row.percent == 0)
        #expect(row.countdown == "Sem janela aberta")
        // A próxima é a da semana; nada mais dorme no meio.
        #expect(harness.plan.nextResetTick == Self.start.addingTimeInterval(3 * 86_400))
        await eventually { harness.sleeper.pending.count == 1 }
        harness.stop()
    }

    @Test("O rótulo falado leva o anel e os pedidos; sem Helper, nem anel nem número")
    func spokenStatus() async {
        let harness = await Self.harness(PlanUsageState(isConnected: true, usage: Self.reading()), approvals: true)
        #expect(harness.menu.badge == "◐ 1")
        #expect(harness.menu.spokenStatus == "Órbita, sessão do Claude Code 42 por cento usada, 1 pedido aguardando você")
        harness.stop()

        let system = SystemModel(client: DeadRuntimeClient(), retryDelay: .seconds(60))
        let menu = MenuBarModel(system: system)
        menu.plan.adopt(PlanUsageState(isConnected: true, usage: Self.reading()))
        #expect(menu.ringFraction == nil)
        #expect(menu.ringText == nil)
        #expect(menu.spokenStatus == "Órbita, conectando")
    }
}
