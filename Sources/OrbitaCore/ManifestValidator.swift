import Foundation

/// Regras de validação de `CONTRACTS.md`, seção 2. Todo manifesto passa por aqui antes de ser salvo.
public struct ManifestValidator: Sendable {
    public enum Mode: Sendable {
        /// Agente novo: o `id` não pode existir.
        case create
        /// Alteração de um agente existente: o próprio `id` é ignorado na checagem de duplicidade.
        case update
    }

    public init() {}

    public func validate(
        _ manifest: AgentManifest,
        existing: [AgentManifest],
        mode: Mode = .update
    ) -> [ManifestIssue] {
        var issues: [ManifestIssue] = []
        let others = existing.filter { $0.id != manifest.id }

        if manifest.id.rawValue.wholeMatch(of: /[a-z][a-z0-9-]{1,31}/) == nil {
            issues.append(ManifestIssue(
                field: "id",
                message: "O id precisa ter de 2 a 32 caracteres, começar com letra e usar só minúsculas, números e hífen."
            ))
        }
        if mode == .create, existing.contains(where: { $0.id == manifest.id }) {
            issues.append(ManifestIssue(field: "id", message: "Já existe um agente com o id “\(manifest.id.rawValue)”."))
        }

        let planet = Self.normalized(manifest.planet)
        if others.contains(where: { Self.normalized($0.planet) == planet }) {
            issues.append(ManifestIssue(field: "planet", message: "Já existe um agente chamado “\(manifest.planet)”."))
        }

        if manifest.permissions.contains(.editSystem), manifest.id != .lume {
            issues.append(ManifestIssue(field: "permissions", message: "Só o Lume pode editar o sistema."))
        }

        for output in manifest.outputs.sorted(by: { $0.rawValue < $1.rawValue }) {
            if let required = output.requiredPermission, !manifest.permissions.contains(required) {
                issues.append(ManifestIssue(
                    field: "outputs",
                    message: "A saída “\(output.rawValue)” exige a permissão “\(required.rawValue)”."
                ))
            }
        }

        if manifest.sources.contains(where: { $0.source == .whatsapp }) {
            if !manifest.permissions.contains(.readMessages) {
                issues.append(ManifestIssue(
                    field: "permissions",
                    message: "A fonte WhatsApp exige a permissão “readMessages”."
                ))
            }
            let listensToSomeChat = manifest.filters.contains { filter in
                if case .chat = filter { return true }
                return false
            }
            if !listensToSomeChat {
                issues.append(ManifestIssue(
                    field: "filters",
                    message: "A fonte WhatsApp exige pelo menos uma conversa escutada."
                ))
            }
        }

        switch manifest.trigger {
        case .schedule(let cron):
            if !CronExpression.isValid(cron) {
                issues.append(ManifestIssue(field: "trigger", message: "O cron “\(cron)” é inválido: use 5 campos."))
            }
        case .continuous(let seconds):
            if seconds < 10 {
                issues.append(ManifestIssue(field: "trigger", message: "O intervalo contínuo mínimo é de 10 segundos."))
            }
        case .event, .manual:
            break
        }

        return issues
    }

    /// Comparação de nomes de planeta: sem acento e sem diferenciar maiúsculas.
    static func normalized(_ planet: String) -> String {
        planet
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .folding(options: [.diacriticInsensitive, .caseInsensitive], locale: nil)
            .lowercased()
    }
}
