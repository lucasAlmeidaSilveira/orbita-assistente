import Foundation
import OrbitaCore

// Como os Ajustes dizem o estado do Claude Code. O texto mora aqui para os testes lerem o mesmo
// que a tela mostra.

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

/// Os textos fixos do Claude Code nos Ajustes.
public enum AccessTexts {
    /// O aviso de sempre no cartão do Claude Code: a cota é a mesma do seu uso.
    public static let sharedLimit = "As chamadas dos agentes e do Lume contam no mesmo limite do seu uso do Claude Code (sessão de 5 h e semanal)."
    /// Depois de "Entrar no Claude Code".
    public static let loginOpened = "O Terminal abriu com o login do Claude Code. Quando terminar, toque em Verificar de novo."
}
