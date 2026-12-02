import Foundation
import OrbitaCore

/// Barramento de eventos: guarda as trajetórias e entrega cada evento só aos agentes que o assinam.
public actor EventBus {
    private var inboxes: [AgentID: AsyncStream<OrbitEvent>.Continuation] = [:]
    private var routes: [Trajectory] = []
    private var tap: Tap?

    /// Vê todo evento publicado antes dos agentes. É por onde as tarefas viram `TaskItem`.
    public typealias Tap = @Sendable (OrbitEvent) async -> Void

    public init() {}

    /// Abre a caixa de entrada do agente. Uma nova assinatura encerra a anterior.
    public func subscribe(_ agent: AgentID) -> AsyncStream<OrbitEvent> {
        inboxes[agent]?.finish()
        let (stream, inbox) = AsyncStream.makeStream(
            of: OrbitEvent.self,
            bufferingPolicy: .bufferingNewest(200)
        )
        inboxes[agent] = inbox
        return stream
    }

    public func unsubscribe(_ agent: AgentID) {
        inboxes.removeValue(forKey: agent)?.finish()
    }

    public func setTap(_ tap: Tap?) {
        self.tap = tap
    }

    /// Entrega o evento aos destinos das trajetórias que o aceitam, uma vez por agente.
    /// Com `only`, a trajetória continua valendo, mas só esses agentes recebem: é como as
    /// mensagens do WhatsApp chegam, já filtradas por quem cada agente escuta.
    public func publish(_ event: OrbitEvent, only agents: Set<AgentID>? = nil) async {
        await tap?(event)
        var delivered = Set<AgentID>()
        for route in routes where route.accepts(event) {
            if let agents, !agents.contains(route.to) { continue }
            if delivered.insert(route.to).inserted { inboxes[route.to]?.yield(event) }
        }
    }

    /// Entrega direta, sem trajetória: usada pelo scheduler, cujo tique pertence a um só agente.
    public func deliver(_ event: OrbitEvent, to agent: AgentID) {
        inboxes[agent]?.yield(event)
    }

    public func setRoutes(_ routes: [Trajectory]) {
        self.routes = routes
    }

    public func isSubscribed(_ agent: AgentID) -> Bool {
        inboxes[agent] != nil
    }
}
