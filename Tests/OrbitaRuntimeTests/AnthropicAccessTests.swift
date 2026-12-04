import Foundation
import Testing
import OrbitaCore
import OrbitaProviders
import OrbitaStore
@testable import OrbitaRuntime

/// O que fica gravado do acesso da Anthropic (fase 8, etapa 5).
@Suite("Acesso pelo Claude Code · settings")
struct AnthropicAccessSettingsTests {
    @Test("Sem nada gravado vale a chave; a escolha, o caminho e o método aceito voltam como foram gravados")
    func roundTrip() async throws {
        let database = try OrbitaDatabase.inMemory()
        #expect(await AnthropicAccessSettings.load(from: database.settings) == AnthropicAccessSettings())
        #expect(AnthropicAccessSettings().access == .apiKey)

        try await AnthropicAccessSettings.save(.claudeCode, to: database.settings)
        try await AnthropicAccessSettings.save(path: "/Users/ana/.local/bin/claude", to: database.settings)
        try await AnthropicAccessSettings.save(acceptedAuthMethod: "api_key", to: database.settings)
        #expect(await AnthropicAccessSettings.load(from: database.settings) == AnthropicAccessSettings(
            access: .claudeCode, claudeCodePath: "/Users/ana/.local/bin/claude", acceptedAuthMethod: "api_key"
        ))
        #expect(try await database.settings.value(for: "anthropic.access") == "claudeCode")
        #expect(try await database.settings.value(for: "claudeCode.path") == "/Users/ana/.local/bin/claude")
        #expect(try await database.settings.value(for: "claudeCode.acceptedAuthMethod") == "api_key")

        // Um valor que esta versão não conhece volta para a chave.
        try await database.settings.set("outro", for: "anthropic.access")
        #expect(await AnthropicAccessSettings.load(from: database.settings).access == .apiKey)
    }
}
