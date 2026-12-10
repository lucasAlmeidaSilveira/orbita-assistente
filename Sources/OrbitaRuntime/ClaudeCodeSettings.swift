import Foundation
import OrbitaCore
import OrbitaStore

/// O que fica gravado do Claude Code: onde está o `claude`, o método de login aceito em "Usar
/// assim mesmo" e o perfil do `ant` da reserva (só o nome; o login fica com o `ant`). O estado lido
/// dele (versão, login, plano) fica só em memória.
struct ClaudeCodeSettings: Equatable, Sendable {
    static let pathKey = "claudeCode.path"
    static let acceptedMethodKey = "claudeCode.acceptedAuthMethod"
    static let reserveProfileKey = "claudeCode.reserveProfile"

    var claudeCodePath: String?
    var acceptedAuthMethod: String?
    var reserveProfile: String?

    static func load(from settings: SettingsStore) async -> ClaudeCodeSettings {
        func value(_ key: String) async -> String? {
            (try? await settings.value(for: key)).flatMap { $0.isEmpty ? nil : $0 }
        }
        return ClaudeCodeSettings(
            claudeCodePath: await value(pathKey), acceptedAuthMethod: await value(acceptedMethodKey),
            reserveProfile: await value(reserveProfileKey).flatMap { ClaudeCodeReserve.isValidProfile($0) ? $0 : nil }
        )
    }

    /// Liga a reserva no perfil, ou desliga (`nil`, gravado vazio).
    static func save(reserveProfile: String?, to settings: SettingsStore) async throws {
        try await settings.set(reserveProfile ?? "", for: reserveProfileKey)
    }

    static func save(path: String, to settings: SettingsStore) async throws {
        try await settings.set(path, for: pathKey)
    }

    static func save(acceptedAuthMethod: String, to settings: SettingsStore) async throws {
        try await settings.set(acceptedAuthMethod, for: acceptedMethodKey)
    }
}
