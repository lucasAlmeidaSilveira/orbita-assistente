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

/// O lado do Helper visto pelos limites do plano, de mentira: guarda o estado, anota os pedidos
/// ("status", "refresh 30", "connect"…) e responde como a empresa.
@MainActor
final class StagedPlanLink: PlanUsageLink {
    var isHelperConnected = true
    var state: PlanUsageState
    private(set) var requests: [String] = []
    private var sinks: [AsyncStream<PlanUsageState>.Continuation] = []

    init(_ state: PlanUsageState) { self.state = state }

    func planUsageUpdates() -> AsyncStream<PlanUsageState> {
        let (stream, sink) = AsyncStream.makeStream(of: PlanUsageState.self)
        sinks.append(sink)
        return stream
    }

    func onHelperConnect(_ handler: @escaping @MainActor () async -> Void) {
        if isHelperConnected { Task { await handler() } }
    }

    /// Um aviso de leitura nova, como o Helper manda.
    func push(_ fresh: PlanUsageState) {
        state = fresh
        sinks.forEach { $0.yield(fresh) }
    }

    func sendPlanUsage(_ request: PlanUsageRequest) async -> Result<PlanUsageState, PlanUsageRefusal> {
        switch request {
        case .status:
            requests.append("status")
        case .connect:
            requests.append("connect")
            state.isConnected = true
        case .disconnect:
            requests.append("disconnect")
            state = PlanUsageState(isConnected: false, preferences: state.preferences)
        case .refresh(let maxAge):
            requests.append("refresh \(Int(maxAge))")
        case .setPreferences(let preferences):
            requests.append("preferences")
            state.preferences = preferences
        }
        return .success(state)
    }
}

@MainActor
@Suite("PlanUsageModel · os limites do Claude Code no app")
struct PlanUsageModelTests {
    static let start = Date(timeIntervalSince1970: 1_796_000_000)

    struct Harness {
        let plan: PlanUsageModel
        let link: StagedPlanLink
        let clock: TestClock
        let sleeper: ParkedSleeper

        @MainActor func stop() {
            plan.panelDidClose()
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

    static func harness(_ plan: PlanUsageState) async -> Harness {
        let link = StagedPlanLink(plan)
        let clock = TestClock(start)
        let sleeper = ParkedSleeper()
        let model = PlanUsageModel(link: link, clock: { clock.now }, sleep: { try await sleeper.sleep($0) })
        model.start()
        // Com o estado desligado, o modelo já nasce igual ao esperado: espera também o pedido que a
        // conexão dispara, senão ele pode sair depois da conferência do teste.
        await eventually { link.requests.contains("status") && model.state == plan }
        return Harness(plan: model, link: link, clock: clock, sleeper: sleeper)
    }

    @Test("Pede o estado a cada conexão e acompanha os avisos do Helper")
    func followsTheHelper() async {
        let connected = PlanUsageState(isConnected: true, usage: Self.reading())
        let harness = await Self.harness(connected)
        #expect(harness.link.requests == ["status"])
        #expect(harness.plan.state.usage?.limit(.session)?.usedPercent == 42)

        // Uma leitura nova chega por aviso, sem pedido.
        harness.link.push(PlanUsageState(isConnected: true, usage: Self.reading(session: 57)))
        await eventually { harness.plan.ringText == "57%" }
        #expect(harness.link.requests == ["status"])

        await harness.plan.disconnect()
        #expect(harness.plan.state.isConnected == false)
        #expect(harness.plan.ringFraction == nil, "desconectada, o ícone volta a ser a estrela")
        await harness.plan.connect()
        #expect(harness.plan.state.isConnected)
        #expect(harness.link.requests == ["status", "disconnect", "connect"])
        harness.stop()
    }

    @Test("Abrir o painel pede a leitura só quando a última passou de 30 s, e o texto anda a cada 30 s até fechar")
    func panelRefreshesWhenStale() async {
        let stale = await Self.harness(PlanUsageState(isConnected: true, usage: Self.reading(age: 31)))
        stale.plan.panelDidOpen()
        await eventually { stale.link.requests.contains("refresh 30") }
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
        #expect(fresh.link.requests == ["status"])
        fresh.stop()

        // Depois de um erro, lê mesmo com a leitura recente.
        let failed = await Self.harness(PlanUsageState(isConnected: true, usage: Self.reading(age: 10), error: .network))
        await failed.plan.refreshIfStale()
        #expect(failed.link.requests == ["status", "refresh 30"])
        failed.stop()

        // Desligada, nem pergunta.
        let off = await Self.harness(.disconnected)
        off.plan.panelDidOpen()
        await off.plan.refreshIfStale()
        await off.plan.refreshNow()
        #expect(off.link.requests == ["status"])
        off.stop()
    }

    @Test("O anel segue a sessão, a semana ou o mais alto; sem o escolhido, o mais alto; sem Helper, nem anel nem número")
    func ringFollowsThePreference() async {
        let harness = await Self.harness(PlanUsageState(isConnected: true, usage: Self.reading()))
        let plan = harness.plan
        #expect(plan.ringText == "42%")
        #expect(plan.ringFraction == 0.42)

        func prefer(_ metric: PlanRingMetric, showsPercent: Bool = true, usage: PlanUsage = Self.reading()) {
            plan.adopt(PlanUsageState(
                isConnected: true, preferences: PlanUsagePreferences(ringMetric: metric, showsPercent: showsPercent), usage: usage
            ))
        }
        prefer(.weekly)
        #expect(plan.ringText == "25%")
        prefer(.highest)
        #expect(plan.ringText == "46%")
        // A leitura veio sem a sessão: o anel mostra o mais alto.
        prefer(.session, usage: Self.reading(includesSession: false))
        #expect(plan.ringText == "46%")
        // Sem a porcentagem ao lado, o anel continua.
        prefer(.session, showsPercent: false)
        #expect(plan.ringText == nil)
        #expect(plan.ringFraction == 0.42)

        // O Helper caiu: a última leitura não vira anel.
        prefer(.session)
        harness.link.isHelperConnected = false
        #expect(plan.ringFraction == nil)
        #expect(plan.ringText == nil)
        harness.stop()
    }

    @Test("O limite vencido aparece vazio no painel e no ícone até a próxima leitura, sem relógio rodando")
    func expiredLimitEmptiesTheRing() async throws {
        let usage = Self.reading(session: 80, sessionReset: 60, age: 10)
        let harness = await Self.harness(PlanUsageState(isConnected: true, usage: usage))
        #expect(harness.plan.ringText == "80%")
        // Uma tarefa só, dormindo até a sessão zerar (e um segundo).
        #expect(harness.plan.nextResetTick == Self.start.addingTimeInterval(60))
        await eventually { harness.sleeper.pending == [.seconds(61)] }

        harness.clock.now = Self.start.addingTimeInterval(61)
        harness.sleeper.release(.seconds(61))
        await eventually { harness.plan.ringText == "0%" }
        #expect(harness.plan.ringFraction == 0)
        let session = try #require(harness.plan.state.usage?.limit(.session))
        let row = PlanLimitPresentation(limit: session, now: harness.plan.now)
        #expect(row.percent == 0)
        #expect(row.countdown == "Sem janela aberta")
        // A próxima é a da semana; nada mais dorme no meio.
        #expect(harness.plan.nextResetTick == Self.start.addingTimeInterval(3 * 86_400))
        await eventually { harness.sleeper.pending.count == 1 }
        harness.stop()
    }

    @Test("Pela empresa: o modelo da janela leva os pedidos ao Helper e entrega o estado; sem Helper, o pedido vira aviso")
    func throughTheCompany() async {
        let company = CompanyModel(
            client: DemoCompanyClient(plan: DemoCompany.plan(.normal), replyDelay: .milliseconds(10)), retryDelay: .milliseconds(20)
        )
        let plan = PlanUsageModel(link: company)
        plan.start()
        company.start()
        await eventually { company.isConnected && plan.state.usage != nil }
        #expect(plan.state.isConnected)
        #expect(plan.ringFraction != nil)
        await plan.disconnect()
        #expect(plan.state.isConnected == false)
        #expect(plan.notice == nil)
        company.stop()

        let dead = CompanyModel(client: DeadCompanyClient(), retryDelay: .seconds(60))
        let offline = PlanUsageModel(link: dead)
        await offline.connect()
        #expect(offline.state == .disconnected)
        #expect(offline.notice != nil)
    }
}
