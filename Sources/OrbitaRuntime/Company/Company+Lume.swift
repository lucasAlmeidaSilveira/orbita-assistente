import Foundation
import OrbitaCore
import OrbitaProviders

/// O Lume: recepção, RH e quem aciona a equipe pelo usuário. Responde sempre, com o expediente
/// ligado ou não. Cada resposta são até `lumeRounds` chamadas: numa rodada ele pode pedir a ficha
/// de um agente, que volta na seguinte. O que ele propõe vira cartão e só vale com o Aprovar.
///
/// O que ele pede a um agente (`askAgent`) roda num turno desse agente, com as habilidades dele,
/// também com o expediente desligado. A resposta volta para a conversa com o Lume, que conclui.
extension Company {
    /// Começa a resposta à conversa como ela está. Uma mensagem nova (do usuário, ou a resposta de
    /// um agente) no meio de uma resposta cancela a anterior: a nova lê tudo.
    func startLume(in conversation: Conversation, after cue: TurnAssembler.ReceptionCue = .user) {
        lumeWork?.task.cancel()
        // O usuário falou: a contagem das idas à equipe recomeça.
        if cue == .user { lumeAsked = 0 }
        let id = UUID()
        lumeWork = (id, Task { [weak self] in await self?.runLume(id, in: conversation, after: cue) })
    }

    private func isCurrentLume(_ id: UUID) -> Bool {
        lumeWork?.id == id && !Task.isCancelled
    }

    private func runLume(_ id: UUID, in conversation: Conversation, after cue: TurnAssembler.ReceptionCue) async {
        var engine = await provider.engine()
        var kaggleFailure: String?
        let lume = metered(account: .lume, purpose: .lume)
        var readings: [String] = []
        var read: Set<String> = []
        var result: Result<ReceptionTurn, any Error> = .failure(CancellationError())
        // As imagens e os arquivos que a rodada mostrou: é deles que o `askAgent` escolhe o que passa adiante.
        var shown: [TurnAssembler.TurnImage] = []
        var shownFiles: [TurnAssembler.TurnFile] = []
        // Os arquivos de mensagens antigas que ele pediu para abrir: o texto volta na rodada seguinte.
        var openedFiles: Set<TurnAssembler.FileKey> = []
        // Quantas mensagens o resumo da conversa passa a cobrir, se a rodada que valeu o pediu.
        var digestCovers: Int?

        var round = 1
        while true {
            let assembler = assembler.fitting(engine)
            let model = engine.model(for: ModelCatalog.lume)
            // A conversa é lida de novo a cada rodada: o resumo pode ter mudado (outra resposta o gravou).
            let current = (try? await database.conversations.get(conversation.id)) ?? conversation
            let context = await context(of: current, limit: Self.lumeHistoryLimit)
            let snapshot = await snapshot()
            let asked = await askedByLume()
            guard isCurrentLume(id) else { return }
            let prompt = assembler.reception(
                team: agents, activity: snapshot.activity, manual: manual, shiftIsOn: shiftIsOn,
                pending: snapshot.proposals, demands: snapshot.demands, installed: packs,
                conversation: context,
                readings: readings, asked: agents.filter { asked.contains($0.id) }, cue: cue, openedFiles: openedFiles, orbit: orbit, now: now()
            )
            shown = prompt.images
            shownFiles = prompt.files
            digestCovers = prompt.digestCovers
            let request = CompletionRequest(
                model: model.model, system: prompt.system, user: prompt.user, schema: prompt.schema,
                effort: model.effort, timeout: Self.timeout(ClaudeCodeTimeouts.lume, with: engine), images: promptImages(prompt.images)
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
                            readings.append(agent(named: name).map { assembler.reading(of: $0) } ?? assembler.missingReading(name))
                            round += 1
                            continue
                        }
                    case .demand(let ref):
                        if read.insert("demanda:" + ref.lowercased()).inserted {
                            readings.append(await reading(ofDemand: ref, by: assembler))
                            round += 1
                            continue
                        }
                    case .file(let ref):
                        // O arquivo que já está no turno, ou que não é desta conversa, não abre nada: vale a resposta.
                        if let file = shownFiles.first(where: { $0.ref == ref.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }),
                           !file.inTurn, openedFiles.insert(file.key).inserted {
                            round += 1
                            continue
                        }
                    }
                }
                result = .success(turn)
            } catch ProviderError.kaggleUnavailable(let reason) where engine.isKaggle {
                // O notebook caiu ou não deu conta: a mesma rodada sai pelo Claude.
                guard isCurrentLume(id) else { return }
                kaggleFailure = reason
                engine = .claude
                continue
            } catch {
                result = .failure(error)
            }
            break
        }

        await beginChange()
        defer { endChange() }
        // "Nova conversa" ou outra mensagem chegou enquanto ele respondia.
        guard isCurrentLume(id) else { return }
        if let kaggleFailure { await notice(Self.kaggleNotice(kaggleFailure), in: conversation.id) }
        await finishLume(in: conversation.id, result: result, images: shown, files: shownFiles, digestCovers: digestCovers)
    }

    /// A demanda com as últimas mensagens da conversa dela. Não usa o modelo.
    private func reading(ofDemand ref: String, by assembler: TurnAssembler) async -> String {
        guard let demand = await demand(ref: ref),
              let conversation = try? await database.conversations.get(demand.conversationID) else {
            return assembler.missingDemand(ref)
        }
        let messages = (try? await database.conversations.messages(of: conversation.id, limit: Self.historyLimit)) ?? []
        let proposals = (try? await database.proposals.all(of: conversation.id)) ?? []
        return assembler.reading(
            of: demand,
            conversation: assembler.fitted(TurnAssembler.ConversationContext(conversation: conversation, messages: messages, proposals: proposals)),
            team: agents
        )
    }

    /// As ações de demanda e os pedidos à equipe valem na hora: é o usuário que está pedindo, e ele
    /// pode sempre. O que foi feito (ou por que não deu) fica como aviso na conversa com o Lume.
    private func perform(
        _ action: ReceptionTurn.Action, in conversation: UUID, turn: UUID, images shown: [TurnAssembler.TurnImage] = [],
        files shownFiles: [TurnAssembler.TurnFile] = []
    ) async {
        do {
            switch action {
            case .askAgent(let name, let request, let refs, let fileRefs):
                let text = request.trimmingCharacters(in: .whitespacesAndNewlines)
                guard let target = agent(named: name) else { throw DemandProblem(text: "não existe agente chamado “\(name)”.") }
                guard !text.isEmpty else { throw DemandProblem(text: "o pedido a \(target.planet) veio sem texto.") }
                guard text.count <= ConversationMessage.maxText else {
                    throw DemandProblem(text: "o pedido a \(target.planet) passa de \(UsageMeter.grouped(ConversationMessage.maxText)) caracteres.")
                }
                // As imagens vão junto pela referência que o Lume viu nesta rodada; a que não é dela fica de fora, com aviso.
                var images: [UUID] = []
                var unknown: [String] = []
                for ref in refs {
                    let key = ref.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                    if let image = shown.first(where: { $0.ref == key }) {
                        if !images.contains(image.id) { images.append(image.id) }
                    } else if !key.isEmpty {
                        unknown.append(ref)
                    }
                }
                // Os arquivos também, com o texto: a mensagem do Lume leva uma cópia.
                var files: [MessageFile] = []
                var unknownFiles: [String] = []
                for ref in fileRefs {
                    let key = ref.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                    if let file = shownFiles.first(where: { $0.ref == key }) {
                        if !files.contains(file.file) { files.append(file.file) }
                    } else if !key.isEmpty {
                        unknownFiles.append(ref)
                    }
                }
                // O pedido fica escrito na conversa direta do agente, e é lá que ele responde: o turno
                // dele é o de sempre, com as habilidades conferidas item por item.
                let direct = try await database.conversations.open(.direct(target.id), now: now())
                let message = try await post(text, by: .lume, in: direct, turn: turn, images: images, files: files)
                if !unknown.isEmpty {
                    let list = unknown.map { "“\(PromptText.oneLine($0, limit: 20))”" }.joined(separator: ", ")
                    await notice("O pedido a \(target.planet) saiu sem a imagem \(list): ela não está nesta conversa.", in: conversation, isError: true, turn: turn)
                }
                if !unknownFiles.isEmpty {
                    let list = unknownFiles.map { "“\(PromptText.oneLine($0, limit: 20))”" }.joined(separator: ", ")
                    await notice(
                        "O pedido a \(target.planet) saiu sem o arquivo \(list): ele não está nesta conversa.", in: conversation, isError: true, turn: turn
                    )
                }
                try await database.pendings.insert(Pending(
                    agent: target.id, reason: .lumeRequest(conversation: direct.id, message: message.id), createdAt: message.createdAt
                ))
                await notice(
                    "O Lume pediu a \(target.planet): “\(PromptText.oneLine(text, limit: Self.lumeRequestPreview))” A resposta chega aqui.",
                    in: conversation, turn: turn
                )
                wake(target.id)
                await broadcastConversation(direct.id)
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
            let what = Self.isAsk(action) ? "O pedido à equipe não saiu" : "A demanda não foi gravada"
            await notice("\(what): \(Self.text(of: error))", in: conversation, isError: true, turn: turn)
        }
    }

    private static func isAsk(_ action: ReceptionTurn.Action) -> Bool {
        if case .askAgent = action { true } else { false }
    }

    // MARK: Pedidos à equipe

    /// Quem tem um pedido do Lume esperando: ainda não atendeu. `done` são as pendências do turno
    /// que está terminando, que ainda não saíram do banco.
    func askedByLume(done: Set<UUID> = []) async -> Set<AgentID> {
        Set(((try? await database.pendings.waiting()) ?? []).filter { $0.isLumeRequest && !done.contains($0.id) }.map(\.agent))
    }

    /// O turno que atendeu um pedido do Lume terminou. O que o agente respondeu na conversa direta
    /// vai, como fala dele, para a conversa com o Lume; sem resposta, vai o motivo. As pendências
    /// do turno ainda não foram consumidas.
    func reportToLume(from agentID: AgentID, pendings: [Pending], turn: UUID, failure: String?) async {
        let places = Set(pendings.filter(\.isLumeRequest).map(\.conversationID))
        guard !places.isEmpty, let lume = try? await database.conversations.open(.lume, now: now()) else { return }
        let planet = agents.first { $0.id == agentID }?.planet ?? agentID.rawValue
        if let failure {
            await notice("\(planet) não atendeu o pedido do Lume: \(failure)", in: lume.id, isError: true, turn: turn)
        } else {
            var answered = false
            var cards: [String] = []
            var settled: [String] = []
            for place in places {
                let written = ((try? await database.conversations.messages(of: place, limit: Self.lumeReportWindow)) ?? [])
                    .filter { $0.turnID == turn && $0.author == .agent(agentID) }
                for message in written {
                    if let id = message.proposalID {
                        // A que o Órbita já aprovou sozinho não espera o usuário.
                        if (try? await database.proposals.get(id))?.isAutomatic == true {
                            settled.append(message.text)
                        } else {
                            cards.append(message.text)
                        }
                    } else if (try? await database.conversations.append(ConversationMessage(
                        conversationID: lume.id, author: .agent(agentID), text: message.text, turnID: turn, createdAt: now()
                    ))) != nil {
                        answered = true
                    }
                }
            }
            if !settled.isEmpty {
                let titles = settled.map { "“\($0)”" }.joined(separator: ", ")
                await notice(
                    "\(planet) propôs na conversa direta o que recomenda, e o Órbita respondeu sem você: \(titles).", in: lume.id, turn: turn
                )
            }
            if !cards.isEmpty {
                let titles = cards.map { "“\($0)”" }.joined(separator: ", ")
                await notice(
                    "\(planet) deixou \(cards.count == 1 ? "uma proposta" : "\(cards.count) propostas") na conversa direta, esperando você: \(titles).",
                    in: lume.id, turn: turn
                )
            } else if !answered, settled.isEmpty {
                await notice("\(planet) terminou o turno sem responder ao pedido do Lume.", in: lume.id, isError: true, turn: turn)
            }
        }
        await resumeLume(in: lume, done: Set(pendings.map(\.id)))
    }

    /// Quem devia uma resposta ao Lume saiu da equipe antes de dar.
    /// O pedido do Lume ficou sem quem responda: `reason` diz por quê, na conversa com ele, e o Lume
    /// conclui com o que tem.
    func lumeLost(_ reason: String) async {
        guard let lume = try? await database.conversations.open(.lume, now: now()) else { return }
        await notice(reason, in: lume.id, isError: true)
        await resumeLume(in: lume)
    }

    /// Chegou o que o Lume esperava da equipe. Ele conclui quando não espera mais ninguém: com dois
    /// pedidos em aberto, a primeira resposta só aparece na conversa.
    private func resumeLume(in lume: Conversation, done: Set<UUID> = []) async {
        if await askedByLume(done: done).isEmpty { startLume(in: lume, after: .team) }
        await broadcastConversation(lume.id)
    }

    private func finishLume(
        in conversation: UUID, result: Result<ReceptionTurn, any Error>, images: [TurnAssembler.TurnImage] = [],
        files: [TurnAssembler.TurnFile] = [], digestCovers: Int? = nil
    ) async {
        let turnID = UUID()
        switch result {
        case .success(let turn):
            // O resumo da conversa, quando a rodada o pediu: vale antes de a resposta entrar nela.
            if let digestCovers { await storeDigest(turn.digest, covering: digestCovers, of: conversation, by: .lume) }
            var actions = Array(turn.actions.prefix(Self.lumeActions))
            // A trava do Lume: sem o usuário escrever, ele não vai à equipe para sempre.
            var heldBack = false
            if actions.contains(where: Self.isAsk) {
                if lumeAsked >= Self.lumeAskRounds {
                    actions.removeAll(where: Self.isAsk)
                    heldBack = true
                } else {
                    lumeAsked += 1
                }
            }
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
                        await perform(action, in: conversation, turn: turnID, images: images, files: files)
                    }
                }
                if heldBack { await notice(Self.lumeHeldBack, in: conversation, isError: true, turn: turnID) }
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
