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

        // O manifesto do Lume não é criado pela interface nem pelo Lume.
        if mode == .create, manifest.id == .lume {
            issues.append(ManifestIssue(field: "id", message: "O id “lume” é do orquestrador."))
        }

        // Os limites de tamanho do schema `AgentManifestDraft`: a saída estruturada não os aplica.
        let planetLength = manifest.planet.trimmingCharacters(in: .whitespacesAndNewlines).count
        if planetLength < Self.limits.planet.lowerBound || planetLength > Self.limits.planet.upperBound {
            issues.append(ManifestIssue(field: "planet", message: "O nome precisa ter de 2 a 24 caracteres."))
        }
        for (field, text, limit) in [
            ("planetMeaning", manifest.planetMeaning, Self.limits.meaning),
            ("role", manifest.role, Self.limits.role),
            ("summary", manifest.summary, Self.limits.summary),
        ] where text.count > limit {
            issues.append(ManifestIssue(field: field, message: "Use no máximo \(limit) caracteres."))
        }
        if manifest.role.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            issues.append(ManifestIssue(field: "role", message: "Diga a função do agente."))
        }
        if manifest.rules.contains(where: { $0.text.count > Self.limits.rule }) {
            issues.append(ManifestIssue(field: "rules", message: "Cada regra pode ter no máximo \(Self.limits.rule) caracteres."))
        }
        // Instruções próprias (fase 9): `nil` é o original; texto em branco não diria nada ao modelo.
        if let instructions = manifest.instructions {
            if instructions.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                issues.append(ManifestIssue(field: "instructions", message: "Escreva as instruções ou restaure o original."))
            } else if instructions.count > Self.limits.instructions {
                issues.append(ManifestIssue(field: "instructions", message: "As instruções podem ter no máximo 4.000 caracteres."))
            }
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

        // A fonte `system` saiu com o Janssen (fase 5, D1): `source:system` é só o emissor do tique.
        for source in Set(manifest.sources.map(\.source)) where source != .whatsapp && source != .claudeCode {
            let name = source == .system ? "Sistema" : source.rawValue
            issues.append(ManifestIssue(field: "sources", message: "A fonte “\(name)” não existe nesta versão. Hoje há o WhatsApp e o Claude Code."))
        }

        // O Claude Code só entrega as métricas do plano (fase 7): a fonte serve a quem dispara por métrica.
        if manifest.sources.contains(where: { $0.source == .claudeCode }), manifest.trigger != .event(.metric) {
            issues.append(ManifestIssue(field: "trigger", message: "A fonte Claude Code exige o gatilho “Nova métrica”."))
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

    /// Tamanhos do schema `AgentManifestDraft` (`CONTRACTS.md`, seção 2) e das instruções (fase 9).
    public static let limits = (planet: 2...24, meaning: 160, role: 40, summary: 200, rule: 200, instructions: 4_000)

    /// Comparação de nomes de planeta: sem acento e sem diferenciar maiúsculas.
    static func normalized(_ planet: String) -> String {
        planet
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .folding(options: [.diacriticInsensitive, .caseInsensitive], locale: nil)
            .lowercased()
    }
}
