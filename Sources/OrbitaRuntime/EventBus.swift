import Foundation
import OrbitaCore

/// Barramento de eventos: guarda as trajetórias e entrega cada evento só aos agentes que o assinam.
public actor EventBus {
    private var inboxes: [AgentID: AsyncStream<OrbitEvent>.Continuation] = [:]
    private var routes: [Trajectory] = []
    private var tap: Tap?
    private var hold: Hold?

    /// Vê todo evento publicado antes dos agentes. É por onde as tarefas viram `TaskItem`.
    public typealias Tap = @Sendable (OrbitEvent) async -> Void
    /// Recebe o evento de uma trajetória com entrega agrupada, em vez da caixa de entrada.
    public typealias Hold = @Sendable (Trajectory, OrbitEvent) async -> Void

    public init() {}

    /// Abre a caixa de entrada do agente, sem teto: nenhum evento é descartado enquanto ele decide.
    /// Uma nova assinatura encerra a anterior.
    public func subscribe(_ agent: AgentID) -> AsyncStream<OrbitEvent> {
        inboxes[agent]?.finish()
        let (stream, inbox) = AsyncStream.makeStream(of: OrbitEvent.self, bufferingPolicy: .unbounded)
        inboxes[agent] = inbox
        return stream
    }

    public func unsubscribe(_ agent: AgentID) {
        inboxes.removeValue(forKey: agent)?.finish()
    }

    public func setTap(_ tap: Tap?) {
        self.tap = tap
    }

    public func setHold(_ hold: Hold?) {
        self.hold = hold
    }

    /// Entrega o evento aos destinos das trajetórias que o aceitam, uma vez por agente.
    /// Com `only`, a trajetória continua valendo, mas só esses agentes recebem: é como as
    /// mensagens do WhatsApp chegam, já filtradas por quem cada agente escuta.
    /// Trajetória com entrega agrupada passa o evento a `hold`, que o entrega na hora marcada.
    public func publish(_ event: OrbitEvent, only agents: Set<AgentID>? = nil) async {
        await tap?(event)
        var delivered = Set<AgentID>()
        // As rotas de agora: a fila pode mudar enquanto `hold` grava.
        let current = routes
        for route in current where route.accepts(event) {
            if let agents, !agents.contains(route.to) { continue }
            guard delivered.insert(route.to).inserted else { continue }
            if case .batched = route.delivery, let hold {
                await hold(route, event)
            } else {
                enqueue(event, for: route.to)
            }
        }
    }

    /// Entrega direta, sem trajetória: usada pelo scheduler, cujo tique pertence a um só agente.
    public func deliver(_ event: OrbitEvent, to agent: AgentID) {
        enqueue(event, for: agent)
    }

    private func enqueue(_ event: OrbitEvent, for agent: AgentID) {
        inboxes[agent]?.yield(event)
    }

    public func setRoutes(_ routes: [Trajectory]) {
        self.routes = routes
    }

    public func isSubscribed(_ agent: AgentID) -> Bool {
        inboxes[agent] != nil
    }
}
