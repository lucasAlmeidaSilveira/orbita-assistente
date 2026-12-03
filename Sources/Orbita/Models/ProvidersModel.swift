import Foundation
import Observation
import OrbitaCore

/// Estado da tela Modelos: quais provedores existem, se têm chave, a chave sendo colada e o
/// consumo de hoje de cada agente e do Lume.
/// A chave só sai daqui para o Helper, que grava no Keychain. Nunca volta.
@Observable
@MainActor
final class ProvidersModel {
    private(set) var providers: [ProviderStatus] = []
    private(set) var isSaving = false
    private(set) var message: String?
    private(set) var failed = false
    var draftKey = ""
    /// Consumo de hoje, com o limite e o custo estimado de cada conta.
    private(set) var usage = UsageReport.empty
    @ObservationIgnored private var usageRefresh: Task<Void, Never>?
    /// Quanto esperar depois de uma decisão antes de pedir o consumo de novo: numa rajada, um pedido só.
    @ObservationIgnored private let usageDelay: Duration

    @ObservationIgnored private let client: any RuntimeClient

    init(client: any RuntimeClient, usageDelay: Duration = .seconds(2)) {
        self.client = client
        self.usageDelay = usageDelay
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
        await loadUsage()
    }

    func loadUsage() async {
        guard case .usage(let report)? = try? await client.send(.usage) else { return }
        usage = report
    }

    /// Acompanha os avisos do Helper enquanto a tela está aberta: cada decisão gasta tokens, e o
    /// snapshot traz quem parou ou voltou pelo orçamento.
    func follow(_ updates: AsyncStream<RuntimeUpdate>) async {
        for await update in updates {
            switch update {
            case .decisionAppended, .snapshot, .lumeMessage:
                usageRefresh?.cancel()
                usageRefresh = Task { [weak self, usageDelay] in
                    try? await Task.sleep(for: usageDelay)
                    guard !Task.isCancelled else { return }
                    await self?.loadUsage()
                }
            default:
                break
            }
        }
    }

    /// Grava o orçamento do Lume. Devolve o motivo quando o Helper recusa.
    func setLumeBudget(_ budget: Budget) async -> String? {
        do {
            switch try await client.send(.setLumeBudget(budget)) {
            case .ok:
                await loadUsage()
                return nil
            case .failure(let text):
                return text
            default:
                return RuntimeClientError.badReply.errorDescription
            }
        } catch {
            return error.localizedDescription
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
