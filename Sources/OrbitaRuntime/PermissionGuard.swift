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
        guard manifest.outputs.contains(kind) else {
            return "Saída “\(kind.rawValue)” bloqueada: não está nas saídas do manifesto."
        }
        if let required = kind.requiredPermission, !manifest.permissions.contains(required) {
            return "Saída “\(kind.rawValue)” bloqueada: falta a permissão “\(required.rawValue)”."
        }
        return nil
    }
}
