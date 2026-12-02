import Foundation
import Security
import OrbitaCore

/// Onde ficam as chaves de API. No app é o Keychain; nos testes, memória.
public protocol SecretStore: Sendable {
    func secret(for account: String) throws -> String?
    /// Grava o segredo; `nil` remove.
    func setSecret(_ value: String?, for account: String) throws
    /// Diz se há segredo sem ler o valor (não dispara pedido de acesso ao Keychain).
    func hasSecret(for account: String) -> Bool
}

public struct KeychainError: Error, Sendable, Equatable, LocalizedError {
    public let status: OSStatus

    public init(status: OSStatus) {
        self.status = status
    }

    public var errorDescription: String? {
        let detail = SecCopyErrorMessageString(status, nil) as String? ?? "erro \(status)"
        return "O Keychain recusou a operação: \(detail)"
    }
}

/// Senhas genéricas no Keychain de login, uma por provedor. Nunca em disco em texto puro.
public struct KeychainStore: SecretStore {
    public let service: String

    public init(service: String = OrbitaXPC.appBundleID) {
        self.service = service
    }

    private func query(_ account: String) -> [CFString: Any] {
        [
            kSecClass: kSecClassGenericPassword,
            kSecAttrService: service,
            kSecAttrAccount: account,
        ]
    }

    public func secret(for account: String) throws -> String? {
        var query = query(account)
        query[kSecReturnData] = true
        query[kSecMatchLimit] = kSecMatchLimitOne
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        switch status {
        case errSecSuccess:
            return (result as? Data).map { String(decoding: $0, as: UTF8.self) }
        case errSecItemNotFound:
            return nil
        default:
            throw KeychainError(status: status)
        }
    }

    public func setSecret(_ value: String?, for account: String) throws {
        guard let value else {
            let status = SecItemDelete(query(account) as CFDictionary)
            guard status == errSecSuccess || status == errSecItemNotFound else { throw KeychainError(status: status) }
            return
        }
        let data = Data(value.utf8)
        let status = SecItemUpdate(query(account) as CFDictionary, [kSecValueData: data] as CFDictionary)
        switch status {
        case errSecSuccess:
            return
        case errSecItemNotFound:
            var item = query(account)
            item[kSecValueData] = data
            item[kSecAttrLabel] = "Órbita: \(account)"
            let added = SecItemAdd(item as CFDictionary, nil)
            guard added == errSecSuccess else { throw KeychainError(status: added) }
        default:
            throw KeychainError(status: status)
        }
    }

    public func hasSecret(for account: String) -> Bool {
        var query = query(account)
        query[kSecReturnAttributes] = true
        query[kSecMatchLimit] = kSecMatchLimitOne
        return SecItemCopyMatching(query as CFDictionary, nil) == errSecSuccess
    }
}

/// Segredos em memória, para testes.
public final class InMemorySecretStore: SecretStore, @unchecked Sendable {
    private let lock = NSLock()
    private var values: [String: String]

    public init(_ values: [String: String] = [:]) {
        self.values = values
    }

    public func secret(for account: String) throws -> String? {
        lock.withLock { values[account] }
    }

    public func setSecret(_ value: String?, for account: String) throws {
        lock.withLock { values[account] = value }
    }

    public func hasSecret(for account: String) -> Bool {
        lock.withLock { values[account] != nil }
    }
}

/// Chaves de API por provedor. Guarda em memória a chave já lida, para não voltar
/// ao Keychain a cada chamada de modelo.
public final class ProviderKeyring: @unchecked Sendable {
    private let store: any SecretStore
    private let lock = NSLock()
    private var cache: [ProviderID: String] = [:]

    public init(store: any SecretStore) {
        self.store = store
    }

    private func account(_ provider: ProviderID) -> String { "provider.\(provider.rawValue)" }

    public func key(for provider: ProviderID) throws -> String? {
        if let cached = lock.withLock({ cache[provider] }) { return cached }
        let value = try store.secret(for: account(provider))
        if let value { lock.withLock { cache[provider] = value } }
        return value
    }

    /// Grava a chave; `nil` ou texto vazio remove.
    public func setKey(_ key: String?, for provider: ProviderID) throws {
        let trimmed = key?.trimmingCharacters(in: .whitespacesAndNewlines)
        let value = (trimmed?.isEmpty ?? true) ? nil : trimmed
        try store.setSecret(value, for: account(provider))
        lock.withLock { cache[provider] = value }
    }

    public func hasKey(for provider: ProviderID) -> Bool {
        if lock.withLock({ cache[provider] != nil }) { return true }
        return store.hasSecret(for: account(provider))
    }
}
