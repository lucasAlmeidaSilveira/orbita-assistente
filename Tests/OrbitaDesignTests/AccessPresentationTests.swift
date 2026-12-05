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

/// Os textos do Claude Code nos Ajustes.
@Suite("Ajustes · textos do Claude Code")
struct AccessPresentationTests {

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

}
