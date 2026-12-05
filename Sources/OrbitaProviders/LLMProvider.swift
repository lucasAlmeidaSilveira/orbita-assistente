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

    /// Uma parada em curso: até a hora dela, toda chamada daria o mesmo erro, sem chamar nada (o
    /// plano do Claude Code esgotado, fase 8). Quem chama confere antes, para não montar pedido à
    /// toa. `nil`: pode chamar.
    var pause: ProviderPause? { get }

    /// O Helper está parando: o provedor encerra o que tem em andamento (os processos do Claude Code,
    /// fase 8) e não começa mais nada.
    func shutdown() async

    /// Uma execução de planeta com ferramentas. Só o Claude Code tem; os outros respondem `unavailable`.
    func runTools<Output: Decodable & Sendable>(
        _ request: ToolRunRequest,
        returning: Output.Type
    ) async throws -> ToolRun<Output>
}

extension LLMProvider {
    /// Provedor sem busca na web: quem chama segue sem ela.
    public func searchWeb(_ request: WebSearchRequest) async throws -> WebSearchResult {
        throw ProviderError.unavailable(id)
    }

    /// Provedor que nunca para sozinho.
    public var pause: ProviderPause? { nil }

    /// Provedor sem nada em andamento fora da própria chamada.
    public func shutdown() async {}

    /// Provedor sem ferramentas.
    public func runTools<Output: Decodable & Sendable>(
        _ request: ToolRunRequest, returning: Output.Type
    ) async throws -> ToolRun<Output> {
        throw ProviderError.unavailable(id)
    }
}

/// Até `until`, toda chamada ao provedor dá `error` sem chamar nada.
public struct ProviderPause: Sendable, Equatable {
    public let error: ProviderError
    public let until: Date

    public init(error: ProviderError, until: Date) {
        self.error = error
        self.until = until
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
    /// Prazo da chamada, em segundos, para o provedor que roda um processo por chamada (o Claude
    /// Code, fase 8). `nil` = o prazo do provedor. O `AnthropicProvider` ignora: tem os 300 s dele.
    public var timeout: TimeInterval?

    public init(
        model: String, system: String, systemSuffix: String? = nil, user: String, schema: String? = nil,
        maxTokens: Int = 16_000, effort: Effort? = nil, cachesSystem: Bool = false, timeout: TimeInterval? = nil
    ) {
        self.model = model
        self.system = system
        self.systemSuffix = systemSuffix
        self.user = user
        self.schema = schema
        self.maxTokens = maxTokens
        self.effort = effort
        self.cachesSystem = cachesSystem
        self.timeout = timeout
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

    /// O tamanho do prompt inteiro: o que o consumo conta como entrada.
    public var promptTokens: Int { inputTokens + cacheReadTokens + cacheWriteTokens }
}

/// Onde o provedor anota o que custou uma resposta que chegou mas terminou em erro (cortada,
/// recusada, fora do schema). O erro não carrega o consumo, e o medidor precisa dele: uma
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
    // Acesso pelo Claude Code (fase 8)
    /// O `claude` não foi achado, ou o caminho gravado sumiu.
    case claudeCodeMissing
    /// O Claude Code está instalado e sem login.
    case claudeCodeSignedOut
    /// O login do Claude Code venceu ou foi revogado.
    case claudeCodeLoginExpired
    /// O Claude Code entra por outra credencial, não pelo plano, e isso ainda não foi aceito em Modelos.
    case claudeCodeOtherCredential
    /// O limite do plano acabou. `resetsAt`: quando volta, se o Claude Code disse.
    case planExhausted(resetsAt: Date?)
    /// O modelo (id no provedor) não está no plano.
    case modelNotInPlan(String)
    /// A versão instalada do Claude Code é velha demais para a API.
    case claudeCodeOutdated
    /// O `claude` passou do prazo e foi encerrado.
    case claudeCodeTimeout(seconds: Int)
    /// O Claude Code terminou com um erro sem código HTTP e de um tipo que o Órbita não conhece.
    case claudeCodeFailed(String)

    /// Erros que valem nova tentativa: rede, 408, 409, 429 e 5xx. Nenhum erro de acesso do Claude
    /// Code é transitório: sem login, plano esgotado ou modelo fora do plano não melhoram sozinhos.
    public var isTransient: Bool {
        switch self {
        case .network: true
        case .http(let status, _, _): status == 408 || status == 409 || status == 429 || status >= 500
        case .missingKey, .unavailable, .refused, .truncated, .invalidOutput,
             .claudeCodeMissing, .claudeCodeSignedOut, .claudeCodeLoginExpired, .claudeCodeOtherCredential,
             .planExhausted, .modelNotInPlan, .claudeCodeOutdated, .claudeCodeTimeout, .claudeCodeFailed:
            false
        }
    }

    /// O motivo de uma saída que não decodifica, em poucas palavras ("falta o campo “ok”"). O mesmo
    /// para todo provedor: a saída fora do schema vira `invalidOutput`, nunca é consertada.
    static func decodingDetail(_ error: any Error) -> String {
        switch error {
        case DecodingError.keyNotFound(let key, _):
            return "falta o campo “\(key.stringValue)”"
        case DecodingError.typeMismatch(_, let context), DecodingError.valueNotFound(_, let context),
             DecodingError.dataCorrupted(let context):
            let path = context.codingPath.map(\.stringValue).joined(separator: ".")
            return path.isEmpty ? context.debugDescription : "\(path): \(context.debugDescription)"
        default:
            return error.localizedDescription
        }
    }

    /// "Limite do plano do Claude Code até 15:00", "… até amanhã às 09:00", "… até sexta às 09:00",
    /// "… até 11/12 às 09:00"; sem a hora de volta, "… atingido".
    public static func planExhaustedText(resetsAt: Date?, now: Date = Date(), calendar: Calendar = .current) -> String {
        let prefix = "Limite do plano do Claude Code"
        guard let resetsAt else { return "\(prefix) atingido" }
        return "\(prefix) até \(returnText(resetsAt, now: now, calendar: calendar))"
    }

    /// A hora de volta como na conversa: "15:00" hoje, "amanhã às 09:00", "terça às 09:00", "11/12 às 09:00".
    public static func returnText(_ moment: Date, now: Date = Date(), calendar: Calendar = .current) -> String {
        let time = DayLabel.time(moment, calendar: calendar)
        guard !calendar.isDate(moment, inSameDayAs: now) else { return time }
        return "\(DayLabel.text(for: moment, relativeTo: now, calendar: calendar)) às \(time)"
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
        case .claudeCodeMissing:
            "O Claude Code não está instalado neste Mac. Instale e toque em Verificar de novo, em Modelos."
        case .claudeCodeSignedOut:
            "O Claude Code está sem login. Entre em Modelos › Entrar no Claude Code."
        case .claudeCodeLoginExpired:
            "O login do Claude Code venceu. Entre de novo em Modelos."
        case .claudeCodeOtherCredential:
            "O Claude Code está entrando por outra credencial, não pelo plano. Confirme em Modelos para usar assim mesmo."
        case .planExhausted(let resetsAt):
            Self.planExhaustedText(resetsAt: resetsAt)
        case .modelNotInPlan(let model):
            "O \(ModelCatalog.label(of: model) ?? model) não está no seu plano do Claude Code. Troque o modelo em Modelos."
        case .claudeCodeOutdated:
            "Atualize o Claude Code (claude update) e tente de novo."
        case .claudeCodeTimeout(let seconds):
            "O Claude Code não respondeu em \(seconds) s."
        case .claudeCodeFailed(let detail):
            "O Claude Code falhou: \(detail)"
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
