import Foundation
import OrbitaCore
import OrbitaProviders

/// O Claude Code do Mac, por onde sai toda chamada da empresa: o estado dele (instalado, com login,
/// o plano), os limites do plano e a reserva para quando ele acaba (o perfil do `ant`). O Órbita só
/// roda o `claude`; nunca lê o token dele, nem o do `ant`, para chamar a API.
extension Company {
    static let claudeCodeUnavailable = "O Claude Code não está disponível nesta cópia do Órbita."
    static let invalidReserveProfile = "O nome do perfil do ant tem só letras sem acento, números, “_”, “.” e “-”, até \(ClaudeCodeReserve.maxProfile)."

    /// Ao subir: o caminho e o método aceito vêm de `settings`, as sobras das pastas de passagem
    /// saem, e o estado é lido fora do caminho da subida (a leitura leva um ou dois segundos).
    func startClaudeCode() async {
        guard leadsClaudeCode else { return }
        await plan.start { [weak self] state in
            await self?.broadcast(.planUsage(state))
            await self?.planUsageRead(state)
            await self?.tellFollowers?()
        }
        guard let claudeCode else { return }
        let saved = await ClaudeCodeSettings.load(from: database.settings)
        claudeCode.configure(savedPath: saved.claudeCodePath, acceptedAuthMethod: saved.acceptedAuthMethod)
        claudeCode.configureReserve(profile: saved.reserveProfile)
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
            await resumeOnReserve()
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
        case .setClaudeCodeReserve(let profile):
            // A reserva guarda só o nome do perfil do `ant`; a leitura diz se o `claude` acha o login.
            let name = profile?.trimmingCharacters(in: .whitespacesAndNewlines)
            if let name, !ClaudeCodeReserve.isValidProfile(name) {
                return .failure(message: Self.invalidReserveProfile)
            }
            try await ClaudeCodeSettings.save(reserveProfile: name, to: database.settings)
            claudeCode.configureReserve(profile: name)
            await claudeCode.refresh()
            await saveClaudeCodePath()
            await resumeOnReserve()
        default:
            return .failure(message: Self.claudeCodeUnavailable)
        }
        broadcast(.claudeCode(claudeCode.status))
        await tellFollowers?()
        return .claudeCode(claudeCode.status)
    }

    /// A órbita original leu o Claude Code ou os limites do plano: esta mostra o mesmo estado, tira a
    /// falha guardada dos agentes se ele está pronto e acorda quem esperava a volta, se ela já veio.
    func followClaudeCode() async {
        broadcast(.claudeCode(claudeCode?.status))
        await claudeCodeReady()
        await resumeOnReserve()
    }

    /// A reserva passou a servir durante um bloqueio do plano (ligada agora, ou lida de novo depois de
    /// uma recusa), ou o plano voltou antes da hora: quem esperava roda, sem esperar a volta marcada.
    private func resumeOnReserve() async {
        guard planWait != nil, provider.pause == nil else { return }
        planWait?.task.cancel()
        planWait = nil
        await wakeWaiting()
        await broadcastSnapshot()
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
        await tellFollowers?()
    }

    /// Com o Claude Code pronto, a falha guardada dos agentes sai: só o próximo turno diz se o
    /// problema continua.
    private func claudeCodeReady() async {
        guard claudeCode?.status?.isReady == true, !failures.isEmpty else { return }
        failures.removeAll()
        await broadcastSnapshot()
    }
}
