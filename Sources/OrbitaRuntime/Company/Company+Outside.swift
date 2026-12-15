import Foundation
import OrbitaConnectors
import OrbitaCore
import OrbitaProviders
import OrbitaStore

/// O mundo de fora: o WhatsApp de quem tem a habilidade Ler WhatsApp e a rotina de cada agente.
///
/// O bridge é somente leitura. Uma mensagem só é guardada se algum agente escuta a conversa e ela
/// não está em "Nunca ler"; ela vira pendência dos agentes que a escutam depois de a conversa
/// ficar parada, e entra no turno como dado não confiável. A do próprio usuário também: o que ele
/// escreve no WhatsApp pode contribuir para o trabalho.
extension Company {
    /// Quanto a conversa precisa ficar sem mensagem nova para o agente acordar, e o máximo que
    /// uma mensagem espera por isso.
    static let quietWait: TimeInterval = 180
    static let longestWait: TimeInterval = 1_800
    /// Quantas mensagens anteriores da conversa entram no turno, para contexto.
    static let outsideEarlier = 12
    /// Quantas mensagens novas de uma conversa um turno leva (as mais recentes).
    static let outsideFresh = 60
    /// As demandas que nasceram da conversa e entram no turno do WhatsApp: as abertas e as
    /// concluídas há até 14 dias, no máximo 10, das mais novas.
    static let outsideDemandDays: TimeInterval = 14 * 86_400
    static let outsideDemands = 10
    static let neverReadKey = "whatsapp.neverRead"
    static let privacyKey = "privacy"
    /// Dias de consumo que ficam no banco.
    static let usageDays = 30
    /// De quanto em quanto a retenção roda.
    static let housekeepingInterval: Duration = .seconds(6 * 3600)
    private static let noBridge = "O conector do WhatsApp não está instalado nesta cópia do Órbita."

    // MARK: Subida

    func startOutside() async {
        neverRead = await storedNeverRead()
        if let whatsapp {
            await refreshListeners()
            if await privacy().transcribeAudio { await whatsapp.setTranscription(true) }
            let events = whatsapp.events
            whatsappPump = Task { [weak self] in
                for await event in events { await self?.receive(event) }
            }
            await whatsapp.start()
        }
        // O Helper reiniciou com mensagens que ainda esperavam a conversa parar.
        var first: [ContactID: Date] = [:]
        for stored in (try? await database.chatMessages.unsettled()) ?? [] where first[stored.message.chat] == nil {
            first[stored.message.chat] = stored.arrivedAt
        }
        for (chat, date) in first { waitForQuiet(in: chat, since: date) }
        scheduleRoutines()
        // Com o relógio de verdade: é raro, e um relógio de teste que não dorme giraria sem parar.
        housekeeping = Task { [weak self] in
            while !Task.isCancelled {
                await self?.runRetention()
                do { try await Task.sleep(for: Self.housekeepingInterval, tolerance: .seconds(600)) } catch { return }
            }
        }
    }

    func stopOutside() async {
        whatsappPump?.cancel()
        whatsappPump = nil
        chatWaits.values.forEach { $0.task.cancel() }
        chatWaits.removeAll()
        routines.values.forEach { $0.task.cancel() }
        routines.removeAll()
        housekeeping?.cancel()
        housekeeping = nil
        await whatsapp?.stop()
    }

    /// A ficha de alguém mudou, alguém entrou ou saiu: quem escuta o quê e as rotinas acompanham.
    func refreshOutside() async {
        await refreshListeners()
        scheduleRoutines()
    }

    // MARK: Quem escuta

    private var blocked: Set<ContactID> { Set(neverRead.map(\.id)) }

    /// Os agentes que escutam a conversa agora: têm a habilidade, a conversa está na ficha e ela
    /// não está em "Nunca ler".
    func listeners(of chat: ContactID) -> [Agent] {
        guard !blocked.contains(chat) else { return [] }
        return agents.filter { $0.skills.contains(.readWhatsApp) && $0.listen.contains { $0.id == chat } }
    }

    func refreshListeners() async {
        guard let whatsapp else { return }
        let listening = agents.filter { $0.skills.contains(.readWhatsApp) && !$0.listen.isEmpty }
        await whatsapp.configure(
            listeners: listening.map { WhatsAppSource.Listener(agent: $0.id, chats: Set($0.listen.map(\.id))) },
            blocked: blocked
        )
    }

    // MARK: Entrada

    func receive(_ event: WhatsAppSource.Event) async {
        switch event {
        case .status(let status):
            broadcast(.whatsapp(status))
        case .sessionEnded:
            // O telefone removeu o dispositivo: vale o mesmo que "Desconectar".
            await forgetMessages()
        case .message(let delivery):
            await store(delivery.message, isMine: delivery.isMine, images: delivery.images)
        }
    }

    /// Guarda a mensagem, se alguém ainda escuta a conversa, e (re)começa a espera dela parar. A
    /// foto, já reduzida, é gravada junto e citada pela mensagem; sem a mensagem, ela não fica.
    func store(_ message: IncomingMessage, isMine: Bool, images: [NormalizedImage] = []) async {
        guard !listeners(of: message.chat).isEmpty, isMine || !blocked.contains(message.sender) else { return }
        var saved: [UUID] = []
        for image in images {
            do {
                saved.append(try database.images.save(image))
            } catch {
                Self.log.error("Imagem não pôde ser guardada: \(String(describing: type(of: error)), privacy: .public)")
            }
        }
        do {
            // `false`: o bridge repetiu uma mensagem já guardada (reconexão).
            guard try await database.chatMessages.insert(saved.isEmpty ? message : message.withImages(saved), isMine: isMine, arrivedAt: now()) else {
                database.images.discard(saved)
                return
            }
        } catch {
            database.images.discard(saved)
            // Nunca registre o conteúdo da mensagem: só o tipo do erro.
            Self.log.error("Mensagem não pôde ser guardada: \(String(describing: type(of: error)), privacy: .public)")
            return
        }
        database.images.settle(saved)
        storedSinceCapCheck += 1
        if storedSinceCapCheck >= 500 {
            storedSinceCapCheck = 0
            do {
                try await database.chatMessages.enforceCap()
                await sweepImages()
            } catch {
                Self.log.error("Teto das mensagens não pôde ser conferido: \(String(describing: type(of: error)), privacy: .public)")
            }
        }
        // A minha também espera a conversa parar e acorda quem escuta.
        waitForQuiet(in: message.chat, since: now())
    }

    /// Espera a conversa ficar `quietWait` sem mensagem nova, sem passar de `longestWait` desde a
    /// primeira que ainda espera.
    private func waitForQuiet(in chat: ContactID, since first: Date) {
        let started = chatWaits[chat]?.first ?? first
        chatWaits[chat]?.task.cancel()
        let fireAt = min(now().addingTimeInterval(Self.quietWait), started.addingTimeInterval(Self.longestWait))
        let delay = max(0, fireAt.timeIntervalSince(now()))
        let id = UUID()
        chatWaits[chat] = (started, id, Task { [weak self, sleep] in
            do { try await sleep(.milliseconds(Int(delay * 1000))) } catch { return }
            guard !Task.isCancelled else { return }
            await self?.settle(chat, wait: id)
        })
    }

    /// A conversa parou: as mensagens que esperavam viram uma pendência de cada agente que a escuta.
    private func settle(_ chat: ContactID, wait: UUID) async {
        await beginChange()
        defer { endChange() }
        guard chatWaits[chat]?.id == wait else { return }
        chatWaits[chat] = nil
        let waiting = (try? await database.chatMessages.unsettled(in: chat)) ?? []
        guard !waiting.isEmpty else { return }
        let fresh = waiting.filter { $0.isMine || !blocked.contains($0.message.sender) }.suffix(Self.outsideFresh).map(\.message.id)
        var woken: [AgentID] = []
        if !fresh.isEmpty {
            for agent in listeners(of: chat) {
                do {
                    let conversation = try await database.conversations.open(.direct(agent.id), now: now())
                    try await database.pendings.insert(Pending(
                        agent: agent.id, reason: .whatsapp(conversation: conversation.id, chat: chat, messages: fresh), createdAt: now()
                    ))
                    woken.append(agent.id)
                } catch {
                    Self.log.error("Pendência do WhatsApp não pôde ser gravada: \(String(describing: type(of: error)), privacy: .public)")
                }
            }
        }
        try? await database.chatMessages.settle(waiting.map(\.message.id), at: now())
        woken.forEach(wake)
        await broadcastSnapshot()
    }

    /// Sem sessão não há o que guardar: o que foi lido sai do banco, e nada mais espera.
    private func forgetMessages() async {
        chatWaits.values.forEach { $0.task.cancel() }
        chatWaits.removeAll()
        do {
            try await database.chatMessages.purgeAll()
        } catch {
            Self.log.error("Mensagens não puderam ser apagadas: \(String(describing: type(of: error)), privacy: .public)")
        }
        // As fotos lidas saem junto com as mensagens.
        await sweepImages()
    }

    // MARK: No turno

    /// As conversas do WhatsApp que as pendências do turno trazem, com as demandas que nasceram
    /// delas. A conferência é refeita aqui: a pendência pode ter esperado o expediente ligar depois
    /// de a escuta mudar ou de a mensagem sair do banco. As pendências que ficaram sem mensagem
    /// saem de `pendings` e são consumidas.
    func outsideChats(for agent: Agent, pendings: inout [Pending]) async -> [ContactID: TurnAssembler.OutsideChat] {
        var wanted: [ContactID: [String]] = [:]
        var order: [ContactID] = []
        for pending in pendings {
            guard case .whatsapp(_, let chat, let messages) = pending.reason else { continue }
            if wanted[chat] == nil { order.append(chat) }
            wanted[chat, default: []] += messages.filter { !(wanted[chat] ?? []).contains($0) }
        }
        guard !order.isEmpty else { return [:] }
        var chats: [ContactID: TurnAssembler.OutsideChat] = [:]
        var number = 0
        for chat in order {
            guard listeners(of: chat).contains(where: { $0.id == agent.id }) else { continue }
            let ids = wanted[chat] ?? []
            let held = ((try? await database.chatMessages.messages(ids)) ?? [])
                .filter { $0.message.chat == chat && ($0.isMine || !blocked.contains($0.message.sender)) }
            guard let first = held.first else { continue }
            let earlier = (try? await database.chatMessages.earlier(
                in: chat, before: first.message.sentAt, excluding: ids, limit: Self.outsideEarlier
            )) ?? []
            let name = agent.listen.first { $0.id == chat }?.name ?? first.message.chatName
            chats[chat] = TurnAssembler.OutsideChat(
                name: name, isGroup: first.message.isGroup,
                earlier: earlier.filter { $0.isMine || !blocked.contains($0.message.sender) }
                    .map { .init(ref: nil, message: $0.message, isMine: $0.isMine) },
                fresh: held.map { stored in
                    number += 1
                    return .init(ref: "m\(number)", message: stored.message, isMine: stored.isMine)
                },
                demands: await demands(quoting: chat)
            )
        }
        let dead = pendings.filter { pending in
            if case .whatsapp(_, let chat, _) = pending.reason { return chats[chat] == nil }
            return false
        }
        if !dead.isEmpty {
            try? await database.pendings.consume(dead.map(\.id), by: UUID())
            pendings.removeAll { pending in dead.contains { $0.id == pending.id } }
        }
        return chats
    }

    /// As demandas que nasceram de uma mensagem da conversa e ainda podem receber o que chega por
    /// ela: as abertas e as concluídas há pouco (essas o agente não reabre: pergunta ao usuário).
    private func demands(quoting chat: ContactID) async -> [Demand] {
        let since = now().addingTimeInterval(-Self.outsideDemandDays)
        let found = (try? await database.demands.quoting(chats: [chat])) ?? []
        return Array(found.filter { $0.state.isOpen || ($0.state == .done && $0.updatedAt >= since) }.prefix(Self.outsideDemands))
    }

    // MARK: Rotinas

    /// O horário de quem tem uma rotina esperando a hora.
    var scheduledRoutines: [AgentID: String] { routines.mapValues(\.source) }

    /// Uma tarefa por agente com rotina, dormindo até a próxima hora. Quem mudou ou perdeu a
    /// rotina tem a tarefa trocada.
    func scheduleRoutines() {
        for (id, entry) in routines where agents.first(where: { $0.id == id })?.routine != entry.source {
            entry.task.cancel()
            routines[id] = nil
        }
        for agent in agents {
            guard let source = agent.routine, routines[agent.id] == nil, let cron = CronExpression(source) else { continue }
            let id = agent.id
            routines[id] = (source, Task { [weak self, now, sleep, calendar] in
                while !Task.isCancelled {
                    guard let next = cron.next(after: now(), calendar: calendar) else { return }
                    do {
                        // Em trechos curtos, para acompanhar mudança de relógio e de fuso.
                        while now() < next {
                            let remaining = Duration.milliseconds(Int(next.timeIntervalSince(now()) * 1000) + 1)
                            try await sleep(min(remaining, .seconds(15 * 60)))
                        }
                    } catch { return }
                    guard !Task.isCancelled else { return }
                    await self?.routineFired(id, at: next)
                }
            })
        }
    }

    /// A hora chegou: o agente ganha a pendência da rotina. Com o expediente desligado ela fica
    /// guardada; uma rotina que já espera não empilha outra.
    private func routineFired(_ id: AgentID, at date: Date) async {
        await beginChange()
        defer { endChange() }
        guard agents.contains(where: { $0.id == id && $0.routine != nil }) else { return }
        let waiting = (try? await database.pendings.waiting(for: id)) ?? []
        guard !waiting.contains(where: { if case .routine = $0.reason { true } else { false } }) else { return }
        do {
            let conversation = try await database.conversations.open(.direct(id), now: now())
            try await database.pendings.insert(Pending(agent: id, reason: .routine(conversation: conversation.id, at: date), createdAt: now()))
        } catch {
            Self.log.error("Rotina não pôde ser gravada: \(String(describing: type(of: error)), privacy: .public)")
            return
        }
        wake(id)
        await broadcastSnapshot()
    }

    // MARK: Pedidos

    func respondToWhatsApp(_ request: CompanyRequest) async throws -> CompanyResponse {
        switch request {
        case .whatsappStatus:
            return .whatsapp(await whatsapp?.currentStatus() ?? WhatsAppStatus(state: .disconnected))

        case .whatsappConnect:
            guard let whatsapp else { return .failure(message: Self.noBridge) }
            try await whatsapp.connect()
            return .whatsapp(await whatsapp.currentStatus())

        case .whatsappDisconnect:
            guard let whatsapp else { return .failure(message: Self.noBridge) }
            try await whatsapp.disconnect()
            // Desconectar leva junto o que foi lido: a sessão no bridge e as mensagens no banco.
            await forgetMessages()
            return .whatsapp(await whatsapp.currentStatus())

        case .listChats(let query):
            guard let whatsapp else { return .failure(message: Self.noBridge) }
            let text = query?.trimmingCharacters(in: .whitespacesAndNewlines)
            return .chats(try await whatsapp.listChats(query: (text ?? "").isEmpty ? nil : text))

        case .neverRead:
            return .neverRead(neverRead)

        case .setNeverRead(let chats):
            var seen: Set<ContactID> = []
            let list = chats.filter { seen.insert($0.id).inserted }
            guard list.count <= ListenedChat.maxNeverRead else {
                return .failure(message: "“Nunca ler” guarda no máximo \(ListenedChat.maxNeverRead) conversas.")
            }
            try await sharedSettings.set(try OrbitaJSON.encodeString(list), for: Self.neverReadKey)
            try await adoptNeverRead(list)
            return .neverRead(neverRead)

        case .privacy:
            return .privacy(await privacy())

        case .setPrivacy(let incoming):
            guard PrivacySettings.retentionChoices.contains(incoming.retentionDays) else {
                return .failure(message: "Prazo de retenção inválido: \(incoming.retentionDays) dias.")
            }
            if incoming.transcribeAudio, await privacy().transcribeAudio {
                // Já estava ligada: gravar o resto (a retenção) não depende de o reconhecimento estar pronto agora.
                await whatsapp?.setTranscription(true)
            } else if incoming.transcribeAudio {
                // Só liga com o reconhecimento local pronto. Aqui o macOS pode pedir a permissão de fala;
                // sem ela nada é gravado e o motivo volta para a tela.
                let status = await whatsapp?.setTranscription(true, asking: true) ?? .missing
                guard status.state == .ready else {
                    return .failure(message: status.reason ?? "A transcrição não pôde ser ligada.")
                }
            } else {
                await whatsapp?.setTranscription(false)
            }
            let settings = PrivacySettings(retentionDays: incoming.retentionDays, transcribeAudio: incoming.transcribeAudio)
            try await sharedSettings.set(try OrbitaJSON.encodeString(settings), for: Self.privacyKey)
            await runRetention()
            return .privacy(settings)

        case .transcription:
            return .transcription(await whatsapp?.transcriptionStatus() ?? .missing)

        default:
            return .failure(message: "Pedido fora do WhatsApp.")
        }
    }

    private func storedNeverRead() async -> [ListenedChat] {
        guard let text = try? await sharedSettings.value(for: Self.neverReadKey) else { return [] }
        return (try? OrbitaJSON.decode([ListenedChat].self, from: text)) ?? []
    }

    /// Passa a valer a lista dada. O que já tinha sido lido das conversas novas dela sai do banco na
    /// hora, com as fotos.
    private func adoptNeverRead(_ list: [ListenedChat]) async throws {
        let added = list.map(\.id).filter { !blocked.contains($0) }
        neverRead = list
        // Antes de apagar: nada dessas conversas entra enquanto o banco é limpo.
        await refreshListeners()
        for chat in added { chatWaits.removeValue(forKey: chat)?.task.cancel() }
        try await database.chatMessages.purge(chats: added)
        await sweepImages()
    }

    /// "Nunca ler" ou a privacidade mudou em outra órbita: vale aqui também, na hora.
    func followSharedSettings() async {
        await beginChange()
        defer { endChange() }
        do {
            try await adoptNeverRead(await storedNeverRead())
        } catch {
            Self.log.error("“Nunca ler” não pôde ser aplicado: \(String(describing: type(of: error)), privacy: .public)")
        }
        await runRetention()
        broadcast(.neverRead(neverRead))
        broadcast(.privacy(await privacy()))
    }

    func privacy() async -> PrivacySettings {
        guard let stored = try? await sharedSettings.value(for: Self.privacyKey),
              let settings = try? OrbitaJSON.decode(PrivacySettings.self, from: stored) else {
            return PrivacySettings()
        }
        return settings
    }

    /// Apaga as mensagens mais antigas que o prazo e confere o teto. As demandas e as citações ficam.
    func runRetention() async {
        let days = await privacy().retentionDays
        do {
            try await database.chatMessages.purge(olderThan: now().addingTimeInterval(-Double(days) * 86_400))
            try await database.chatMessages.enforceCap()
            // O consumo não tem conteúdo de ninguém: fica 30 dias, seja qual for a retenção das mensagens.
            let oldest = now().addingTimeInterval(-Double(Self.usageDays) * 86_400)
            try await database.usage.purge(before: UsageMeter.dayKey(oldest, calendar: calendar))
        } catch {
            Self.log.error("Retenção falhou: \(String(describing: type(of: error)), privacy: .public)")
        }
        // As fotos das mensagens que saíram, e o que sobrou de uma gravação interrompida.
        await sweepImages()
    }
}
