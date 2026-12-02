import Foundation
import OrbitaCore

/// Portão de autonomia: decide o que acontece com as saídas já aprovadas pelo `PermissionGuard`.
///
/// - `.observe`: só registra; nada sai.
/// - `.suggest`: vira um pedido na fila "Aguardando você".
/// - `.act`: publica no barramento, a menos que a decisão peça confirmação
///   (`needsApproval`), tenha confiança baixa com sensibilidade equilibrada ou
///   altere tarefas que já existem (`TaskDraft.replaces`): mover e mesclar sempre passam por você.
public struct AutonomyGate: Sendable {
    public struct Outcome: Sendable, Hashable {
        /// Eventos liberados para o barramento.
        public let published: [OrbitEvent]
        /// Pedido criado na fila "Aguardando você", se houve.
        public let approval: ApprovalRequest?
    }

    private let now: @Sendable () -> Date

    public init(now: @escaping @Sendable () -> Date = { Date() }) {
        self.now = now
    }

    /// Só decide: quem chama grava a decisão e o pedido juntos (`DecisionStore.record`)
    /// e publica o que foi liberado depois que a gravação deu certo.
    public func release(_ outputs: [OrbitEvent], decision: Decision, manifest: AgentManifest) -> Outcome {
        guard manifest.autonomy != .observe else {
            return Outcome(published: [], approval: nil)
        }

        let asksForYou = decision.verdict == .needsApproval
        let lowConfidence = manifest.sensitivity == .balanced && decision.confidence == .low
        let altersExisting = outputs.contains { event in
            if case .task(let draft) = event.payload { return !draft.replaces.isEmpty }
            return false
        }
        guard manifest.autonomy == .suggest || asksForYou || lowConfidence || altersExisting else {
            return Outcome(published: outputs, approval: nil)
        }
        // Sem nada a propor, só um `needsApproval` explícito abre um pedido.
        guard !outputs.isEmpty || asksForYou else {
            return Outcome(published: [], approval: nil)
        }

        let approval = ApprovalRequest(
            agent: manifest.id, decision: decision.id, title: decision.summary,
            proposed: outputs, createdAt: now()
        )
        return Outcome(published: [], approval: approval)
    }
}
