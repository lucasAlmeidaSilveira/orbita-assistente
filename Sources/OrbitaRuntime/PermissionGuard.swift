import Foundation
import OrbitaCore

/// Checa em código o que um agente pode emitir. O runtime recusa saídas fora do manifesto
/// mesmo que o modelo as peça: o prompt nunca é a única barreira.
public struct PermissionGuard: Sendable {
    public struct Blocked: Sendable, Hashable {
        public let event: OrbitEvent
        public let reason: String
    }

    public struct Result: Sendable, Hashable {
        public let allowed: [OrbitEvent]
        public let blocked: [Blocked]
    }

    public init() {}

    public func check(_ outputs: [OrbitEvent], manifest: AgentManifest) -> Result {
        var allowed: [OrbitEvent] = []
        var blocked: [Blocked] = []
        for event in outputs {
            if let reason = denial(of: event, manifest: manifest) {
                blocked.append(Blocked(event: event, reason: reason))
            } else {
                allowed.append(event)
            }
        }
        return Result(allowed: allowed, blocked: blocked)
    }

    private func denial(of event: OrbitEvent, manifest: AgentManifest) -> String? {
        let kind = event.kind
        guard event.emitter == .agent(manifest.id) else {
            return "Saída “\(kind.rawValue)” bloqueada: o emissor não é o próprio agente."
        }
        guard kind != .message, kind != .tick else {
            return "Saída “\(kind.rawValue)” bloqueada: agentes não emitem esse tipo de evento."
        }
        if case .action(let action) = event.payload {
            return Self.denial(of: action, manifest: manifest)
        }
        guard manifest.outputs.contains(kind) else {
            return "Saída “\(kind.rawValue)” bloqueada: não está nas saídas do manifesto."
        }
        if let required = kind.requiredPermission, !manifest.permissions.contains(required) {
            return "Saída “\(kind.rawValue)” bloqueada: falta a permissão “\(required.rawValue)”."
        }
        return nil
    }

    /// Uma ação só passa num planeta com ferramentas, com a permissão do tipo dela, numa pasta com
    /// escrita do manifesto e, ao criar arquivo, com um caminho que não sai da pasta. A execução
    /// confere de novo, com os links resolvidos (`ActionExecutor`).
    static func denial(of action: AgentAction, manifest: AgentManifest) -> String? {
        let label = action.kind == .writeFile ? "Criar arquivo" : "Rodar comando"
        guard let tools = manifest.tools else {
            return "\(label) bloqueado: \(manifest.planet) não tem ferramentas."
        }
        let required = action.requiredPermission
        guard manifest.permissions.contains(required) else {
            return "\(label) bloqueado: falta a permissão “\(required.rawValue)”."
        }
        guard tools.writableFolders.contains(where: { $0.path == action.folder }) else {
            return "\(label) bloqueado: “\(action.folder)” não é uma pasta com escrita do planeta."
        }
        switch action.kind {
        case .writeFile:
            guard isInside(action.path) else {
                return "Criar arquivo bloqueado: o caminho “\(action.path)” sai da pasta."
            }
            guard action.content.utf8.count <= maxFileBytes else {
                return "Criar arquivo bloqueado: o conteúdo passa de 1 MB."
            }
        case .runCommand:
            let command = action.command.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !command.isEmpty else { return "Rodar comando bloqueado: o comando veio vazio." }
            guard command.count <= maxCommandLength else {
                return "Rodar comando bloqueado: o comando passa de \(maxCommandLength) caracteres."
            }
        }
        return nil
    }

    /// Caminho relativo que não sai da pasta: sem barra no começo, sem `~` e sem `..`.
    static func isInside(_ path: String) -> Bool {
        let parts = path.split(separator: "/", omittingEmptySubsequences: true)
        guard !path.isEmpty, !path.hasPrefix("/"), !path.hasPrefix("~"), !parts.isEmpty else { return false }
        return !parts.contains("..") && !path.contains("\0")
    }

    static let maxFileBytes = 1_000_000
    static let maxCommandLength = 4_000
}
