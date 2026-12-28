import Foundation
import OrbitaConnectors
import OrbitaCore

/// Do celular para o Órbita: o código de pareamento, o toque num botão e a resposta a uma
/// mensagem. Só o chat pareado é ouvido, numa conversa particular; o resto é descartado sem
/// resposta. O que o usuário escreve ali vale como o que ele escreve na tela, e passa pelos mesmos
/// pedidos dela.
extension PhoneDesk {
    func receive(_ update: TelegramUpdate) async {
        // Numa conversa particular, quem escreve é a própria conversa. Grupo e canal não entram.
        guard update.isPrivate, update.chat == update.sender else { return }
        if let pairing, pairing.until > now(), update.id >= pairing.from, case .message(_, let text?, _) = update.kind {
            if text.filter(\.isNumber) == pairing.code, text.filter({ !$0.isWhitespace }).count == pairing.code.count {
                await pair(update.chat)
                return
            }
            if update.chat != record.chat {
                await missed()
                return
            }
        }
        guard let chat = record.chat, update.chat == chat else { return }
        switch update.kind {
        case .message(let id, let text, let replyTo):
            await message(id, text: text, replyTo: replyTo)
        case .tap(let callback, let message, let data):
            await tap(callback, on: message, data: data)
        }
    }

    private func pair(_ chat: Int64) async {
        if record.chat != chat { record.links = [] }
        record.chat = chat
        pairing = nil
        problem = nil
        await save()
        arrange()
        await announce()
        await post(PhoneCards.paired)
    }

    /// Um código errado de quem ainda não é o celular pareado. Ninguém recebe resposta: quem achou
    /// o bot não fica sabendo de nada.
    private func missed() async {
        pairing?.misses += 1
        guard let pairing, pairing.misses >= PhoneLimits.pairingAttempts else { return }
        self.pairing = nil
        problem = "O bot recebeu \(PhoneLimits.pairingAttempts) códigos errados e o pareamento foi encerrado. Gere outro código."
        arrange()
        await announce()
    }

    // MARK: Mensagens

    private func message(_ id: Int, text: String?, replyTo: Int?) async {
        guard let text = text?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else {
            await post(PhoneCards.onlyText, replyTo: id)
            return
        }
        if text.hasPrefix("/") {
            let command = text.split(whereSeparator: { $0 == " " || $0 == "@" }).first.map(String.init) ?? text
            if command == "/pendentes" {
                await resend()
            } else {
                await post(PhoneCards.help)
            }
            return
        }
        guard let replyTo else {
            await post(PhoneCards.needsReply, replyTo: id)
            return
        }
        guard let link = link(for: replyTo) else {
            await post(PhoneCards.forgotten, replyTo: id)
            return
        }
        let place = Place(orbit: link.orbit, conversation: link.conversation)
        if link.isOpen, let proposal = link.proposal {
            await watch(place)
            switch await wiring.ask(link.orbit, .answerProposal(proposal, .comment(text))) {
            case .conversation(let detail):
                if let answered = detail.proposal(proposal), answered.state == .commented, answered.note == text {
                    await close(answered, in: link.orbit)
                    await post(PhoneCards.commented, replyTo: id)
                    return
                }
                // Já tinha sido respondida: o que ele escreveu vai para a conversa, como fala.
            case .failure(let reason):
                follows[place] = nil
                await post("✕ \(reason)", replyTo: id)
                return
            default:
                break
            }
        }
        await speak(text, at: place, replyTo: id)
    }

    /// A fala do usuário na conversa de uma demanda, de uma proposta ou de um agente que respondeu.
    private func speak(_ text: String, at place: Place, replyTo id: Int) async {
        await watch(place)
        switch await wiring.ask(place.orbit, .send(conversation: place.conversation, text: text)) {
        case .conversation:
            await post(PhoneCards.sent, replyTo: id)
        case .failure(let reason):
            follows[place] = nil
            await post("✕ \(reason)", replyTo: id)
        default:
            follows[place] = nil
        }
    }

    /// `/pendentes`: manda de novo o que espera o usuário em todas as órbitas. Os cartões antigos
    /// das mesmas propostas perdem os botões.
    private func resend() async {
        orbits = await wiring.orbits()
        var count = 0
        for orbit in orbits {
            guard case .snapshot(let snapshot) = await wiring.ask(orbit.id, .snapshot) else { continue }
            boards[orbit.id] = Board(snapshot)
            for proposal in snapshot.proposals {
                for link in record.links where link.orbit == orbit.id && link.isOpen && link.proposal == proposal.id {
                    shut(link.message)
                    await redraw(link.message, text: nil, buttons: [])
                }
                await sendProposal(proposal, in: orbit.id)
                count += 1
            }
            for demand in snapshot.demands where demand.state == .needsYou {
                toldDemands[demand.id] = demand.updatedAt
                await sendDemand(demand, in: orbit.id)
                count += 1
            }
        }
        if count == 0 { await post(PhoneCards.nothingWaiting) }
    }

    // MARK: Toques

    private func tap(_ callback: String, on message: Int?, data: String) async {
        guard let message, let link = link(for: message) else {
            await answer(callback, PhoneCards.forgotten)
            return
        }
        let place = Place(orbit: link.orbit, conversation: link.conversation)
        switch link.target {
        case .proposal(let id, _, let confirms):
            guard link.isOpen else {
                await answer(callback, PhoneCards.alreadyAnswered)
                return
            }
            switch data {
            case PhoneCards.approve where confirms:
                await redraw(message, text: nil, buttons: PhoneCards.confirmButtons)
                await answer(callback, nil)
            case PhoneCards.back:
                await redraw(message, text: nil, buttons: PhoneCards.proposalButtons)
                await answer(callback, nil)
            case PhoneCards.approve, PhoneCards.confirm:
                await respond(.approve, to: id, at: place, callback: callback)
            case PhoneCards.reject:
                await respond(.reject, to: id, at: place, callback: callback)
            default:
                await answer(callback, nil)
            }
        case .paused(let conversation):
            guard data == PhoneCards.resume, link.isOpen else {
                await answer(callback, link.isOpen ? nil : PhoneCards.alreadyResumed)
                return
            }
            await watch(place)
            switch await wiring.ask(link.orbit, .resumeConversation(conversation)) {
            case .conversation:
                shut(message)
                await save()
                await redraw(message, text: PhoneCards.resumed, buttons: [])
                await answer(callback, "Retomada.")
            case .failure(let reason):
                follows[place] = nil
                await answer(callback, reason)
            default:
                await answer(callback, nil)
            }
        case .demand, .talk:
            await answer(callback, nil)
        }
    }

    /// Aprovar e Recusar, pelo mesmo pedido do cartão da tela: as conferências são as de lá.
    private func respond(_ reply: ProposalAnswer, to id: UUID, at place: Place, callback: String) async {
        await watch(place)
        switch await wiring.ask(place.orbit, .answerProposal(id, reply)) {
        case .conversation(let detail):
            guard let proposal = detail.proposal(id), let outcome = PhoneCards.outcome(of: proposal) else {
                await answer(callback, nil)
                return
            }
            await close(proposal, in: place.orbit)
            await answer(callback, outcome)
        case .failure(let reason):
            follows[place] = nil
            await answer(callback, reason)
        default:
            await answer(callback, nil)
        }
    }
}
