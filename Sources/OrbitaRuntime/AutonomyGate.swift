import Foundation
import OrbitaCore
import OrbitaStore

/// Portão de autonomia: decide o que acontece com as saídas já aprovadas pelo `PermissionGuard`.
///
/// - `.observe`: só registra; nada sai.
/// - `.suggest`: vira um pedido na fila "Aguardando você".
/// - `.act`: publica no barramento, a menos que a decisão peça confirmação
///   (`needsApproval`) ou tenha confiança baixa com sensibilidade equilibrada.
public struct AutonomyGate: Sendable {
    public struct Outcome: Sendable, Hashable {
        /// Eventos liberados para o barramento.
        public let published: [OrbitEvent]
        /// Pedido criado na fila "Aguardando você", se houve.
        public let approval: ApprovalRequest?
    }

    private let approvals: ApprovalStore
    private let now: @Sendable () -> Date

    public init(approvals: ApprovalStore, now: @escaping @Sendable () -> Date = { Date() }) {
        self.approvals = approvals
        self.now = now
    }

    public func release(_ outputs: [OrbitEvent], decision: Decision, manifest: AgentManifest) async throws -> Outcome {
        guard manifest.autonomy != .observe else {
            return Outcome(published: [], approval: nil)
        }

        let asksForYou = decision.verdict == .needsApproval
        let lowConfidence = manifest.sensitivity == .balanced && decision.confidence == .low
        guard manifest.autonomy == .suggest || asksForYou || lowConfidence else {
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
        try await approvals.insert(approval)
        return Outcome(published: [], approval: approval)
    }
}
