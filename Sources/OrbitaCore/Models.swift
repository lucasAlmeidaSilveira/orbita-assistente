import Foundation

public struct ModelRef: Codable, Sendable, Hashable {
    public var provider: ProviderID
    /// Id do modelo no provedor, escolhido na ficha do agente.
    public var model: String
    /// Quanto o modelo raciocina antes de responder, escolhido na ficha. `nil`: o `claude` roda sem
    /// `--effort` e vale o padrão dele.
    public var effort: Effort?

    public init(provider: ProviderID, model: String, effort: Effort? = nil) {
        self.provider = provider
        self.model = model
        self.effort = effort
    }

    /// O mesmo modelo, sem olhar o esforço: é o que o catálogo e a ficha comparam.
    public func isSameModel(as other: ModelRef) -> Bool {
        provider == other.provider && model == other.model
    }
}

/// Esforço de raciocínio de uma chamada, os níveis que o `claude --effort` aceita. O que o modelo
/// pensa conta no limite do plano: quanto menor, mais rápida a resposta.
public enum Effort: String, Codable, Sendable, CaseIterable {
    case low, medium, high, xhigh, max
}

public enum ProviderID: String, Codable, Sendable, CaseIterable { case anthropic, openai, local, agentSDK }

/// Os modelos que um agente pode usar e o do próprio Lume.
public enum ModelCatalog {
    public struct Entry: Sendable, Hashable {
        public let model: ModelRef
        public let label: String
        /// Quando usar, em uma frase: vai para o Lume e para o menu de modelo da ficha.
        public let note: String
        /// Preço de tabela, lido em 02/12/2026. Serve à estimativa de custo em Ajustes.
        public let price: ModelPrice
    }

    public static let entries: [Entry] = [
        Entry(model: ModelRef(provider: .anthropic, model: "claude-haiku-5-5"), label: "Haiku 5.5",
              note: "rápido e barato, para quem roda a cada mensagem",
              price: ModelPrice(input: 0.10, output: 0.50, cacheRead: 0.1)),
        Entry(model: ModelRef(provider: .anthropic, model: "claude-sonnet-5-5"), label: "Sonnet 5.5",
              note: "intermediário, para decisões com mais contexto",
              price: ModelPrice(input: 2, output: 10, cacheRead: 0.05)),
        // Preço do Opus lido em 05/12/2026.
        Entry(model: ModelRef(provider: .anthropic, model: "claude-opus-5-5"), label: "Opus 5.5",
              note: "avançado, para tarefas difíceis",
              price: ModelPrice(input: 4, output: 20, cacheRead: 0.05)),
        Entry(model: ModelRef(provider: .anthropic, model: "claude-fable-5-2"), label: "Fable 5.2",
              note: "o mais capaz, para raciocínio pesado e prompts longos",
              price: ModelPrice(input: 8, output: 40, cacheRead: 0.025)),
    ]

    /// O preço de um modelo pelo id no provedor. `nil` para modelo fora do catálogo. O do Kaggle não
    /// cobra por token.
    public static func price(of model: String) -> ModelPrice? {
        if KaggleStatus.modelName(of: model) != nil { return ModelPrice(input: 0, output: 0, cacheRead: 0) }
        return entries.first { $0.model.model == model }?.price
    }

    /// O nome do modelo para o texto ("Fable 5.2", "qwen2.5-coder:14b no Kaggle") pelo id no provedor.
    /// `nil` fora do catálogo.
    public static func label(of model: String) -> String? {
        if let name = KaggleStatus.modelName(of: model) { return "\(name) no Kaggle" }
        return entries.first { $0.model.model == model }?.label
    }

    /// O modelo do Lume: o mais capaz.
    public static let lume = ModelRef(provider: .anthropic, model: "claude-fable-5-2")
}
