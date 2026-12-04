import Foundation
import Testing
import OrbitaCore
@testable import OrbitaDesign

private let now = Date(timeIntervalSince1970: 1_796_385_600)   // 2026-12-04 12:00 UTC

private func status(
    _ state: ClaudeCodeStatus.State, method: String? = nil, accepted: Bool = false, expires: Date? = nil,
    lastError: String? = nil
) -> ClaudeCodeStatus {
    ClaudeCodeStatus(
        state: state, version: state == .notInstalled ? nil : "2.1.336", authMethod: method,
        plan: state == .connected ? "max" : nil, loginExpiresAt: expires, isOtherCredentialAccepted: accepted,
        lastError: lastError
    )
}

private func anthropic(_ access: AnthropicAccess, hasKey: Bool = true, _ claudeCode: ClaudeCodeStatus? = nil) -> ProviderStatus {
    ProviderStatus(provider: .anthropic, isAvailable: true, hasKey: hasKey, access: access, claudeCode: claudeCode)
}

/// Os textos do acesso da Anthropic em Modelos (fase 8, etapa 7).
@Suite("Modelos · textos do acesso")
struct AccessPresentationTests {
    @Test("O selo do cartão segue o acesso escolhido, com texto em cada estado")
    func badges() {
        let cases: [(ProviderStatus, String, AccessTone)] = [
            (anthropic(.apiKey), "● Chave no Keychain", .ready),
            (anthropic(.apiKey, hasKey: false), "◐ Sem chave", .attention),
            // Pelo Claude Code, a chave salva não conta.
            (anthropic(.claudeCode, hasKey: true, nil), "◐ Verificando o Claude Code", .muted),
            (anthropic(.claudeCode, status(.connected, method: "claude.ai")), "● Claude Code conectado", .ready),
            (anthropic(.claudeCode, status(.signedOut)), "◐ Sem login", .attention),
            (anthropic(.claudeCode, status(.loginExpired)), "◐ Login vencido", .attention),
            (anthropic(.claudeCode, status(.notInstalled)), "◐ Claude Code não instalado", .attention),
            (anthropic(.claudeCode, status(.otherCredential, method: "api_key")), "◐ Outra credencial", .attention),
            (anthropic(.claudeCode, status(.otherCredential, method: "api_key", accepted: true)), "● Outra credencial aceita", .ready),
            (ProviderStatus(provider: .openai, isAvailable: false, hasKey: false), "○ Indisponível", .muted),
        ]
        for (provider, text, tone) in cases {
            #expect(provider.badge.text == text)
            #expect(provider.badge.tone == tone)
        }
    }

    @Test("O aviso do menu de modelo é o do acesso escolhido")
    func menuWarning() {
        #expect(anthropic(.apiKey, hasKey: false).accessWarning == "Falta a chave da Anthropic")
        #expect(anthropic(.apiKey).accessWarning == nil)
        #expect(anthropic(.claudeCode, hasKey: true, status(.signedOut)).accessWarning == "O Claude Code não está pronto")
        #expect(anthropic(.claudeCode, hasKey: true, nil).accessWarning == "O Claude Code não está pronto")
        #expect(anthropic(.claudeCode, hasKey: false, status(.connected, method: "claude.ai")).accessWarning == nil)
    }

    @Test("Critério de aceite: cada estado do Claude Code tem texto, o que fazer e os botões certos")
    func states() {
        let connected = status(.connected, method: "claude.ai")
        #expect(connected.text == "Conectado, plano Max")
        #expect(connected.detail == "As chamadas dos agentes e do Lume saem pelo Claude Code deste Mac, com o login dele. O Órbita não lê nem guarda a credencial.")
        #expect(!connected.offersLogin && !connected.asksConfirmation)

        let signedOut = status(.signedOut)
        #expect(signedOut.text == "Sem login")
        #expect(signedOut.detail.hasPrefix("O Claude Code está instalado, mas sem login."))
        #expect(signedOut.offersLogin && !signedOut.asksConfirmation)

        let expired = status(.loginExpired)
        #expect(expired.text == "Login vencido")
        #expect(expired.offersLogin)

        let missing = status(.notInstalled)
        #expect(missing.text == "Não instalado")
        #expect(missing.detail == "Não achei o claude neste Mac. Instale o Claude Code e toque em Verificar de novo.")
        #expect(!missing.offersLogin)

        let other = status(.otherCredential, method: "api_key")
        #expect(other.text == "Entrando com chave de API")
        #expect(other.detail == "Entrando com chave de API: as chamadas seriam cobradas nela, não no plano. Entre com a conta do plano, ou use assim mesmo.")
        #expect(other.offersLogin && other.asksConfirmation)

        let accepted = status(.otherCredential, method: "api_key", accepted: true)
        #expect(accepted.detail == "Entrando com chave de API, como você confirmou: as chamadas são cobradas nela, não no plano. Para usar o plano, entre com a conta dele.")
        #expect(!accepted.asksConfirmation)

        // O pronome segue a credencial.
        #expect(status(.otherCredential, method: "oauth_token").detail.hasPrefix("Entrando com um token de acesso: as chamadas seriam cobradas nele"))
        #expect(status(.otherCredential, method: "third_party").detail.hasPrefix("Entrando por outro provedor de nuvem: as chamadas seriam cobradas nele"))
        #expect(status(.otherCredential, method: "outro").detail.hasPrefix("Entrando por outra credencial: as chamadas seriam cobradas nela"))
    }

    @Test("A versão e até quando vale o login; sem versão, nada")
    func versionLine() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "America/Sao_Paulo")!
        let expires = now.addingTimeInterval(17 * 86_400)
        #expect(status(.connected, method: "claude.ai", expires: expires).versionLine(now: now, calendar: calendar) == "Versão 2.1.336 · login até 21/12")
        #expect(status(.signedOut).versionLine(now: now, calendar: calendar) == "Versão 2.1.336")
        // Vencido: a validade não diz nada útil, o estado já diz.
        #expect(status(.loginExpired, expires: now.addingTimeInterval(-86_400)).versionLine(now: now, calendar: calendar) == "Versão 2.1.336")
        #expect(status(.notInstalled).versionLine(now: now, calendar: calendar) == nil)
    }

    @Test("A nota dos preços diz, pelo Claude Code, que as chamadas contam no limite do plano")
    func priceNote() {
        let key = AccessTexts.priceNote(access: .apiKey)
        let code = AccessTexts.priceNote(access: .claudeCode)
        #expect(key.hasPrefix("Preço por milhão de tokens, entrada / saída: "))
        #expect(key.hasSuffix("O custo mostrado é uma estimativa por esses preços; o que vale é a fatura do provedor."))
        #expect(code.hasSuffix("Pelo Claude Code, as chamadas não custam por token: contam no limite do plano (sessão de 5 h e semanal). O custo mostrado é o que elas custariam pela chave."))
        #expect(key.dropLast(AccessTexts.apiKeyPricing.count) == code.dropLast(AccessTexts.claudeCodePricing.count))
    }
}
