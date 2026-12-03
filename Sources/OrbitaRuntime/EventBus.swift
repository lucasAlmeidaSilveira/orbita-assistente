import Foundation
import OrbitaCore

/// Barramento de eventos: guarda as trajetórias e entrega cada evento só aos agentes que o assinam.
public actor EventBus {
    private var inboxes: [AgentID: AsyncStream<OrbitEvent>.Continuation] = [:]
    private var routes: [Trajectory] = []
    private var tap: Tap?
    private var hold: Hold?
    /// Eventos que não couberam na caixa de entrada de cada agente desde a última conferência.
    private var dropped: [AgentID: Int] = [:]
    /// Os eventos de tarefa entre os descartados: quem cuida do andamento da tarefa precisa saber
    /// qual ficou sem decisão. São poucos; o resto só é contado.
    private var droppedTasks: [AgentID: [OrbitEvent]] = [:]

    /// Quantos eventos a caixa de entrada de um agente segura enquanto ele decide.
    public static let inboxLimit = 200

    /// Vê todo evento publicado antes dos agentes. É por onde as tarefas viram `TaskItem`.
    public typealias Tap = @Sendable (OrbitEvent) async -> Void
    /// Recebe o evento de uma trajetória com entrega agrupada, em vez da caixa de entrada.
    public typealias Hold = @Sendable (Trajectory, OrbitEvent) async -> Void

    public init() {}

    /// Abre a caixa de entrada do agente. Uma nova assinatura encerra a anterior.
    public func subscribe(_ agent: AgentID) -> AsyncStream<OrbitEvent> {
        inboxes[agent]?.finish()
        let (stream, inbox) = AsyncStream.makeStream(
            of: OrbitEvent.self,
            bufferingPolicy: .bufferingNewest(Self.inboxLimit)
        )
        inboxes[agent] = inbox
        return stream
    }

    public func unsubscribe(_ agent: AgentID) {
        inboxes.removeValue(forKey: agent)?.finish()
        dropped[agent] = nil
        droppedTasks[agent] = nil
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

    /// Com a caixa cheia, o evento mais antigo sai para o novo entrar. O que saiu não some calado:
    /// fica contado, e o agente registra no log quantos ficaram sem decisão.
    private func enqueue(_ event: OrbitEvent, for agent: AgentID) {
        guard let inbox = inboxes[agent] else { return }
        if case .dropped(let old) = inbox.yield(event) {
            dropped[agent, default: 0] += 1
            if case .task = old.payload { droppedTasks[agent, default: []].append(old) }
        }
    }

    /// Os eventos de tarefa que a caixa do agente descartou desde a última pergunta. Zera a lista.
    public func takeDroppedTasks(_ agent: AgentID) -> [OrbitEvent] {
        droppedTasks.removeValue(forKey: agent) ?? []
    }

    /// Quantos eventos a caixa do agente descartou desde a última pergunta. Zera a conta.
    public func takeDropped(_ agent: AgentID) -> Int {
        dropped.removeValue(forKey: agent) ?? 0
    }

    public func setRoutes(_ routes: [Trajectory]) {
        self.routes = routes
    }

    public func isSubscribed(_ agent: AgentID) -> Bool {
        inboxes[agent] != nil
    }
}
