import Foundation
import OrbitaCore

/// O que o modo Fluxo pede ao runtime: condição no prompt, entrega agrupada e atividade do dia
/// (fase 5, D3 e decisões 4, 5 e 10).
extension RuntimeService {
    // MARK: Condição

    /// A condição da trajetória por onde o evento chegou ao agente. Uma origem liga a um destino
    /// uma vez só (`TrajectoryRules`), então o emissor diz qual é.
    func condition(for event: OrbitEvent, at agent: AgentID) -> TrajectoryCondition? {
        guard let route = trajectories.first(where: { $0.from == event.emitter && $0.to == agent && $0.carries.contains(event.kind) }),
              let rule = route.condition else { return nil }
        return TrajectoryCondition(rule: rule, origin: TrajectoryRules(agents: agents).name(of: route.from))
    }

    // MARK: Entrega agrupada

    /// A primeira marca do relógio depois de `date` (com 15 min: :00, :15, :30, :45), contada da
    /// meia-noite. O intervalo mínimo é de 1 minuto.
    static func deliveryTime(after date: Date, every seconds: Int, calendar: Calendar = .current) -> Date {
        let period = Double(max(seconds, Self.minimumBatch))
        let day = calendar.startOfDay(for: date)
        let slots = (date.timeIntervalSince(day) / period).rounded(.down) + 1
        let next = day.addingTimeInterval(slots * period)
        let tomorrow = calendar.date(byAdding: .day, value: 1, to: day) ?? next
        return min(next, tomorrow)
    }

    static let minimumBatch = 60

    /// Guarda o evento até a próxima entrega da trajetória. Se não der para gravar, entrega na hora:
    /// atrasar sem garantia seria perder o evento.
    func hold(_ event: OrbitEvent, on route: Trajectory) async {
        do {
            try await database.deliveries.hold(event, trajectory: route.id, at: now())
            await scheduleDeliveries()
        } catch {
            Self.log.error("Entrega agrupada não gravou: \(String(describing: type(of: error)), privacy: .public)")
            await bus.deliver(event, to: route.to)
        }
    }

    /// Entrega o que já passou da hora: trajetória agrupada na marca do relógio, a que voltou a
    /// "Imediata" na hora. Pausada guarda a fila. Depois, agenda a próxima.
    func deliverDue() async {
        let pending = (try? await database.deliveries.pending()) ?? []
        let moment = now()
        for item in pending {
            guard let route = trajectories.first(where: { $0.id == item.trajectory }), !route.isPaused,
                  deliveryDate(for: route, oldest: item.oldest) <= moment,
                  let events = try? await database.deliveries.take(route.id) else { continue }
            for event in events { await bus.deliver(event, to: route.to) }
        }
        await scheduleDeliveries()
    }

    private func deliveryDate(for route: Trajectory, oldest: Date) -> Date {
        guard case .batched(let seconds) = route.delivery else { return oldest }
        return Self.deliveryTime(after: oldest, every: seconds)
    }

    /// Dorme até a próxima entrega, em trechos de no máximo 1 minuto (acompanha mudança de relógio).
    func scheduleDeliveries() async {
        deliveryTimer?.cancel()
        deliveryTimer = nil
        let pending = (try? await database.deliveries.pending()) ?? []
        let dates = pending.compactMap { item -> Date? in
            guard let route = trajectories.first(where: { $0.id == item.trajectory }), !route.isPaused else { return nil }
            return deliveryDate(for: route, oldest: item.oldest)
        }
        guard let next = dates.min() else { return }
        deliveryTimer = Task { [weak self, now] in
            while !Task.isCancelled {
                let wait = next.timeIntervalSince(now())
                guard wait > 0 else { break }
                do { try await Task.sleep(for: .seconds(min(wait, 60)), tolerance: .seconds(1)) } catch { return }
            }
            guard !Task.isCancelled else { return }
            await self?.deliverDue()
        }
    }

    // MARK: Atividade do dia

    func flowActivity() async throws -> FlowActivity {
        let start = Calendar.current.startOfDay(for: now())
        var counts: [Trajectory.ID: Int] = [:]
        for route in trajectories {
            counts[route.id] = try await database.decisions.arrivalCount(at: route.to, from: route.from, kinds: route.carries, since: start)
        }
        var pending: [Trajectory.ID: PendingDelivery] = [:]
        for item in try await database.deliveries.pending() {
            guard let route = trajectories.first(where: { $0.id == item.trajectory }) else { continue }
            pending[route.id] = PendingDelivery(count: item.count, deliverAt: deliveryDate(for: route, oldest: item.oldest))
        }
        return FlowActivity(trajectories: counts, outputs: try await database.events.produced(since: start), pending: pending)
    }

    func trajectoryActivity(_ id: Trajectory.ID) async throws -> RuntimeResponse {
        guard let route = trajectories.first(where: { $0.id == id }) else {
            return .failure(message: "Essa trajetória não existe mais.")
        }
        let start = Calendar.current.startOfDay(for: now())
        let decisions = try await database.decisions.arrivals(at: route.to, from: route.from, kinds: route.carries, since: start)
        return .trajectoryActivity(decisions.map { TrajectoryPassage(at: $0.createdAt, text: $0.summary) })
    }
}
