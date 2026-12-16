import Foundation
import OrbitaCore

/// O Parar de uma conversa: o usuário interrompe quem pensa ou escreve nela. É o único jeito de um
/// turno não ir até o fim por vontade dele. Cancelar a tarefa encerra o `claude` que ela esperava
/// (pelo PID, no provedor), e a saída que chegar depois disso não vale.
///
/// O que esperava resposta naquela conversa é descartado, como no turno que falha: nada tenta de
/// novo sozinho, e o usuário escreve de novo se quiser. O que o agente tinha para outras conversas
/// continua, num turno novo. O que o turno já tinha feito fora do Órbita fica feito: os arquivos na
/// pasta de trabalho de uma demanda e as chamadas de API que já saíram.
extension Company {
    func stopConversation(_ id: UUID) async throws -> CompanyResponse {
        guard let conversation = try await database.conversations.get(id) else { return .failure(message: Self.unknownConversation) }
        let waiting = try await database.pendings.waiting()
        let turn = UUID()
        var touched: Set<UUID> = []
        switch conversation.kind {
        case .lume:
            // O Lume e quem ele acionou: os pedidos dele à equipe saem junto, atendidos ou ainda na espera.
            let wasAnswering = lumeWork != nil
            lumeWork?.task.cancel()
            lumeWork = nil
            let asked = waiting.filter(\.isLumeRequest)
            guard wasAnswering || !asked.isEmpty else { break }
            let stopped = try await discard(asked, turn: turn)
            for place in Set(asked.map(\.conversationID)) {
                await notice("Você parou o Lume: este pedido dele ficou sem resposta.", in: place, turn: turn)
                touched.insert(place)
            }
            let text = stopped.isEmpty ? "Você parou a resposta do Lume."
                : "Você parou o Lume: \(stopped.count == 1 ? "o pedido" : "os pedidos") a \(Self.listed(stopped)) "
                    + "\(stopped.count == 1 ? "ficou" : "ficaram") sem resposta."
            await notice(text, in: id, turn: turn)
        case .direct, .team:
            // Quem está num turno e tem o que responder aqui. A pendência guardada (o expediente
            // desligado, a conversa pausada) não é de ninguém que esteja trabalhando: fica como está.
            let here = waiting.filter { $0.conversationID == id && isEligible($0) && workers[$0.agent] != nil }
            guard !here.isEmpty else { break }
            let stopped = try await discard(here, turn: turn)
            await notice("\(Self.stoppedByUser)\(Self.listed(stopped)).", in: id, turn: turn)
            // O Lume esperava esta resposta: ele fica sabendo, e não conclui sozinho o que o usuário parou.
            let owed = here.filter(\.isLumeRequest)
            if !owed.isEmpty, let lume = try? await database.conversations.open(.lume, now: now()) {
                let names = Self.listed(agents.filter { agent in owed.contains { $0.agent == agent.id } }.map(\.planet))
                await notice("Você parou \(names) antes da resposta ao pedido do Lume.", in: lume.id, turn: turn)
                touched.insert(lume.id)
            }
        }
        for conversation in touched { await broadcastConversation(conversation) }
        await broadcastSnapshot()
        guard let detail = try await detail(of: id) else { return .failure(message: Self.unknownConversation) }
        broadcast(.conversation(detail))
        return .conversation(detail)
    }

    /// Descarta as pendências e tira do turno quem rodava alguma delas. Quem está num turno que não
    /// leva nenhuma (ela chegou depois de ele começar) segue nele. Quem saiu do turno volta a
    /// trabalhar se ainda tem o que fazer por outra conversa. Devolve os nomes de quem tinha as
    /// pendências, na ordem da equipe. Roda dentro de uma mudança.
    private func discard(_ pendings: [Pending], turn: UUID) async throws -> [String] {
        let ids = Set(pendings.map(\.id))
        let owners = agents.filter { agent in pendings.contains { $0.agent == agent.id } }
        var cut: [AgentID] = []
        for agent in owners {
            guard let worker = workers[agent.id] else { continue }
            // Sem o registro, o turno ainda está sendo montado e pode levar qualquer uma delas.
            if let running = turnPendings[agent.id], running.worker == worker.id, running.ids.isDisjoint(with: ids) { continue }
            worker.task.cancel()
            workers[agent.id] = nil
            turnPendings[agent.id] = nil
            queued[agent.id] = nil
            cut.append(agent.id)
        }
        try await database.pendings.consume(Array(ids), by: turn)
        // Nenhuma demanda fica presa na revisão que o turno parado ia dar ou responder.
        for agent in owners {
            await settleReviews(after: pendings.filter { $0.agent == agent.id }, of: agent.id, turn: turn, failure: nil, interrupted: true)
        }
        let left = ((try? await database.pendings.waiting()) ?? []).filter(isEligible)
        for agent in cut where left.contains(where: { $0.agent == agent }) { wake(agent) }
        return owners.map(\.planet)
    }

    /// "Io", "Io e Titã", "Io, Titã e Europa".
    static func listed(_ names: [String]) -> String {
        guard let last = names.last, names.count > 1 else { return names.first ?? "" }
        return names.dropLast().joined(separator: ", ") + " e " + last
    }
}
