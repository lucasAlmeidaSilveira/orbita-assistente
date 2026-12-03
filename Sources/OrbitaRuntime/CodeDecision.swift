import Foundation
import OrbitaCore

/// O que o runtime decide sozinho, sem chamar o modelo (fase 6, economia de tokens, itens 8 a 10).
/// Sempre "ignorada", com zero tokens, e sempre com o motivo no log: a correção funciona igual.
/// Vale do mesmo jeito no agente, na prévia e no teste no histórico.
struct CodeDecision: Sendable, Hashable {
    let summary: String
    /// A regra que decidiu, quando foi a condição da trajetória.
    var rulesApplied: [Rule.ID] = []

    static let step = "Decidida pelo Órbita, sem chamar o modelo."
    static let noNews = "Nada novo desde o último resumo."

    /// A decisão em código para este evento, ou `nil` se ele precisa do modelo.
    static func make(for event: OrbitEvent, context: PromptContext) -> CodeDecision? {
        // A condição pronta vem primeiro: ela é do usuário e decide se o evento sequer interessa.
        if let condition = context.condition, condition.rule.isEnabled,
           let preset = ConditionPreset(text: condition.rule.text), preset.holds(for: event.payload) == false {
            return CodeDecision(
                summary: "A condição da trajetória não vale: \(preset.unmet).", rulesApplied: [condition.rule.id]
            )
        }
        switch event.payload {
        case .message(let message) where !message.hasReadableContent:
            return CodeDecision(summary: "\(message.emptyContentLabel): sem texto para analisar.")
        case .tick:
            // Agendado que lê mensagens e não recebeu nenhuma no período: não há o que resumir.
            if let period = context.period, period.incoming == 0 { return CodeDecision(summary: noNews) }
            return nil
        default:
            return nil
        }
    }

    /// O contexto que segue para o modelo. A condição pronta que o código já conferiu (e vale)
    /// sai do prompt: perguntar de novo gastaria tokens e abriria espaço para o modelo discordar.
    static func settled(_ context: PromptContext, for event: OrbitEvent) -> PromptContext {
        guard let condition = context.condition, let preset = ConditionPreset(text: condition.rule.text),
              preset.holds(for: event.payload) == true else { return context }
        var context = context
        context.condition = nil
        return context
    }

    func decision(for event: OrbitEvent, manifest: AgentManifest, at date: Date) -> Decision {
        Decision(
            agent: manifest.id, input: event.id, correlationID: event.correlationID,
            verdict: .ignored, confidence: .high, summary: summary,
            steps: [ReasoningStep(kind: .info, text: Self.step)], rulesApplied: rulesApplied,
            usage: Usage(model: manifest.model, inputTokens: 0, outputTokens: 0, latencyMs: 0),
            outputs: [], createdAt: date
        )
    }
}
