import Foundation
import OrbitaCore
import OrbitaProviders

/// O Lume: recepção e RH. Responde sempre, com o expediente ligado ou não. Cada resposta são até
/// `lumeRounds` chamadas: numa rodada ele pode pedir a ficha de um agente, que volta na seguinte.
/// O que ele propõe vira cartão e só vale com o Aprovar.
extension Company {
    /// Começa a resposta à conversa como ela está. Uma mensagem nova do usuário no meio de uma
    /// resposta cancela a anterior: a nova lê as duas falas.
    func startLume(in conversation: Conversation) {
        lumeWork?.task.cancel()
        let id = UUID()
        lumeWork = (id, Task { [weak self] in await self?.runLume(id, in: conversation) })
    }

    private func isCurrentLume(_ id: UUID) -> Bool {
        lumeWork?.id == id && !Task.isCancelled
    }

    private func runLume(_ id: UUID, in conversation: Conversation) async {
        let model = ModelCatalog.lume
        let lume = metered(account: .lume, purpose: .lume)
        var readings: [String] = []
        var read: Set<String> = []
        var result: Result<ReceptionTurn, any Error> = .failure(CancellationError())

        for round in 1...Self.lumeRounds {
            let messages = (try? await database.conversations.messages(of: conversation.id, limit: Self.lumeHistoryLimit)) ?? []
            let proposals = (try? await database.proposals.all(of: conversation.id)) ?? []
            let snapshot = await snapshot()
            guard isCurrentLume(id) else { return }
            let prompt = assembler.reception(
                team: agents, activity: snapshot.activity, manual: manual, shiftIsOn: shiftIsOn,
                pending: snapshot.proposals, demands: snapshot.demands,
                conversation: TurnAssembler.ConversationContext(conversation: conversation, messages: messages, proposals: proposals),
                readings: readings, now: now()
            )
            let request = CompletionRequest(
                model: model.model, system: prompt.system, user: prompt.user, schema: ReceptionTurn.jsonSchema,
                effort: model.effort, timeout: ClaudeCodeTimeouts.lume
            )
            do {
                let turn = try await lume.complete(request, returning: ReceptionTurn.self).output
                guard isCurrentLume(id) else { return }
                // A leitura não usa o modelo: a ficha sai do estado de agora. Repetida ou na última
                // rodada, vale a resposta que veio.
                if round < Self.lumeRounds {
                    switch turn.read {
                    case .none:
                        break
                    case .agent(let name):
                        if read.insert("agente:" + AgentID(planet: name).rawValue).inserted {
                            readings.append(agent(named: name).map(assembler.reading(of:)) ?? assembler.missingReading(name))
                            continue
                        }
                    case .demand(let ref):
                        if read.insert("demanda:" + ref.lowercased()).inserted {
                            readings.append(await reading(ofDemand: ref))
                            continue
                        }
                    }
                }
                result = .success(turn)
            } catch {
                result = .failure(error)
            }
            break
        }

        await beginChange()
        defer { endChange() }
        // "Nova conversa" ou outra mensagem chegou enquanto ele respondia.
        guard isCurrentLume(id) else { return }
        await finishLume(in: conversation.id, result: result)
    }

    /// A demanda com as últimas mensagens da conversa dela. Não usa o modelo.
    private func reading(ofDemand ref: String) async -> String {
        guard let demand = await demand(ref: ref),
              let conversation = try? await database.conversations.get(demand.conversationID) else {
            return assembler.missingDemand(ref)
        }
        let messages = (try? await database.conversations.messages(of: conversation.id, limit: Self.historyLimit)) ?? []
        let proposals = (try? await database.proposals.all(of: conversation.id)) ?? []
        return assembler.reading(
            of: demand, conversation: TurnAssembler.ConversationContext(conversation: conversation, messages: messages, proposals: proposals),
            team: agents
        )
    }

    /// As ações de demanda do Lume valem na hora: é o usuário que está pedindo, e ele pode sempre.
    /// O que foi feito (ou por que não deu) fica como aviso na conversa com o Lume.
    private func perform(_ action: ReceptionTurn.Action, in conversation: UUID, turn: UUID) async {
        do {
            switch action {
            case .createDemand(let title, let details, let priority, let who):
                var assignee: AgentID?
                let who = who.trimmingCharacters(in: .whitespacesAndNewlines)
                if !who.isEmpty, who != TurnOutput.nobody {
                    guard let found = agent(named: who) else {
                        throw DemandProblem(text: "não existe agente chamado “\(who)”.")
                    }
                    assignee = found.id
                }
                let (demand, created) = try await createDemand(
                    title: title, details: details, priority: priority, assignee: assignee, by: .lume, turn: turn
                )
                let owner = assignee.map { "responsável \(name(of: .agent($0)))" } ?? "sem responsável"
                await notice(
                    "Demanda \(demand.ref) criada: “\(demand.title)” · prioridade \(priority.label.lowercased()) · \(owner).",
                    in: conversation, turn: turn
                )
                await broadcastConversation(created.id)
            case .updateDemand(let update):
                guard let demand = await demand(ref: update.demand) else {
                    throw DemandProblem(text: "não existe demanda “\(update.demand)”.")
                }
                var change = DemandChange(priority: update.priority, state: update.state)
                switch update.assignee {
                case .keep: break
                case .none: change.assignee = .none
                case .named(let name):
                    guard let found = agent(named: name) else { throw DemandProblem(text: "não existe agente chamado “\(name)”.") }
                    change.assignee = .agent(found.id)
                }
                let edited = try await changeDemand(demand, change, by: .lume, turn: turn)
                let parts = Self.changes(from: demand, to: edited) { self.name(of: .agent($0)) }
                await notice(
                    parts.isEmpty ? "Demanda \(demand.ref): nada mudou." : "Demanda \(demand.ref) · \(parts.joined(separator: " · ")).",
                    in: conversation, turn: turn
                )
                await broadcastConversation(demand.conversationID)
            case .createAgent, .editAgent, .editManual:
                break
            }
        } catch {
            await notice("A demanda não foi gravada: \(Self.text(of: error))", in: conversation, isError: true, turn: turn)
        }
    }

    private func finishLume(in conversation: UUID, result: Result<ReceptionTurn, any Error>) async {
        let turnID = UUID()
        switch result {
        case .success(let turn):
            let actions = Array(turn.actions.prefix(Self.lumeActions))
            var reply = turn.reply.trimmingCharacters(in: .whitespacesAndNewlines)
            if reply.count > ConversationMessage.maxText {
                reply = String(reply.prefix(ConversationMessage.maxText - 1)) + "…"
            }
            if reply.isEmpty, actions.isEmpty { reply = "(sem texto na resposta)" }
            do {
                if !reply.isEmpty {
                    try await database.conversations.append(ConversationMessage(
                        conversationID: conversation, author: .lume, text: reply, turnID: turnID, createdAt: now()
                    ))
                }
                for action in actions {
                    if let proposal = proposal(for: action, in: conversation, author: .lume) {
                        try await add(proposal, turn: turnID)
                    } else {
                        await perform(action, in: conversation, turn: turnID)
                    }
                }
            } catch {
                Self.log.error("Resposta do Lume não pôde ser gravada: \(String(describing: type(of: error)), privacy: .public)")
                await notice("A resposta do Lume não pôde ser gravada.", in: conversation, isError: true, turn: turnID)
            }
        case .failure(let error):
            guard !(error is CancellationError) else { break }
            Self.log.error("Lume falhou: \(String(describing: type(of: error)), privacy: .public)")
            await notice(Self.text(of: error), in: conversation, isError: true, turn: turnID)
        }
        // Só agora ele deixa de "responder": quem lê a conversa antes disso veria a resposta pela metade.
        lumeWork = nil
        await broadcastConversation(conversation)
        await broadcastSnapshot()
    }
}
