import Foundation
import OrbitaCore

/// A revisão do trabalho de código por outro agente. Quando cada liberação de uma demanda abriu o
/// PR, um agente com a habilidade Revisar que não fez parte confere o diff com o pedido, e só depois
/// a demanda pede o usuário. O revisor só escreve o veredito: quem muda a demanda é este código, e
/// nada aqui toca o merge nem aprova o PR no GitHub.
///
/// Toda saída leva a demanda ao usuário: revisão aprovada, mudanças feitas e revistas (até
/// `DemandReview.maxRounds` vezes), revisão que não saiu, ou resposta sem mudança no código.
extension Company {
    /// Quantos vereditos um turno dá.
    static let turnReviews = 3
    /// Por que as rotas de API ficam de fora do turno de revisão: o diff é texto que veio de fora.
    static let apiOffWithReview = "ele traz o diff de uma revisão, que é dado de fora"

    /// Quem revisa a demanda: o primeiro, pela ordem do nome, com Revisar que não é o responsável
    /// nem tem parte no código dela.
    func reviewer(for demand: Demand, grants: [CodeGrant]) -> Agent? {
        let authors = Set(grants.map(\.agentID))
        return agents
            .filter { $0.skills.contains(.review) && $0.id != demand.assignee && !authors.contains($0.id) }
            .min { $0.planet.localizedStandardCompare($1.planet) == .orderedAscending }
    }

    /// O trabalho de código da demanda ficou pronto (cada liberação tem o PR), ou mudou depois de a
    /// revisão pedir mudanças: vai para a revisão, se há quem revise e ainda cabe uma, ou direto
    /// para o usuário. Com o expediente desligado ninguém revisaria: segue para o usuário.
    func handOver(_ demand: Demand, by owner: AgentID, turn: UUID?) async {
        // O revisor já foi chamado e ainda não respondeu: ele lê o PR como estiver no turno dele.
        if demand.review?.state == .waiting { return }
        let rounds = demand.review?.rounds ?? 0
        let grants = (try? await database.grants.active(of: demand.id)) ?? []
        if shiftIsOn, rounds < DemandReview.maxRounds, let reviewer = reviewer(for: demand, grants: grants) {
            var current = demand
            current.review = DemandReview(reviewer: reviewer.id, state: .waiting, rounds: rounds + 1, updatedAt: now())
            current.updatedAt = now()
            do {
                try await database.demands.update(current)
                try await database.pendings.insert(Pending(
                    agent: reviewer.id, reason: .review(demand: demand.id, conversation: demand.conversationID), createdAt: now()
                ))
                await notice(
                    rounds == 0
                        ? "Antes de chegar a você, \(reviewer.planet) confere o trabalho com o que foi pedido."
                        : "\(reviewer.planet) confere de novo o trabalho, com as mudanças (revisão \(rounds + 1) de \(DemandReview.maxRounds)).",
                    in: demand.conversationID, turn: turn
                )
                await progress(in: demand.conversationID)
                wake(reviewer.id)
                return
            } catch {
                Self.log.error("Revisão não pôde ser pedida: \(String(describing: type(of: error)), privacy: .public)")
            }
        }
        if demand.review?.state == .changes, rounds >= DemandReview.maxRounds {
            await notice(
                "A revisão já pediu mudanças \(DemandReview.maxRounds) vezes: agora a decisão é sua.", in: demand.conversationID, turn: turn
            )
        }
        await askUser(about: demand, by: owner, turn: turn)
    }

    /// A demanda passa a pedir o usuário, como fazia sem revisão.
    private func askUser(about demand: Demand, by owner: AgentID?, turn: UUID?) async {
        let current = (try? await database.demands.get(demand.id)) ?? demand
        guard current.state.isOpen, current.state != .needsYou, let owner = owner ?? current.assignee else { return }
        _ = try? await changeDemand(current, DemandChange(state: .needsYou), by: .agent(owner), turn: turn)
    }

    /// Grava como a revisão ficou. Devolve a demanda como ficou no banco.
    @discardableResult
    private func storeReview(_ review: DemandReview, of demand: Demand) async -> Demand {
        var current = (try? await database.demands.get(demand.id)) ?? demand
        current.review = review
        current.updatedAt = now()
        try? await database.demands.update(current)
        return current
    }

    // MARK: O turno do revisor

    /// O que cada pendência de revisão do turno traz: os PRs abertos da demanda, lidos agora no
    /// GitHub. A pendência que não vale mais (a demanda fechou, a revisão já saiu, o revisor é
    /// outro) sai aqui; a que ficou sem diff para ler encerra a revisão, e a demanda segue para o usuário.
    func reviewContexts(for agent: Agent, pendings: inout [Pending]) async -> [TurnAssembler.ReviewContext] {
        var contexts: [TurnAssembler.ReviewContext] = []
        var dead: [Pending] = []
        for pending in pendings {
            guard case .review(let id, _) = pending.reason else { continue }
            guard !contexts.contains(where: { $0.demand.id == id }) else { continue }
            guard let demand = try? await database.demands.get(id), demand.state.isOpen, let review = demand.review,
                  review.state == .waiting, review.reviewer == agent.id else {
                dead.append(pending)
                continue
            }
            guard agent.skills.contains(.review) else {
                await skipReview(of: demand, because: "\(agent.planet) não tem mais a habilidade Revisar")
                dead.append(pending)
                continue
            }
            let grants = (try? await database.grants.all(of: demand.id)) ?? []
            var requests: [TurnAssembler.ReviewContext.Request] = []
            var failure: String?
            for request in demand.openPullRequests {
                do {
                    let read = try await pullRequests.review(of: request)
                    requests.append(.init(
                        ref: request, author: grants.first { request.belongs(to: $0) }?.agentID, commits: read.commits,
                        additions: read.additions, deletions: read.deletions, changedFiles: read.changedFiles, files: read.files,
                        isCut: read.isDiffCut
                    ))
                } catch {
                    failure = failure ?? Self.text(of: error)
                }
            }
            guard !requests.isEmpty else {
                await skipReview(of: demand, because: failure.map { "o PR não pôde ser lido (\($0))" } ?? "não há PR aberto para ler")
                dead.append(pending)
                continue
            }
            contexts.append(.init(demand: demand, round: review.rounds, requests: requests))
        }
        if !dead.isEmpty {
            try? await database.pendings.consume(dead.map(\.id), by: UUID())
            pendings.removeAll { pending in dead.contains { $0.id == pending.id } }
        }
        return contexts
    }

    /// A revisão não saiu: a demanda segue para o usuário sem ela, e a conversa diz por quê.
    func skipReview(of demand: Demand, because reason: String, turn: UUID? = nil) async {
        await beginChange()
        defer { endChange() }
        await skipReviewLocked(of: demand, because: reason, turn: turn)
    }

    /// O mesmo, para quem já está dentro de uma mudança.
    func skipReviewLocked(of demand: Demand, because reason: String, turn: UUID? = nil) async {
        guard let fresh = try? await database.demands.get(demand.id), var review = fresh.review, review.state == .waiting else { return }
        review.state = .skipped
        review.note = reason
        review.updatedAt = now()
        let stored = await storeReview(review, of: fresh)
        await notice("A revisão não saiu (\(reason)): a demanda segue para você sem ela.", in: fresh.conversationID, turn: turn)
        await askUser(about: stored, by: nil, turn: turn)
        await progress(in: fresh.conversationID)
    }

    /// O veredito que a saída do turno deu. Só vale de quem tem Revisar, para a demanda que este
    /// turno pediu para revisar e que ainda espera por ele.
    func concludeReview(
        _ item: TurnOutput.Review, on demand: Demand, by agent: Agent, turn: UUID, into applied: inout Applied
    ) async {
        guard let fresh = try? await database.demands.get(demand.id), var review = fresh.review,
              review.state == .waiting, review.reviewer == agent.id else {
            applied.refuse("Revisão da \(demand.ref): ela não espera mais a sua revisão.")
            return
        }
        var comment = item.comment.trimmingCharacters(in: .whitespacesAndNewlines)
        if comment.count > TurnOutput.Review.maxComment {
            comment = String(comment.prefix(TurnOutput.Review.maxComment - 1)) + "…"
            applied.rejections.append(Rejection(
                text: "Comentário da revisão da \(demand.ref) cortado em \(UsageMeter.grouped(TurnOutput.Review.maxComment)) caracteres.",
                isRefusal: false
            ))
        }
        review.note = comment
        review.updatedAt = now()
        applied.touched.insert(fresh.conversationID)
        switch item.verdict {
        case .approved:
            review.state = .approved
            let stored = await storeReview(review, of: fresh)
            await notice(
                "✓ Revisão de \(agent.planet): o trabalho confere com o pedido." + (comment.isEmpty ? "" : "\n\(comment)"),
                in: fresh.conversationID, turn: turn
            )
            await askUser(about: stored, by: nil, turn: turn)
        case .changes:
            guard !comment.isEmpty else {
                applied.refuse("Revisão da \(demand.ref): para pedir mudanças, diga em \"comment\" o que precisa mudar.")
                return
            }
            // Quem corrige é quem fez: os que têm liberação ativa na demanda, ou o responsável.
            var authors: [AgentID] = []
            for grant in (try? await database.grants.active(of: fresh.id)) ?? [] where !authors.contains(grant.agentID) {
                authors.append(grant.agentID)
            }
            if authors.isEmpty, let assignee = fresh.assignee { authors = [assignee] }
            authors.removeAll { $0 == agent.id }
            guard !authors.isEmpty, let place = try? await database.conversations.get(fresh.conversationID), place.state == .open,
                  (try? await post("Revisão: precisa mudar antes de chegar ao usuário.\n\(comment)", by: .agent(agent.id), in: place, mentions: authors, turn: turn)) != nil
            else {
                // Sem ninguém para corrigir, ou com a conversa parada: o que o revisor achou vai ao usuário.
                review.state = .changes
                let stored = await storeReview(review, of: fresh)
                await notice(
                    "Revisão de \(agent.planet): precisa mudar, e não há quem chamar para corrigir agora. A decisão é sua.\n\(comment)",
                    in: fresh.conversationID, turn: turn
                )
                await askUser(about: stored, by: nil, turn: turn)
                return
            }
            review.state = .changes
            await storeReview(review, of: fresh)
            await progress(in: fresh.conversationID)
        }
    }

    // MARK: Depois de um turno

    /// O que um turno deixou em aberto na revisão. O revisor que terminou sem veredito (ou cujo
    /// turno falhou) encerra a revisão; quem fez o trabalho e respondeu a um pedido de mudança sem
    /// subir nada devolve a decisão ao usuário. Assim nenhuma demanda fica presa na revisão.
    ///
    /// `interrupted`: o usuário parou o turno (`Company+Stop.swift`). A revisão se resolve do mesmo
    /// jeito, e o aviso diz que foi ele quem parou.
    func settleReviews(after pendings: [Pending], of agent: AgentID, turn: UUID, failure: String?, interrupted: Bool = false) async {
        let planet = agents.first { $0.id == agent }?.planet ?? agent.rawValue
        var returned: Set<UUID> = []
        for pending in pendings {
            // A demanda é lida de novo a cada pendência: a anterior pode já ter resolvido a revisão dela.
            var id = pending.demandID
            if id == nil { id = (try? await database.conversations.get(pending.conversationID))?.demandID }
            guard let id, let demand = try? await database.demands.get(id), demand.state.isOpen, let review = demand.review else { continue }
            if review.state == .waiting, review.reviewer == agent {
                guard case .review = pending.reason else { continue }
                let reason = interrupted ? "você parou o turno de \(planet)"
                    : failure.map { "o turno de \(planet) falhou: \($0)" } ?? "\(planet) terminou o turno sem dar o veredito"
                await skipReviewLocked(of: demand, because: reason, turn: turn)
            } else if review.state == .changes, review.reviewer != agent, demand.state != .needsYou,
                      pending.createdAt >= review.updatedAt {
                // Só o turno que veio depois do pedido de mudança é a resposta a ele.
                let grants = (try? await database.grants.active(of: demand.id)) ?? []
                guard demand.assignee == agent || grants.contains(where: { $0.agentID == agent }), returned.insert(id).inserted else { continue }
                await notice(
                    interrupted ? "Você parou \(planet) na resposta à revisão: a decisão é sua."
                        : "\(planet) respondeu à revisão sem subir mudança no código: a decisão é sua.",
                    in: demand.conversationID, turn: turn
                )
                await askUser(about: demand, by: nil, turn: turn)
            }
        }
    }

    /// O revisor saiu da equipe com revisão por dar: as demandas seguem para o usuário.
    func releaseReviews(of agent: Agent) async {
        for demand in (try? await database.demands.open()) ?? []
        where demand.review?.state == .waiting && demand.review?.reviewer == agent.id {
            await skipReviewLocked(of: demand, because: "\(agent.planet) saiu da equipe")
        }
    }
}
