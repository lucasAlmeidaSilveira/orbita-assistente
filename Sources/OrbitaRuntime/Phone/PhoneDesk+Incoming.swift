import Foundation
import OrbitaConnectors
import OrbitaCore

/// Do celular para o Órbita: o código de pareamento, o toque num botão, a resposta a uma
/// mensagem e o que o usuário escreve por iniciativa dele ao Lume ou a um agente. Só o chat pareado é ouvido, numa conversa particular; o resto é descartado sem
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
        if record.chat != chat {
            record.links = []
            record.orbit = nil
        }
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
            await command(text, replyTo: id)
            return
        }
        guard let replyTo else {
            // Texto solto é um pedido ao Lume da órbita escolhida.
            orbits = await wiring.orbits()
            let orbit = targetOrbit
            await say(text, in: await wiring.ask(orbit, .lumeConversation), to: "Lume", orbit: orbit, replyTo: id)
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

    // MARK: Comandos

    /// `/pendentes`, `/agente`, `/orbita`; qualquer outro mostra a ajuda. O Telegram pode mandar o
    /// comando como `/agente@nome_do_bot`.
    private func command(_ text: String, replyTo id: Int) async {
        let parts = text.split(maxSplits: 1, whereSeparator: \.isWhitespace).map(String.init)
        let name = parts.first?.split(separator: "@").first.map(String.init) ?? text
        let rest = parts.count > 1 ? parts[1].trimmingCharacters(in: .whitespacesAndNewlines) : ""
        switch name {
        case "/pendentes": await resend()
        case "/agente": await talkToAgent(rest, replyTo: id)
        case "/orbita": await chooseOrbit(rest, replyTo: id)
        default: await post(PhoneCards.help)
        }
    }

    /// `/agente Io <mensagem>`: a fala vai para a conversa Geral do agente, na órbita escolhida. Sem
    /// nome, ou com um que não existe, mostra a equipe.
    private func talkToAgent(_ rest: String, replyTo id: Int) async {
        orbits = await wiring.orbits()
        let orbit = targetOrbit
        // A equipe de agora, e não a do último retrato que o canal guardou.
        guard case .snapshot(let snapshot) = await wiring.ask(orbit, .snapshot) else {
            await post(PhoneCards.unavailable, replyTo: id)
            return
        }
        let names = Board(snapshot).names
        let team = names.values.sorted { $0.localizedStandardCompare($1) == .orderedAscending }
        guard !rest.isEmpty else {
            await post(PhoneCards.team(team, orbit: label(of: orbit)), replyTo: id)
            return
        }
        // O nome mais comprido que abre o texto: um planeta pode ter mais de uma palavra.
        let words = rest.split(whereSeparator: \.isWhitespace).map(String.init)
        var found: (agent: AgentID, words: Int)?
        for (agent, planet) in names {
            let count = planet.split(whereSeparator: \.isWhitespace).count
            guard count > 0, count <= words.count, count > (found?.words ?? 0),
                  Self.folded(words.prefix(count).joined(separator: " ")) == Self.folded(planet) else { continue }
            found = (agent, count)
        }
        guard let found, let planet = names[found.agent] else {
            await post(PhoneCards.unknownAgent(team, orbit: label(of: orbit)), replyTo: id)
            return
        }
        let message = words.dropFirst(found.words).joined(separator: " ")
        guard !message.isEmpty else {
            await post(PhoneCards.emptyMessage(to: planet), replyTo: id)
            return
        }
        // O texto como foi escrito, com as quebras de linha, depois do nome.
        var body = Substring(rest)
        for _ in 0..<found.words {
            body = body.drop(while: \.isWhitespace).drop { !$0.isWhitespace }
        }
        await say(
            body.trimmingCharacters(in: .whitespacesAndNewlines), in: await wiring.ask(orbit, .directConversation(found.agent)),
            to: planet, orbit: orbit, replyTo: id
        )
    }

    /// `/orbita <nome>`: a órbita do Lume e dos agentes com quem o usuário fala por iniciativa dele.
    /// Sem nome, mostra as órbitas e qual está escolhida. As pendências chegam de todas, sempre.
    private func chooseOrbit(_ rest: String, replyTo id: Int) async {
        orbits = await wiring.orbits()
        let wanted = Self.folded(rest)
        guard !wanted.isEmpty else {
            await post(PhoneCards.orbits(orbits.map(\.name), current: orbits.first { $0.id == targetOrbit }?.name), replyTo: id)
            return
        }
        let exact = orbits.filter { Self.folded($0.name) == wanted }
        let matches = exact.isEmpty ? orbits.filter { Self.folded($0.name).hasPrefix(wanted) } : exact
        guard matches.count == 1, let orbit = matches.first else {
            await post(PhoneCards.unknownOrbit(orbits.map(\.name)), replyTo: id)
            return
        }
        record.orbit = orbit.isOrigin ? nil : orbit.id
        await save()
        await post(PhoneCards.orbitChosen(orbit.name), replyTo: id)
    }

    /// Fala na conversa com o Lume ou na Geral de um agente, que o pedido da tela acabou de abrir.
    private func say(_ text: String, in opened: CompanyResponse, to who: String, orbit: OrbitID, replyTo id: Int) async {
        switch opened {
        case .conversation(let detail):
            await speak(
                text, at: Place(orbit: orbit, conversation: detail.conversation.id), replyTo: id,
                confirmation: PhoneCards.sent(to: who, orbit: label(of: orbit))
            )
        case .failure(let reason):
            await post("✕ \(reason)", replyTo: id)
        default:
            await post(PhoneCards.unavailable, replyTo: id)
        }
    }

    /// A fala do usuário na conversa de uma demanda, de uma proposta, do Lume ou de um agente.
    private func speak(_ text: String, at place: Place, replyTo id: Int, confirmation: String = PhoneCards.sent) async {
        await watch(place)
        switch await wiring.ask(place.orbit, .send(conversation: place.conversation, text: text)) {
        case .conversation:
            await post(confirmation, replyTo: id)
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
