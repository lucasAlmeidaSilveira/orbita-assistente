import Foundation
import OrbitaCore
import OrbitaProviders

/// Por onde saem as chamadas da Anthropic (fase 8): a chave de API ou o Claude Code do Mac, uma
/// escolha só para o app. O roteador (`AnthropicAccessProvider`) é o provedor `.anthropic`; aqui
/// ficam a escolha gravada, os pedidos da tela Modelos e o "pronto?" que substitui o "há chave?".
extension RuntimeService {
    static let accessUnavailable = "O acesso pelo Claude Code não está disponível nesta versão."

    /// O que a tela Modelos sabe de um provedor. Nunca a chave.
    func providerStatus(_ provider: ProviderID) -> ProviderStatus {
        let isAnthropic = provider == .anthropic
        return ProviderStatus(
            provider: provider,
            isAvailable: providers[provider] != nil,
            hasKey: keyring.hasKey(for: provider),
            access: isAnthropic ? (anthropicAccess?.access ?? .standard) : nil,
            claudeCode: isAnthropic ? anthropicAccess?.connection.status : nil
        )
    }

    func providerStatuses() -> [ProviderStatus] {
        ProviderID.allCases.map(providerStatus)
    }

    /// O acesso escolhido pode chamar o modelo agora (`ProviderStatus.isReady`).
    func isReady(_ provider: ProviderID) -> Bool {
        providerStatus(provider).isReady
    }

    /// Ao subir: a escolha, o caminho e o método aceito vêm de `settings`; as sobras da pasta de
    /// passagem saem; e, só com o Claude Code escolhido, o estado dele é lido, fora do caminho do
    /// `start` (a leitura leva um ou dois segundos).
    func startAnthropicAccess() async {
        guard let router = anthropicAccess else { return }
        let saved = await AnthropicAccessSettings.load(from: database.settings)
        router.connection.configure(savedPath: saved.claudeCodePath, acceptedAuthMethod: saved.acceptedAuthMethod)
        router.setAccess(saved.access)
        router.connection.removeLeftovers(now: Date())
        ToolRunSetup.removeLeftovers(root: ToolRunSetup.root(), now: Date())
        router.connection.setOnChange { [weak self] in await self?.claudeCodeChanged() }
        guard saved.access == .claudeCode else { return }
        Task { [weak self] in
            await self?.readClaudeCode()
            await self?.claudeCodeChanged()
        }
    }

    func respondToAnthropicAccess(_ request: RuntimeRequest) async throws -> RuntimeResponse {
        guard let router = anthropicAccess else { return .failure(message: Self.accessUnavailable) }
        switch request {
        case .setAnthropicAccess(let access):
            try await AnthropicAccessSettings.save(access, to: database.settings)
            router.setAccess(access)
            // Trocar para o Claude Code lê o estado dele dentro do pedido.
            if access == .claudeCode { await readClaudeCode() }
            await anthropicAccessChanged()
        case .refreshClaudeCode:
            await readClaudeCode()
            if router.access == .claudeCode, isReady(.anthropic) { await anthropicAccessChanged() }
        case .confirmClaudeCodeAuth:
            if let method = router.connection.acceptCurrentMethod() {
                try await AnthropicAccessSettings.save(acceptedAuthMethod: method, to: database.settings)
                if router.access == .claudeCode { await anthropicAccessChanged() }
            }
        case .claudeCodeLogin:
            // O login acontece no Claude Code, no Terminal; o estado se lê depois, em "Verificar de novo".
            try terminal.open(script: try await router.connection.writeLoginScript())
            return .ok
        default:
            return .failure(message: Self.accessUnavailable)
        }
        return .providers(providerStatuses())
    }

    /// Lê o estado do Claude Code e grava o caminho achado, se mudou.
    func readClaudeCode() async {
        guard let router = anthropicAccess else { return }
        await router.connection.refresh()
        await saveClaudeCodePath()
    }

    /// Grava em `settings` o caminho que a conexão conhece, se mudou: o das leituras que o runtime pede
    /// e o das que a própria conexão faz (depois de um erro de login, no login, antes da primeira chamada).
    func saveClaudeCodePath() async {
        guard let path = anthropicAccess?.connection.path else { return }
        if (try? await database.settings.value(for: AnthropicAccessSettings.pathKey)) != path {
            try? await AnthropicAccessSettings.save(path: path, to: database.settings)
        }
    }

    /// O estado do Claude Code mudou sem a tela pedir (o resultado de uma chamada, uma leitura que a
    /// conexão fez sozinha, a leitura ao subir): o caminho achado vai para `settings`, e o estado, às telas.
    func claudeCodeChanged() async {
        await saveClaudeCodePath()
        broadcast(.providers(providerStatuses()))
    }

    /// O acesso da Anthropic mudou ou ficou pronto: quem estava parado pelo plano esgotado e pode
    /// voltar volta, e a falha guardada dos agentes da Anthropic sai.
    func anthropicAccessChanged() async {
        await planResumed()
        await clearFailures(of: .anthropic)
    }

    /// Tira a falha guardada dos agentes de um provedor: só a próxima decisão diz se o problema
    /// continua. Quem segue parado pelo plano do Claude Code continua falhando, com o motivo.
    func clearFailures(of provider: ProviderID) async {
        var cleared = false
        for manifest in agents where manifest.model.provider == provider && lastFailure[manifest.id] != nil {
            if await runners[manifest.id]?.runner.planMissedCount != nil { continue }
            lastFailure[manifest.id] = nil
            cleared = true
        }
        if cleared { await broadcastSnapshot() }
    }
}
