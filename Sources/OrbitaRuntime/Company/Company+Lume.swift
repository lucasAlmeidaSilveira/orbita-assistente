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
                pending: snapshot.proposals,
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
                if case .agent(let name) = turn.read, round < Self.lumeRounds {
                    let key = AgentID(planet: name).rawValue
                    if read.insert(key).inserted {
                        readings.append(agent(named: name).map(assembler.reading(of:)) ?? assembler.missingReading(name))
                        continue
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
                    try await add(proposal(for: action, in: conversation, author: .lume), turn: turnID)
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
