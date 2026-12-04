import Foundation
import OrbitaCore

/// Como a tela Modelos diz o acesso da Anthropic (fase 8): o selo do cartão, o painel do Claude
/// Code, o aviso do menu de modelo e a nota dos preços. O texto mora aqui para os testes lerem o
/// mesmo que a tela mostra.
public enum AccessTone: Sendable, Equatable {
    /// Pronto para chamar: a cor da órbita Máquina.
    case ready
    /// Falta algo que você resolve: âmbar.
    case attention
    /// Sem adaptador ou ainda lendo: apagado.
    case muted
}

extension ProviderStatus {
    /// O selo do canto do cartão, que segue o acesso escolhido: "● Chave no Keychain",
    /// "● Claude Code conectado", "◐ Sem login".
    public var badge: (text: String, tone: AccessTone) {
        guard isAvailable else { return ("○ Indisponível", .muted) }
        guard access == .claudeCode else {
            return hasKey ? ("● Chave no Keychain", .ready) : ("◐ Sem chave", .attention)
        }
        guard let claudeCode else { return ("◐ Verificando o Claude Code", .muted) }
        switch claudeCode.state {
        case .connected: return ("● Claude Code conectado", .ready)
        case .otherCredential where claudeCode.isOtherCredentialAccepted: return ("● Outra credencial aceita", .ready)
        case .otherCredential: return ("◐ Outra credencial", .attention)
        case .signedOut: return ("◐ Sem login", .attention)
        case .loginExpired: return ("◐ Login vencido", .attention)
        case .notInstalled: return ("◐ Claude Code não instalado", .attention)
        }
    }

    /// O aviso no menu de modelo de um agente deste provedor quando o acesso escolhido não está
    /// pronto: "Falta a chave da Anthropic" ou "O Claude Code não está pronto".
    public var accessWarning: String? {
        if access == .claudeCode { return isReady ? nil : AccessTexts.claudeCodeNotReady }
        return hasKey ? nil : provider.missingKeyText
    }
}

extension ClaudeCodeStatus {
    /// "Versão 2.1.336 · login até 21/12": o que o `claude` disse da versão e da validade do login.
    /// `nil` sem versão (não instalado).
    public func versionLine(now: Date = Date(), calendar: Calendar = .current) -> String? {
        guard let version, state != .notInstalled else { return nil }
        var parts = ["Versão \(version)"]
        if let loginExpiresAt, isLoggedIn {
            parts.append("login até \(DayLabel.text(for: loginExpiresAt, relativeTo: now, calendar: calendar))")
        }
        return parts.joined(separator: " · ")
    }

    /// O que o estado quer dizer e o que fazer, em uma ou duas frases.
    public var detail: String {
        switch state {
        case .notInstalled:
            "Não achei o claude neste Mac. Instale o Claude Code e toque em Verificar de novo."
        case .signedOut:
            "O Claude Code está instalado, mas sem login. Entre com a conta do seu plano (Pro ou Max): o login acontece no Terminal, no próprio Claude Code."
        case .loginExpired:
            "O login do Claude Code venceu ou foi recusado. Entre de novo para as chamadas voltarem."
        case .otherCredential where isOtherCredentialAccepted:
            "\(Self.charged(authMethod, confirmed: true)) Para usar o plano, entre com a conta dele."
        case .otherCredential:
            "\(Self.charged(authMethod, confirmed: false)) Entre com a conta do plano, ou use assim mesmo."
        case .connected:
            "As chamadas dos agentes e do Lume saem pelo Claude Code deste Mac, com o login dele. O Órbita não lê nem guarda a credencial."
        }
    }

    /// "Entrar no Claude Code" faz sentido: instalado e ainda não no plano.
    public var offersLogin: Bool {
        state == .signedOut || state == .loginExpired || state == .otherCredential
    }

    /// "Usar assim mesmo": outro método de login, ainda não aceito.
    public var asksConfirmation: Bool {
        state == .otherCredential && !isOtherCredentialAccepted
    }

    /// "Entrando com chave de API: as chamadas seriam cobradas nela, não no plano."
    static func charged(_ method: String?, confirmed: Bool) -> String {
        // O pronome segue a credencial: a chave e a credencial são "nela", o token e o provedor, "nele".
        let pronoun = method == "oauth_token" || method == "third_party" ? "nele" : "nela"
        let verb = confirmed ? "são" : "seriam"
        let confirmation = confirmed ? ", como você confirmou" : ""
        return "\(methodText(method))\(confirmation): as chamadas \(verb) cobradas \(pronoun), não no plano."
    }
}

/// Os textos fixos do acesso da Anthropic em Modelos.
public enum AccessTexts {
    public static let apiKey = "Chave de API"
    public static let claudeCode = "Claude Code"
    public static let claudeCodeNotReady = "O Claude Code não está pronto"
    /// O aviso de sempre no painel do Claude Code: a cota é a mesma do seu uso.
    public static let sharedLimit = "As chamadas dos agentes e do Lume contam no mesmo limite do seu uso do Claude Code (sessão de 5 h e semanal). O orçamento de cada agente continua valendo."
    /// A nota dos preços com o Claude Code escolhido (decisão 13).
    public static let claudeCodePricing = "Pelo Claude Code, as chamadas não custam por token: contam no limite do plano (sessão de 5 h e semanal). O custo mostrado é o que elas custariam pela chave."
    /// A nota dos preços com a chave.
    public static let apiKeyPricing = "O custo mostrado é uma estimativa por esses preços; o que vale é a fatura do provedor."
    /// Depois de "Entrar no Claude Code".
    public static let loginOpened = "O Terminal abriu com o login do Claude Code. Quando terminar, toque em Verificar de novo."

    /// A nota embaixo de "Modelo de cada agente": os preços de tabela e o que o custo quer dizer
    /// pelo acesso escolhido (decisão 13).
    public static func priceNote(access: AnthropicAccess) -> String {
        let prices = ModelCatalog.entries
            .map { "\($0.label) \(UsagePresentation.price($0.price, unit: false))" }
            .joined(separator: " · ")
        return "Preço por milhão de tokens, entrada / saída: \(prices). "
            + (access == .claudeCode ? claudeCodePricing : apiKeyPricing)
    }
}
