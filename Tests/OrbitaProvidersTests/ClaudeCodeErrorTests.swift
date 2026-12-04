import Foundation
import Testing
import OrbitaCore
@testable import OrbitaProviders

/// Os erros do acesso pelo Claude Code (fase 8, etapa 1): o texto que o agente e a tela mostram.
@Suite("Acesso pelo Claude Code · erros")
struct ClaudeCodeErrorTests {
    private static let accessErrors: [ProviderError] = [
        .claudeCodeMissing, .claudeCodeSignedOut, .claudeCodeLoginExpired, .claudeCodeOtherCredential,
        .planExhausted(resetsAt: nil), .planExhausted(resetsAt: Date()), .modelNotInPlan("claude-fable-5-2"),
        .claudeCodeOutdated, .claudeCodeTimeout(seconds: 120), .claudeCodeFailed("API Error: empty response"),
    ]

    @Test("Cada erro do Claude Code tem texto, e nenhum é transitório")
    func textsAndTransience() {
        for error in Self.accessErrors {
            let text = error.errorDescription ?? ""
            #expect(text.contains("Claude Code"), "texto sem dizer de onde veio: \(text)")
            #expect(!error.isTransient, "\(error) não melhora sozinho")
        }
        #expect(ProviderError.claudeCodeMissing.errorDescription
            == "O Claude Code não está instalado neste Mac. Instale e toque em Verificar de novo, em Modelos.")
        #expect(ProviderError.claudeCodeSignedOut.errorDescription
            == "O Claude Code está sem login. Entre em Modelos › Entrar no Claude Code.")
        #expect(ProviderError.claudeCodeLoginExpired.errorDescription
            == "O login do Claude Code venceu. Entre de novo em Modelos.")
        #expect(ProviderError.claudeCodeOutdated.errorDescription
            == "Atualize o Claude Code (claude update) e tente de novo.")
        #expect(ProviderError.claudeCodeTimeout(seconds: 180).errorDescription == "O Claude Code não respondeu em 180 s.")
        #expect(ProviderError.claudeCodeFailed("API Error: empty response").errorDescription
            == "O Claude Code falhou: API Error: empty response")
        // O erro é o texto que vai para o `failing` do agente e para o inspetor.
        #expect(ProviderError.claudeCodeSignedOut.localizedDescription == ProviderError.claudeCodeSignedOut.errorDescription)
    }

    @Test("O modelo fora do plano aparece pelo nome do catálogo, ou pelo id quando não está nele")
    func modelNotInPlan() {
        #expect(ProviderError.modelNotInPlan("claude-fable-5-2").errorDescription
            == "O Fable 5.2 não está no seu plano do Claude Code. Troque o modelo em Modelos.")
        #expect(ProviderError.modelNotInPlan("claude-outro-9").errorDescription
            == "O claude-outro-9 não está no seu plano do Claude Code. Troque o modelo em Modelos.")
    }

    @Test("Continuam transitórios a rede e o 5xx")
    func transientStays() {
        #expect(ProviderError.network("sem conexão").isTransient)
        #expect(ProviderError.http(status: 500, type: "api_error", message: "erro").isTransient)
        #expect(ProviderError.http(status: 529, type: "overloaded_error", message: "ocupado").isTransient)
        #expect(!ProviderError.http(status: 400, type: "invalid_request_error", message: "pedido").isTransient)
        #expect(!ProviderError.truncated.isTransient)
        #expect(!ProviderError.invalidOutput("x").isTransient)
    }

    @Test("A volta do plano é dita como na conversa: hoje só a hora, depois o dia e a hora")
    func planExhaustedText() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try #require(TimeZone(identifier: "America/Sao_Paulo"))
        // Sexta, 04/12/2026, 10:00 em São Paulo.
        let now = try #require(calendar.date(from: DateComponents(year: 2026, month: 12, day: 4, hour: 10)))
        func at(day: Int, hour: Int, minute: Int = 0) throws -> Date {
            try #require(calendar.date(from: DateComponents(year: 2026, month: 12, day: day, hour: hour, minute: minute)))
        }
        func text(_ resetsAt: Date?) -> String {
            ProviderError.planExhaustedText(resetsAt: resetsAt, now: now, calendar: calendar)
        }

        #expect(text(try at(day: 4, hour: 15)) == "Limite do plano do Claude Code até 15:00")
        #expect(text(try at(day: 4, hour: 23, minute: 59)) == "Limite do plano do Claude Code até 23:59")
        #expect(text(try at(day: 5, hour: 9)) == "Limite do plano do Claude Code até amanhã às 09:00")
        #expect(text(try at(day: 5, hour: 0)) == "Limite do plano do Claude Code até amanhã às 00:00")
        #expect(text(try at(day: 8, hour: 9)) == "Limite do plano do Claude Code até terça às 09:00")
        #expect(text(try at(day: 11, hour: 9)) == "Limite do plano do Claude Code até 11/12 às 09:00")
        #expect(text(nil) == "Limite do plano do Claude Code atingido")
    }
}
