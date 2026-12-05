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
    /// Planeta com ferramentas: agiu (criou ou editou arquivo, rodou comando) ou propôs ações.
    case acted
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
    /// `.task`, `.ignored` ou `.needsApproval` ("pedir minha confirmação"). Igual ao veredito da
    /// decisão: "Estava certo", ou "Projeto errado" quando vem com `taskOverride`.
    public let expected: Verdict
    /// Título, projeto e prazo corrigidos. Em "Projeto errado" (decisão de quem organiza tarefas),
    /// a tarefa com o projeto certo em `projectHint` (`nil` = Caixa geral).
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

    /// A correção contraria a decisão: pede outro veredito, ou o mesmo veredito em outro projeto.
    /// "Estava certo" (mesmo veredito, sem tarefa corrigida) não contraria.
    public func contradicts(_ decision: Decision) -> Bool {
        expected != decision.verdict || taskOverride != nil
    }

    /// "Projeto errado": o veredito estava certo, o projeto não.
    public func movesProject(of decision: Decision) -> Bool {
        expected == decision.verdict && taskOverride != nil
    }
}

/// Que correção cabe a uma decisão. Quem diz é o Helper, e é ele que confere ao aplicar.
public enum CorrectionMode: String, Codable, Sendable {
    /// Virar tarefa, ignorar, pedir confirmação ou "Estava certo": decisões sobre mensagem.
    case verdict
    /// "Projeto errado" ou "Estava certo": quem organiza tarefas pôs a tarefa num projeto.
    case project
    /// "Não era duplicata" ou "Estava certo": quem organiza tarefas descartou a tarefa como repetida.
    case duplicate
    /// Só "Estava certo": o prompt se refaz pelo "Gerar de novo" da tarefa, e mover ou mesclar
    /// tarefas se decide em "Aguardando você".
    case confirmOnly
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
    /// "O prompt de “X” sai junto." num pedido de mesclar; "Roda “npm run build” em site." numa ação.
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
