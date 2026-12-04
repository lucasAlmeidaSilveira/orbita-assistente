import Foundation
import Observation
import OrbitaCore
import OrbitaDesign

/// Estado da tela Modelos: quais provedores existem, se têm chave, a chave sendo colada, o acesso
/// da Anthropic (a chave ou o Claude Code, fase 8) e o consumo de hoje de cada agente e do Lume.
/// A chave só sai daqui para o Helper, que grava no Keychain. Nunca volta.
@Observable
@MainActor
final class ProvidersModel {
    private(set) var providers: [ProviderStatus] = []
    private(set) var isSaving = false
    private(set) var message: String?
    private(set) var failed = false
    var draftKey = ""
    /// O acesso que acabou de ser escolhido, enquanto o Helper grava (e lê o Claude Code).
    private(set) var pendingAccess: AnthropicAccess?
    /// O Helper está lendo o estado do Claude Code ("Verificar de novo", ou ao abrir a tela).
    private(set) var isCheckingClaudeCode = false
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

    /// O estado da Anthropic, com o acesso escolhido.
    var anthropic: ProviderStatus? {
        providers.first { $0.provider == .anthropic }
    }

    /// O acesso que o seletor mostra: o recém-escolhido, enquanto o Helper responde.
    var shownAccess: AnthropicAccess {
        pendingAccess ?? anthropic?.access ?? .standard
    }

    /// O Helper está lendo o Claude Code: em "Verificar de novo", ao abrir a tela ou ao trocar para ele.
    var isReadingClaudeCode: Bool {
        isCheckingClaudeCode || pendingAccess == .claudeCode
    }

    /// O estado como o cartão mostra: com a troca em curso, o acesso novo, e o Claude Code ainda
    /// sendo lido (`claudeCode` nil) quando é para ele que se troca.
    func shown(_ status: ProviderStatus) -> ProviderStatus {
        guard status.provider == .anthropic, let pendingAccess else { return status }
        return ProviderStatus(
            provider: status.provider, isAvailable: status.isAvailable, hasKey: status.hasKey,
            access: pendingAccess, claudeCode: pendingAccess == .claudeCode ? nil : status.claudeCode
        )
    }

    /// Ao abrir a tela. Com o Claude Code escolhido, o Helper lê o estado dele de novo (decisão 6):
    /// o que já se sabia aparece antes, e a leitura chega depois.
    func load() async {
        await loadProviders()
        await loadUsage()
        if anthropic?.access == .claudeCode { await refreshClaudeCode() }
    }

    private func loadProviders() async {
        do {
            guard case .providers(let fresh) = try await client.send(.providerStatus) else {
                throw RuntimeClientError.badReply
            }
            providers = fresh
        } catch {
            report(error.localizedDescription, failed: true)
        }
    }

    // MARK: O acesso da Anthropic

    /// "Chave de API" ou "Claude Code": vale na próxima chamada. Trocar para o Claude Code lê o
    /// estado dele dentro do pedido.
    func setAccess(_ access: AnthropicAccess) async {
        guard access != shownAccess, pendingAccess == nil else { return }
        pendingAccess = access
        message = nil
        await sendAccess(.setAnthropicAccess(access))
        pendingAccess = nil
    }

    /// "Verificar de novo": acha o `claude` e lê a versão e o login.
    func refreshClaudeCode() async {
        // A troca para o Claude Code já lê o estado dentro do pedido.
        guard !isReadingClaudeCode else { return }
        isCheckingClaudeCode = true
        await sendAccess(.refreshClaudeCode)
        isCheckingClaudeCode = false
    }

    /// "Usar assim mesmo": aceita o método de login de agora, que não é o do plano.
    func confirmClaudeCodeAuth() async {
        await sendAccess(.confirmClaudeCodeAuth)
    }

    /// "Entrar no Claude Code": o Terminal abre com o login dele; o estado se lê depois.
    func claudeCodeLogin() async {
        do {
            switch try await client.send(.claudeCodeLogin) {
            case .ok: report(AccessTexts.loginOpened, failed: false)
            case .failure(let text): report(text, failed: true)
            default: report(RuntimeClientError.badReply.errorDescription ?? "", failed: true)
            }
        } catch {
            report(error.localizedDescription, failed: true)
        }
    }

    private func sendAccess(_ request: RuntimeRequest) async {
        do {
            switch try await client.send(request) {
            case .providers(let fresh):
                providers = fresh
                if message == AccessTexts.loginOpened { message = nil }
            case .failure(let text):
                report(text, failed: true)
            default:
                report(RuntimeClientError.badReply.errorDescription ?? "", failed: true)
            }
        } catch {
            report(error.localizedDescription, failed: true)
        }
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
            case .providers(let fresh):
                // O estado do Claude Code mudou numa chamada (login recusado, plano esgotado).
                providers = fresh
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
    /// O modelo da conversa no painel do Lume. O Helper avisa o novo pelo snapshot; devolve o motivo
    /// se ele recusou.
    func setLumeModel(_ ref: ModelRef) async -> String? {
        do {
            switch try await client.send(.setLumeModel(ref)) {
            case .ok: return nil
            case .failure(let text): return text
            default: return RuntimeClientError.badReply.errorDescription
            }
        } catch {
            return error.localizedDescription
        }
    }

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
                await loadProviders()
                await loadUsage()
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
