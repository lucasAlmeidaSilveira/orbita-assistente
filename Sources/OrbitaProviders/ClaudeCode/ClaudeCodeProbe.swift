import Foundation
import OrbitaCore

/// A leitura do estado do Claude Code: `claude --version` e
/// `claude auth status --json`, com o mesmo ambiente e a mesma pasta das chamadas de modelo (sem o
/// teto de saída, que só elas têm). Nenhuma das duas chama modelo.
enum ClaudeCodeProbe {
    static func versionInvocation(executable: URL, workingDirectory: URL, user: ClaudeCodeUser) -> ClaudeCodeInvocation {
        invocation(["--version"], executable: executable, workingDirectory: workingDirectory, user: user)
    }

    /// `reserveProfile`: lê o login que o `claude` acha com o perfil do `ant` da reserva.
    static func authStatusInvocation(
        executable: URL, workingDirectory: URL, user: ClaudeCodeUser, reserveProfile: String? = nil
    ) -> ClaudeCodeInvocation {
        invocation(
            ["auth", "status", "--json"], executable: executable, workingDirectory: workingDirectory, user: user,
            reserveProfile: reserveProfile
        )
    }

    private static func invocation(
        _ arguments: [String], executable: URL, workingDirectory: URL, user: ClaudeCodeUser, reserveProfile: String? = nil
    ) -> ClaudeCodeInvocation {
        ClaudeCodeInvocation(
            executable: executable,
            arguments: arguments,
            environment: ClaudeCodeInvocation.environment(maxOutputTokens: nil, user: user, reserveProfile: reserveProfile),
            workingDirectory: workingDirectory,
            input: Data()
        )
    }

    /// "2.1.336 (Claude Code)" vira "2.1.336". `nil` se a saída não começa por uma versão.
    static func version(from stdout: Data) -> String? {
        let text = String(decoding: stdout, as: UTF8.self)
        guard let first = text.split(whereSeparator: \.isWhitespace).first.map(String.init),
              first.range(of: #"^[0-9]+(\.[0-9]+)+$"#, options: .regularExpression) != nil
        else { return nil }
        return first
    }

    /// Os campos do `auth status --json` que o Órbita lê. O e-mail, a organização e os caminhos vêm
    /// junto e nem são decodificados.
    struct AuthStatus: Decodable, Equatable {
        var loggedIn: Bool
        var authMethod: String?
        var subscriptionType: String?
        /// Quando o login termina: a validade da renovação, que o uso não adia. O Claude Code a
        /// escreve em ISO 8601 com milissegundos ("2026-12-21T18:18:32.825Z"), e `null` fora do plano.
        var loginExpiresAt: Date?

        private enum CodingKeys: String, CodingKey {
            case loggedIn, authMethod, subscriptionType, loginExpiresAt
        }

        init(loggedIn: Bool, authMethod: String?, subscriptionType: String?, loginExpiresAt: Date?) {
            self.loggedIn = loggedIn
            self.authMethod = authMethod
            self.subscriptionType = subscriptionType
            self.loginExpiresAt = loginExpiresAt
        }

        init(from decoder: any Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            loggedIn = try container.decode(Bool.self, forKey: .loggedIn)
            authMethod = try? container.decodeIfPresent(String.self, forKey: .authMethod)
            subscriptionType = try? container.decodeIfPresent(String.self, forKey: .subscriptionType)
            // Uma data num formato que esta versão não conhece fica sem data, em vez de perder o resto.
            loginExpiresAt = (try? container.decodeIfPresent(String.self, forKey: .loginExpiresAt))
                .flatMap(ClaudeCodeProbe.date(from:))
        }
    }

    /// O `auth status` lido com o perfil da reserva diz se o `claude` achou o login dele. Com um perfil
    /// que não existe ou não tem login, o `claude` cai no login do plano (`claude.ai`) sem avisar
    /// (medido na 2.1.341): só outro método é o perfil. `nil` se a saída não dá para ler.
    static func reserveLoggedIn(from stdout: Data) -> Bool? {
        guard let auth = authStatus(from: stdout) else { return nil }
        guard auth.loggedIn, let method = auth.authMethod, !method.isEmpty, method != "none" else { return false }
        return method != ClaudeCodeStatus.planAuthMethod
    }

    static func authStatus(from stdout: Data) -> AuthStatus? {
        try? JSONDecoder().decode(AuthStatus.self, from: stdout)
    }

    static func date(from text: String) -> Date? {
        let withFraction = ISO8601DateFormatter()
        withFraction.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let date = withFraction.date(from: text) { return date }
        return ISO8601DateFormatter().date(from: text)
    }

    /// O login que uma chamada viu ser recusado: enquanto o `auth status` mostrar o mesmo, ele
    /// continua vencido, mesmo com a data no futuro.
    struct LoginMark: Equatable {
        var method: String
        var expiresAt: Date?
    }

    /// O estado a partir das duas respostas. Sem versão, o `claude` não está instalado (ou não roda).
    /// Um `auth status` que não responde ou não se lê conta como sem login: sem ele, não há como
    /// saber se as chamadas iriam pelo plano.
    static func status(
        version: String?, auth: AuthStatus?, acceptedMethod: String?, refusedLogin: LoginMark?, now: Date
    ) -> ClaudeCodeStatus {
        guard let version else { return ClaudeCodeStatus(state: .notInstalled) }
        guard let auth, auth.loggedIn, let method = auth.authMethod, !method.isEmpty, method != "none" else {
            return ClaudeCodeStatus(state: .signedOut, version: version)
        }
        let mark = LoginMark(method: method, expiresAt: auth.loginExpiresAt)
        let ended = auth.loginExpiresAt.map { $0 <= now } ?? false
        let state: ClaudeCodeStatus.State = if ended || mark == refusedLogin {
            .loginExpired
        } else if method == ClaudeCodeStatus.planAuthMethod {
            .connected
        } else {
            .otherCredential
        }
        return ClaudeCodeStatus(
            state: state, version: version, authMethod: method, plan: auth.subscriptionType,
            loginExpiresAt: auth.loginExpiresAt, isOtherCredentialAccepted: state == .otherCredential && method == acceptedMethod
        )
    }
}
