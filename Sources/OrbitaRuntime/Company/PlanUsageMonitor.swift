import Foundation
import OrbitaConnectors
import OrbitaCore
import OrbitaStore

/// Os limites do plano do Claude Code, para a empresa: lê no intervalo escolhido, com espera maior
/// a cada falha, e avisa quando o estado muda. Desligada, nada é agendado nem lido. O token só
/// existe dentro de `PlanUsageClient.fetch()`.
actor PlanUsageMonitor {
    enum Command: Sendable {
        case status
        case connect
        case disconnect
        case refresh(maxAge: TimeInterval)
        case setPreferences(PlanUsagePreferences)
    }

    struct Unavailable: LocalizedError {
        var errorDescription: String? { "A leitura dos limites do Claude Code não está disponível nesta cópia do Órbita." }
    }

    static let job = "plan-usage"
    /// As chaves em `settings`: a fonte ligada ("1") e as preferências, em JSON.
    static let connectedKey = "planUsage.connected"
    static let preferencesKey = "planUsage.preferences"

    private let settings: SettingsStore
    private let source: (any PlanUsageFetching)?
    private let scheduler: RepeatingWork
    private let now: @Sendable () -> Date
    private var onChange: (@Sendable (PlanUsageState) async -> Void)?

    private var state = PlanUsageState.disconnected
    /// Falhas seguidas, para a espera crescer.
    private var failures = 0
    /// O `Retry-After` do último 429.
    private var retryAfter: TimeInterval?
    /// Muda ao ligar e ao desligar: uma leitura que começou antes não vale depois.
    private var generation = 0

    init(
        settings: SettingsStore, source: (any PlanUsageFetching)?, now: @escaping @Sendable () -> Date,
        sleep: (@Sendable (Duration) async throws -> Void)? = nil
    ) {
        self.settings = settings
        self.source = source
        self.now = now
        scheduler = if let sleep { RepeatingWork(sleep: sleep) } else { RepeatingWork() }
    }

    /// Carrega a conexão e as preferências e, conectada, lê na hora e agenda.
    func start(onChange: @escaping @Sendable (PlanUsageState) async -> Void) async {
        self.onChange = onChange
        let connected = (try? await settings.value(for: Self.connectedKey)) == "1"
        var preferences = PlanUsagePreferences.standard
        if let text = try? await settings.value(for: Self.preferencesKey),
           let stored = try? OrbitaJSON.decode(PlanUsagePreferences.self, from: text) {
            preferences = stored.normalized()
        }
        state = PlanUsageState(isConnected: connected && source != nil, preferences: preferences)
        guard state.isConnected else { return }
        await scheduleRead(after: 0)
    }

    func stop() async {
        generation += 1
        await scheduler.cancelAll()
    }

    /// Há leitura agendada? Desligada, não pode haver.
    func isReadScheduled() async -> Bool {
        await scheduler.isRepeating(Self.job)
    }

    func respond(to command: Command) async throws -> PlanUsageState {
        switch command {
        case .status:
            break

        case .connect:
            guard source != nil else { throw Unavailable() }
            guard !state.isConnected else { break }
            try await settings.set("1", for: Self.connectedKey)
            reset(isConnected: true)
            // A primeira leitura sai agora, pela tarefa agendada. Conectado, sem leitura e sem erro é
            // o que o app mostra como "Lendo o uso…"; o resultado chega pelo aviso.
            await scheduleRead(after: 0)
            await onChange?(state)

        case .disconnect:
            try await settings.set("0", for: Self.connectedKey)
            await scheduler.cancelWork(Self.job)
            reset(isConnected: false)
            await onChange?(state)

        case .refresh(let maxAge):
            guard state.isConnected, !state.isRefreshing else { break }
            if state.error == nil, let usage = state.usage, now().timeIntervalSince(usage.fetchedAt) < maxAge { break }
            guard await read() else { break }
            // A leitura agendada seguinte conta a partir desta.
            await scheduleRead(after: delay)
            await onChange?(state)

        case .setPreferences(let incoming):
            let preferences = incoming.normalized()
            try await settings.set(try OrbitaJSON.encodeString(preferences), for: Self.preferencesKey)
            let intervalChanged = preferences.refreshSeconds != state.preferences.refreshSeconds
            state.preferences = preferences
            // Com uma leitura em andamento, a próxima espera já sai com o intervalo novo.
            if intervalChanged, state.isConnected, !state.isRefreshing {
                await scheduleRead(after: delay)
            }
            await onChange?(state)
        }
        return state
    }

    private func reset(isConnected: Bool) {
        generation += 1
        failures = 0
        retryAfter = nil
        state = PlanUsageState(isConnected: isConnected, preferences: state.preferences)
    }

    /// A espera até a próxima leitura: o intervalo, ou mais com falhas seguidas.
    private var delay: TimeInterval {
        PlanUsageBackoff.delay(base: TimeInterval(state.preferences.refreshSeconds), failures: failures, retryAfter: retryAfter)
    }

    /// (Re)agenda a leitura: a primeira depois de `delay` segundos, as outras pelo intervalo.
    private func scheduleRead(after delay: TimeInterval) async {
        state.nextReadAt = now().addingTimeInterval(delay)
        await scheduler.repeatWork(Self.job, after: .milliseconds(Int64(delay * 1000))) { [weak self] in
            await self?.scheduledRead()
        }
    }

    /// A vez da leitura agendada. Devolve a espera até a próxima; `nil` desconectado.
    private func scheduledRead() async -> Duration? {
        guard state.isConnected else { return nil }
        // Uma leitura pedida pelo app já está em andamento: ela reagenda quando terminar.
        let applied = state.isRefreshing ? false : await read()
        guard state.isConnected else { return nil }
        let delay = delay
        state.nextReadAt = now().addingTimeInterval(delay)
        if applied { await onChange?(state) }
        return .milliseconds(Int64(delay * 1000))
    }

    /// Lê uma vez e guarda o resultado. `false` se a leitura não valeu (a fonte foi desligada ou
    /// religada no meio). Não avisa nem agenda: quem chamou faz isso.
    private func read() async -> Bool {
        guard let source, state.isConnected, !state.isRefreshing else { return false }
        let generation = generation
        state.isRefreshing = true
        // Fora da tarefa agendada: reagendar não corta uma leitura no meio.
        let result: Result<PlanUsage, PlanUsageError> = await Task {
            do throws(PlanUsageError) {
                return .success(try await source.fetch())
            } catch {
                return .failure(error)
            }
        }.value
        guard generation == self.generation else { return false }
        state.isRefreshing = false
        switch result {
        case .success(let usage):
            state.usage = usage
            state.error = nil
            failures = 0
            retryAfter = nil
        case .failure(let error):
            state.error = error
            failures += 1
            if case .rateLimited(let retryAfter) = error { self.retryAfter = retryAfter }
        }
        return true
    }
}
