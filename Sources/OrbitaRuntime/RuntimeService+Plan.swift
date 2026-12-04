import Foundation
import OrbitaCore
import OrbitaProviders

/// O plano do Claude Code esgotado (fase 8, decisão 2): nenhuma chamada sai antes da hora de volta,
/// e quem estava parado volta sozinho nela, como no orçamento do dia.
extension RuntimeService {
    /// Acorda na hora de volta. Um bloqueio que termina mais tarde empurra o despertador; um que
    /// termina antes não o adianta, porque quem está parado só volta quando todos voltaram.
    func schedulePlanResume(at until: Date) {
        if planTimer != nil, let scheduled = planResumeAt, scheduled >= until { return }
        planTimer?.cancel()
        planResumeAt = until
        let wait = max(until.timeIntervalSince(now()), 0)
        planTimer = Task { [weak self] in
            // Um segundo a mais: na hora exata o provedor ainda pode estar parado.
            try? await Task.sleep(for: .seconds(wait + 1))
            guard !Task.isCancelled else { return }
            await self?.planTimerFired(at: until)
        }
    }

    /// O despertador tocou. Se outro já tomou o lugar dele, não faz nada; senão sai da vez antes de
    /// conferir, para `planResumed` não cancelar a tarefa em que está rodando.
    private func planTimerFired(at until: Date) async {
        guard planResumeAt == until else { return }
        planTimer = nil
        planResumeAt = nil
        await planResumed()
    }

    /// Passou a hora de volta, ou o acesso mudou: cada agente que estava parado pelo plano registra
    /// quantos eventos ficaram de fora e sai do "falhando". Quem ainda está parado (o bloqueio foi
    /// estendido) espera a hora nova.
    func planResumed() async {
        planTimer?.cancel()
        planTimer = nil
        planResumeAt = nil
        var changed = false
        var waiting = false
        for (id, running) in runners {
            if await running.runner.resumePlan() {
                lastFailure[id] = nil
                changed = true
            } else if await running.runner.planMissedCount != nil {
                waiting = true
            }
        }
        if waiting, let until = providers.values.compactMap(\.pause?.until).max() {
            schedulePlanResume(at: until)
        }
        if changed { await broadcastSnapshot() }
    }

    /// Para os testes: quantos eventos o agente contou parado pelo plano; `nil` se não está parado.
    func planMissed(_ id: AgentID) async -> Int? {
        await runners[id]?.runner.planMissedCount
    }

    /// "O Lume parou até 15:00: limite do plano do Claude Code."; sem a hora de volta,
    /// "O Lume parou: limite do plano do Claude Code atingido."
    func lumePlanText(_ resetsAt: Date?) -> String {
        guard let resetsAt else { return "O Lume parou: limite do plano do Claude Code atingido." }
        return "O Lume parou até \(ProviderError.returnText(resetsAt, now: now(), calendar: calendar)): limite do plano do Claude Code."
    }
}
