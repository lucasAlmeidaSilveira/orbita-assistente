import Foundation
import Testing
import OrbitaConnectors
import OrbitaCore
import OrbitaProviders
import OrbitaStore
@testable import OrbitaRuntime

/// Relógio de passo: `sleep` anota a espera e fica parado até o teste soltar (`release`), que
/// avança a hora por ela. Cancelar a tarefa solta com erro, como o `Task.sleep`.
final class StepClock: @unchecked Sendable {
    private let lock = NSLock()
    private var current: Date
    private var naps: [Duration] = []
    private var parked: [(id: UUID, duration: Duration, continuation: CheckedContinuation<Void, any Error>)] = []
    private var cancelled: Set<UUID> = []

    init(_ start: Date) { current = start }

    var now: Date { lock.withLock { current } }
    /// Toda espera pedida, na ordem, inclusive as canceladas depois.
    var sleeps: [Duration] { lock.withLock { naps } }
    var parkedCount: Int { lock.withLock { parked.count } }

    func advance(_ seconds: TimeInterval) { lock.withLock { current += seconds } }

    func sleep(_ duration: Duration) async throws {
        let id = UUID()
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
                let isCancelled = lock.withLock { () -> Bool in
                    naps.append(duration)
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

    /// Solta a espera mais antiga e avança a hora por ela.
    func release() {
        let continuation = lock.withLock { () -> CheckedContinuation<Void, any Error>? in
            guard !parked.isEmpty else { return nil }
            let first = parked.removeFirst()
            current += Double(first.duration.components.seconds) + Double(first.duration.components.attoseconds) / 1e18
            return first.continuation
        }
        continuation?.resume()
    }
}

/// Leitura de mentira: segue o roteiro e, sem roteiro, devolve uma leitura boa na hora do relógio.
actor FakePlanSource: PlanUsageFetching {
    private var script: [Result<PlanUsage, PlanUsageError>]
    private let clock: StepClock
    private(set) var count = 0
    /// Segura a próxima leitura no meio, para montar corridas.
    private var hold: Latch?

    init(clock: StepClock, script: [Result<PlanUsage, PlanUsageError>] = []) {
        self.clock = clock
        self.script = script
    }

    func holdNext(_ latch: Latch) { hold = latch }
    func enqueue(_ result: Result<PlanUsage, PlanUsageError>) { script.append(result) }

    func fetch() async throws(PlanUsageError) -> PlanUsage {
        count += 1
        if let latch = hold {
            hold = nil
            await latch.wait()
        }
        let next = script.isEmpty ? .success(Self.reading(session: 30, at: clock.now)) : script.removeFirst()
        return try next.get()
    }

    static func reading(session: Double, weekly: Double = 20, at date: Date) -> PlanUsage {
        PlanUsage(limits: [
            PlanLimit(id: "session", kind: .session, usedPercent: session, resetsAt: date.addingTimeInterval(3 * 3600)),
            PlanLimit(id: "weekly", kind: .weekly, usedPercent: weekly, resetsAt: date.addingTimeInterval(4 * 86_400)),
        ], plan: "max", fetchedAt: date)
    }
}

struct PlanHarness {
    let database: OrbitaDatabase
    let clock: StepClock
    let source: FakePlanSource
    let service: RuntimeService

    init(database: OrbitaDatabase? = nil, clock: StepClock = StepClock(testDate), script: [Result<PlanUsage, PlanUsageError>] = []) async throws {
        self.database = try database ?? OrbitaDatabase.inMemory()
        self.clock = clock
        source = FakePlanSource(clock: clock, script: script)
        service = RuntimeService(
            database: self.database, providers: [], keyring: ProviderKeyring(store: InMemorySecretStore()),
            assembler: testAssembler, planUsage: source, now: { clock.now }, schedulerSleep: { try await clock.sleep($0) }
        )
        try await service.start()
    }

    func state(_ request: RuntimeRequest) async -> PlanUsageState? {
        guard case .planUsage(let state) = await service.handle(request) else { return nil }
        return state
    }

    /// Espera a leitura número `count` terminar e a tarefa voltar a dormir.
    func waitForRead(_ count: Int, parked: Int = 1) async throws {
        try await eventually { await source.count >= count && clock.parkedCount >= parked }
        try await eventually { await service.handle(.planUsageStatus).planState?.isRefreshing == false }
    }
}

extension RuntimeResponse {
    var planState: PlanUsageState? {
        if case .planUsage(let state) = self { return state }
        return nil
    }
}

@Suite("Fonte Claude Code no Helper")
struct PlanUsageRuntimeTests {
    @Test("Critério de aceite: desconectada, nada é agendado nem lido")
    func disconnectedReadsNothing() async throws {
        let harness = try await PlanHarness()
        #expect(await harness.state(.planUsageStatus) == .disconnected)
        #expect(await harness.service.isPlanReadScheduled() == false)
        // Pedir uma leitura sem estar conectado não lê.
        #expect(await harness.state(.planUsageRefresh(maxAge: 0))?.isConnected == false)
        #expect(await harness.source.count == 0)
        #expect(harness.clock.sleeps.isEmpty)

        // Conectada, lê; desligada, cancela e esquece.
        _ = await harness.state(.planUsageConnect)
        try await harness.waitForRead(1)
        let off = try #require(await harness.state(.planUsageDisconnect))
        #expect(off.isConnected == false)
        #expect(off.usage == nil)
        #expect(await harness.service.isPlanReadScheduled() == false)
        harness.clock.release()
        try await Task.sleep(for: .milliseconds(50))
        #expect(await harness.source.count == 1)
        await harness.service.stop()
    }

    @Test("Lê no intervalo escolhido, e mudar o intervalo reagenda")
    func readsOnInterval() async throws {
        let harness = try await PlanHarness()
        let connected = try #require(await harness.state(.planUsageConnect))
        #expect(connected.isConnected)
        try await harness.waitForRead(1)
        #expect(harness.clock.sleeps == [.seconds(120)])
        let first = try #require(await harness.state(.planUsageStatus))
        #expect(first.usage?.limit(.session)?.usedPercent == 30)
        #expect(first.nextReadAt == testDate.addingTimeInterval(120))

        harness.clock.release()
        try await harness.waitForRead(2)
        #expect(harness.clock.sleeps == [.seconds(120), .seconds(120)])

        // Um minuto: a espera em curso é trocada pela nova.
        let changed = try #require(await harness.state(.setPlanUsagePreferences(PlanUsagePreferences(refreshSeconds: 60))))
        #expect(changed.preferences.refreshSeconds == 60)
        try await eventually { harness.clock.sleeps.count == 3 && harness.clock.parkedCount == 1 }
        #expect(harness.clock.sleeps.last == .seconds(60))
        harness.clock.release()
        try await harness.waitForRead(3)
        #expect(harness.clock.sleeps.suffix(2) == [.seconds(60), .seconds(60)])
        await harness.service.stop()
    }

    @Test("Falhando, a espera dobra até 15 minutos e respeita o Retry-After")
    func backoff() async throws {
        let harness = try await PlanHarness(script: [
            .failure(.network), .failure(.network), .failure(.server(status: 503)), .failure(.network),
            .failure(.network), .failure(.rateLimited(retryAfter: 1800)),
        ])
        _ = await harness.state(.planUsageConnect)
        for read in 1...6 {
            try await harness.waitForRead(read)
            if read < 6 { harness.clock.release() }
        }
        #expect(harness.clock.sleeps == [120, 240, 480, 900, 900, 1800].map { .seconds($0) })
        let state = try #require(await harness.state(.planUsageStatus))
        #expect(state.error == .rateLimited(retryAfter: 1800))
        #expect(state.usage == nil)

        // A próxima dá certo: a espera volta ao intervalo.
        harness.clock.release()
        try await harness.waitForRead(7)
        #expect(harness.clock.sleeps.last == .seconds(120))
        #expect(await harness.state(.planUsageStatus)?.error == nil)
        await harness.service.stop()
    }

    @Test("Com erro, a última leitura boa continua, com o motivo ao lado")
    func errorKeepsLastReading() async throws {
        let harness = try await PlanHarness()
        _ = await harness.state(.planUsageConnect)
        try await harness.waitForRead(1)
        await harness.source.enqueue(.failure(.network))
        harness.clock.release()
        try await harness.waitForRead(2)
        let state = try #require(await harness.state(.planUsageStatus))
        #expect(state.error == .network)
        #expect(state.usage?.limit(.session)?.usedPercent == 30)
        #expect(state.usage?.fetchedAt == testDate)
        await harness.service.stop()
    }

    @Test("planUsageRefresh(maxAge: 30) só lê quando a última leitura passou de 30 s, e a próxima conta dela")
    func refreshIfStale() async throws {
        let harness = try await PlanHarness()
        _ = await harness.state(.planUsageConnect)
        try await harness.waitForRead(1)

        harness.clock.advance(10)
        _ = await harness.state(.planUsageRefresh(maxAge: 30))
        #expect(await harness.source.count == 1, "leitura de 10 s atrás ainda vale")

        harness.clock.advance(30)
        let fresh = try #require(await harness.state(.planUsageRefresh(maxAge: 30)))
        #expect(await harness.source.count == 2)
        #expect(fresh.usage?.fetchedAt == testDate.addingTimeInterval(40))
        // A espera antiga foi trocada por uma nova, de um intervalo inteiro a partir desta leitura.
        try await eventually { harness.clock.sleeps.count == 2 && harness.clock.parkedCount == 1 }
        #expect(harness.clock.sleeps == [.seconds(120), .seconds(120)])
        #expect(fresh.nextReadAt == testDate.addingTimeInterval(160))

        // Depois de uma falha, lê mesmo com a leitura recente.
        await harness.source.enqueue(.failure(.network))
        harness.clock.release()
        try await harness.waitForRead(3)
        harness.clock.advance(1)
        _ = await harness.state(.planUsageRefresh(maxAge: 30))
        #expect(await harness.source.count == 4)
        await harness.service.stop()
    }

    @Test("A conexão e as preferências sobrevivem a reiniciar o runtime")
    func survivesRestart() async throws {
        let database = try OrbitaDatabase.inMemory()
        let first = try await PlanHarness(database: database)
        _ = await first.state(.planUsageConnect)
        try await first.waitForRead(1)
        let preferences = PlanUsagePreferences(refreshSeconds: 300, ringMetric: .highest, showsPercent: false)
        _ = await first.state(.setPlanUsagePreferences(preferences))
        await first.service.stop()

        let second = try await PlanHarness(database: database)
        let state = try #require(await second.state(.planUsageStatus))
        #expect(state.isConnected)
        #expect(state.preferences == preferences)
        // Conectada, a leitura começa ao subir, sem clique.
        try await second.waitForRead(1)
        #expect(second.clock.sleeps == [.seconds(300)])
        await second.service.stop()

        // Desligada antes de reiniciar, continua desligada.
        let third = try await PlanHarness(database: database)
        _ = await third.state(.planUsageDisconnect)
        await third.service.stop()
        let fourth = try await PlanHarness(database: database)
        #expect(await fourth.state(.planUsageStatus)?.isConnected == false)
        #expect(await fourth.service.isPlanReadScheduled() == false)
        await fourth.service.stop()
    }

    @Test("Desligar com uma leitura em andamento descarta o resultado dela")
    func disconnectDuringRead() async throws {
        let harness = try await PlanHarness()
        let latch = Latch()
        await harness.source.holdNext(latch)
        _ = await harness.state(.planUsageConnect)
        try await eventually { await harness.source.count == 1 }
        _ = await harness.state(.planUsageDisconnect)
        await latch.open()
        try await Task.sleep(for: .milliseconds(50))
        let state = try #require(await harness.state(.planUsageStatus))
        #expect(state.isConnected == false)
        #expect(state.usage == nil)
        #expect(harness.clock.sleeps.isEmpty)
        await harness.service.stop()
    }

    @Test("Preferência com intervalo fora da lista volta ao padrão")
    func normalizesPreferences() async throws {
        let harness = try await PlanHarness()
        let state = try #require(await harness.state(.setPlanUsagePreferences(PlanUsagePreferences(refreshSeconds: 7))))
        #expect(state.preferences.refreshSeconds == 120)
        await harness.service.stop()
    }

    @Test("O estado e os avisos nunca levam o token")
    func tokenNeverLeaves() async throws {
        let token = "token-marcado-\(UUID().uuidString)"
        struct Login: ClaudeCodeCredentialReading {
            let token: String
            func read() async throws(PlanUsageError) -> ClaudeCodeCredential {
                ClaudeCodeCredential(accessToken: token, expiresAt: nil, plan: "max")
            }
        }
        let body = Data(#"{"limits":[{"kind":"session","percent":12,"resets_at":"2026-12-02T15:00:00Z"}]}"#.utf8)
        let client = PlanUsageClient(
            credentials: Login(token: token), configuration: .init(userAgent: "Orbita/test (macOS)"),
            send: { request in (body, HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!) },
            now: { testDate }
        )
        let database = try OrbitaDatabase.inMemory()
        let clock = StepClock(testDate)
        let service = RuntimeService(
            database: database, providers: [], keyring: ProviderKeyring(store: InMemorySecretStore()),
            assembler: testAssembler, planUsage: client, now: { clock.now }, schedulerSleep: { try await clock.sleep($0) }
        )
        try await service.start()
        let updates = await service.updates()
        _ = await service.handle(.planUsageConnect)
        var seen: [String] = []
        for await update in updates {
            seen.append(try OrbitaJSON.encodeString(update))
            if case .planUsage(let state) = update, state.usage != nil { break }
        }
        let response = try OrbitaJSON.encodeString(await service.handle(.planUsageStatus))
        #expect(response.contains("\"usedPercent\":12"))
        for text in seen + [response] {
            #expect(!text.contains(token))
        }
        // Nem o banco guarda o token.
        let stored = [try await database.settings.value(for: "planUsage.connected"), try await database.settings.value(for: "planUsage.preferences")]
        #expect(stored.allSatisfy { $0?.contains(token) != true })
        await service.stop()
    }
}

@Suite("Scheduler: trabalho repetido")
struct SchedulerRepeatingWorkTests {
    actor Runs {
        var count = 0
        func next() -> Int {
            count += 1
            return count
        }
    }

    @Test("Dorme o que o trabalho pede, para com nil, e a mesma chave troca o anterior")
    func repeatingWork() async throws {
        let clock = StepClock(testDate)
        let scheduler = Scheduler(now: { clock.now }, sleep: { try await clock.sleep($0) }) { _, _ in }
        let runs = Runs()
        await scheduler.repeatWork("leitura", after: .seconds(5)) {
            let run = await runs.next()
            return run < 3 ? .seconds(10 * run) : nil
        }
        #expect(await scheduler.isRepeating("leitura"))
        for _ in 1...3 {
            try await eventually { clock.parkedCount == 1 }
            clock.release()
        }
        try await eventually { await runs.count == 3 }
        #expect(clock.sleeps == [.seconds(5), .seconds(10), .seconds(20)])
        // Parou sozinho: a chave sai.
        try await eventually { await scheduler.isRepeating("leitura") == false }

        // Trocar pela mesma chave cancela a espera anterior; cancelar a chave para tudo.
        await scheduler.repeatWork("outra", after: .seconds(60)) { .seconds(60) }
        try await eventually { clock.parkedCount == 1 }
        await scheduler.repeatWork("outra", after: .seconds(30)) { .seconds(30) }
        try await eventually { clock.sleeps.count == 5 && clock.parkedCount == 1 }
        await scheduler.cancelWork("outra")
        try await eventually { clock.parkedCount == 0 }
        #expect(await scheduler.isRepeating("outra") == false)
        await scheduler.cancelAll()
    }
}
