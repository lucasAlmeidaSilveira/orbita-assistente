import Foundation
import OrbitaConnectors
import OrbitaCore
import OrbitaStore

/// O que a leitura dos limites do Claude Code lembra entre uma vez e outra. Só em memória, menos
/// a conexão e as preferências, gravadas em `settings`.
struct PlanUsageRuntime: Sendable {
    var state = PlanUsageState.disconnected
    /// Falhas seguidas, para a espera crescer.
    var failures = 0
    /// O `Retry-After` do último 429.
    var retryAfter: TimeInterval?
    /// Muda ao ligar e ao desligar: uma leitura que começou antes não vale depois.
    var generation = 0
    /// A última leitura de cada métrica (`plan.session`…), como está em `settings`.
    var lastSamples: [String: PlanSampleMemory] = [:]
}

/// A última leitura de um limite, para saber se a próxima cruza um limiar.
struct PlanSampleMemory: Codable, Sendable, Hashable {
    var value: Double
    /// Quando a janela da leitura zera.
    var resetsAt: Date?

    /// O valor que conta como anterior numa leitura feita em `date`: a janela que já zerou conta
    /// como vazia, e assim arma de novo mesmo sem nenhuma leitura no meio (o Mac dormiu).
    func value(at date: Date) -> Double {
        if let resetsAt, resetsAt <= date { return 0 }
        return value
    }

    /// A mesma leitura, sem contar menos de 1 min na hora de zerar (a resposta pode variar nas
    /// frações de segundo): é o que evita gravar a cada leitura com o uso parado.
    func matches(_ other: PlanSampleMemory) -> Bool {
        guard value == other.value else { return false }
        switch (resetsAt, other.resetsAt) {
        case (nil, nil): return true
        case let (mine?, theirs?): return abs(mine.timeIntervalSince(theirs)) < 60
        default: return false
        }
    }
}

/// A fonte Claude Code no runtime (fase 7): lê os limites do plano no intervalo escolhido, com
/// espera maior a cada falha, e avisa o app por `RuntimeUpdate.planUsage`. Desligada, nada é
/// agendado nem lido. O token só existe dentro de `PlanUsageClient.fetch()`.
extension RuntimeService {
    static let planConnectedKey = "planUsage.connected"
    static let planPreferencesKey = "planUsage.preferences"
    static let planJob = "plan-usage"
    static let planSamplesKey = "planUsage.lastSamples"
    static let planMigratedKey = "planUsage.migrated"
    private static let planUnavailable = "A leitura dos limites do Claude Code não está disponível nesta cópia do Órbita."

    // MARK: Ciclo de vida

    /// Carrega a conexão e as preferências (trazidas do app antigo na primeira vez) e, conectada,
    /// lê na hora e agenda.
    func startPlanUsage() async {
        await migratePlanUsage()
        let connected = (try? await database.settings.value(for: Self.planConnectedKey)) == "1"
        var preferences = PlanUsagePreferences.standard
        if let text = try? await database.settings.value(for: Self.planPreferencesKey),
           let stored = try? OrbitaJSON.decode(PlanUsagePreferences.self, from: text) {
            preferences = stored.normalized()
        }
        plan.state = PlanUsageState(isConnected: connected && planSource != nil, preferences: preferences)
        guard plan.state.isConnected else { return }
        // A última leitura de antes de reiniciar: o cruzamento não se perde nem se repete.
        if let text = try? await database.settings.value(for: Self.planSamplesKey),
           let stored = try? OrbitaJSON.decode([String: PlanSampleMemory].self, from: text) {
            plan.lastSamples = stored
        }
        await schedulePlanRead(after: 0)
    }

    /// Na primeira subida desta versão, traz do Orbita antigo a conexão e as preferências, e marca
    /// como feito: depois disso o domínio dele não é mais lido. O que este app já gravou vale mais
    /// (a migração só preenche o que falta); sem o domínio, só marca, e ficam os padrões. Se a
    /// gravação falha, tenta de novo na próxima subida.
    func migratePlanUsage() async {
        guard let legacyPlan else { return }
        let settings = database.settings
        do {
            guard try await settings.value(for: Self.planMigratedKey) == nil else { return }
            if let legacy = legacyPlan() {
                if try await settings.value(for: Self.planConnectedKey) == nil {
                    try await settings.set(legacy.connectsHere ? "1" : "0", for: Self.planConnectedKey)
                }
                if try await settings.value(for: Self.planPreferencesKey) == nil {
                    try await settings.set(try OrbitaJSON.encodeString(legacy.preferences), for: Self.planPreferencesKey)
                }
            }
            try await settings.set("1", for: Self.planMigratedKey)
        } catch {
            Self.log.error("Preferências do Orbita antigo não migraram: \(error.localizedDescription, privacy: .public)")
        }
    }

    // MARK: Pedidos

    func respondToPlanUsage(_ request: RuntimeRequest) async throws -> RuntimeResponse {
        switch request {
        case .planUsageStatus:
            return .planUsage(plan.state)

        case .planUsageConnect:
            guard planSource != nil else { return .failure(message: Self.planUnavailable) }
            guard !plan.state.isConnected else { return .planUsage(plan.state) }
            try await database.settings.set("1", for: Self.planConnectedKey)
            plan.generation += 1
            plan.failures = 0
            plan.retryAfter = nil
            plan.state = PlanUsageState(isConnected: true, preferences: plan.state.preferences)
            // A primeira leitura depois de conectar só serve de base.
            await forgetPlanSamples()
            // A primeira leitura sai agora, pela tarefa agendada. Conectado, sem leitura e sem erro é
            // o que o app mostra como "Lendo o uso…"; o resultado chega pelo aviso.
            await schedulePlanRead(after: 0)
            broadcast(.planUsage(plan.state))
            return .planUsage(plan.state)

        case .planUsageDisconnect:
            try await database.settings.set("0", for: Self.planConnectedKey)
            await scheduler.cancelWork(Self.planJob)
            plan.generation += 1
            plan.failures = 0
            plan.retryAfter = nil
            plan.state = PlanUsageState(isConnected: false, preferences: plan.state.preferences)
            await forgetPlanSamples()
            broadcast(.planUsage(plan.state))
            return .planUsage(plan.state)

        case .planUsageRefresh(let maxAge):
            guard plan.state.isConnected, !plan.state.isRefreshing else { return .planUsage(plan.state) }
            if plan.state.error == nil, let usage = plan.state.usage, now().timeIntervalSince(usage.fetchedAt) < maxAge {
                return .planUsage(plan.state)
            }
            guard await performPlanRead() else { return .planUsage(plan.state) }
            // A leitura agendada seguinte conta a partir desta.
            await schedulePlanRead(after: planDelay)
            broadcast(.planUsage(plan.state))
            return .planUsage(plan.state)

        case .setPlanUsagePreferences(let incoming):
            let preferences = incoming.normalized()
            try await database.settings.set(try OrbitaJSON.encodeString(preferences), for: Self.planPreferencesKey)
            let intervalChanged = preferences.refreshSeconds != plan.state.preferences.refreshSeconds
            plan.state.preferences = preferences
            // Com uma leitura em andamento, a próxima espera já sai com o intervalo novo.
            if intervalChanged, plan.state.isConnected, !plan.state.isRefreshing {
                await schedulePlanRead(after: planDelay)
            }
            broadcast(.planUsage(plan.state))
            return .planUsage(plan.state)

        default:
            return .failure(message: "Pedido fora da fonte Claude Code.")
        }
    }

    // MARK: Leitura

    /// A espera até a próxima leitura: o intervalo, ou mais com falhas seguidas.
    var planDelay: TimeInterval {
        PlanUsageBackoff.delay(
            base: TimeInterval(plan.state.preferences.refreshSeconds), failures: plan.failures, retryAfter: plan.retryAfter
        )
    }

    /// (Re)agenda a leitura: a primeira depois de `delay` segundos, as outras pelo intervalo.
    private func schedulePlanRead(after delay: TimeInterval) async {
        plan.state.nextReadAt = now().addingTimeInterval(delay)
        await scheduler.repeatWork(Self.planJob, after: .milliseconds(Int64(delay * 1000))) { [weak self] in
            await self?.scheduledPlanRead()
        }
    }

    /// A vez da leitura agendada. Devolve a espera até a próxima; `nil` desconectado.
    private func scheduledPlanRead() async -> Duration? {
        guard plan.state.isConnected else { return nil }
        // Uma leitura pedida pelo app já está em andamento: ela reagenda quando terminar.
        let applied = plan.state.isRefreshing ? false : await performPlanRead()
        guard plan.state.isConnected else { return nil }
        let delay = planDelay
        plan.state.nextReadAt = now().addingTimeInterval(delay)
        if applied { broadcast(.planUsage(plan.state)) }
        return .milliseconds(Int64(delay * 1000))
    }

    /// Lê uma vez e guarda o resultado. `false` se a leitura não valeu (a fonte foi desligada ou
    /// religada no meio). Não avisa nem agenda: quem chamou faz isso.
    func performPlanRead() async -> Bool {
        guard let source = planSource, plan.state.isConnected, !plan.state.isRefreshing else { return false }
        let generation = plan.generation
        plan.state.isRefreshing = true
        // Fora da tarefa agendada: reagendar não corta uma leitura no meio.
        let result: Result<PlanUsage, PlanUsageError> = await Task {
            do throws(PlanUsageError) {
                return .success(try await source.fetch())
            } catch {
                return .failure(error)
            }
        }.value
        guard generation == plan.generation else { return false }
        plan.state.isRefreshing = false
        switch result {
        case .success(let usage):
            plan.state.usage = usage
            plan.state.error = nil
            plan.failures = 0
            plan.retryAfter = nil
            await publishPlanMetrics(usage, generation: generation)
        case .failure(let error):
            plan.state.error = error
            plan.failures += 1
            if case .rateLimited(let retryAfter) = error { plan.retryAfter = retryAfter }
        }
        return true
    }

    // MARK: Métricas

    /// Um `MetricSample` por limite no barramento, a cada leitura boa. Só recebe quem tem uma
    /// trajetória da fonte com "Só quando passar de 70%" ou de 90% e só na leitura que cruza o
    /// limiar subindo: o resto não entra em caixa nenhuma, não grava decisão nem chama o modelo.
    /// A leitura fica registrada antes da entrega, para reiniciar não repetir o cruzamento.
    func publishPlanMetrics(_ usage: PlanUsage, generation: Int) async {
        let at = usage.fetchedAt
        let routes = trajectories.compactMap { route -> (agent: AgentID, preset: ConditionPreset)? in
            guard route.from == .source(.claudeCode), !route.isPaused, route.carries.contains(.metric),
                  let preset = TrajectoryRules.threshold(of: route) else { return nil }
            return (route.to, preset)
        }
        var next = plan.lastSamples
        var events: [(OrbitEvent, Set<AgentID>)] = []
        var names = Set<String>()
        // O limite que já zerou entra vazio, como no painel.
        for limit in usage.resolved(at: at).limits {
            let name = limit.kind.metricName
            // Dois limites com o mesmo nome: vale o primeiro, na ordem da leitura.
            guard names.insert(name).inserted else { continue }
            let previous = plan.lastSamples[name]?.value(at: at)
            let receivers = Set(routes.filter { $0.preset.crossed(from: previous, to: limit.usedPercent) }.map(\.agent))
            let sample = MetricSample(name: name, value: limit.usedPercent, unit: "%", at: at)
            events.append((OrbitEvent(emitter: .source(.claudeCode), payload: .metric(sample), createdAt: now()), receivers))
            next[name] = PlanSampleMemory(value: limit.usedPercent, resetsAt: limit.resetsAt)
        }
        await rememberPlanSamples(next)
        for (event, receivers) in events {
            // Desligada no meio: o resto da leitura não segue.
            guard generation == plan.generation else { return }
            await bus.publish(event, only: receivers)
        }
    }

    /// Grava a última leitura só quando ela muda.
    private func rememberPlanSamples(_ next: [String: PlanSampleMemory]) async {
        let unchanged = next.count == plan.lastSamples.count
            && next.allSatisfy { name, sample in plan.lastSamples[name]?.matches(sample) == true }
        guard !unchanged else { return }
        plan.lastSamples = next
        do {
            try await database.settings.set(try OrbitaJSON.encodeString(next), for: Self.planSamplesKey)
        } catch {
            Self.log.error("Última leitura do plano não gravada: \(String(describing: type(of: error)), privacy: .public)")
        }
    }

    /// Ligar e desligar esquecem a última leitura de cada limite.
    func forgetPlanSamples() async {
        plan.lastSamples = [:]
        guard let stored = try? await database.settings.value(for: Self.planSamplesKey), stored != "{}" else { return }
        try? await database.settings.set("{}", for: Self.planSamplesKey)
    }

    /// Para os testes: se a leitura está agendada.
    func isPlanReadScheduled() async -> Bool {
        await scheduler.isRepeating(Self.planJob)
    }
}
