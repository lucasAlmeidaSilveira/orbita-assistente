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
        case codePrompt(CodePromptDraft)
        /// Só de planeta com ferramentas: o que ele propõe e o Órbita executa.
        case action(AgentAction)

        public var kind: PayloadKind {
            switch self {
            case .task: .task
            case .alert: .alert
            case .summary: .summary
            case .metric: .metric
            case .codePrompt: .codePrompt
            case .action: .action
            }
        }

        /// O conteúdo do evento que este item vira. O prompt precisa da tarefa que vai recebê-lo
        /// e do contexto que o runtime forneceu; sem tarefa, ou com o texto fora das regras, falha.
        public func payload(codeTask target: CodePromptTarget? = nil) throws -> EventPayload {
            switch self {
            case .task(let value): return .task(value)
            case .alert(let value): return .alert(value)
            case .summary(let value): return .summary(value)
            case .metric(let value): return .metric(value)
            case .action(let value): return .action(value)
            case .codePrompt(let draft):
                guard let target else { throw AgentOutputError.promptWithoutTask }
                return .codePrompt(try draft.payload(for: target))
            }
        }
    }
}

extension AgentOutput.Item: Codable {
    private enum CodingKeys: String, CodingKey { case kind, task, alert, summary, metric, codePrompt, action }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let kind = try container.decode(PayloadKind.self, forKey: .kind)
        switch kind {
        case .task: self = .task(try container.decode(TaskDraft.self, forKey: .task))
        case .alert: self = .alert(try container.decode(AlertPayload.self, forKey: .alert))
        case .summary: self = .summary(try container.decode(SummaryPayload.self, forKey: .summary))
        case .metric: self = .metric(try container.decode(MetricSample.self, forKey: .metric))
        case .codePrompt: self = .codePrompt(try container.decode(CodePromptDraft.self, forKey: .codePrompt))
        case .action: self = .action(try container.decode(AgentAction.self, forKey: .action))
        case .message, .tick:
            throw DecodingError.dataCorruptedError(
                forKey: .kind, in: container,
                debugDescription: "Saída do tipo \(kind.rawValue) não é aceita de um agente"
            )
        }
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(kind, forKey: .kind)
        switch self {
        case .task(let value): try container.encode(value, forKey: .task)
        case .alert(let value): try container.encode(value, forKey: .alert)
        case .summary(let value): try container.encode(value, forKey: .summary)
        case .metric(let value): try container.encode(value, forKey: .metric)
        case .codePrompt(let value): try container.encode(value, forKey: .codePrompt)
        case .action(let value): try container.encode(value, forKey: .action)
        }
    }
}

extension AgentOutput {
    /// O schema do planeta com ferramentas: o de sempre, mais o veredito `acted` e o item `action`
    /// nas saídas. Montado a partir de `jsonSchema`, para os dois não se separarem.
    public static let toolsJSONSchema: String = {
        guard var root = (try? JSONSerialization.jsonObject(with: Data(jsonSchema.utf8))) as? [String: Any],
              var properties = root["properties"] as? [String: Any],
              var verdict = properties["verdict"] as? [String: Any],
              var verdicts = verdict["enum"] as? [String],
              var outputs = properties["outputs"] as? [String: Any],
              var items = outputs["items"] as? [String: Any],
              var variants = items["anyOf"] as? [Any]
        else { return jsonSchema }
        verdicts.append(Verdict.acted.rawValue)
        verdict["enum"] = verdicts
        properties["verdict"] = verdict
        variants.append([
            "type": "object",
            "additionalProperties": false,
            "required": ["kind", "action"],
            "properties": [
                "kind": ["const": "action"],
                "action": [
                    "type": "object",
                    "additionalProperties": false,
                    "required": ["kind", "folder", "path", "content", "command"],
                    "properties": [
                        "kind": ["enum": AgentAction.Kind.allCases.map(\.rawValue)],
                        "folder": ["type": "string"],
                        "path": ["type": "string"],
                        "content": ["type": "string"],
                        "command": ["type": "string"],
                    ] as [String: Any],
                ] as [String: Any],
            ] as [String: Any],
        ] as [String: Any])
        items["anyOf"] = variants
        outputs["items"] = items
        properties["outputs"] = outputs
        root["properties"] = properties
        guard let data = try? JSONSerialization.data(withJSONObject: root, options: [.sortedKeys]),
              let text = String(data: data, encoding: .utf8) else { return jsonSchema }
        return text
    }()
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
                    "required": ["title", "details", "projectHint", "due", "needsCode", "urgency", "sourceMessageIDs", "replaces"],
                    "properties": {
                      "title": { "type": "string" },
                      "details": { "anyOf": [{ "type": "string" }, { "type": "null" }] },
                      "projectHint": { "anyOf": [{ "type": "string" }, { "type": "null" }] },
                      "due": { "anyOf": [{ "type": "string", "format": "date-time" }, { "type": "null" }] },
                      "needsCode": { "type": "boolean" },
                      "urgency": { "anyOf": [{ "enum": ["urgent", "attention"] }, { "type": "null" }] },
                      "sourceMessageIDs": { "type": "array", "items": { "type": "string" } },
                      "replaces": { "type": "array", "items": { "type": "string", "format": "uuid" } }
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
              },
              {
                "type": "object",
                "additionalProperties": false,
                "required": ["kind", "codePrompt"],
                "properties": {
                  "kind": { "const": "codePrompt" },
                  "codePrompt": {
                    "type": "object",
                    "additionalProperties": false,
                    "required": ["markdown", "gaps", "context"],
                    "properties": {
                      "markdown": { "type": "string" },
                      "gaps": {
                        "type": "array",
                        "items": {
                          "type": "object",
                          "additionalProperties": false,
                          "required": ["question", "options", "placeholder"],
                          "properties": {
                            "question": { "type": "string" },
                            "options": { "type": "array", "items": { "type": "string" } },
                            "placeholder": { "type": "string" }
                          }
                        }
                      },
                      "context": { "type": "array", "items": { "enum": ["repository", "claudeMD", "stack", "conversation"] } }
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
