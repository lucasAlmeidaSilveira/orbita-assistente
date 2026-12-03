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

    /// Busca na web feita pelo provedor, restrita a domínios. Devolve o que a busca achou;
    /// quem chama decide o que fazer com isso (`searchPlanetNames`, `CONTRACTS.md` seção 8).
    func searchWeb(_ request: WebSearchRequest) async throws -> WebSearchResult
}

extension LLMProvider {
    /// Provedor sem busca na web: quem chama segue sem ela.
    public func searchWeb(_ request: WebSearchRequest) async throws -> WebSearchResult {
        throw ProviderError.unavailable(id)
    }
}

public struct WebSearchRequest: Sendable, Hashable {
    public var model: String
    public var system: String
    public var user: String
    /// Domínios sem esquema ("wikipedia.org"); subdomínios entram junto.
    public var allowedDomains: [String]
    public var maxUses: Int
    public var maxTokens: Int
    public var effort: Effort?

    public init(
        model: String, system: String, user: String, allowedDomains: [String],
        maxUses: Int = 2, maxTokens: Int = 4_000, effort: Effort? = nil
    ) {
        self.model = model
        self.system = system
        self.user = user
        self.allowedDomains = allowedDomains
        self.maxUses = maxUses
        self.maxTokens = maxTokens
        self.effort = effort
    }
}

public struct WebSearchResult: Sendable, Hashable {
    public struct Hit: Sendable, Hashable {
        public let url: URL
        public let title: String
        public init(url: URL, title: String) {
            self.url = url
            self.title = title
        }
    }

    public struct Citation: Sendable, Hashable {
        public let url: URL
        public let title: String
        /// Até 150 caracteres da página.
        public let text: String
        public init(url: URL, title: String, text: String) {
            self.url = url
            self.title = title
            self.text = text
        }
    }

    /// Páginas que a busca devolveu, sem repetir.
    public let hits: [Hit]
    /// Trechos que o modelo citou ao comentar os resultados.
    public let citations: [Citation]
    /// O texto que o modelo escreveu sobre os resultados.
    public let text: String
    /// Código de erro da busca quando nenhuma deu certo ("unavailable", "too_many_requests"…).
    public let failure: String?
    /// Tokens gastos pela busca, somando as retomadas. As páginas que a busca lê contam como entrada.
    public let inputTokens: Int
    public let outputTokens: Int

    public init(
        hits: [Hit], citations: [Citation] = [], text: String = "", failure: String? = nil,
        inputTokens: Int = 0, outputTokens: Int = 0
    ) {
        self.hits = hits
        self.citations = citations
        self.text = text
        self.failure = failure
        self.inputTokens = inputTokens
        self.outputTokens = outputTokens
    }
}

public struct CompletionRequest: Sendable, Hashable {
    /// Id do modelo no provedor (`ModelRef.model`).
    public var model: String
    /// A parte do SYSTEM que se repete de um pedido para o outro. É ela que pode ir para o cache.
    public var system: String
    /// A parte do SYSTEM que muda a cada pedido (a condição da trajetória). Vai depois de `system`.
    public var systemSuffix: String?
    public var user: String
    /// JSON Schema da saída. Obrigatório em `complete`, ignorado em `stream`.
    public var schema: String?
    /// Teto de segurança, não ajuste fino: resposta cortada é chamada perdida.
    public var maxTokens: Int
    /// Quanto o modelo raciocina. `nil` = o padrão do modelo, que costuma ser o mais caro.
    public var effort: Effort?
    /// Pede ao provedor para guardar `system` no cache de prompt. Só vale a pena quando outro
    /// pedido igual vem em seguida: gravar custa mais que mandar, ler custa uma fração.
    public var cachesSystem: Bool

    public init(
        model: String, system: String, systemSuffix: String? = nil, user: String, schema: String? = nil,
        maxTokens: Int = 16_000, effort: Effort? = nil, cachesSystem: Bool = false
    ) {
        self.model = model
        self.system = system
        self.systemSuffix = systemSuffix
        self.user = user
        self.schema = schema
        self.maxTokens = maxTokens
        self.effort = effort
        self.cachesSystem = cachesSystem
    }

    /// O SYSTEM inteiro, como o modelo o lê.
    public var fullSystem: String {
        guard let systemSuffix, !systemSuffix.isEmpty else { return system }
        return system + "\n\n" + systemSuffix
    }
}

public struct Completion<Output: Sendable>: Sendable {
    public let output: Output
    /// Modelo que de fato respondeu, segundo o provedor.
    public let model: String
    /// Tokens de entrada cobrados pelo preço cheio: o que não veio do cache nem foi gravado nele.
    public let inputTokens: Int
    public let outputTokens: Int
    public let latencyMs: Int
    /// Tokens de entrada lidos do cache de prompt (uma fração do preço).
    public let cacheReadTokens: Int
    /// Tokens de entrada gravados no cache de prompt (um pouco acima do preço).
    public let cacheWriteTokens: Int

    public init(
        output: Output, model: String, inputTokens: Int, outputTokens: Int, latencyMs: Int,
        cacheReadTokens: Int = 0, cacheWriteTokens: Int = 0
    ) {
        self.output = output
        self.model = model
        self.inputTokens = inputTokens
        self.outputTokens = outputTokens
        self.latencyMs = latencyMs
        self.cacheReadTokens = cacheReadTokens
        self.cacheWriteTokens = cacheWriteTokens
    }

    /// O tamanho do prompt inteiro: o que o orçamento conta como entrada.
    public var promptTokens: Int { inputTokens + cacheReadTokens + cacheWriteTokens }
}

/// Onde o provedor anota o que custou uma resposta que chegou mas terminou em erro (cortada,
/// recusada, fora do schema). O erro não carrega o consumo, e o orçamento precisa dele: uma
/// resposta cortada é a mais cara de todas. Quem mede liga o coletor em volta da chamada
/// (`BilledUsage.$current.withValue`); a resposta que dá certo traz o consumo nela mesma e não passa por aqui.
public final class BilledUsage: @unchecked Sendable {
    @TaskLocal public static var current: BilledUsage?

    private let lock = NSLock()
    private var total = UsageTotals()

    public init() {}

    public func add(_ totals: UsageTotals) {
        lock.withLock { total = total + totals }
    }

    public var totals: UsageTotals {
        lock.withLock { total }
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
