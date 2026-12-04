import Foundation

extension LumeTurn {
    /// JSON Schema enviado ao provedor. Segue as restrições de saída estruturada: todo objeto com
    /// `additionalProperties: false`, todos os campos em `required`, sem limites de tamanho nem de
    /// quantidade. Esses limites (3 perguntas, 2 a 4 opções, 24 letras no nome…) são conferidos em
    /// código depois de decodificar.
    ///
    /// É plano de propósito: escolhas (`anyOf`) aninhadas dentro de outra escolha fazem a gramática
    /// compilada crescer de forma exponencial, e a API recusa com "The compiled grammar is too large".
    /// Só o rascunho é anulável; gatilho e filtro são um objeto só com `kind`/`type`, e "sem valor"
    /// é texto vazio em vez de `null`.
    public static let jsonSchema: String = """
    {
      "type": "object",
      "additionalProperties": false,
      "required": ["text", "draft", "connections", "replies", "nameOptions", "tool", "idea"],
      "properties": {
        "text": { "type": "string" },
        "draft": { "anyOf": [\(AgentManifestDraft.jsonSchema), { "type": "null" }] },
    \(creationProperties)
      }
    }
    """

    /// As propriedades de criar agente que o turno do Lançar e o do painel do Lume dividem
    /// (depois de `draft`).
    static let creationProperties = """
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
              "source": { "type": "string" }
            }
          }
        },
        "tool": { "enum": ["none", "searchPlanetNames", "searchChats", "testOnHistory"] },
        "idea": { "type": "string" }
"""
}

extension LumeAssistantTurn {
    /// JSON Schema da conversa no painel do Lume: o do Lançar mais `read` e `actions`, com as mesmas
    /// restrições (plano, uma escolha só, a do rascunho). Ação sem um campo vem com "", 0 ou false;
    /// o que cada tipo exige é conferido em código.
    public static let jsonSchema: String = """
    {
      "type": "object",
      "additionalProperties": false,
      "required": ["text", "read", "actions", "draft", "connections", "replies", "nameOptions", "tool", "idea"],
      "properties": {
        "text": { "type": "string" },
        "read": {
          "type": "object",
          "additionalProperties": false,
          "required": ["kind", "agent", "search", "days"],
          "properties": {
            "kind": { "enum": ["none", "agent", "decisions", "tasks", "activity"] },
            "agent": { "type": "string" },
            "search": { "type": "string" },
            "days": { "type": "integer" }
          }
        },
        "actions": {
          "type": "array",
          "items": {
            "type": "object",
            "additionalProperties": false,
            "required": ["kind", "agent", "target", "carries", "text", "number", "flag"],
            "properties": {
              "kind": { "enum": [\(LumeAction.Kind.allCases.map { "\"\($0.rawValue)\"" }.joined(separator: ", "))] },
              "agent": { "type": "string" },
              "target": { "type": "string" },
              "carries": { "enum": ["", "message", "task", "alert", "metric", "summary", "codePrompt"] },
              "text": { "type": "string" },
              "number": { "type": "integer" },
              "flag": { "type": "boolean" }
            }
          }
        },
        "draft": { "anyOf": [\(AgentManifestDraft.jsonSchema), { "type": "null" }] },
    \(LumeTurn.creationProperties)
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
        "planetSource": { "type": "string" },
        "role": { "type": "string" },
        "summary": { "type": "string" },
        "orbit": { "enum": ["comunicacao", "projetos", "maquina"] },
        "trigger": {
          "type": "object",
          "additionalProperties": false,
          "required": ["kind", "event", "cron", "seconds"],
          "properties": {
            "kind": { "enum": ["event", "schedule", "continuous", "manual"] },
            "event": { "enum": ["message", "task", "alert", "metric", "summary", "codePrompt", "tick"] },
            "cron": { "type": "string" },
            "seconds": { "type": "integer" }
          }
        },
        "sources": { "type": "array", "items": { "enum": ["whatsapp", "claude-code"] } },
        "filters": {
          "type": "array",
          "items": {
            "type": "object",
            "additionalProperties": false,
            "required": ["type", "contact", "senders", "keyword"],
            "properties": {
              "type": { "enum": ["chat", "groupSenders", "never", "keyword"] },
              "contact": { "type": "string" },
              "senders": { "type": "array", "items": { "type": "string" } },
              "keyword": { "type": "string" }
            }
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
        "permissions": { "type": "array", "items": { "enum": ["readMessages", "readRepository", "createTasks", "createNotes", "notify", "createCodePrompt"] } },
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
