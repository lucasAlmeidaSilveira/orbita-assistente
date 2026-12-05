import Foundation
import OrbitaCore
import OrbitaStore

/// O que fica gravado do Claude Code: onde está o `claude` e o método de login aceito em "Usar
/// assim mesmo". O estado lido dele (versão, login, plano) fica só em memória.
struct ClaudeCodeSettings: Equatable, Sendable {
    static let pathKey = "claudeCode.path"
    static let acceptedMethodKey = "claudeCode.acceptedAuthMethod"

    var claudeCodePath: String?
    var acceptedAuthMethod: String?

    static func load(from settings: SettingsStore) async -> ClaudeCodeSettings {
        func value(_ key: String) async -> String? {
            (try? await settings.value(for: key)).flatMap { $0.isEmpty ? nil : $0 }
        }
        return ClaudeCodeSettings(claudeCodePath: await value(pathKey), acceptedAuthMethod: await value(acceptedMethodKey))
    }

    static func save(path: String, to settings: SettingsStore) async throws {
        try await settings.set(path, for: pathKey)
    }

    static func save(acceptedAuthMethod: String, to settings: SettingsStore) async throws {
        try await settings.set(acceptedAuthMethod, for: acceptedMethodKey)
    }
}
