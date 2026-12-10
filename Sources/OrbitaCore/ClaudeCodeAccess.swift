import Foundation

// O Claude Code, por onde toda chamada ao modelo sai: o que o Helper sabe do `claude` instalado
// no Mac. Nenhum destes tipos leva credencial, e-mail ou organização.

/// O que o Helper sabe do Claude Code instalado. Sai de `claude --version`, de
/// `claude auth status --json` e do erro de acesso da última chamada. Do `auth status` ficam só o
/// método, o plano e a validade do login: e-mail e organização nunca são guardados.
public struct ClaudeCodeStatus: Codable, Sendable, Hashable {
    public enum State: String, Codable, Sendable, CaseIterable {
        /// O executável não foi achado, ou não respondeu ao `--version`.
        case notInstalled
        /// Instalado e sem login.
        case signedOut
        /// O login venceu ou foi revogado: só entrar de novo resolve.
        case loginExpired
        /// Logado por outra credencial (chave de API, token, nuvem): as chamadas seriam cobradas
        /// nela, não no plano.
        case otherCredential
        /// Logado com a conta do Claude.ai: as chamadas contam no plano.
        case connected
    }

    public var state: State
    /// Como `claude --version` diz ("2.1.336"); `nil` sem executável.
    public var version: String?
    /// O `authMethod` do `auth status` ("claude.ai", "api_key", "oauth_token"…); `nil` sem login.
    public var authMethod: String?
    /// O `subscriptionType` do `auth status` ("max", "pro"); `nil` fora do plano.
    public var plan: String?
    /// O `loginExpiresAt` do `auth status`.
    public var loginExpiresAt: Date?
    /// Em `otherCredential`: este método de login já foi aceito em Ajustes ("Usar assim mesmo").
    public var isOtherCredentialAccepted: Bool
    /// O erro de acesso da última chamada pelo Claude Code (plano esgotado, modelo fora do plano),
    /// em uma frase; `nil` depois de uma chamada que deu certo.
    public var lastError: String?
    /// A reserva para quando o plano acaba; `nil` com ela desligada.
    public var reserve: ClaudeCodeReserve?

    public init(
        state: State, version: String? = nil, authMethod: String? = nil, plan: String? = nil,
        loginExpiresAt: Date? = nil, isOtherCredentialAccepted: Bool = false, lastError: String? = nil,
        reserve: ClaudeCodeReserve? = nil
    ) {
        self.state = state
        self.version = version
        self.authMethod = authMethod
        self.plan = plan
        self.loginExpiresAt = loginExpiresAt
        self.isOtherCredentialAccepted = isOtherCredentialAccepted
        self.lastError = lastError
        self.reserve = reserve
    }

    /// O método de login do plano: o único que não pede confirmação.
    public static let planAuthMethod = "claude.ai"

    public var isInstalled: Bool { state != .notInstalled }
    public var isLoggedIn: Bool { state == .connected || state == .otherCredential }
    /// As chamadas podem sair por ele: logado no plano, ou noutro método já aceito.
    public var isReady: Bool {
        state == .connected || (state == .otherCredential && isOtherCredentialAccepted)
    }

    /// O estado em texto, como Ajustes mostra: "Não instalado", "Sem login", "Login vencido",
    /// "Conectado, plano Max", "Entrando com chave de API".
    public var text: String {
        switch state {
        case .notInstalled: "Não instalado"
        case .signedOut: "Sem login"
        case .loginExpired: "Login vencido"
        case .connected: plan.map { "Conectado, plano \(Self.planName($0))" } ?? "Conectado"
        case .otherCredential: Self.methodText(authMethod)
        }
    }

    /// O plano como o `auth status` diz, com a primeira letra maiúscula: "max" vira "Max".
    public static func planName(_ plan: String) -> String {
        plan.prefix(1).uppercased() + plan.dropFirst()
    }

    /// Como aparece o login por um método que não é o do plano.
    public static func methodText(_ method: String?) -> String {
        switch method {
        case "api_key", "api_key_helper": "Entrando com chave de API"
        case "oauth_token": "Entrando com um token de acesso"
        case "third_party": "Entrando por outro provedor de nuvem"
        default: "Entrando por outra credencial"
        }
    }
}

/// A reserva para quando o limite do plano acaba: o login do `ant` (o CLI da plataforma da Anthropic)
/// num perfil. Com o plano esgotado, o `claude` roda com `ANTHROPIC_PROFILE` e cobra no crédito da
/// organização do Console, em vez do plano. O Órbita guarda só o nome do perfil: o login fica com o
/// `ant`, e o Órbita nunca o lê. Nenhum campo leva credencial, e-mail ou organização.
public struct ClaudeCodeReserve: Codable, Sendable, Hashable {
    /// O perfil do `ant`: `default`, se o `ant auth login` não ganhou outro nome.
    public var profile: String
    /// A última leitura (`claude auth status` com o perfil) achou o login do perfil. `false`: o
    /// `claude` não achou e cairia no login do plano. `nil` antes de ler.
    public var isLoggedIn: Bool?
    /// Com o plano esgotado, as chamadas saem pela reserva até esta hora (o fim do bloqueio do plano).
    public var inUseUntil: Date?
    /// A hora de volta do plano, quando o Claude Code disse.
    public var planReturnsAt: Date?
    /// Por que a reserva parou neste bloqueio do plano (o login do perfil venceu, a organização ficou
    /// sem crédito). Sai quando o plano volta, em Verificar de novo e ao mudar a reserva.
    public var refusal: String?

    public init(
        profile: String = ClaudeCodeReserve.defaultProfile, isLoggedIn: Bool? = nil, inUseUntil: Date? = nil,
        planReturnsAt: Date? = nil, refusal: String? = nil
    ) {
        self.profile = profile
        self.isLoggedIn = isLoggedIn
        self.inUseUntil = inUseUntil
        self.planReturnsAt = planReturnsAt
        self.refusal = refusal
    }

    public static let defaultProfile = "default"
    public static let maxProfile = 64

    /// Letras sem acento, dígitos, `_`, `.` e `-`, até 64: o nome que o `claude` aceita em
    /// `ANTHROPIC_PROFILE`.
    public static func isValidProfile(_ name: String) -> Bool {
        !name.isEmpty && name.count <= maxProfile && name.unicodeScalars.allSatisfy { scalar in
            scalar.isASCII && (CharacterSet.alphanumerics.contains(scalar) || "_.-".unicodeScalars.contains(scalar))
        }
    }

    /// As chamadas estão saindo pela reserva em `now`.
    public func isInUse(now: Date = Date()) -> Bool {
        refusal == nil && (inUseUntil.map { $0 > now } ?? false)
    }
}

/// Prazos do acesso pelo Claude Code. A leitura do estado acontece dentro do
/// pedido ao Helper (`refreshClaudeCode`), então o app espera a resposta por mais que a leitura
/// inteira.
public enum ClaudeCodeTimeouts {
    /// Uma chamada de modelo, da subida do processo à resposta.
    public static let call: TimeInterval = 120
    /// Uma resposta do Lume, que pode escrever a ficha inteira de um agente.
    public static let lume: TimeInterval = 180
    /// Depois do SIGTERM, quanto o processo tem para sair antes do SIGKILL.
    public static let terminateGrace: TimeInterval = 3
    /// A pergunta ao shell de login (`command -v claude`), quando o executável não está nas pastas
    /// de sempre.
    public static let shellLookup: TimeInterval = 5
    /// Cada comando da leitura do estado: `claude --version`, `claude auth status --json` e, com a
    /// reserva ligada, o mesmo `auth status` com o perfil do `ant`.
    public static let probe: TimeInterval = 10
    /// A leitura do estado mais lenta que ainda dá resultado.
    public static var read: TimeInterval { shellLookup + 3 * probe }
}
