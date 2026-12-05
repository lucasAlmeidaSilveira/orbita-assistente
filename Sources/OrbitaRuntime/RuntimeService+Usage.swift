import Foundation
import OrbitaCore
import OrbitaProviders
import OrbitaStore

/// Consumo: toda chamada ao modelo passa pelo `UsageMeter`, na conta de quem ela serve. Só mede,
/// sem limite.
extension RuntimeService {
    /// Dias de consumo guardados. A tela só mostra hoje; o resto serve para conferir depois.
    static let usageDays = 30

    /// A conta que paga uma chamada feita por um rascunho: o agente, se ele já existe; senão o Lume
    /// (o rascunho que está sendo criado na conversa).
    func account(for draft: AgentManifest) -> AgentID {
        agents.first(where: { $0.id == draft.id })?.id ?? .lume
    }

    /// O provedor com o medidor na frente, para uma conta e uma finalidade.
    func metered(_ provider: any LLMProvider, account: AgentID, purpose: UsagePurpose) -> any LLMProvider {
        MeteredProvider(base: provider, meter: meter, account: account, purpose: purpose)
    }

    /// O consumo de hoje: o Lume primeiro, depois os agentes na ordem do sistema.
    func usageReport() async -> UsageReport {
        var lines = [await meter.line(for: .lume)]
        for manifest in agents {
            lines.append(await meter.line(for: manifest.id))
        }
        return UsageReport(lines: lines)
    }

    /// Um registro do próprio Órbita no log de um agente (eventos que ficaram de fora com o plano do
    /// Claude Code esgotado). Não mexe no estado "falhando".
    func didNotice(_ decision: Decision) async {
        broadcast(.decisionAppended(decision))
        await broadcastSnapshot()
    }
}
