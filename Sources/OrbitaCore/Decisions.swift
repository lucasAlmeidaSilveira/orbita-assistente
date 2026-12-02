import Foundation

/// Registro imutável de uma decisão de agente, inclusive falhas.
public struct Decision: Codable, Sendable, Identifiable, Hashable {
    public let id: UUID
    public let agent: AgentID
    public let input: OrbitEvent.ID
    public let correlationID: UUID
    public let verdict: Verdict
    public let confidence: Confidence
    /// Uma linha para a lista do log.
    public let summary: String
    public let steps: [ReasoningStep]
    public let rulesApplied: [Rule.ID]
    public let usage: Usage
    public let outputs: [OrbitEvent.ID]
    /// Preenchido quando `verdict == .failed`.
    public let error: String?
    public let createdAt: Date

    public init(
        id: UUID = UUID(), agent: AgentID, input: OrbitEvent.ID, correlationID: UUID,
        verdict: Verdict, confidence: Confidence, summary: String, steps: [ReasoningStep],
        rulesApplied: [Rule.ID], usage: Usage, outputs: [OrbitEvent.ID], error: String? = nil,
        createdAt: Date = Date()
    ) {
        self.id = id
        self.agent = agent
        self.input = input
        self.correlationID = correlationID
        self.verdict = verdict
        self.confidence = confidence
        self.summary = summary
        self.steps = steps
        self.rulesApplied = rulesApplied
        self.usage = usage
        self.outputs = outputs
        self.error = error
        self.createdAt = createdAt
    }
}

public enum Verdict: String, Codable, Sendable, CaseIterable {
    case task, ignored, alert, summary, metric, needsApproval, reclassified, promptGenerated, failed
}

public enum Confidence: String, Codable, Sendable, CaseIterable {
    case high, medium, low

    /// Ordem para filtros de confiança mínima: low < medium < high.
    public var rank: Int {
        switch self {
        case .low: 0
        case .medium: 1
        case .high: 2
        }
    }
}

public struct ReasoningStep: Codable, Sendable, Hashable {
    public enum Kind: String, Codable, Sendable { case ok, warning, info }
    public let kind: Kind
    public let text: String

    public init(kind: Kind, text: String) {
        self.kind = kind
        self.text = text
    }
}

public struct Usage: Codable, Sendable, Hashable {
    public let model: ModelRef
    public let inputTokens: Int
    public let outputTokens: Int
    public let latencyMs: Int

    public init(model: ModelRef, inputTokens: Int, outputTokens: Int, latencyMs: Int) {
        self.model = model
        self.inputTokens = inputTokens
        self.outputTokens = outputTokens
        self.latencyMs = latencyMs
    }
}

public struct Correction: Codable, Sendable, Identifiable, Hashable {
    public let id: UUID
    public let decision: Decision.ID
    /// `.task`, `.ignored` ou `.needsApproval` ("pedir minha confirmação").
    public let expected: Verdict
    /// Título, projeto e prazo corrigidos.
    public let taskOverride: TaskDraft?
    public let reason: String?
    public let createdRule: Rule.ID?
    public let reprocessSimilar: Bool
    public let createdAt: Date

    public init(
        id: UUID = UUID(), decision: Decision.ID, expected: Verdict, taskOverride: TaskDraft? = nil,
        reason: String? = nil, createdRule: Rule.ID? = nil, reprocessSimilar: Bool = false,
        createdAt: Date = Date()
    ) {
        self.id = id
        self.decision = decision
        self.expected = expected
        self.taskOverride = taskOverride
        self.reason = reason
        self.createdRule = createdRule
        self.reprocessSimilar = reprocessSimilar
        self.createdAt = createdAt
    }
}

/// Item da fila "Aguardando você".
public struct ApprovalRequest: Codable, Sendable, Identifiable, Hashable {
    public let id: UUID
    public let agent: AgentID
    public let decision: Decision.ID
    /// "Mover 2 tarefas para “Loja”".
    public let title: String
    public let proposed: [OrbitEvent]
    public var status: Status
    public let createdAt: Date
    /// O que aprovar descarta junto, posto pelo runtime a cada snapshot (não é gravado):
    /// "O prompt de “X” sai junto." num pedido de mesclar.
    public var notice: String?

    public init(
        id: UUID = UUID(), agent: AgentID, decision: Decision.ID, title: String,
        proposed: [OrbitEvent], status: Status = .pending, createdAt: Date = Date(), notice: String? = nil
    ) {
        self.id = id
        self.agent = agent
        self.decision = decision
        self.title = title
        self.proposed = proposed
        self.status = status
        self.createdAt = createdAt
        self.notice = notice
    }

    public enum Status: String, Codable, Sendable { case pending, approved, rejected, expired }
}
