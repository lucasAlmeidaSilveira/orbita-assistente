import Foundation
import OrbitaConnectors
import OrbitaCore
import OrbitaProviders
import OrbitaStore

/// O que as ligações entre planetas pedem ao runtime: condição no prompt, entrega agrupada e
/// atividade do dia (fase 5, D3 e decisões 4, 5 e 10).
extension RuntimeService {
    // MARK: Condição

    /// A condição da trajetória por onde o evento chegou ao agente. Uma origem liga a um destino
    /// uma vez só (`TrajectoryRules`), então o emissor diz qual é.
    func condition(for event: OrbitEvent, at agent: AgentID) -> TrajectoryCondition? {
        guard let route = trajectories.first(where: { $0.from == event.emitter && $0.to == agent && $0.carries.contains(event.kind) }),
              let rule = route.condition else { return nil }
        return TrajectoryCondition(rule: rule, origin: TrajectoryRules(agents: agents).name(of: route.from))
    }

    // MARK: Tique com dados

    static let periodDays = 7.0
    static let periodLimit = 60

    /// O que um agente agendado lê num tique: as mensagens das conversas que ele escuta que chegaram
    /// ao Mac desde a última vez que decidiu (no máximo 7 dias atrás), as 60 mais recentes. Conta a
    /// chegada, não o envio: o que foi entregue com atraso entra no resumo seguinte, e não some. Sem isso o tique chegava
    /// vazio e o modelo não tinha o que resumir. `nil` para quem não é agendado ou não lê mensagens.
    func period(for manifest: AgentManifest, tick event: OrbitEvent) async -> PromptContext.Period? {
        guard case .tick = event.payload, manifest.permissions.contains(.readMessages),
              manifest.sources.contains(where: { $0.source == .whatsapp }) else { return nil }
        switch manifest.trigger {
        case .schedule, .continuous: break
        case .event, .manual: return nil
        }
        let filter = ListenFilter(manifest.filters, blocked: blockedContacts())
        var chats: [ContactID] = []
        for case .chat(let chat) in manifest.filters where filter.listens(to: chat) && !chats.contains(chat) {
            chats.append(chat)
        }
        let floor = event.createdAt.addingTimeInterval(-Self.periodDays * 86_400)
        let since = max(await lastRun(of: manifest.id, before: event) ?? floor, floor)
        let stored = (try? await database.messages.messages(in: chats, arrivedSince: since, limit: Self.periodLimit * 4)) ?? []
        // O filtro de agora vale para o período todo: quem deixou de ser escutado não entra.
        let kept = stored
            .filter { $0.isMine ? filter.listens(to: $0.message.chat) : filter.allows($0.message) }
            .suffix(Self.periodLimit)
        return PromptContext.Period(since: since, messages: kept.map(\.message), incoming: kept.filter { !$0.isMine }.count)
    }

    /// O provedor do agente. O planeta com ferramentas roda sempre pelo Claude Code, mesmo com a
    /// chave escolhida, e a parada que vale para ele é a do Claude Code.
    func provider(for manifest: AgentManifest) -> (any LLMProvider)? {
        if manifest.usesTools {
            return anthropicAccess?.toolRunner ?? providers[.anthropic]
        }
        return providers[manifest.model.provider]
    }

    /// O tique de uma mensagem no chat do agente.
    static func isChat(_ event: OrbitEvent) -> Bool {
        guard event.emitter == .user, case .tick(let tick) = event.payload else { return false }
        return tick.label == AgentRunner.chatLabel && tick.request != nil
    }

    /// As mensagens que o agente com `readMessages` e a fonte WhatsApp lê: as das conversas que ele
    /// escuta, pelo filtro de agora, que chegaram nos últimos 7 dias, até `limit`.
    private func listenedMessages(for manifest: AgentManifest, at moment: Date, limit: Int) async -> [MessageStore.Stored]? {
        guard manifest.permissions.contains(.readMessages),
              manifest.sources.contains(where: { $0.source == .whatsapp }) else { return nil }
        let filter = ListenFilter(manifest.filters, blocked: blockedContacts())
        var chats: [ContactID] = []
        for case .chat(let chat) in manifest.filters where filter.listens(to: chat) && !chats.contains(chat) {
            chats.append(chat)
        }
        let since = moment.addingTimeInterval(-Self.periodDays * 86_400)
        let stored = (try? await database.messages.messages(in: chats, arrivedSince: since, limit: limit)) ?? []
        return stored.filter { $0.isMine ? filter.listens(to: $0.message.chat) : filter.allows($0.message) }
    }

    /// No chat, o agente que lê mensagens vê as dos últimos 7 dias das conversas dele (as 60 mais
    /// recentes), como o tique de quem é agendado.
    func chatPeriod(for manifest: AgentManifest, at moment: Date) async -> PromptContext.Period? {
        guard let kept = await listenedMessages(for: manifest, at: moment, limit: Self.periodLimit * 4)?.suffix(Self.periodLimit) else {
            return nil
        }
        return PromptContext.Period(
            since: moment.addingTimeInterval(-Self.periodDays * 86_400),
            messages: kept.map(\.message), incoming: kept.filter { !$0.isMine }.count
        )
    }

    /// O planeta com ferramentas que lê mensagens recebe as conversas dele dos últimos 7 dias em
    /// arquivos (até 200 por conversa, `ToolRunSetup.perChatLimit`).
    func toolMessages(for manifest: AgentManifest, at moment: Date) async -> [IncomingMessage] {
        (await listenedMessages(for: manifest, at: moment, limit: Self.toolMessageLimit) ?? []).map(\.message)
    }

    static let toolMessageLimit = 2_000

    /// Quando o agente rodou pela última vez com resultado: a hora do tique da última decisão dele
    /// que não falhou. Falha não conta (as mensagens daquele período ainda não foram vistas), nem
    /// os avisos que o próprio Órbita põe no log.
    private func lastRun(of agent: AgentID, before event: OrbitEvent) async -> Date? {
        let recent = (try? await database.decisions.query(DecisionQuery(agents: [agent], limit: 20))) ?? []
        guard let last = recent.first(where: { decision in
            decision.verdict != .failed && decision.input != event.id && !decision.isSystemNotice
        }) else { return nil }
        // A hora do tique, não a da resposta: mensagem que chegou enquanto o modelo pensava entra no próximo.
        let input = try? await database.events.get(last.input)
        return input?.createdAt ?? last.createdAt
    }

    // MARK: Publicação

    /// Toda publicação passa aqui (o `tap` do barramento). A saída de agente fica marcada como
    /// publicada: a atividade do dia e o teste no histórico não contam o que ficou num pedido ou
    /// com o agente em Observar. Depois, ela vira tarefa ou prompt.
    func didPublish(_ event: OrbitEvent) async {
        if case .agent = event.emitter {
            do {
                try await database.events.markPublished(event.id, at: now())
            } catch {
                Self.log.error("Publicação não marcada: \(String(describing: type(of: error)), privacy: .public)")
            }
        }
        await materialize(event)
    }

    // MARK: Entrega agrupada

    /// A primeira marca do relógio depois de `date` (com 15 min: :00, :15, :30, :45), contada da
    /// meia-noite no fuso do usuário (o mesmo do log). O intervalo mínimo é de 1 minuto.
    static func deliveryTime(after date: Date, every seconds: Int, calendar: Calendar) -> Date {
        let period = Double(max(seconds, Self.minimumBatch))
        let day = calendar.startOfDay(for: date)
        let slots = (date.timeIntervalSince(day) / period).rounded(.down) + 1
        let next = day.addingTimeInterval(slots * period)
        let tomorrow = calendar.date(byAdding: .day, value: 1, to: day) ?? next
        return min(next, tomorrow)
    }

    static let minimumBatch = 60

    /// Guarda o evento até a próxima entrega da trajetória. Se não der para gravar, entrega na hora:
    /// atrasar sem garantia seria perder o evento. Trajetória removida não guarda nada: remover
    /// descarta a fila, inclusive o que estava sendo gravado quando ela saiu.
    func hold(_ event: OrbitEvent, on route: Trajectory) async {
        guard trajectories.contains(where: { $0.id == route.id }) else { return }
        do {
            try await database.deliveries.hold(event, trajectory: route.id, at: now())
            if !trajectories.contains(where: { $0.id == route.id }) {
                try await database.deliveries.discard(keeping: Set(trajectories.map(\.id)))
                return
            }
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
            for event in events {
                await markGenerating(delivering: event, to: route.to)
                await bus.deliver(event, to: route.to)
            }
        }
        await scheduleDeliveries()
    }

    private func deliveryDate(for route: Trajectory, oldest: Date) -> Date {
        guard case .batched(let seconds) = route.delivery else { return oldest }
        return Self.deliveryTime(after: oldest, every: seconds, calendar: calendar)
    }

    /// Dorme até a próxima entrega, em trechos de no máximo 1 minuto (acompanha mudança de relógio).
    /// Na hora, a entrega roda numa tarefa própria: ela reagenda, e reagendar cancela o timer; se
    /// rodasse dentro dele, cancelaria a si mesma e a próxima fila ficaria sem horário.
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
            guard !Task.isCancelled, let self else { return }
            Task { await self.deliverDue() }
        }
    }

    // MARK: Atividade do dia

    func flowActivity() async throws -> FlowActivity {
        let start = today().start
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
        let start = today().start
        let decisions = try await database.decisions.arrivals(at: route.to, from: route.from, kinds: route.carries, since: start)
        return .trajectoryActivity(decisions.map { TrajectoryPassage(at: $0.createdAt, text: $0.summary) })
    }
}
