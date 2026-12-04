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
}

/// A fonte Claude Code no runtime (fase 7): lê os limites do plano no intervalo escolhido, com
/// espera maior a cada falha, e avisa o app por `RuntimeUpdate.planUsage`. Desligada, nada é
/// agendado nem lido. O token só existe dentro de `PlanUsageClient.fetch()`.
extension RuntimeService {
    static let planConnectedKey = "planUsage.connected"
    static let planPreferencesKey = "planUsage.preferences"
    static let planJob = "plan-usage"
    private static let planUnavailable = "A leitura dos limites do Claude Code não está disponível nesta cópia do Órbita."

    // MARK: Ciclo de vida

    /// Carrega a conexão e as preferências e, conectada, lê na hora e agenda.
    func startPlanUsage() async {
        let connected = (try? await database.settings.value(for: Self.planConnectedKey)) == "1"
        var preferences = PlanUsagePreferences.standard
        if let text = try? await database.settings.value(for: Self.planPreferencesKey),
           let stored = try? OrbitaJSON.decode(PlanUsagePreferences.self, from: text) {
            preferences = stored.normalized()
        }
        plan.state = PlanUsageState(isConnected: connected && planSource != nil, preferences: preferences)
        guard plan.state.isConnected else { return }
        await schedulePlanRead(after: 0)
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
            await didReadPlanUsage(usage)
        case .failure(let error):
            plan.state.error = error
            plan.failures += 1
            if case .rateLimited(let retryAfter) = error { plan.retryAfter = retryAfter }
        }
        return true
    }

    /// Uma leitura boa chegou: as métricas vão ao barramento (etapa 5).
    func didReadPlanUsage(_ usage: PlanUsage) async {}

    /// Desligar esquece o que as métricas lembravam (etapa 5).
    func forgetPlanSamples() async {}

    /// Para os testes: se a leitura está agendada.
    func isPlanReadScheduled() async -> Bool {
        await scheduler.isRepeating(Self.planJob)
    }
}
