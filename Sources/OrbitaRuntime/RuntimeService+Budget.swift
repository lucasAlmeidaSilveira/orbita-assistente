import Foundation
import OrbitaCore
import OrbitaProviders
import OrbitaStore

/// Orçamento (fase 6, D3): toda chamada ao modelo passa pelo `BudgetMeter`, na conta de quem ela serve.
extension RuntimeService {
    static let lumeBudgetKey = "lumeBudget"
    /// Dias de consumo guardados. A tela só mostra hoje; o resto serve para conferir depois.
    static let usageDays = 30

    /// A conta que paga uma chamada feita por um rascunho: o agente, se ele já existe; senão o Lume
    /// (o rascunho que está sendo criado na conversa).
    func account(for draft: AgentManifest) -> (id: AgentID, budget: Budget) {
        if let stored = agents.first(where: { $0.id == draft.id }) {
            return (stored.id, stored.budget)
        }
        return (.lume, lumeBudget)
    }

    /// O provedor com o medidor na frente, para uma conta e uma finalidade.
    func metered(
        _ provider: any LLMProvider, account: AgentID, budget: Budget, purpose: UsagePurpose
    ) -> any LLMProvider {
        MeteredProvider(base: provider, meter: meter, account: account, purpose: purpose, budget: budget)
    }

    func loadLumeBudget() async {
        guard let text = try? await database.settings.value(for: Self.lumeBudgetKey),
              let stored = try? OrbitaJSON.decode(Budget.self, from: text), stored.problem == nil
        else { return }
        lumeBudget = stored
    }

    func setLumeBudget(_ budget: Budget) async throws -> RuntimeResponse {
        if let problem = budget.problem { return .failure(message: problem) }
        try await database.settings.set(try OrbitaJSON.encodeString(budget), for: Self.lumeBudgetKey)
        lumeBudget = budget
        return .ok
    }

    /// O consumo de hoje: o Lume primeiro, depois os agentes na ordem do sistema.
    func usageReport() async -> UsageReport {
        var lines = [await meter.line(for: .lume, budget: lumeBudget)]
        for manifest in agents {
            lines.append(await meter.line(for: manifest.id, budget: manifest.budget))
        }
        return UsageReport(lines: lines, resetsAt: await meter.resetsAt())
    }

    /// Um registro do próprio Órbita no log de um agente (orçamento, fila cheia). Não mexe no
    /// estado "falhando": quem diz que o agente está parado é o medidor, no snapshot.
    func didNotice(_ decision: Decision) async {
        // A falha por orçamento de quem escreve prompt não publica prompt: a tarefa sai de "gerando prompt…".
        if decision.verdict == .failed { await settleGeneration(after: decision, approval: nil) }
        broadcast(.decisionAppended(decision))
        await broadcastSnapshot()
    }

    /// Acorda na virada do dia: o consumo zera, quem estava parado pelo orçamento volta e o app
    /// recebe o estado novo. Entre uma virada e outra o Helper dorme.
    func scheduleBudgetReset() {
        budgetTimer?.cancel()
        budgetTimer = Task { [weak self] in
            while !Task.isCancelled {
                // O serviço não fica preso à espera: só é pego na hora de olhar o relógio e de avisar.
                guard let wait = await self?.secondsToBudgetReset() else { return }
                try? await Task.sleep(for: .seconds(max(wait, 1) + 1))
                guard !Task.isCancelled else { return }
                await self?.budgetDayChanged()
            }
        }
    }

    private func secondsToBudgetReset() async -> TimeInterval {
        await meter.resetsAt().timeIntervalSince(now())
    }

    /// O dia virou (ou um limite subiu): cada agente confere se voltou e registra o que ficou de fora.
    func budgetDayChanged() async {
        for running in runners.values {
            await running.runner.refreshBudget()
        }
        await broadcastSnapshot()
    }
}
