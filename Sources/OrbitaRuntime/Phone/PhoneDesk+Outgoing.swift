import Foundation
import OrbitaConnectors
import OrbitaCore

/// Do Órbita para o celular: a proposta nova, a demanda que passou a pedir o usuário, a conversa
/// pausada e as falas que respondem ao que ele escreveu por lá. Tudo sai dos avisos que as telas
/// já recebem; nada aqui chama o modelo.
extension PhoneDesk {
    /// Ouve os avisos das órbitas enquanto houver celular pareado. O que já esperava quando o
    /// canal subiu não é mandado: `/pendentes` manda.
    func feed() async {
        let updates = await wiring.updates()
        orbits = await wiring.orbits()
        for orbit in orbits { _ = await board(of: orbit.id) }
        for await update in updates {
            if Task.isCancelled { return }
            switch update {
            case .orbits(let state):
                orbits = state.orbits
                for gone in boards.keys where !orbits.contains(where: { $0.id == gone }) { boards[gone] = nil }
            case .phone:
                break
            case .company(let orbit, let update):
                switch update {
                case .proposalAdded(let proposal):
                    await sendProposal(proposal, in: orbit)
                case .conversationPaused(let conversation):
                    await sendPaused(conversation, in: orbit)
                case .snapshot(let snapshot):
                    await compare(snapshot, in: orbit)
                case .conversation(let detail):
                    await forward(detail, in: orbit)
                default:
                    break
                }
            }
        }
    }

    /// O que o canal sabe da órbita; lê o retrato dela na primeira vez.
    func board(of orbit: OrbitID) async -> Board? {
        if let board = boards[orbit] { return board }
        guard case .snapshot(let snapshot) = await wiring.ask(orbit, .snapshot) else { return nil }
        if boards[orbit] == nil { boards[orbit] = Board(snapshot) }
        return boards[orbit]
    }

    // MARK: Propostas

    func card(of proposal: Proposal, in orbit: OrbitID) async -> String {
        let board = await board(of: orbit)
        return PhoneCards.proposal(
            proposal, author: board?.name(of: proposal.author) ?? "Agente", orbit: label(of: orbit),
            demand: proposal.demandID.flatMap { board?.demands[$0] }, names: board?.names ?? [:]
        )
    }

    /// A que saiu de um turno com mensagens do WhatsApp vai sem o texto e sem os botões: aprovar
    /// sem ler não é resposta.
    func sendProposal(_ proposal: Proposal, in orbit: OrbitID) async {
        guard proposal.state == .pending,
              !record.links.contains(where: { $0.orbit == orbit && $0.isOpen && $0.proposal == proposal.id }) else { return }
        let text = await card(of: proposal, in: orbit)
        guard let message = await post(text, buttons: proposal.fromOutside ? [] : PhoneCards.proposalButtons) else { return }
        await remember(Link(
            message: message, orbit: orbit,
            target: .proposal(proposal.id, conversation: proposal.conversationID, confirms: PhoneCards.confirms(proposal)),
            isOpen: !proposal.fromOutside
        ))
    }

    /// A proposta foi respondida (aqui, no Mac ou por outra proposta): o cartão ganha o resultado e
    /// perde os botões.
    func close(_ proposal: Proposal, in orbit: OrbitID) async {
        guard let outcome = PhoneCards.outcome(of: proposal) else { return }
        let open = record.links.filter { $0.orbit == orbit && $0.isOpen && $0.proposal == proposal.id }
        guard !open.isEmpty else { return }
        open.forEach { shut($0.message) }
        await save()
        let text = PhoneCards.closed(await card(of: proposal, in: orbit), outcome: outcome)
        for link in open { await redraw(link.message, text: text, buttons: []) }
    }

    // MARK: Demandas

    /// O retrato novo de uma órbita: avisa das demandas que passaram a pedir o usuário e fecha os
    /// cartões das propostas respondidas por outro caminho.
    private func compare(_ snapshot: CompanySnapshot, in orbit: OrbitID) async {
        let fresh = Board(snapshot)
        let before = boards[orbit]
        boards[orbit] = fresh
        if let before {
            for demand in snapshot.demands where fresh.asking.contains(demand.id) && !before.asking.contains(demand.id) {
                guard toldDemands[demand.id] != demand.updatedAt else { continue }
                toldDemands[demand.id] = demand.updatedAt
                await sendDemand(demand, in: orbit)
            }
        }
        let waiting = Set(snapshot.proposals.map(\.id))
        let gone = Set(record.links.filter { $0.orbit == orbit && $0.isOpen }.compactMap(\.proposal)).subtracting(waiting)
        guard !gone.isEmpty, case .proposals(let recent) = await wiring.ask(orbit, .proposals) else { return }
        // Um retrato atrasado pode não trazer a proposta que acabou de nascer: só fecha a que o banco diz respondida.
        for proposal in recent where gone.contains(proposal.id) && proposal.state != .pending {
            await close(proposal, in: orbit)
        }
        // A que saiu do banco com a conversa dela só perde os botões.
        let known = Set(recent.map(\.id))
        for link in record.links where link.orbit == orbit && link.isOpen {
            guard let id = link.proposal, gone.contains(id), !known.contains(id) else { continue }
            shut(link.message)
            await redraw(link.message, text: nil, buttons: [])
        }
        await save()
    }

    func sendDemand(_ demand: Demand, in orbit: OrbitID) async {
        let board = await board(of: orbit)
        var last: (author: String, text: String)?
        var stayed = false
        if case .conversation(let detail) = await wiring.ask(orbit, .conversation(demand.conversationID)),
           let message = detail.messages.last(where: { Self.speaks($0) && !$0.isError }) {
            if await isOutside(message, in: orbit, among: detail.messages) {
                stayed = true
            } else {
                last = (board?.name(of: message.author) ?? "Agente", message.text)
            }
        }
        let text = PhoneCards.demand(
            demand, assignee: demand.assignee.map { board?.names[$0] ?? $0.rawValue }, orbit: label(of: orbit), last: last, stayed: stayed
        )
        guard let message = await post(text) else { return }
        await remember(Link(message: message, orbit: orbit, target: .demand(demand.id, conversation: demand.conversationID), isOpen: false))
    }

    // MARK: Conversas

    private func sendPaused(_ conversation: Conversation, in orbit: OrbitID) async {
        let board = await board(of: orbit)
        let text = PhoneCards.paused(conversation, demand: conversation.demandID.flatMap { board?.demands[$0] }, orbit: label(of: orbit))
        guard let message = await post(text, buttons: PhoneCards.pausedButtons) else { return }
        await remember(Link(message: message, orbit: orbit, target: .paused(conversation: conversation.id), isOpen: true))
    }

    /// Uma fala que alguém escreveu para o usuário ler: de um agente ou do Lume, fora do cartão de
    /// proposta (que chega à parte), ou o aviso de falha do Órbita.
    static func speaks(_ message: ConversationMessage) -> Bool {
        guard message.proposalID == nil else { return false }
        switch message.author {
        case .agent, .lume: return true
        case .system: return message.isError
        case .user: return false
        }
    }

    /// O texto de uma fala de agente que saiu de um turno com mensagens do WhatsApp fica no Mac. A
    /// que não diz de que turno saiu fica também: sem saber o que ela leu, não sai. O Lume não lê o
    /// WhatsApp, mas lê o que a equipe respondeu a ele: a fala dele que vem depois de uma dessas,
    /// desde a última fala do usuário, fica no Mac também. O aviso do Órbita é escrito em código.
    func isOutside(_ message: ConversationMessage, in orbit: OrbitID, among messages: [ConversationMessage]) async -> Bool {
        switch message.author {
        case .agent:
            guard let turn = message.turnID else { return true }
            return await wiring.outsideTurns(orbit, [turn]).contains(turn)
        case .lume:
            guard let index = messages.firstIndex(where: { $0.id == message.id }) else { return false }
            let start = messages[..<index].lastIndex { $0.author == .user }.map { $0 + 1 } ?? 0
            let heard = messages[start..<index].filter { if case .agent = $0.author { true } else { false } }
            guard !heard.isEmpty else { return false }
            let turns = heard.compactMap(\.turnID)
            guard turns.count == heard.count else { return true }
            return !(await wiring.outsideTurns(orbit, turns)).isEmpty
        case .user, .system:
            return false
        }
    }

    /// Começa a seguir a conversa, a partir do que ela tem agora. Antes de mandar a fala do usuário:
    /// a resposta pode chegar antes de o pedido voltar.
    func watch(_ place: Place) async {
        var seen: Set<UUID> = []
        var isLume = false
        if case .conversation(let detail) = await wiring.ask(place.orbit, .conversation(place.conversation)) {
            seen = Set(detail.messages.map(\.id))
            if case .lume = detail.conversation.kind { isLume = true }
        }
        follows[place] = Follow(
            seen: seen, until: now().addingTimeInterval(isLume ? PhoneLimits.lumeWindow : PhoneLimits.followWindow),
            limit: isLume ? PhoneLimits.lumeMessages : PhoneLimits.followedMessages, endsWhenQuiet: !isLume
        )
    }

    /// As falas novas de uma conversa em que o usuário respondeu pelo celular. Para de seguir
    /// quando quem responde termina, depois de `followedMessages` falas ou de `followWindow`. A do
    /// Lume segue por `lumeMessages` falas ou `lumeWindow`, sem parar quando ele termina.
    private func forward(_ detail: ConversationDetail, in orbit: OrbitID) async {
        let place = Place(orbit: orbit, conversation: detail.conversation.id)
        guard let follow = follows[place] else { return }
        guard follow.until > now() else {
            follows[place] = nil
            return
        }
        let room = follow.limit - follow.sent
        let fresh = detail.messages.filter { !follow.seen.contains($0.id) && Self.speaks($0) }.prefix(room)
        // Marcadas antes de mandar: outro aviso da mesma conversa não as manda de novo.
        follows[place]?.seen.formUnion(detail.messages.map(\.id))
        follows[place]?.sent += fresh.count
        let board = await board(of: orbit)
        let name = detail.demand.map { PhoneCards.name(of: $0, to: 80) } ?? detail.conversation.topic.map { PhoneCards.clip($0, to: 80) }
        for message in fresh {
            let stayed = await isOutside(message, in: orbit, among: detail.messages)
            let text = PhoneCards.line(
                by: board?.name(of: message.author) ?? "Agente", text: stayed ? nil : message.text, isError: message.isError,
                where: name, orbit: label(of: orbit)
            )
            guard let sent = await post(text) else { continue }
            await remember(Link(message: sent, orbit: orbit, target: .talk(conversation: detail.conversation.id), isOpen: false))
        }
        guard let current = follows[place] else { return }
        if current.sent >= current.limit || (current.endsWhenQuiet && current.sent > 0 && !detail.isThinking) {
            follows[place] = nil
        }
    }
}
