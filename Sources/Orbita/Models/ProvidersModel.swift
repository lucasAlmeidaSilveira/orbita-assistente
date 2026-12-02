import Foundation
import Observation
import OrbitaCore

/// Estado da tela Modelos: quais provedores existem, se têm chave, e a chave sendo colada.
/// A chave só sai daqui para o Helper, que grava no Keychain. Nunca volta.
@Observable
@MainActor
final class ProvidersModel {
    private(set) var providers: [ProviderStatus] = []
    private(set) var isSaving = false
    private(set) var message: String?
    private(set) var failed = false
    var draftKey = ""

    @ObservationIgnored private let client: any RuntimeClient

    init(client: any RuntimeClient) {
        self.client = client
    }

    var canSave: Bool {
        !isSaving && !draftKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    func load() async {
        do {
            guard case .providers(let fresh) = try await client.send(.providerStatus) else {
                throw RuntimeClientError.badReply
            }
            providers = fresh
        } catch {
            report(error.localizedDescription, failed: true)
        }
    }

    func saveKey(for provider: ProviderID) async {
        let key = draftKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty else { return }
        if await store(key, for: provider) {
            draftKey = ""
            report("Chave salva no Keychain.", failed: false)
        }
    }

    func removeKey(for provider: ProviderID) async {
        if await store(nil, for: provider) {
            report("Chave removida.", failed: false)
        }
    }

    private func store(_ key: String?, for provider: ProviderID) async -> Bool {
        isSaving = true
        defer { isSaving = false }
        do {
            switch try await client.send(.setProviderKey(provider, key: key)) {
            case .ok:
                await load()
                return true
            case .failure(let text):
                report(text, failed: true)
            default:
                report(RuntimeClientError.badReply.errorDescription ?? "", failed: true)
            }
        } catch {
            report(error.localizedDescription, failed: true)
        }
        return false
    }

    private func report(_ text: String, failed: Bool) {
        message = text
        self.failed = failed
    }
}
