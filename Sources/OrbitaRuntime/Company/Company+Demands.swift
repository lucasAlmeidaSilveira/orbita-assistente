import Foundation
import OrbitaCore

/// As demandas: o quadro de trabalho. Criar e comentar é livre; priorizar, atribuir, concluir e
/// descartar pedem a habilidade Coordenar, conferida aqui (o usuário e o Lume, que age por ele,
/// podem sempre; o responsável muda o estado da própria).
extension Company {
    /// Quantas demandas, abertas e fechadas, a tela Demandas recebe.
    static let demandListLimit = 200

    struct DemandProblem: Error, LocalizedError {
        let text: String
        var errorDescription: String? { text }
    }

    func isCoordinator(_ author: Author) -> Bool {
        switch author {
        // `.system` é o próprio Helper, como no Aprovar que ele dá sozinho: nenhum turno fala por ele.
        case .user, .lume, .system: true
        case .agent(let id): agents.first { $0.id == id }?.skills.contains(.coordinate) ?? false
        }
    }

    var coordinators: [AgentID] {
        agents.filter { $0.skills.contains(.coordinate) }.map(\.id)
    }

    /// A demanda com essa referência (`d12`), aberta ou fechada.
    func demand(ref: String) async -> Demand? {
        let text = ref.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard text.hasPrefix("d"), let number = Int(text.dropFirst()) else { return nil }
        return try? await database.demands.get(number: number)
    }

    /// Cria a demanda com a conversa dela e avisa quem deve: o responsável, ou, sem responsável,
    /// quem tem Coordenar. Quem criou não é avisado do que ele mesmo fez.
    ///
    /// `adopting`: uma conversa de equipe sem demanda que passa a ser a dela, em vez de abrir outra
    /// (o assunto que virou trabalho continua onde estava).
    @discardableResult
    func createDemand(
        title: String, details: String, priority: Demand.Priority, assignee: AgentID?, by author: Author,
        quote: DemandQuote? = nil, adopting: Conversation? = nil, turn: UUID? = nil
    ) async throws -> (Demand, Conversation) {
        let title = title.trimmingCharacters(in: .whitespacesAndNewlines)
        let details = details.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty else { throw DemandProblem(text: "A demanda precisa de um título.") }
        guard title.count <= Demand.maxTitle else { throw DemandProblem(text: "O título passa de \(Demand.maxTitle) caracteres.") }
        guard details.count <= Demand.maxDetails else {
            throw DemandProblem(text: "A descrição passa de \(UsageMeter.grouped(Demand.maxDetails)) caracteres.")
        }
        if let assignee, !agents.contains(where: { $0.id == assignee }) { throw DemandProblem(text: Self.unknownAgent) }
        if let adopting, !adopting.isTeam || adopting.demandID != nil {
            throw DemandProblem(text: "A conversa \(adopting.ref) não pode virar a da demanda: só uma conversa de equipe sem demanda.")
        }

        var participants: [AgentID] = adopting?.participants ?? []
        if case .agent(let id) = author, !participants.contains(id) { participants.append(id) }
        if let assignee, !participants.contains(assignee) { participants.append(assignee) }
        let demandID = UUID()
        var conversation = adopting ?? Conversation(
            kind: .team(topic: String(title.prefix(Conversation.maxTopic))), openedBy: author, createdAt: now()
        )
        conversation.participants = participants
        conversation.demandID = demandID
        let draft = Demand(
            id: demandID, title: title, details: details, origin: author, priority: priority, assignee: assignee,
            conversationID: conversation.id, quote: quote, createdAt: now()
        )
        let (demand, created) = adopting == nil
            ? try await database.demands.create(draft, conversation: conversation)
            : try await database.demands.create(draft, adopting: conversation)
        let owner = assignee.map { "responsável \(name(of: .agent($0)))" } ?? "sem responsável"
        await notice(
            "Demanda \(demand.ref) aberta \(by(author)) · prioridade \(priority.label.lowercased()) · \(owner).",
            in: created.id, turn: turn
        )
        // A descrição é de quem criou: entra como fala dele, não como aviso do Órbita.
        if !details.isEmpty {
            try await database.conversations.append(ConversationMessage(
                conversationID: created.id, author: author, text: details, turnID: turn, createdAt: now()
            ))
        }
        if let assignee {
            try await tell(assignee, .demandAssigned(demand: demand.id, conversation: created.id), unless: author)
        } else {
            for coordinator in coordinators {
                try await tell(coordinator, .newDemand(demand: demand.id, conversation: created.id), unless: author)
            }
        }
        return (demand, created)
    }

    /// Grava a pendência e acorda o agente, a não ser que tenha sido ele mesmo quem agiu.
    func tell(_ agent: AgentID, _ reason: Pending.Reason, unless author: Author) async throws {
        guard author != .agent(agent), agents.contains(where: { $0.id == agent }) else { return }
        try await database.pendings.insert(Pending(agent: agent, reason: reason, createdAt: now()))
        wake(agent)
    }

    /// Por que `author` não pode fazer esta mudança; `nil` quando pode.
    func refusal(of change: DemandChange, to demand: Demand, by author: Author) -> String? {
        guard change.coordinates, !isCoordinator(author) else { return nil }
        let own: Set<Demand.State> = [.queued, .inProgress, .needsYou, .done]
        if case .agent(let id) = author, demand.assignee == id, change.priority == nil, change.assignee == .keep,
           let state = change.state, own.contains(state) {
            return nil
        }
        return "Só quem tem a habilidade Coordenar muda prioridade, responsável e estado de demanda de outro; "
            + "o responsável muda o estado da própria (na fila, em andamento, pede você ou concluída)."
    }

    /// Muda a demanda, se `author` pode, e avisa o responsável (o novo, e o que deixou de ser).
    /// Devolve a demanda como ficou; lança `DemandProblem` com o motivo quando a mudança não vale.
    @discardableResult
    func changeDemand(_ demand: Demand, _ change: DemandChange, by author: Author, turn: UUID? = nil) async throws -> Demand {
        if let refusal = refusal(of: change, to: demand, by: author) { throw DemandProblem(text: refusal) }
        if case .agent(let id) = change.assignee, !agents.contains(where: { $0.id == id }) {
            throw DemandProblem(text: Self.unknownAgent)
        }
        var edited = demand
        if let problem = edited.apply(change, at: now()) { throw DemandProblem(text: problem) }
        guard edited != demand else { return demand }
        try await database.demands.update(edited)

        let parts = Self.changes(from: demand, to: edited) { self.name(of: .agent($0)) }
        await notice("Demanda \(edited.ref) · \(parts.joined(separator: " · ")) · \(by(author)).", in: edited.conversationID, turn: turn)
        await progress(in: edited.conversationID)
        // As liberações de código são de quem tem parte numa demanda aberta: fechar a demanda as
        // encerra. Trocar o responsável não: cada parte continua com quem a faz.
        if !edited.state.isOpen {
            await endGrants(of: edited, because: "a demanda foi \(edited.state == .done ? "concluída" : "descartada")")
        }

        if edited.assignee != demand.assignee {
            if let assignee = edited.assignee {
                try await tell(assignee, .demandAssigned(demand: edited.id, conversation: edited.conversationID), unless: author)
            }
            if let previous = demand.assignee {
                try await tell(previous, .demandChanged(demand: edited.id, conversation: edited.conversationID), unless: author)
            }
            if edited.state == .new {
                for coordinator in coordinators where coordinator != demand.assignee {
                    try await tell(coordinator, .newDemand(demand: edited.id, conversation: edited.conversationID), unless: author)
                }
            }
        } else if let assignee = edited.assignee {
            try await tell(assignee, .demandChanged(demand: edited.id, conversation: edited.conversationID), unless: author)
        }
        return edited
    }

    /// O que mudou de uma demanda para a outra, uma parte por campo.
    static func changes(from old: Demand, to new: Demand, name: (AgentID) -> String) -> [String] {
        var parts: [String] = []
        if new.title != old.title { parts.append("título novo") }
        if new.details != old.details { parts.append("descrição nova") }
        if new.priority != old.priority {
            parts.append("prioridade \(old.priority.label.lowercased()) → \(new.priority.label.lowercased())")
        }
        if new.assignee != old.assignee {
            parts.append(new.assignee.map { "responsável \(name($0))" } ?? "sem responsável")
        }
        if new.state != old.state { parts.append("estado \(old.state.label.lowercased()) → \(new.state.label.lowercased())") }
        return parts
    }

    // MARK: Pedidos da tela

    func createDemand(_ draft: DemandDraft) async throws -> CompanyResponse {
        do {
            let (_, conversation) = try await createDemand(
                title: draft.title, details: draft.details, priority: draft.priority, assignee: draft.assignee, by: .user
            )
            await broadcastSnapshot()
            return .conversation(try await detail(of: conversation))
        } catch let problem as DemandProblem {
            return .failure(message: problem.text)
        }
    }

    func updateDemand(_ id: UUID, _ change: DemandChange) async throws -> CompanyResponse {
        guard let demand = try await database.demands.get(id) else { return .failure(message: "Essa demanda não existe mais.") }
        do {
            let edited = try await changeDemand(demand, change, by: .user)
            // A mudança do usuário na demanda destrava a conversa dela, como uma fala dele.
            if edited != demand { await unlock(edited.conversationID) }
        } catch let problem as DemandProblem {
            return .failure(message: problem.text)
        }
        await broadcastConversation(demand.conversationID)
        let snapshot = await snapshot()
        broadcast(.snapshot(snapshot))
        return .snapshot(snapshot)
    }

    /// O agente saiu da equipe: as demandas abertas dele voltam a ficar sem responsável.
    func releaseDemands(of agent: Agent) async {
        for demand in (try? await database.demands.open()) ?? [] where demand.assignee == agent.id {
            var edited = demand
            guard edited.apply(DemandChange(assignee: .none), at: now()) == nil else { continue }
            try? await database.demands.update(edited)
            await notice(
                "Demanda \(edited.ref) · sem responsável · \(agent.planet) saiu da equipe.", in: edited.conversationID
            )
            for coordinator in coordinators where coordinator != agent.id {
                try? await tell(coordinator, .newDemand(demand: edited.id, conversation: edited.conversationID), unless: .system)
            }
        }
    }
}
