import Foundation

/// Saída estruturada de todo agente: o que o LLM devolve (CONTRACTS.md, seção 4).
/// Decodificar para este tipo é a validação contra o schema; saída que não decodifica vira decisão `failed`.
public struct AgentOutput: Codable, Sendable, Hashable {
    public var verdict: Verdict
    public var confidence: Confidence
    public var summary: String
    public var steps: [ReasoningStep]
    public var rulesApplied: [UUID]
    public var outputs: [Item]

    public init(
        verdict: Verdict, confidence: Confidence, summary: String,
        steps: [ReasoningStep] = [], rulesApplied: [UUID] = [], outputs: [Item] = []
    ) {
        self.verdict = verdict
        self.confidence = confidence
        self.summary = summary
        self.steps = steps
        self.rulesApplied = rulesApplied
        self.outputs = outputs
    }

    /// Em JSON: `{"kind":"task","task":{...}}`.
    public enum Item: Sendable, Hashable {
        case task(TaskDraft)
        case alert(AlertPayload)
        case summary(SummaryPayload)
        case metric(MetricSample)

        public var payload: EventPayload {
            switch self {
            case .task(let value): .task(value)
            case .alert(let value): .alert(value)
            case .summary(let value): .summary(value)
            case .metric(let value): .metric(value)
            }
        }
    }
}

extension AgentOutput.Item: Codable {
    private enum CodingKeys: String, CodingKey { case kind, task, alert, summary, metric }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let kind = try container.decode(PayloadKind.self, forKey: .kind)
        switch kind {
        case .task: self = .task(try container.decode(TaskDraft.self, forKey: .task))
        case .alert: self = .alert(try container.decode(AlertPayload.self, forKey: .alert))
        case .summary: self = .summary(try container.decode(SummaryPayload.self, forKey: .summary))
        case .metric: self = .metric(try container.decode(MetricSample.self, forKey: .metric))
        case .message, .codePrompt, .tick:
            throw DecodingError.dataCorruptedError(
                forKey: .kind, in: container,
                debugDescription: "Saída do tipo \(kind.rawValue) não é aceita de um agente"
            )
        }
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(payload.kind, forKey: .kind)
        switch self {
        case .task(let value): try container.encode(value, forKey: .task)
        case .alert(let value): try container.encode(value, forKey: .alert)
        case .summary(let value): try container.encode(value, forKey: .summary)
        case .metric(let value): try container.encode(value, forKey: .metric)
        }
    }
}

extension AgentOutput {
    /// JSON Schema enviado ao provedor. Segue as restrições de saída estruturada:
    /// todo objeto com `additionalProperties: false` e todos os campos em `required`
    /// (opcionais aceitam `null`), sem limites numéricos nem de tamanho.
    public static let jsonSchema: String = """
    {
      "type": "object",
      "additionalProperties": false,
      "required": ["verdict", "confidence", "summary", "steps", "rulesApplied", "outputs"],
      "properties": {
        "verdict": { "enum": ["task", "ignored", "alert", "summary", "metric", "needsApproval", "reclassified", "promptGenerated"] },
        "confidence": { "enum": ["high", "medium", "low"] },
        "summary": { "type": "string" },
        "steps": {
          "type": "array",
          "items": {
            "type": "object",
            "additionalProperties": false,
            "required": ["kind", "text"],
            "properties": {
              "kind": { "enum": ["ok", "warning", "info"] },
              "text": { "type": "string" }
            }
          }
        },
        "rulesApplied": { "type": "array", "items": { "type": "string", "format": "uuid" } },
        "outputs": {
          "type": "array",
          "items": {
            "anyOf": [
              {
                "type": "object",
                "additionalProperties": false,
                "required": ["kind", "task"],
                "properties": {
                  "kind": { "const": "task" },
                  "task": {
                    "type": "object",
                    "additionalProperties": false,
                    "required": ["title", "projectHint", "due", "needsCode", "urgency", "sourceMessageIDs"],
                    "properties": {
                      "title": { "type": "string" },
                      "projectHint": { "anyOf": [{ "type": "string" }, { "type": "null" }] },
                      "due": { "anyOf": [{ "type": "string", "format": "date-time" }, { "type": "null" }] },
                      "needsCode": { "type": "boolean" },
                      "urgency": { "anyOf": [{ "enum": ["urgent", "attention"] }, { "type": "null" }] },
                      "sourceMessageIDs": { "type": "array", "items": { "type": "string" } }
                    }
                  }
                }
              },
              {
                "type": "object",
                "additionalProperties": false,
                "required": ["kind", "alert"],
                "properties": {
                  "kind": { "const": "alert" },
                  "alert": {
                    "type": "object",
                    "additionalProperties": false,
                    "required": ["title", "body", "level", "relatedMessageID"],
                    "properties": {
                      "title": { "type": "string" },
                      "body": { "type": "string" },
                      "level": { "enum": ["urgent", "attention"] },
                      "relatedMessageID": { "anyOf": [{ "type": "string" }, { "type": "null" }] }
                    }
                  }
                }
              },
              {
                "type": "object",
                "additionalProperties": false,
                "required": ["kind", "summary"],
                "properties": {
                  "kind": { "const": "summary" },
                  "summary": {
                    "type": "object",
                    "additionalProperties": false,
                    "required": ["title", "bullets", "periodStart", "periodEnd"],
                    "properties": {
                      "title": { "type": "string" },
                      "bullets": { "type": "array", "items": { "type": "string" } },
                      "periodStart": { "type": "string", "format": "date-time" },
                      "periodEnd": { "type": "string", "format": "date-time" }
                    }
                  }
                }
              },
              {
                "type": "object",
                "additionalProperties": false,
                "required": ["kind", "metric"],
                "properties": {
                  "kind": { "const": "metric" },
                  "metric": {
                    "type": "object",
                    "additionalProperties": false,
                    "required": ["name", "value", "unit", "at"],
                    "properties": {
                      "name": { "type": "string" },
                      "value": { "type": "number" },
                      "unit": { "type": "string" },
                      "at": { "type": "string", "format": "date-time" }
                    }
                  }
                }
              }
            ]
          }
        }
      }
    }
    """
}
