import Foundation
import OrbitaCore
import OrbitaStore

/// O que fica gravado do acesso da Anthropic (fase 8, decisão 8): por onde as chamadas saem, onde
/// está o `claude` e o método de login aceito em "Usar assim mesmo". O estado lido do Claude Code
/// (versão, login, plano) fica só em memória.
struct AnthropicAccessSettings: Equatable, Sendable {
    static let accessKey = "anthropic.access"
    static let pathKey = "claudeCode.path"
    static let acceptedMethodKey = "claudeCode.acceptedAuthMethod"

    /// Sem nada gravado (ou com um valor que esta versão não conhece), a chave.
    var access: AnthropicAccess = .apiKey
    var claudeCodePath: String?
    var acceptedAuthMethod: String?

    static func load(from settings: SettingsStore) async -> AnthropicAccessSettings {
        func value(_ key: String) async -> String? {
            (try? await settings.value(for: key)).flatMap { $0.isEmpty ? nil : $0 }
        }
        return AnthropicAccessSettings(
            access: await value(accessKey).flatMap(AnthropicAccess.init(rawValue:)) ?? .apiKey,
            claudeCodePath: await value(pathKey),
            acceptedAuthMethod: await value(acceptedMethodKey)
        )
    }

    static func save(_ access: AnthropicAccess, to settings: SettingsStore) async throws {
        try await settings.set(access.rawValue, for: accessKey)
    }

    static func save(path: String, to settings: SettingsStore) async throws {
        try await settings.set(path, for: pathKey)
    }

    static func save(acceptedAuthMethod: String, to settings: SettingsStore) async throws {
        try await settings.set(acceptedAuthMethod, for: acceptedMethodKey)
    }
}
