import Foundation

/// Regras de validação de `CONTRACTS.md`, seção 2. Todo manifesto passa por aqui antes de ser salvo.
public struct ManifestValidator: Sendable {
    public enum Mode: Sendable {
        /// Agente novo: o `id` não pode existir.
        case create
        /// Alteração de um agente existente: o próprio `id` é ignorado na checagem de duplicidade.
        case update
    }

    /// A pasta pessoal do usuário: as pastas das ferramentas são conferidas contra ela.
    let home: String

    public init(home: String = NSHomeDirectory()) {
        self.home = (home as NSString).standardizingPath
    }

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

        issues += toolIssues(manifest)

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

    /// As regras do planeta com ferramentas (`CONTRACTS.md`, seção 2).
    private func toolIssues(_ manifest: AgentManifest) -> [ManifestIssue] {
        var issues: [ManifestIssue] = []
        if manifest.outputs.contains(.action) {
            issues.append(ManifestIssue(field: "outputs", message: "Ação não é saída: ela é executada pelo Órbita, não vai a outro agente."))
        }
        let toolPermissions = manifest.permissions.intersection(Permission.tools)
        guard let tools = manifest.tools else {
            for permission in toolPermissions.sorted(by: { $0.rawValue < $1.rawValue }) {
                issues.append(ManifestIssue(
                    field: "permissions",
                    message: "A permissão “\(permission.rawValue)” só vale para planeta com ferramentas."
                ))
            }
            return issues
        }
        if manifest.model.provider != .anthropic {
            issues.append(ManifestIssue(field: "model", message: "Planeta com ferramentas roda pelo Claude Code: escolha um modelo da Anthropic."))
        }
        switch manifest.trigger {
        case .event(.message):
            issues.append(ManifestIssue(field: "trigger", message: "Planeta com ferramentas não roda a cada mensagem: use agenda, manual ou o evento de outro agente."))
        case .continuous:
            issues.append(ManifestIssue(field: "trigger", message: "Planeta com ferramentas não roda por intervalo: use agenda, manual ou o evento de outro agente."))
        case .event, .schedule, .manual:
            break
        }
        if !AgentTools.minutes.contains(tools.maxMinutes) {
            issues.append(ManifestIssue(field: "tools", message: "O tempo de cada execução vai de 1 a 30 minutos."))
        }
        if tools.folders.count > Self.limits.folders {
            issues.append(ManifestIssue(field: "tools", message: "Use no máximo \(Self.limits.folders) pastas."))
        }
        if tools.sites.count > Self.limits.sites {
            issues.append(ManifestIssue(field: "tools", message: "Use no máximo \(Self.limits.sites) sites."))
        }
        if toolPermissions.contains(.readFiles), tools.folders.isEmpty {
            issues.append(ManifestIssue(field: "tools", message: "Escolha pelo menos uma pasta para ele ler."))
        }
        if !toolPermissions.isDisjoint(with: [.writeFiles, .runCommands]), tools.writableFolders.isEmpty {
            issues.append(ManifestIssue(field: "tools", message: "Marque pelo menos uma pasta com escrita para ele criar arquivos ou rodar comandos."))
        }
        var seen: Set<String> = []
        for folder in tools.folders {
            if let problem = folderProblem(folder.path) {
                issues.append(ManifestIssue(field: "tools", message: problem))
            } else if !seen.insert(folder.path).inserted {
                issues.append(ManifestIssue(field: "tools", message: "A pasta “\(folder.name)” aparece duas vezes."))
            }
        }
        for site in tools.sites where !Self.isSite(site) {
            issues.append(ManifestIssue(field: "tools", message: "“\(site)” não é um site: use só o domínio, como exemplo.com ou *.exemplo.com."))
        }
        return issues
    }

    /// O que impede uma pasta de ser liberada, ou `nil`. Ficam de fora a pasta pessoal inteira (e o
    /// que a contém), as pastas do sistema e as que guardam dados do Órbita, chaves e logins.
    func folderProblem(_ path: String) -> String? {
        let name = (path as NSString).lastPathComponent
        guard path.hasPrefix("/"), (path as NSString).standardizingPath == path else {
            return "A pasta “\(path)” precisa de um caminho completo, sem “..” nem barra no fim."
        }
        if path == "/" || Self.contains(path, home) {
            return "A pasta pessoal inteira não pode ser liberada: escolha uma pasta dentro dela."
        }
        let protected = Self.protectedInHome.map { "\(home)/\($0)" } + Self.protectedSystem
        if protected.contains(where: { Self.contains($0, path) || Self.contains(path, $0) }) {
            return "A pasta “\(name)” guarda dados do sistema, do Órbita ou logins e não pode ser liberada."
        }
        return nil
    }

    /// Dentro da pasta pessoal: a `Library` (dados do Órbita, Keychain, Mail), chaves e logins.
    static let protectedInHome = ["Library", ".ssh", ".claude", ".gnupg", ".aws", ".config", ".docker", ".kube"]
    static let protectedSystem = ["/System", "/Library", "/private", "/etc", "/usr", "/bin", "/sbin", "/var", "/Applications", "/cores", "/dev"]

    /// `outer` é `inner` ou a contém.
    static func contains(_ outer: String, _ inner: String) -> Bool {
        inner == outer || inner.hasPrefix(outer.hasSuffix("/") ? outer : outer + "/")
    }

    /// Só o domínio, em minúsculas: `exemplo.com`, `docs.exemplo.com` ou `*.exemplo.com`.
    static func isSite(_ site: String) -> Bool {
        site.wholeMatch(of: /(\*\.)?[a-z0-9]([a-z0-9-]*[a-z0-9])?(\.[a-z0-9]([a-z0-9-]*[a-z0-9])?)+/) != nil
    }

    /// Tamanhos do schema `AgentManifestDraft` (`CONTRACTS.md`, seção 2) e das instruções (fase 9).
    public static let limits = (
        planet: 2...24, meaning: 160, role: 40, summary: 200, rule: 200, instructions: 4_000, folders: 10, sites: 20
    )

    /// Comparação de nomes de planeta: sem acento e sem diferenciar maiúsculas.
    static func normalized(_ planet: String) -> String {
        planet
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .folding(options: [.diacriticInsensitive, .caseInsensitive], locale: nil)
            .lowercased()
    }
}
