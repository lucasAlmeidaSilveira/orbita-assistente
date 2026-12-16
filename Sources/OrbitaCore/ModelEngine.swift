import Foundation

// O motor das chamadas ao modelo: o Claude, pelo plano do Claude Code, ou o modelo aberto que o
// usuário roda num notebook do Kaggle. A escolha é do Mac inteiro e vale para todas as órbitas.

/// Quem responde aos turnos que vão começar.
public enum ModelEngine: Codable, Sendable, Hashable {
    case claude
    /// O modelo do notebook, pelo nome dele no Ollama (`qwen2.5-coder:14b`).
    case kaggle(model: String)

    public var isKaggle: Bool {
        if case .kaggle = self { true } else { false }
    }

    /// O modelo que responde no lugar do da ficha: no Kaggle há um só, e o esforço não vale.
    public func model(for wanted: ModelRef) -> ModelRef {
        switch self {
        case .claude: wanted
        case .kaggle(let model): ModelRef(provider: .local, model: KaggleStatus.modelID(model))
        }
    }
}

/// O que o Helper sabe do notebook do Kaggle: o endereço do túnel, o modelo e se ele responde. O token
/// nunca aparece aqui: fica no Keychain, e daqui sai só se há um.
public struct KaggleStatus: Codable, Sendable, Hashable {
    public enum Health: String, Codable, Sendable, CaseIterable {
        /// Ainda não foi testado com esta configuração.
        case unchecked
        case online
        /// Não respondeu, recusou o token ou não tem o modelo: os turnos saem pelo Claude.
        case offline
    }

    /// O usuário escolheu o Kaggle. Fora do ar, a escolha fica, e os turnos saem pelo Claude até ele voltar.
    public var isSelected: Bool
    /// O endereço do túnel, sem barra no fim nem `/v1`; vazio enquanto não há um.
    public var address: String
    /// O nome do modelo no Ollama do notebook.
    public var model: String
    public var hasToken: Bool
    public var health: Health
    /// Por que ele não serve agora, em uma frase curta, sem ponto final.
    public var problem: String?
    /// Os modelos que o notebook tem, da última vez que respondeu.
    public var models: [String]
    public var checkedAt: Date?

    public init(
        isSelected: Bool = false, address: String = "", model: String = KaggleStatus.defaultModel, hasToken: Bool = false,
        health: Health = .unchecked, problem: String? = nil, models: [String] = [], checkedAt: Date? = nil
    ) {
        self.isSelected = isSelected
        self.address = address
        self.model = model
        self.hasToken = hasToken
        self.health = health
        self.problem = problem
        self.models = models
        self.checkedAt = checkedAt
    }

    public static let defaultModel = "qwen2.5-coder:14b"
    public static let maxAddress = 300
    public static let maxModel = 100
    public static let maxToken = 500

    /// Há endereço e token: dá para escolher o Kaggle.
    public var isConfigured: Bool { !address.isEmpty && hasToken }
    /// Os turnos que vão começar saem pelo Kaggle.
    public var isInUse: Bool { isSelected && isConfigured && health != .offline }
    /// O usuário escolheu o Kaggle, e os turnos estão saindo pelo Claude.
    public var isFallingBack: Bool { isSelected && !isInUse }

    /// O estado em texto: "Responde", "Fora do ar", "Ainda não testado", "Falta configurar".
    public var text: String {
        guard isConfigured else { return "Falta configurar" }
        return switch health {
        case .unchecked: "Ainda não testado"
        case .online: "Responde"
        case .offline: "Fora do ar"
        }
    }

    // MARK: O modelo no consumo e nos turnos

    private static let modelPrefix = "kaggle:"

    /// O modelo como o Órbita o registra: `kaggle:qwen2.5-coder:14b`. É por ele que o provedor sabe por
    /// onde a chamada sai.
    public static func modelID(_ name: String) -> String { modelPrefix + name }

    /// O nome no Ollama, se o id é de um modelo do Kaggle.
    public static func modelName(of id: String) -> String? {
        id.hasPrefix(modelPrefix) ? String(id.dropFirst(modelPrefix.count)) : nil
    }

    // MARK: O que o usuário digita

    /// O endereço como o Órbita guarda: `https://nome.trycloudflare.com`, sem barra no fim nem `/v1`.
    /// `nil` se não serve: só `https`, porque o token vai em cada pedido. `http` só neste Mac.
    public static func normalizedAddress(_ text: String) -> String? {
        var text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, text.count <= maxAddress else { return nil }
        if !text.contains("://") { text = "https://" + text }
        guard var parts = URLComponents(string: text), let host = parts.host?.lowercased(), !host.isEmpty,
              parts.user == nil, parts.password == nil, parts.query == nil, parts.fragment == nil else { return nil }
        let isLocal = ["localhost", "127.0.0.1", "[::1]", "::1"].contains(host)
        guard let scheme = parts.scheme?.lowercased(), scheme == "https" || (scheme == "http" && isLocal) else { return nil }
        var path = parts.path
        while path.hasSuffix("/") { path.removeLast() }
        if path.hasSuffix("/v1") { path.removeLast(3) }
        while path.hasSuffix("/") { path.removeLast() }
        parts.scheme = scheme
        parts.host = host
        parts.path = path
        return parts.string
    }

    /// O nome de um modelo do Ollama: letras sem acento, dígitos e `_.-:/`.
    public static func isValidModel(_ name: String) -> Bool {
        !name.isEmpty && name.count <= maxModel && name.unicodeScalars.allSatisfy { scalar in
            scalar.isASCII && (CharacterSet.alphanumerics.contains(scalar) || "_.-:/".unicodeScalars.contains(scalar))
        }
    }

    /// O token vai num cabeçalho: sem espaço nem quebra de linha.
    public static func isValidToken(_ token: String) -> Bool {
        !token.isEmpty && token.count <= maxToken && token.unicodeScalars.allSatisfy { $0.isASCII && $0.value > 0x20 && $0.value < 0x7F }
    }
}

/// O que o usuário preenche para ligar o notebook. O token vai do app ao Helper por XPC e de lá ao
/// Keychain; `nil` mantém o que está guardado.
public struct KaggleDraft: Codable, Sendable, Hashable {
    public var address: String
    public var model: String
    public var token: String?

    public init(address: String, model: String, token: String? = nil) {
        self.address = address
        self.model = model
        self.token = token
    }

    public enum Problem: Error, Sendable, Hashable, LocalizedError {
        case address, model, token, missingToken

        public var errorDescription: String? {
            switch self {
            case .address: "O endereço precisa ser o do túnel, com https: https://nome.trycloudflare.com."
            case .model: "O nome do modelo tem só letras sem acento, números, “_”, “.”, “-”, “:” e “/”."
            case .token: "O token não pode ter espaço, acento nem quebra de linha."
            case .missingToken: "Falta o token: é o valor da secret OLLAMA_TOKEN do notebook."
            }
        }
    }

    /// O que está errado, ou `nil`. `hasToken`: já há um token guardado.
    public func problem(hasToken: Bool) -> Problem? {
        if KaggleStatus.normalizedAddress(address) == nil { return .address }
        if !KaggleStatus.isValidModel(model.trimmingCharacters(in: .whitespacesAndNewlines)) { return .model }
        let token = token?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if token.isEmpty { return hasToken ? nil : .missingToken }
        return KaggleStatus.isValidToken(token) ? nil : .token
    }
}

/// Prazos e medidas do Kaggle.
public enum KaggleTimeouts {
    /// O teste de saúde (`GET /api/tags`).
    public static let check: TimeInterval = 5
    /// Por quanto tempo um teste vale antes de o próximo turno testar de novo.
    public static let checkAge: TimeInterval = 30
    /// Quanto uma resposta pode ficar sem mandar nada: o túnel da Cloudflare corta por volta de 100 s.
    public static let silence: TimeInterval = 130
    /// Quantas vezes o prazo de uma chamada pelo Claude: o modelo do notebook é mais lento.
    public static let factor: Double = 3
}
