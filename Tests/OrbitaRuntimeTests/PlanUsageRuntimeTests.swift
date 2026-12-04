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

/// Conta quantas vezes uma função de mentira foi chamada, de qualquer tarefa.
final class Counter: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0
    var value: Int { lock.withLock { count } }
    func increment() { lock.withLock { count += 1 } }
}

struct PlanHarness {
    let database: OrbitaDatabase
    let clock: StepClock
    let source: FakePlanSource
    let provider: FixtureProvider
    let service: RuntimeService

    init(
        database: OrbitaDatabase? = nil, clock: StepClock = StepClock(testDate),
        script: [Result<PlanUsage, PlanUsageError>] = [], seed: SeedData? = nil,
        legacy: (@Sendable () -> LegacyPlanSettings?)? = nil
    ) async throws {
        self.database = try database ?? OrbitaDatabase.inMemory()
        self.clock = clock
        source = FakePlanSource(clock: clock, script: script)
        provider = FixtureProvider([], route: { _ in .json(Outputs.ignored) })
        service = RuntimeService(
            database: self.database, providers: [provider], keyring: ProviderKeyring(store: InMemorySecretStore()),
            assembler: testAssembler, planUsage: source, legacyPlan: legacy, now: { clock.now },
            schedulerSleep: { try await clock.sleep($0) }
        )
        try await service.start(seed: seed)
    }

    func decisions(of agent: String) async throws -> [Decision] {
        try await database.decisions.query(DecisionQuery(agents: [AgentID(agent)])).reversed()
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

    /// Escuta o barramento no lugar do runtime: guarda cada `MetricSample` da fonte publicado,
    /// chegue ele a um agente ou não, e repassa todo evento ao runtime, como a escuta dele faz.
    func tapMetrics() async -> MetricTap {
        let tap = MetricTap()
        await service.bus.setTap { [weak service] event in
            if case .source(.claudeCode) = event.emitter, case .metric(let sample) = event.payload {
                await tap.record(sample)
            }
            await service?.didPublish(event)
        }
        return tap
    }
}

/// Os `MetricSample` publicados no barramento, na ordem.
actor MetricTap {
    private(set) var samples: [MetricSample] = []

    func record(_ sample: MetricSample) {
        samples.append(sample)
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

    @Test("Falhando, a primeira espera é o intervalo e as seguintes dobram, até 15 minutos, respeitando o Retry-After")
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

    @Test("Critério de aceite: as preferências do app antigo aparecem iguais no novo, e a migração roda uma vez só")
    func migratesOnce() async throws {
        let database = try OrbitaDatabase.inMemory()
        let reads = Counter()
        let old = LegacyPlanSettings(isConnected: false, refreshIntervalSeconds: 300, menuBarMetric: "weekly", showsPercentInMenuBar: false)
        let first = try await PlanHarness(database: database, legacy: { reads.increment(); return old })
        let state = try #require(await first.state(.planUsageStatus))
        #expect(state.isConnected == false)
        #expect(state.preferences == PlanUsagePreferences(refreshSeconds: 300, ringMetric: .weekly, showsPercent: false))
        #expect(try await database.settings.value(for: RuntimeService.planMigratedKey) == "1")
        await first.service.stop()

        // Mudar aqui e reiniciar: o domínio antigo não é lido de novo nem desfaz a mudança.
        let second = try await PlanHarness(database: database, legacy: { reads.increment(); return LegacyPlanSettings(isConnected: true, refreshIntervalSeconds: 60) })
        let mine = PlanUsagePreferences(refreshSeconds: 900, ringMetric: .highest, showsPercent: true)
        _ = await second.state(.setPlanUsagePreferences(mine))
        await second.service.stop()
        let third = try await PlanHarness(database: database, legacy: { reads.increment(); return old })
        #expect(await third.state(.planUsageStatus)?.preferences == mine)
        #expect(await third.state(.planUsageStatus)?.isConnected == false)
        #expect(reads.value == 1)
        await third.service.stop()
    }

    @Test("Conectado no app antigo, a leitura começa no novo sem clique, no intervalo de lá")
    func migratedConnectionReads() async throws {
        let harness = try await PlanHarness(legacy: { LegacyPlanSettings(isConnected: true, refreshIntervalSeconds: 60) })
        let state = try #require(await harness.state(.planUsageStatus))
        #expect(state.isConnected)
        try await harness.waitForRead(1)
        #expect(await harness.source.count == 1)
        #expect(harness.clock.sleeps == [.seconds(60)])
        await harness.service.stop()
    }

    @Test("Valor desconhecido vira o padrão; sem o domínio, só marca e ficam os padrões; o que o app novo já gravou vale mais")
    func migrationDefaults() async throws {
        let odd = try await PlanHarness(legacy: { LegacyPlanSettings(refreshIntervalSeconds: 45, menuBarMetric: "monthly") })
        let oddState = try #require(await odd.state(.planUsageStatus))
        #expect(oddState.isConnected == false)
        #expect(oddState.preferences == .standard)
        await odd.service.stop()

        let database = try OrbitaDatabase.inMemory()
        let none = try await PlanHarness(database: database, legacy: { nil })
        #expect(await none.state(.planUsageStatus) == .disconnected)
        #expect(await none.service.isPlanReadScheduled() == false)
        #expect(try await database.settings.value(for: RuntimeService.planMigratedKey) == "1")
        #expect(try await database.settings.value(for: RuntimeService.planPreferencesKey) == nil)
        await none.service.stop()

        let saved = try OrbitaDatabase.inMemory()
        let mine = PlanUsagePreferences(refreshSeconds: 900, ringMetric: .highest, showsPercent: true)
        try await saved.settings.set("0", for: RuntimeService.planConnectedKey)
        try await saved.settings.set(try OrbitaJSON.encodeString(mine), for: RuntimeService.planPreferencesKey)
        let kept = try await PlanHarness(database: saved, legacy: { LegacyPlanSettings(isConnected: true, refreshIntervalSeconds: 60) })
        let keptState = try #require(await kept.state(.planUsageStatus))
        #expect(keptState.isConnected == false)
        #expect(keptState.preferences == mine)
        #expect(try await saved.settings.value(for: RuntimeService.planMigratedKey) == "1")
        await kept.service.stop()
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

@Suite("Métricas do Claude Code no barramento")
struct PlanMetricsRuntimeTests {
    /// Disparado por métrica: recebe as leituras da fonte pelas trajetórias.
    static func watcher(_ id: String) -> AgentManifest {
        makeManifest(id, trigger: .event(.metric), autonomy: .act, permissions: [.notify], outputs: [.alert], rules: [])
    }

    static func link(_ id: String, _ condition: String, paused: Bool = false) -> Trajectory {
        Trajectory(
            from: .source(.claudeCode), to: AgentID(id), carries: [.metric],
            condition: Rule(kind: .condition, text: condition), isPaused: paused
        )
    }

    /// Vigia com 90 %, Sentinela com 70 % e Farol com 90 %, mas pausada.
    static let seed = SeedData(
        manifests: [watcher("vigia"), watcher("sentinela"), watcher("farol")],
        trajectories: [
            link("vigia", "Só quando passar de 90%"), link("sentinela", "Só quando passar de 70%"),
            link("farol", "Só quando passar de 90%", paused: true),
        ]
    )

    static func reading(_ session: Double, weekly: Double = 20, at date: Date = testDate) -> Result<PlanUsage, PlanUsageError> {
        .success(FakePlanSource.reading(session: session, weekly: weekly, at: date))
    }

    /// Espera a primeira leitura e solta uma espera por vez até a leitura número `count`, sem
    /// passar dela (uma leitura a mais sairia do roteiro).
    static func read(until count: Int, _ harness: PlanHarness) async throws {
        try await harness.waitForRead(1)
        while await harness.source.count < count {
            let done = await harness.source.count
            harness.clock.release()
            try await harness.waitForRead(done + 1)
        }
        #expect(await harness.source.count == count)
    }

    /// Espera o pedido ao modelo com esta leitura: o agente decide uma de cada vez, então tudo o
    /// que chegou antes já foi pedido também.
    static func waitForRequest(_ harness: PlanHarness, name: String, value: Int) async throws {
        try await eventually {
            harness.provider.requests.contains { $0.user.contains("\"name\":\"\(name)\"") && $0.user.contains("\"value\":\(value)") }
        }
    }

    @Test("Critério de aceite: cada leitura publica um MetricSample por limite, e a trajetória com “Só quando passar de 90%” entrega a leitura que cruza")
    func crossingReachesTheAgent() async throws {
        let harness = try await PlanHarness(
            script: [Self.reading(50, weekly: 20), Self.reading(80, weekly: 75), Self.reading(95, weekly: 76)], seed: Self.seed
        )
        let tap = await harness.tapMetrics()
        _ = await harness.state(.planUsageConnect)
        try await Self.read(until: 3, harness)
        try await Self.waitForRequest(harness, name: "plan.session", value: 95)
        try await eventually { try await harness.decisions(of: "vigia").count == 1 && harness.provider.requests.count == 3 }

        // No barramento, um MetricSample por limite a cada leitura, em %, inclusive na primeira,
        // que não cruza nada: quem escolhe o que chega a cada agente é a entrega.
        try await eventually { await tap.samples.count == 6 }
        let samples = await tap.samples
        #expect(samples.map(\.name) == ["plan.session", "plan.weekly", "plan.session", "plan.weekly", "plan.session", "plan.weekly"])
        #expect(samples.map(\.value) == [50, 20, 80, 75, 95, 76])
        #expect(samples.allSatisfy { $0.unit == "%" })

        // Sentinela (70 %) recebe a sessão e a semana, que cruzaram juntas na segunda leitura;
        // Vigia (90 %), só a sessão na terceira; Farol, pausada, nada.
        let requests = harness.provider.requests
        #expect(requests.count == 3)
        let sentinela = requests.filter { $0.system.contains("Você é Sentinela") }.map(\.user)
        #expect(sentinela.count == 2)
        #expect(sentinela.contains { $0.contains("\"name\":\"plan.session\"") && $0.contains("\"value\":80") })
        #expect(sentinela.contains { $0.contains("\"name\":\"plan.weekly\"") && $0.contains("\"value\":75") })
        let vigia = try #require(requests.first { $0.system.contains("Você é Vigia") })
        #expect(vigia.user.contains("\"name\":\"plan.session\"") && vigia.user.contains("\"value\":95") && vigia.user.contains("\"unit\":\"%\""))
        #expect(vigia.user.contains("claude-code"))
        // A condição já foi conferida em código: sai do prompt.
        #expect(requests.allSatisfy { !$0.fullSystem.contains("condicao_da_trajetoria") })
        try await eventually { try await harness.decisions(of: "sentinela").count == 2 }
        #expect(try await harness.decisions(of: "farol").isEmpty)
        await harness.service.stop()
    }

    @Test("Abaixo do limiar, e acima depois de cruzar, nada chega ao agente nem ao log")
    func onlyTheCrossing() async throws {
        let values: [Double] = [50, 60, 95, 97, 92, 89.9, 10, 91]
        let harness = try await PlanHarness(
            script: values.map { Self.reading($0, weekly: 20) },
            seed: SeedData(manifests: [Self.watcher("vigia")], trajectories: [Self.link("vigia", "Só quando passar de 90%")])
        )
        let tap = await harness.tapMetrics()
        _ = await harness.state(.planUsageConnect)
        try await Self.read(until: values.count, harness)
        try await Self.waitForRequest(harness, name: "plan.session", value: 91)
        #expect(harness.provider.requests.count == 2)
        try await eventually { try await harness.decisions(of: "vigia").count == 2 }
        #expect(try await harness.decisions(of: "vigia").count == 2)
        // Toda leitura foi ao barramento, com a sessão e a semana; só duas chegaram ao agente.
        try await eventually { await tap.samples.count == values.count * 2 }
        #expect(await tap.samples.filter { $0.name == "plan.session" }.map(\.value) == values)
        await harness.service.stop()
    }

    @Test("A janela que zera arma de novo, mesmo sem leitura no meio")
    func windowResetRearms() async throws {
        let later = testDate.addingTimeInterval(4 * 3600)
        let harness = try await PlanHarness(
            script: [
                Self.reading(50), Self.reading(95), Self.reading(10), Self.reading(93), Self.reading(96),
                // A sessão de antes zerou às 3 h; esta já é da janela nova.
                Self.reading(92, at: later),
            ],
            seed: SeedData(manifests: [Self.watcher("vigia")], trajectories: [Self.link("vigia", "Só quando passar de 90%")])
        )
        _ = await harness.state(.planUsageConnect)
        try await Self.read(until: 6, harness)
        try await Self.waitForRequest(harness, name: "plan.session", value: 92)
        let values = harness.provider.requests.map(\.user)
        #expect(values.count == 3)
        #expect(values[0].contains("\"value\":95"))
        #expect(values[1].contains("\"value\":93"))
        #expect(values[2].contains("\"value\":92"))
        await harness.service.stop()
    }

    @Test("Reiniciar o runtime não repete nem perde um cruzamento")
    func restartKeepsTheLastReading() async throws {
        let database = try OrbitaDatabase.inMemory()
        let seed = SeedData(manifests: [Self.watcher("vigia")], trajectories: [Self.link("vigia", "Só quando passar de 90%")])

        let first = try await PlanHarness(database: database, script: [Self.reading(50), Self.reading(95)], seed: seed)
        _ = await first.state(.planUsageConnect)
        try await Self.read(until: 2, first)
        try await Self.waitForRequest(first, name: "plan.session", value: 95)
        await first.service.stop()
        let stored = try #require(try await database.settings.value(for: "planUsage.lastSamples"))
        #expect(stored.contains("plan.session") && stored.contains("95"))

        // 96 depois de reiniciar não repete; 60 arma; 94 cruza.
        let second = try await PlanHarness(
            database: database, script: [Self.reading(96), Self.reading(60), Self.reading(94), Self.reading(40)], seed: seed
        )
        try await Self.read(until: 4, second)
        try await Self.waitForRequest(second, name: "plan.session", value: 94)
        #expect(second.provider.requests.count == 1)
        await second.service.stop()

        // A última antes de parar foi 40: a primeira depois de subir, 93, cruza.
        let third = try await PlanHarness(database: database, script: [Self.reading(93)], seed: seed)
        try await third.waitForRead(1)
        try await Self.waitForRequest(third, name: "plan.session", value: 93)
        #expect(third.provider.requests.count == 1)
        await third.service.stop()
    }

    @Test("A primeira leitura depois de conectar só serve de base")
    func connectStartsFresh() async throws {
        let harness = try await PlanHarness(
            script: [Self.reading(50), Self.reading(95), Self.reading(20), Self.reading(91)],
            seed: SeedData(manifests: [Self.watcher("vigia")], trajectories: [Self.link("vigia", "Só quando passar de 90%")])
        )
        _ = await harness.state(.planUsageConnect)
        try await harness.waitForRead(1)
        _ = await harness.state(.planUsageDisconnect)
        #expect(try await harness.database.settings.value(for: "planUsage.lastSamples") == "{}")
        _ = await harness.state(.planUsageConnect)
        // 95 logo depois de conectar de novo: base, mesmo com 50 antes de desligar.
        try await harness.waitForRead(2)
        try await Self.read(until: 4, harness)
        try await Self.waitForRequest(harness, name: "plan.session", value: 91)
        #expect(harness.provider.requests.count == 1)
        await harness.service.stop()
    }

    @Test("Ligar a fonte a um agente sem condição pronta é recusado; com ela, vale")
    func refusesLinkWithoutThreshold() async throws {
        let harness = try await PlanHarness(seed: SeedData(manifests: [Self.watcher("vigia")], trajectories: []))
        let bare = Trajectory(from: .source(.claudeCode), to: AgentID("vigia"), carries: [.metric])
        guard case .failure(let reason) = await harness.service.handle(.setTrajectories([bare])) else {
            Issue.record("deveria recusar"); return
        }
        #expect(reason == "A fonte Claude Code publica a cada leitura: escolha Só quando passar de 70% ou de 90%.")
        let linked = Self.link("vigia", "Só quando passar de 90%")
        guard case .ok = await harness.service.handle(.setTrajectories([linked])) else {
            Issue.record("deveria aceitar"); return
        }
        await harness.service.stop()
    }

    @Test("Etapa 10: lançar um agente com a fonte Claude Code cria a ligação com “Só quando passar de 90%”, e a leitura que cruza chega a ele uma vez")
    func launchLinksTheSource() async throws {
        let harness = try await PlanHarness(script: [Self.reading(50), Self.reading(95), Self.reading(97)])
        var draft = Self.watcher("vigia")
        draft.sources = [SourceRef(source: .claudeCode)]
        draft.filters = []
        guard case .testResult(let items) = await harness.service.handle(.testOnHistory(draft, days: 7)) else {
            Issue.record("sem teste"); return
        }
        #expect(items.isEmpty, "não há leituras guardadas para reproduzir")
        #expect(isOK(await harness.service.handle(.launch(draft, trajectories: []))))

        guard case .snapshot(let snapshot) = await harness.service.handle(.snapshot) else { Issue.record("sem snapshot"); return }
        let links = snapshot.trajectories.filter { $0.to == draft.id }
        #expect(links.map(\.from) == [.source(.claudeCode)])
        #expect(links.first?.carries == [.metric])
        #expect(links.first.flatMap(TrajectoryRules.threshold(of:)) == .above90)

        // A primeira leitura serve de base; a de 95 % cruza; a de 97 % não cruza de novo.
        _ = await harness.state(.planUsageConnect)
        try await Self.read(until: 3, harness)
        try await Self.waitForRequest(harness, name: "plan.session", value: 95)
        try await eventually { try await harness.decisions(of: "vigia").count == 1 }
        #expect(harness.provider.requests.count == 1)
        await harness.service.stop()
    }

    @Test("A última leitura conta vazia depois de zerar, e só muda de verdade com outro valor ou outra janela")
    func memory() {
        let resets = testDate.addingTimeInterval(3600)
        let sample = PlanSampleMemory(value: 95, resetsAt: resets)
        #expect(sample.value(at: testDate) == 95)
        #expect(sample.value(at: resets) == 0)
        #expect(PlanSampleMemory(value: 40, resetsAt: nil).value(at: resets) == 40)
        #expect(sample.matches(PlanSampleMemory(value: 95, resetsAt: resets.addingTimeInterval(0.4))))
        #expect(!sample.matches(PlanSampleMemory(value: 96, resetsAt: resets)))
        #expect(!sample.matches(PlanSampleMemory(value: 95, resetsAt: resets.addingTimeInterval(5 * 3600))))
        #expect(!sample.matches(PlanSampleMemory(value: 95, resetsAt: nil)))
    }
}
