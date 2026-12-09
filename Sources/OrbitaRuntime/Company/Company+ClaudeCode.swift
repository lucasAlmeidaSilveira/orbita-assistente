import Foundation
import OrbitaCore
import OrbitaProviders

/// O Claude Code do Mac, por onde sai toda chamada da empresa: o estado dele (instalado, com login,
/// o plano) e os limites do plano. O Órbita só roda o `claude`; nunca lê o token dele para chamar a API.
extension Company {
    static let claudeCodeUnavailable = "O Claude Code não está disponível nesta cópia do Órbita."

    /// Ao subir: o caminho e o método aceito vêm de `settings`, as sobras das pastas de passagem
    /// saem, e o estado é lido fora do caminho da subida (a leitura leva um ou dois segundos).
    func startClaudeCode() async {
        await plan.start { [weak self] state in
            await self?.broadcast(.planUsage(state))
            await self?.planUsageRead(state)
        }
        guard let claudeCode else { return }
        let saved = await ClaudeCodeSettings.load(from: database.settings)
        claudeCode.configure(savedPath: saved.claudeCodePath, acceptedAuthMethod: saved.acceptedAuthMethod)
        claudeCode.removeLeftovers(now: now())
        ToolRunSetup.removeLeftovers(root: ToolRunSetup.root(), now: now())
        claudeCode.setOnChange { [weak self] in await self?.claudeCodeChanged() }
        Task { [weak self] in
            await claudeCode.refresh()
            await self?.claudeCodeChanged()
        }
    }

    func respondToClaudeCode(_ request: CompanyRequest) async throws -> CompanyResponse {
        switch request {
        case .planUsageStatus:
            return .planUsage(try await plan.respond(to: .status))
        case .planUsageConnect:
            return .planUsage(try await plan.respond(to: .connect))
        case .planUsageDisconnect:
            return .planUsage(try await plan.respond(to: .disconnect))
        case .planUsageRefresh(let maxAge):
            return .planUsage(try await plan.respond(to: .refresh(maxAge: maxAge)))
        case .setPlanUsagePreferences(let preferences):
            return .planUsage(try await plan.respond(to: .setPreferences(preferences)))
        default:
            break
        }
        guard let claudeCode else { return .failure(message: Self.claudeCodeUnavailable) }
        switch request {
        case .claudeCodeStatus:
            return .claudeCode(claudeCode.status)
        case .refreshClaudeCode:
            await claudeCode.refresh()
            await saveClaudeCodePath()
            await claudeCodeReady()
        case .confirmClaudeCodeAuth:
            // "Usar assim mesmo": o login por outra credencial, que não é o plano, passa a valer.
            if let method = claudeCode.acceptCurrentMethod() {
                try await ClaudeCodeSettings.save(acceptedAuthMethod: method, to: database.settings)
                await claudeCodeReady()
            }
        case .claudeCodeLogin:
            // O login acontece no Claude Code, no Terminal; o estado se lê depois, em "Verificar de novo".
            try terminal.open(script: try await claudeCode.writeLoginScript())
            return .ok
        default:
            return .failure(message: Self.claudeCodeUnavailable)
        }
        broadcast(.claudeCode(claudeCode.status))
        return .claudeCode(claudeCode.status)
    }

    /// Grava em `settings` o caminho que a conexão conhece, se mudou.
    private func saveClaudeCodePath() async {
        guard let path = claudeCode?.path else { return }
        if (try? await database.settings.value(for: ClaudeCodeSettings.pathKey)) != path {
            try? await ClaudeCodeSettings.save(path: path, to: database.settings)
        }
    }

    /// O estado mudou sem a tela pedir (o resultado de uma chamada, uma leitura que a conexão fez
    /// sozinha, a leitura ao subir): o caminho achado vai para `settings`, e o estado, às telas.
    private func claudeCodeChanged() async {
        await saveClaudeCodePath()
        broadcast(.claudeCode(claudeCode?.status))
        await claudeCodeReady()
    }

    /// Com o Claude Code pronto, a falha guardada dos agentes sai: só o próximo turno diz se o
    /// problema continua.
    private func claudeCodeReady() async {
        guard claudeCode?.status?.isReady == true, !failures.isEmpty else { return }
        failures.removeAll()
        await broadcastSnapshot()
    }
}
