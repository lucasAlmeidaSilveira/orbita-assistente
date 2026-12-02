import Foundation

extension LumeTurn {
    /// JSON Schema enviado ao provedor. Segue as restrições de saída estruturada: todo objeto com
    /// `additionalProperties: false`, todos os campos em `required` (opcionais aceitam `null`), sem
    /// limites de tamanho nem de quantidade. Esses limites (3 perguntas, 2 a 4 opções, 24 letras no
    /// nome…) são conferidos em código depois de decodificar.
    public static let jsonSchema: String = """
    {
      "type": "object",
      "additionalProperties": false,
      "required": ["text", "draft", "connections", "replies", "nameOptions", "tool", "idea"],
      "properties": {
        "text": { "type": "string" },
        "draft": { "anyOf": [\(AgentManifestDraft.jsonSchema), { "type": "null" }] },
        "connections": {
          "type": "array",
          "items": {
            "type": "object",
            "additionalProperties": false,
            "required": ["agent", "direction", "carries"],
            "properties": {
              "agent": { "type": "string" },
              "direction": { "enum": ["out", "in"] },
              "carries": { "enum": ["message", "task", "alert", "metric", "summary", "codePrompt"] }
            }
          }
        },
        "replies": { "type": "array", "items": { "type": "string" } },
        "nameOptions": {
          "type": "array",
          "items": {
            "type": "object",
            "additionalProperties": false,
            "required": ["name", "meaning", "source"],
            "properties": {
              "name": { "type": "string" },
              "meaning": { "type": "string" },
              "source": { "type": "string", "format": "uri" }
            }
          }
        },
        "tool": { "enum": ["none", "searchPlanetNames", "testOnHistory"] },
        "idea": { "anyOf": [{ "type": "string" }, { "type": "null" }] }
      }
    }
    """
}

extension AgentManifestDraft {
    /// O schema `AgentManifestDraft` de `CONTRACTS.md`, seção 2, na forma aceita pela saída estruturada.
    public static let jsonSchema: String = """
    {
      "type": "object",
      "additionalProperties": false,
      "required": ["planet", "planetMeaning", "planetSource", "role", "summary", "orbit", "trigger", "sources", "filters", "rules", "sensitivity", "model", "autonomy", "permissions", "outputs", "inferredFields", "openQuestions"],
      "properties": {
        "planet": { "type": "string" },
        "planetMeaning": { "type": "string" },
        "planetSource": { "anyOf": [{ "type": "string", "format": "uri" }, { "type": "null" }] },
        "role": { "type": "string" },
        "summary": { "type": "string" },
        "orbit": { "enum": ["comunicacao", "projetos", "maquina"] },
        "trigger": {
          "anyOf": [
            { "type": "object", "additionalProperties": false, "required": ["event"], "properties": { "event": { "enum": ["message", "task", "alert", "metric", "summary", "codePrompt", "tick"] } } },
            { "type": "object", "additionalProperties": false, "required": ["schedule"], "properties": { "schedule": { "type": "string" } } },
            { "type": "object", "additionalProperties": false, "required": ["continuousSeconds"], "properties": { "continuousSeconds": { "type": "integer" } } },
            { "type": "object", "additionalProperties": false, "required": ["manual"], "properties": { "manual": { "const": true } } }
          ]
        },
        "sources": { "type": "array", "items": { "enum": ["whatsapp", "system"] } },
        "filters": {
          "type": "array",
          "items": {
            "anyOf": [
              { "type": "object", "additionalProperties": false, "required": ["type", "contact"], "properties": { "type": { "const": "chat" }, "contact": { "type": "string" } } },
              { "type": "object", "additionalProperties": false, "required": ["type", "contact", "senders"], "properties": { "type": { "const": "groupSenders" }, "contact": { "type": "string" }, "senders": { "type": "array", "items": { "type": "string" } } } },
              { "type": "object", "additionalProperties": false, "required": ["type", "contact"], "properties": { "type": { "const": "never" }, "contact": { "type": "string" } } },
              { "type": "object", "additionalProperties": false, "required": ["type", "keyword"], "properties": { "type": { "const": "keyword" }, "keyword": { "type": "string" } } }
            ]
          }
        },
        "rules": {
          "type": "array",
          "items": {
            "type": "object",
            "additionalProperties": false,
            "required": ["kind", "text"],
            "properties": { "kind": { "enum": ["create", "ignore", "condition"] }, "text": { "type": "string" } }
          }
        },
        "sensitivity": { "enum": ["conservative", "balanced", "attentive"] },
        "model": {
          "type": "object",
          "additionalProperties": false,
          "required": ["provider", "model"],
          "properties": { "provider": { "enum": ["anthropic", "openai", "local", "agentSDK"] }, "model": { "type": "string" } }
        },
        "autonomy": { "enum": ["observe", "suggest", "act"] },
        "permissions": { "type": "array", "items": { "enum": ["readMessages", "readSystemMetrics", "readRepository", "createTasks", "createNotes", "notify", "createCodePrompt"] } },
        "outputs": { "type": "array", "items": { "enum": ["message", "task", "alert", "metric", "summary", "codePrompt", "tick"] } },
        "inferredFields": { "type": "array", "items": { "enum": ["name", "role", "orbit", "source", "trigger", "filter", "model", "output", "autonomy"] } },
        "openQuestions": {
          "type": "array",
          "items": {
            "type": "object",
            "additionalProperties": false,
            "required": ["field", "question", "options"],
            "properties": {
              "field": { "enum": ["name", "role", "orbit", "source", "trigger", "filter", "model", "output", "autonomy"] },
              "question": { "type": "string" },
              "options": { "type": "array", "items": { "type": "string" } }
            }
          }
        }
      }
    }
    """
}
