import Foundation
import OrbitaCore

/// A retomada das demandas paradas. Um agente só trabalha quando algo o chama; um turno que termina
/// sem chamar ninguém, sem proposta e sem fechar a demanda deixava o trabalho aberto e a equipe parada
/// até o usuário perceber. Com o expediente ligado, o Órbita olha o quadro de tempos em tempos e chama
/// o responsável da que ficou sem ninguém. Quem decide é este arquivo; nenhuma chamada ao modelo sai
/// para descobrir o que está parado.
extension Company {
    /// De quanto em quanto o quadro é olhado.
    static let resumeInterval: Duration = .seconds(5 * 60)
    /// Quanto uma demanda fica sem nada novo antes de ser retomada; dobra a cada retomada seguida.
    static let resumeAfter: TimeInterval = 10 * 60
    /// Quantas retomadas seguidas, sem o usuário agir na demanda nem outra demanda fechar. Sem a
    /// trava, a que não tem como andar chamaria o agente para sempre.
    static let resumeLimit = 4

    /// Como começa o aviso do Parar numa conversa de equipe: é por ele que a ronda sabe que a demanda
    /// parou por vontade do usuário.
    static let stoppedByUser = "Você parou "

    static let resumeEnded = "O Órbita chamou o responsável \(resumeLimit) vezes e a demanda não andou. "
        + "Ele volta a chamar quando outra demanda fechar ou quando você escrever aqui."

    /// Com o relógio de verdade, como a retenção: um relógio de teste que não dorme giraria sem parar.
    func startResumeRound() {
        resumeRound?.cancel()
        resumeRound = Task { [weak self] in
            while !Task.isCancelled {
                do { try await Task.sleep(for: Self.resumeInterval, tolerance: .seconds(30)) } catch { return }
                await self?.resumeIdleDemands()
            }
        }
    }

    /// Chama o responsável de cada demanda parada. Uma por agente a cada ronda, a primeira do quadro:
    /// ele roda um turno por vez, e a seguinte pode andar com o que sair deste.
    func resumeIdleDemands() async {
        guard shiftIsOn, provider.pause == nil else { return }
        await beginChange()
        defer { endChange() }
        guard shiftIsOn, let open = try? await database.demands.open(), let waiting = try? await database.pendings.waiting(),
              let proposals = try? await database.proposals.pending(),
              let recent = try? await database.demands.recent(limit: Self.demandListLimit) else { return }
        // Quem tem pendência tem o que fazer; a conversa com pendência de alguém não está parada. E quem
        // falhou no último turno espera o usuário: nada repete uma falha sozinho.
        var busy = Set(workers.keys).union(waiting.map(\.agent)).union(failures.keys)
        let called = Set(waiting.map(\.conversationID))
        let asking = Set(proposals.map(\.conversationID))
        // A demanda que fechou pode ser a que segurava as outras.
        let closed = recent.filter { !$0.state.isOpen }.map(\.updatedAt).max() ?? .distantPast
        var resumed = false
        for demand in open.sorted(by: Demand.boardOrder) {
            guard demand.state == .queued || demand.state == .inProgress, demand.review?.state != .waiting,
                  let assignee = demand.assignee, agents.contains(where: { $0.id == assignee }), !busy.contains(assignee),
                  !called.contains(demand.conversationID), !asking.contains(demand.conversationID),
                  !paused.contains(demand.conversationID),
                  let messages = try? await database.conversations.messages(of: demand.conversationID, limit: ConversationDetail.messageLimit),
                  let resumes = try? await database.pendings.resumes(of: demand.id) else { continue }
            let spoke = messages.filter { $0.author == .user }.map(\.createdAt).max() ?? .distantPast
            // O que o usuário mandou parar só volta quando ele falar.
            let stopped = messages.contains { $0.author == .system && $0.createdAt >= spoke && $0.text.hasPrefix(Self.stoppedByUser) }
            guard !stopped else { continue }
            let streak = resumes.filter { $0 > max(spoke, closed) }.count
            let last = ([demand.updatedAt] + messages.map(\.createdAt) + resumes).max() ?? demand.updatedAt
            guard now().timeIntervalSince(last) >= Self.resumeAfter * pow(2, Double(min(streak, Self.resumeLimit))) else { continue }
            guard streak < Self.resumeLimit else {
                if resumesEnded.insert(demand.id).inserted {
                    await notice(Self.resumeEnded, in: demand.conversationID)
                    await broadcastConversation(demand.conversationID)
                }
                continue
            }
            resumesEnded.remove(demand.id)
            do {
                try await tell(assignee, .resume(demand: demand.id, conversation: demand.conversationID), unless: .system)
            } catch {
                Self.log.error("A demanda parada não foi retomada: \(String(describing: type(of: error)), privacy: .public)")
                continue
            }
            busy.insert(assignee)
            resumed = true
        }
        if resumed { await broadcastSnapshot() }
    }
}
