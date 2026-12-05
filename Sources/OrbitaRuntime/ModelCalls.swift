import Foundation
import OrbitaCore
import OrbitaProviders

/// Quanto cada tipo de chamada ao modelo pode gastar: o esforço de raciocínio e o teto da resposta.
/// Fica num lugar só para o custo de uma chamada não depender de quem a escreveu
/// (`docs/phases/fase-6-plano.md`, "Economia de tokens").
enum ModelCalls {
    /// O cache de prompt do provedor dura 5 minutos e é renovado a cada leitura.
    static let cacheWindow: TimeInterval = 5 * 60

    /// Tetos de resposta. São freio para resposta descontrolada, não ajuste: o que encurta a
    /// resposta é o esforço e o que o prompt pede.
    static let decisionMaxTokens = 4_000
    static let codePromptMaxTokens = 8_000
    static let ruleMaxTokens = 1_000
    static let namePickMaxTokens = 2_000

    static let ruleEffort = Effort.low
    static let nameEffort = Effort.low
    static let lumeEffort = Effort.medium

    /// Decidir sobre um evento é classificar: esforço baixo. Escrever um prompt de código pede mais.
    /// O que o usuário escolheu em Modelos vence o padrão.
    static func effort(for manifest: AgentManifest) -> Effort {
        manifest.effectiveEffort
    }

    static func maxTokens(for manifest: AgentManifest) -> Int {
        manifest.outputs.contains(.codePrompt) ? codePromptMaxTokens : decisionMaxTokens
    }

    /// No chat a resposta tem também o texto para você e a proposta de mudança.
    static func chatMaxTokens(for manifest: AgentManifest) -> Int {
        maxTokens(for: manifest) + 2_000
    }

    /// O pedido de decisão de um agente, igual no runtime, na prévia e no teste no histórico.
    static func decision(
        _ manifest: AgentManifest, prompt: PromptAssembler.Prompt, cachesSystem: Bool
    ) -> CompletionRequest {
        CompletionRequest(
            model: manifest.model.model, system: prompt.system, systemSuffix: prompt.systemSuffix, user: prompt.user,
            schema: AgentOutput.jsonSchema, maxTokens: maxTokens(for: manifest), effort: effort(for: manifest),
            cachesSystem: cachesSystem
        )
    }
}
