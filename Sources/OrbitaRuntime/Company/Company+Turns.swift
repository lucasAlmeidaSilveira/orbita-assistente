import Foundation
import OrbitaCore
import OrbitaProviders

/// Os turnos dos agentes. Um agente roda um turno por vez, e o turno leva todas as pendências
/// dele que podem rodar agora: com o expediente desligado, só as da conversa direta.
extension Company {
    /// Acorda quem tem pendência que pode rodar agora.
    func wakeWaiting() async {
        let waiting = (try? await database.pendings.waiting()) ?? []
        for agent in Set(waiting.filter(isEligible).map(\.agent)) { wake(agent) }
    }

    /// Põe o agente para trabalhar, se ele não estiver num turno. Quem já está olha de novo as
    /// pendências antes de parar.
    func wake(_ agent: AgentID) {
        guard agents.contains(where: { $0.id == agent }) else { return }
        guard workers[agent] == nil else {
            rewake.insert(agent)
            return
        }
        let id = UUID()
        workers[agent] = (id, Task { [weak self] in await self?.work(agent, worker: id) })
    }

    private func isCurrent(_ worker: UUID, of agent: AgentID) -> Bool {
        workers[agent]?.id == worker && !Task.isCancelled
    }

    private func work(_ agentID: AgentID, worker: UUID) async {
        var announced = false
        while isCurrent(worker, of: agentID) {
            rewake.remove(agentID)
            let waiting = ((try? await database.pendings.waiting(for: agentID)) ?? []).filter(isEligible)
            guard isCurrent(worker, of: agentID) else { return }
            guard !waiting.isEmpty, let agent = agents.first(where: { $0.id == agentID }) else {
                // Chegou pendência enquanto o banco respondia: a lista lida pode ser de antes dela.
                if rewake.contains(agentID) { continue }
                break
            }
            if !announced {
                announced = true
                await broadcastSnapshot()
                for conversation in Set(waiting.map(\.conversationID)) { await broadcastConversation(conversation) }
            }
            await runTurn(of: agent, pendings: waiting, worker: worker)
        }
        guard workers[agentID]?.id == worker else { return }
        workers[agentID] = nil
        guard announced else { return }
        await broadcastSnapshot()
        if let conversation = try? await database.conversations.all().first(where: { $0.agent == agentID }) {
            await broadcastConversation(conversation.id)
        }
    }

    private func runTurn(of agent: Agent, pendings: [Pending], worker: UUID) async {
        let startedAt = now()
        var contexts: [TurnAssembler.ConversationContext] = []
        var seen: Set<UUID> = []
        for pending in pendings where seen.insert(pending.conversationID).inserted {
            guard let conversation = try? await database.conversations.get(pending.conversationID) else { continue }
            let messages = (try? await database.conversations.messages(of: conversation.id, limit: Self.historyLimit)) ?? []
            contexts.append(TurnAssembler.ConversationContext(conversation: conversation, messages: messages))
        }
        guard isCurrent(worker, of: agent.id) else { return }
        let prompt = assembler.agentTurn(
            agent: agent, team: agents, manual: manual, pendings: pendings, conversations: contexts, now: startedAt
        )
        let request = CompletionRequest(
            model: agent.model.model, system: prompt.system, systemSuffix: prompt.suffix, user: prompt.user,
            schema: TurnOutput.jsonSchema, effort: agent.model.effort, timeout: Self.turnTimeout
        )
        let result: Result<Completion<TurnOutput>, any Error>
        do {
            result = .success(try await metered(account: agent.id, purpose: .chat).complete(request, returning: TurnOutput.self))
        } catch {
            result = .failure(error)
        }

        await beginChange()
        defer { endChange() }
        // O agente foi apagado (ou o Helper está encerrando) enquanto o modelo respondia.
        guard isCurrent(worker, of: agent.id) else { return }
        if case .failure(let error) = result, error is CancellationError { return }
        await finishTurn(
            of: agent.id, pendings: pendings, conversations: contexts.map(\.conversation), refs: prompt.conversations,
            model: agent.model.model, startedAt: startedAt, result: result
        )
    }

    /// Confere e aplica cada item da saída. O que não vale é recusado com o motivo, que fica no
    /// registro do turno; o resto segue.
    private func finishTurn(
        of agentID: AgentID, pendings: [Pending], conversations: [Conversation], refs: [String: UUID],
        model: String, startedAt: Date, result: Result<Completion<TurnOutput>, any Error>
    ) async {
        let turnID = UUID()
        let planet = agents.first { $0.id == agentID }?.planet ?? agentID.rawValue
        var rejections: [String] = []
        var outcome = AgentTurn.Outcome.ok
        var usage = UsageTotals()
        var touched = Set(conversations.map(\.id))

        switch result {
        case .success(let completion):
            usage = UsageTotals(
                calls: 1, inputTokens: completion.inputTokens, cacheReadTokens: completion.cacheReadTokens,
                cacheWriteTokens: completion.cacheWriteTokens, outputTokens: completion.outputTokens
            )
            var answered: Set<UUID> = []
            for item in completion.output.messages {
                let ref = item.conversation.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                guard let conversation = refs[ref] else {
                    rejections.append("Mensagem para “\(item.conversation)”: essa conversa não veio neste turno.")
                    continue
                }
                var text = item.text.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !text.isEmpty else {
                    rejections.append("Mensagem vazia para \(ref).")
                    continue
                }
                if text.count > ConversationMessage.maxText {
                    text = String(text.prefix(ConversationMessage.maxText - 1)) + "…"
                    rejections.append("Mensagem para \(ref) cortada em \(ConversationMessage.maxText) caracteres.")
                }
                var mentions: [AgentID] = []
                for name in item.mentions {
                    if let colleague = agent(named: name), colleague.id != agentID {
                        if !mentions.contains(colleague.id) { mentions.append(colleague.id) }
                    } else {
                        rejections.append("Menção a “\(name)”: não é um colega.")
                    }
                }
                do {
                    try await database.conversations.append(ConversationMessage(
                        conversationID: conversation, author: .agent(agentID), text: text, mentions: mentions,
                        turnID: turnID, createdAt: now()
                    ))
                    answered.insert(conversation)
                } catch {
                    rejections.append("Mensagem para \(ref) não pôde ser gravada.")
                }
            }
            if let memory = completion.output.memory?.trimmingCharacters(in: .whitespacesAndNewlines) {
                if memory.count > Agent.maxMemory {
                    rejections.append("Memória com mais de \(Agent.maxMemory) caracteres: ficou a anterior.")
                } else if var current = agents.first(where: { $0.id == agentID }), current.memory != memory {
                    // A memória é do agente: gravá-la não sobe a versão da ficha, que é do usuário.
                    current.memory = memory
                    do {
                        try await database.agents.upsert(current)
                        if let index = agents.firstIndex(where: { $0.id == agentID }) { agents[index] = current }
                    } catch {
                        rejections.append("A memória não pôde ser gravada.")
                    }
                }
            }
            // O usuário perguntou e ficou sem resposta: a conversa diz isso, em vez de ficar muda.
            for conversation in Set(pendings.filter(\.isDirect).map(\.conversationID)).subtracting(answered) {
                await notice("\(planet) terminou o turno sem responder aqui.", in: conversation, isError: true, turn: turnID)
            }
            failures[agentID] = nil
        case .failure(let error):
            let reason = Self.text(of: error)
            outcome = .failed(reason)
            failures[agentID] = reason
            for conversation in Set(pendings.map(\.conversationID)) {
                await notice(reason, in: conversation, isError: true, turn: turnID)
                touched.insert(conversation)
            }
            Self.log.error("Turno falhou: \(String(describing: type(of: error)), privacy: .public)")
        }

        // As pendências saem mesmo quando o turno falha: tentar de novo sozinho repetiria a falha
        // sem ninguém pedir. O usuário vê o motivo na conversa e manda de novo.
        do {
            try await database.pendings.consume(pendings.map(\.id), by: turnID)
            try await database.turns.insert(AgentTurn(
                id: turnID, agent: agentID, pendings: pendings.map(\.id), model: model, startedAt: startedAt,
                endedAt: now(), outcome: outcome, rejections: rejections, usage: usage
            ))
        } catch {
            Self.log.error("Turno não pôde ser registrado: \(String(describing: type(of: error)), privacy: .public)")
            // Sem consumir, o mesmo turno rodaria para sempre: o agente para até a próxima pendência.
            workers[agentID]?.task.cancel()
        }
        for conversation in touched { await broadcastConversation(conversation) }
        await broadcastSnapshot()
    }
}
