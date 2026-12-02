import Foundation
import OrbitaCore

/// O runtime só conhece este protocolo: trocar de modelo é mudar um campo do manifesto.
public protocol LLMProvider: Sendable {
    var id: ProviderID { get }

    /// Uma chamada com saída estruturada: a resposta é validada ao decodificar para `Output`.
    func complete<Output: Decodable & Sendable>(
        _ request: CompletionRequest,
        returning: Output.Type
    ) async throws -> Completion<Output>

    /// Texto livre em pedaços, para conversas.
    func stream(_ request: CompletionRequest) -> AsyncThrowingStream<String, any Error>
}

public struct CompletionRequest: Sendable, Hashable {
    /// Id do modelo no provedor (`ModelRef.model`).
    public var model: String
    public var system: String
    public var user: String
    /// JSON Schema da saída. Obrigatório em `complete`, ignorado em `stream`.
    public var schema: String?
    public var maxTokens: Int

    public init(model: String, system: String, user: String, schema: String? = nil, maxTokens: Int = 16_000) {
        self.model = model
        self.system = system
        self.user = user
        self.schema = schema
        self.maxTokens = maxTokens
    }
}

public struct Completion<Output: Sendable>: Sendable {
    public let output: Output
    /// Modelo que de fato respondeu, segundo o provedor.
    public let model: String
    public let inputTokens: Int
    public let outputTokens: Int
    public let latencyMs: Int

    public init(output: Output, model: String, inputTokens: Int, outputTokens: Int, latencyMs: Int) {
        self.output = output
        self.model = model
        self.inputTokens = inputTokens
        self.outputTokens = outputTokens
        self.latencyMs = latencyMs
    }
}

public enum ProviderError: Error, Sendable, Equatable {
    /// Não há chave no Keychain para o provedor.
    case missingKey(ProviderID)
    /// Não há adaptador para o provedor nesta versão.
    case unavailable(ProviderID)
    case http(status: Int, type: String?, message: String)
    case network(String)
    /// O modelo recusou o pedido (classificadores de segurança).
    case refused(category: String?)
    /// A resposta foi cortada por `max_tokens`.
    case truncated
    /// A resposta não segue o schema pedido. Nunca é "consertada".
    case invalidOutput(String)

    /// Erros que valem nova tentativa: rede, 408, 409, 429 e 5xx.
    public var isTransient: Bool {
        switch self {
        case .network: true
        case .http(let status, _, _): status == 408 || status == 409 || status == 429 || status >= 500
        case .missingKey, .unavailable, .refused, .truncated, .invalidOutput: false
        }
    }
}

extension ProviderError: LocalizedError {
    public var errorDescription: String? {
        switch self {
        case .missingKey(let provider):
            "Falta a chave de API de \(provider.displayName). Cole a chave em Modelos."
        case .unavailable(let provider):
            "O provedor \(provider.displayName) ainda não está disponível nesta versão."
        case .http(let status, _, let message):
            "O provedor respondeu \(status): \(message)"
        case .network(let message):
            "Falha de rede: \(message)"
        case .refused(let category):
            category.map { "O modelo recusou o pedido (\($0))." } ?? "O modelo recusou o pedido."
        case .truncated:
            "A resposta do modelo foi cortada pelo limite de tokens."
        case .invalidOutput(let detail):
            "A saída do modelo não segue o formato pedido: \(detail)"
        }
    }
}

extension ProviderID {
    public var displayName: String {
        switch self {
        case .anthropic: "Anthropic"
        case .openai: "OpenAI"
        case .local: "Local"
        case .agentSDK: "Agent SDK"
        }
    }
}

/// Quantas vezes e com que espera repetir uma chamada que falhou por erro transitório.
public struct RetryPolicy: Sendable, Hashable {
    public var maxRetries: Int
    public var baseDelay: Duration
    public var maxDelay: Duration

    public init(maxRetries: Int = 2, baseDelay: Duration = .milliseconds(500), maxDelay: Duration = .seconds(30)) {
        self.maxRetries = maxRetries
        self.baseDelay = baseDelay
        self.maxDelay = maxDelay
    }

    /// Backoff exponencial: 0,5 s, 1 s, 2 s… limitado a `maxDelay`. `retryAfter` do servidor vence.
    func delay(forAttempt attempt: Int, retryAfter: Duration?) -> Duration {
        if let retryAfter { return min(retryAfter, maxDelay) }
        return min(baseDelay * (1 << min(attempt, 16)), maxDelay)
    }
}
