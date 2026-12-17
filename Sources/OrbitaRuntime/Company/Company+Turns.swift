import Foundation
import OrbitaCore
import OrbitaProviders

/// Os turnos dos agentes. Um agente roda um turno por vez, e o turno leva todas as pendências
/// dele que podem rodar agora: com o expediente desligado, só as da conversa direta (o que o
/// usuário escreveu ali, e o que o Lume pediu por ele).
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
            // Ele já espera a vez: se o que chegou é do usuário, passa para a frente da fila.
            if queued[agent] != nil { Task { [weak self] in await self?.promoteIfUserWaits(agent) } }
            return
        }
        let id = UUID()
        workers[agent] = (id, Task { [weak self] in await self?.work(agent, worker: id) })
    }

    private func isCurrent(_ worker: UUID, of agent: AgentID) -> Bool {
        workers[agent]?.id == worker && !Task.isCancelled
    }

    /// O que o agente tem para rodar agora.
    private enum Next {
        case turn(Agent, [Pending])
        /// Chegou pendência enquanto o banco respondia: a lista lida pode ser de antes dela.
        case again
        case stop
    }

    private func nextTurn(of agentID: AgentID, worker: UUID) async -> Next {
        // Espera a mudança em curso terminar: quem acordou o agente pode ainda estar gravando
        // outras pendências dele (um turno que o chama e muda a demanda dele), e o turno leva todas.
        await beginChange()
        rewake.remove(agentID)
        let waiting = ((try? await database.pendings.waiting(for: agentID)) ?? []).filter(isEligible)
        endChange()
        guard isCurrent(worker, of: agentID) else { return .stop }
        guard !waiting.isEmpty, let agent = agents.first(where: { $0.id == agentID }) else {
            return rewake.contains(agentID) ? .again : .stop
        }
        // O plano esgotou: nada roda até a volta, e as pendências ficam como estão.
        if let pause = provider.pause {
            await holdForPlan(pause, agent: agent, waiting: waiting)
            return .stop
        }
        return .turn(agent, waiting)
    }

    /// O turno traz algo que o usuário fez e espera: uma fala dele (na conversa direta, na conversa
    /// que é do agente ou chamando-o com @), um pedido dele pelo Lume ou a resposta a uma proposta.
    /// Esse turno passa na frente dos chamados entre agentes na fila. Passar na frente é só a ordem
    /// da espera: o turno que já roda vai até o fim.
    func waitsForUser(_ pendings: [Pending]) async -> Bool {
        var mentions: [UUID] = []
        for pending in pendings {
            switch pending.reason {
            case .directMessage, .userMessage, .lumeRequest: return true
            case .proposalAnswered(let id, _, _):
                // A que o Órbita aprovou sozinho não é o usuário: ela não passa à frente de ninguém.
                guard let proposal = try? await database.proposals.get(id), proposal.isAutomatic else { return true }
            case .mention(_, let message): mentions.append(message)
            default: break
            }
        }
        guard !mentions.isEmpty else { return false }
        let authors = (try? await database.conversations.authors(of: mentions)) ?? [:]
        return authors.values.contains(.user)
    }

    /// O agente espera a vez e chegou pendência nova: se ela é do usuário, ele vai para a frente.
    private func promoteIfUserWaits(_ agent: AgentID) async {
        guard queued[agent] != nil else { return }
        let waiting = ((try? await database.pendings.waiting(for: agent)) ?? []).filter(isEligible)
        guard await waitsForUser(waiting), let ticket = queued[agent] else { return }
        toolTurns.prioritize(ticket)
    }

    /// O turno do agente roda com ferramentas (as de arquivo ou a web) e, por isso, espera a vez.
    static func runsWithTools(_ agent: Agent) -> Bool {
        agent.skills.contains(.code) || agent.skills.contains(.web)
    }

    private func work(_ agentID: AgentID, worker: UUID) async {
        var announced = false
        while isCurrent(worker, of: agentID) {
            var next = await nextTurn(of: agentID, worker: worker)
            guard case .turn(let woken, let found) = next else {
                if case .again = next { continue }
                break
            }
            // A vez vem antes de o turno ser montado. Com ela na mão, as pendências e as conversas
            // são lidas de novo: o turno já vê o que os colegas escreveram enquanto ele esperava, e
            // leva junto as pendências que chegaram nesse tempo, em vez de virarem outro turno.
            var holdsTurn = false
            defer { if holdsTurn { toolTurns.release() } }
            let queues = Self.runsWithTools(woken)
            var ticket: UUID?
            if queues {
                holdsTurn = toolTurns.tryAcquire()
                if !holdsTurn {
                    // Sem vaga: ele aparece como "na fila" até a vez chegar.
                    ticket = UUID()
                    queued[agentID] = ticket
                }
            }
            if !announced {
                announced = true
                await broadcastSnapshot()
                for conversation in Set(found.map(\.conversationID)) { await broadcastConversation(conversation) }
            } else if ticket != nil {
                await broadcastSnapshot()
            }
            if let ticket {
                // O que o usuário espera passa na frente dos chamados entre agentes.
                let first = await waitsForUser(found)
                let got = (try? await toolTurns.acquire(id: ticket, priority: first)) != nil
                if queued[agentID] == ticket { queued[agentID] = nil }
                // Daqui em diante ninguém mais o promove: a prioridade que chegou tarde não fica guardada.
                toolTurns.forget(ticket)
                // Cancelado na fila (o agente saiu, o Helper está parando): não há vez a devolver.
                guard got else { break }
                holdsTurn = true
                await broadcastSnapshot()
            }
            if ticket != nil { next = await nextTurn(of: agentID, worker: worker) }
            guard case .turn(let agent, let waiting) = next else {
                if case .again = next { continue }
                break
            }
            await runTurn(of: agent, pendings: waiting, worker: worker)
        }
        guard workers[agentID]?.id == worker else { return }
        workers[agentID] = nil
        // As conversas já foram avisadas no fim de cada turno; falta o agente voltar a "em espera".
        if announced { await broadcastSnapshot() }
    }

    // MARK: Plano esgotado

    /// Marca a espera pela volta do plano. Quem escreveu na conversa direta fica sabendo, uma vez,
    /// que a resposta vem depois.
    private func holdForPlan(_ pause: ProviderPause, agent: Agent, waiting: [Pending]) async {
        schedulePlanReturn(at: pause.until)
        for conversation in Set(waiting.filter(\.isDirect).map(\.conversationID)) {
            let last = try? await database.conversations.messages(of: conversation, limit: 1).last
            guard last?.author != .system else { continue }
            await notice(
                "\(Self.text(of: pause.error)). \(agent.planet) responde quando o plano voltar.", in: conversation, isError: true
            )
            await broadcastConversation(conversation)
        }
        await broadcastSnapshot()
    }

    private func schedulePlanReturn(at until: Date) {
        if let planWait, planWait.until >= until { return }
        planWait?.task.cancel()
        // Um segundo a mais: acordar em cima da hora ainda encontraria o plano parado.
        let delay = max(0, until.timeIntervalSince(now())) + 1
        planWait = (until, Task { [weak self, sleep] in
            try? await sleep(.seconds(delay))
            guard !Task.isCancelled else { return }
            await self?.planReturned(until)
        })
    }

    private func planReturned(_ until: Date) async {
        guard planWait?.until == until else { return }
        planWait = nil
        await wakeWaiting()
        await broadcastSnapshot()
    }

    /// Cada leitura dos limites do plano. A parada que venceu acaba aqui também (e o erro do plano
    /// sai dos Ajustes), mesmo sem ninguém esperando por ela. Sem nenhum limite esgotado na leitura,
    /// a parada sem hora de volta era palpite: acaba, e a equipe volta sem esperar os 15 minutos.
    func planUsageRead(_ state: PlanUsageState) async {
        _ = provider.pause
        guard let usage = state.usage?.resolved(at: now()), !usage.limits.isEmpty,
              usage.limits.allSatisfy({ $0.usedPercent < 100 }),
              provider.liftGuessedPause(readAt: usage.fetchedAt) else { return }
        planWait?.task.cancel()
        planWait = nil
        await wakeWaiting()
        await broadcastSnapshot()
    }

    // MARK: Um turno

    /// As demandas que o agente vê no turno: o quadro inteiro para quem tem Coordenar; para os
    /// outros, as dele, as em que ele tem parte no código, as das pendências e as das conversas que
    /// o trouxeram (quem é chamado na conversa de uma demanda trabalha nela). Com mensagens do
    /// WhatsApp, também as que nasceram dessas conversas, mesmo de um colega ou concluídas há pouco:
    /// o que chega por lá pode completar o trabalho delas.
    private func visibleDemands(
        for agent: Agent, pendings: [Pending], in contexts: [TurnAssembler.ConversationContext],
        outside: [ContactID: TurnAssembler.OutsideChat]
    ) async -> [Demand] {
        let open = (try? await database.demands.open()) ?? []
        var visible: [Demand]
        if agent.skills.contains(.coordinate) {
            visible = open
        } else {
            let parts = Set(((try? await database.grants.active()) ?? []).filter { $0.agentID == agent.id }.map(\.demandID))
            visible = open.filter { $0.assignee == agent.id || parts.contains($0.id) }
            let wanted = Set(pendings.compactMap(\.demandID)).union(contexts.compactMap(\.conversation.demandID))
            for id in wanted where !visible.contains(where: { $0.id == id }) {
                if let demand = try? await database.demands.get(id) { visible.append(demand) }
            }
        }
        for demand in outside.values.flatMap(\.demands) where !visible.contains(where: { $0.id == demand.id }) {
            visible.append(demand)
        }
        return visible.sorted(by: Demand.boardOrder)
    }

    private func runTurn(of agent: Agent, pendings waiting: [Pending], worker: UUID) async {
        let startedAt = now()
        // O turno trabalha numa liberação de código só: as pendências das outras ficam para o seguinte.
        var pendings = waiting
        // As mensagens do WhatsApp são conferidas de novo; a pendência que ficou sem nenhuma sai aqui.
        let outside = await outsideChats(for: agent, pendings: &pendings)
        guard !pendings.isEmpty else { return }
        var code = await codeContext(for: agent, pendings: &pendings)
        // O que o turno revisa, com o diff lido agora; a revisão que não vale mais sai aqui.
        let reviews = await reviewContexts(for: agent, pendings: &pendings)
        guard isCurrent(worker, of: agent.id), !pendings.isEmpty else { return }
        // Daqui até o fim, o Parar sabe o que este turno leva (`Company+Stop.swift`).
        turnPendings[agent.id] = (worker, Set(pendings.map(\.id)))
        defer { if turnPendings[agent.id]?.worker == worker { turnPendings[agent.id] = nil } }
        // Com mensagem de fora no turno (o WhatsApp, ou o diff de uma revisão), a web só pesquisa:
        // abrir página fica para os outros turnos.
        let web: TurnAssembler.Web = !agent.skills.contains(.web) ? .none : (outside.isEmpty && reviews.isEmpty ? .open : .search)
        if code != nil {
            // Os PRs abertos das demandas do agente, como estão agora no GitHub: é assim que ele sabe do merge.
            await beginChange()
            let parts = Set(((try? await database.grants.active()) ?? []).filter { $0.agentID == agent.id }.map(\.demandID))
            for demand in (try? await database.demands.open()) ?? [] where demand.assignee == agent.id || parts.contains(demand.id) {
                await refreshPullRequest(of: demand, telling: false)
            }
            endChange()
            guard isCurrent(worker, of: agent.id) else { return }
        }
        var contexts: [TurnAssembler.ConversationContext] = []
        var seen: Set<UUID> = []
        for pending in pendings where seen.insert(pending.conversationID).inserted {
            guard let conversation = try? await database.conversations.get(pending.conversationID) else { continue }
            contexts.append(await context(of: conversation, limit: Self.historyLimit))
        }
        let demands = await visibleDemands(for: agent, pendings: pendings, in: contexts, outside: outside)
        // As conversas das demandas entram só pela referência: o agente pode falar nelas.
        var linked: [Conversation] = []
        for demand in demands where !seen.contains(demand.conversationID) {
            if let conversation = try? await database.conversations.get(demand.conversationID) { linked.append(conversation) }
        }
        // As skills da ficha, com o texto como foi instalado. Com ferramentas no turno, a pasta de
        // cada uma entra só para leitura.
        let hasTools = code != nil || web != .none
        let packs = await packContexts(for: agent, readable: hasTools)
        guard isCurrent(worker, of: agent.id) else { return }
        // Quem tem Banco de dados pode pedir consultas, quem tem Rotas de API, chamadas, e quem tem
        // Conectores, as ferramentas deles; quem tem Código, os logs do GitHub Actions: o Helper
        // roda e chama de novo, com o resultado, até `queryRounds` vezes. A última rodada não pede.
        // Num turno com mensagem de fora, as rotas e os conectores ficam de fora.
        let apiOff = !outside.isEmpty ? Self.apiOffWithOutside : reviews.isEmpty ? nil : Self.apiOffWithReview
        var readings: [TurnAssembler.QueryReading] = []
        var calls: [TurnAssembler.ApiCallResult] = []
        var connectorUses: [TurnAssembler.ConnectorUse] = []
        var logs: [TurnAssembler.LogReading] = []
        // Os logs inteiros ficam em arquivos que o agente lê com o Read e o Grep, só até o turno acabar.
        var logFolder: URL?
        defer { if let logFolder { ToolRunSetup.remove(logFolder) } }
        var earlier = UsageTotals()
        var uses: [ToolUse] = []
        var prompt: TurnAssembler.AgentPrompt
        var result: Result<Completion<TurnOutput>, any Error>
        var round = 1
        // O que o agente pediu para abrir (o texto de uma skill ou de um arquivo antigo): uma rodada
        // só por turno, fora da conta das consultas.
        var openedPacks: [String] = []
        var openedFiles: Set<TurnAssembler.FileKey> = []
        var openedLessons: Set<UUID> = []
        var hasOpened = false
        // O modelo deste turno: o da ficha, ou o da triagem quando só há mensagem nova do WhatsApp.
        // O prompt é o mesmo; só muda quem responde. Com o Kaggle escolhido e no ar, responde o
        // modelo de lá, com o prompt enxuto.
        var engine = await provider.engine()
        var caller = agent
        caller.model = engine.model(for: agent.model(for: pendings))
        // Por que o Kaggle largou o turno no meio, se largou: daí em diante quem responde é o Claude.
        var kaggleFailure: String?
        guard isCurrent(worker, of: agent.id) else { return }
        while true {
            let assembler = assembler.fitting(engine)
            let packs = assembler.fitted(packs, hasTools: hasTools)
            // Com o resultado de uma consulta, de uma chamada, de um conector ou um log na rodada, a web só pesquisa, como
            // no turno com mensagem de fora.
            let broughtText = !(readings.isEmpty && calls.isEmpty && connectorUses.isEmpty && logs.isEmpty)
            let roundWeb: TurnAssembler.Web = web == .open && broughtText ? .search : web
            // O Docker também sai com texto de fora. O log do CI é do próprio repositório: com ele na
            // rodada, o agente ainda reproduz a falha.
            code?.docker = dockerState(
                withOutside: !(outside.isEmpty && reviews.isEmpty && readings.isEmpty && calls.isEmpty && connectorUses.isEmpty)
            )
            prompt = assembler.agentTurn(
                agent: agent, team: agents, manual: manual, shiftIsOn: shiftIsOn, pendings: pendings, conversations: contexts,
                demands: demands, linked: linked, code: code, outside: outside, web: roundWeb, packs: packs,
                installed: agent.skills.contains(.prompts) ? self.packs : [],
                databases: databaseContext(for: agent, readings: readings, round: round),
                apis: apiContext(for: agent, results: calls, round: round, off: apiOff),
                connectors: connectorContext(for: agent, results: connectorUses, round: round, off: apiOff),
                logs: TurnAssembler.LogContext(readings: logs, roundsLeft: max(0, Self.queryRounds + 1 - round)),
                openedPacks: openedPacks, openedFiles: openedFiles, reviews: reviews,
                lessons: lessonIndex, openedLessons: openedLessons, orbit: orbit, now: startedAt
            )
            do {
                // As imagens das mensagens do turno vão depois do texto, com a legenda de cada uma.
                let images = promptImages(prompt.images)
                if hasTools {
                    // Quem tem Código roda com as ferramentas de arquivo (na pasta de trabalho, com a
                    // liberação); quem tem Web, com a pesquisa.
                    let run = try await runToolTurn(
                        of: caller, on: engine, prompt: prompt, code: code, web: roundWeb,
                        reading: packs.compactMap(\.folder) + [logFolder?.path].compactMap { $0 }, images: images
                    )
                    uses += run.uses
                    result = .success(run.completion)
                } else {
                    let request = CompletionRequest(
                        model: caller.model.model, system: prompt.system, user: prompt.user,
                        schema: prompt.schema, effort: caller.model.effort, timeout: Self.timeout(Self.turnTimeout, with: engine), images: images
                    )
                    result = .success(try await metered(account: agent.id, purpose: .chat).complete(request, returning: TurnOutput.self))
                }
            } catch ProviderError.kaggleUnavailable(let reason) where engine.isKaggle {
                // O notebook caiu ou não deu conta: a mesma rodada sai pelo Claude, do começo. O que as
                // rodadas anteriores consultaram e chamaram já está no turno, e não se repete.
                guard isCurrent(worker, of: agent.id) else { return }
                kaggleFailure = reason
                engine = .claude
                caller.model = agent.model(for: pendings)
                continue
            } catch {
                result = .failure(error)
            }
            // A rodada que pede para abrir, consultar ou chamar não vale como resposta: o resto da
            // saída dela é deixado de lado.
            guard case .success(let completion) = result else { break }
            let output = completion.output
            if !hasOpened, !output.open.isEmpty {
                let wanted = Self.opening(output.open, packs: packs, files: prompt.files)
                let wantedLessons = Self.openingLessons(output.open.lessons, among: lessonIndex, shown: prompt.lessons)
                if !wanted.packs.isEmpty || !wanted.files.isEmpty || !wantedLessons.isEmpty {
                    guard isCurrent(worker, of: agent.id) else { return }
                    hasOpened = true
                    openedPacks = wanted.packs
                    openedFiles = wanted.files
                    openedLessons = wantedLessons
                    earlier = earlier + Self.usage(of: completion)
                    continue
                }
            }
            guard round <= Self.queryRounds else { break }
            let asksDatabase = !output.queries.isEmpty && agent.skills.contains(.database) && !agent.databases.isEmpty
            let asksApi = !output.calls.isEmpty && agent.skills.contains(.api) && !agent.apis.isEmpty
            let asksConnector = !output.connectorCalls.isEmpty && agent.skills.contains(.connectors) && !agent.connectors.isEmpty
            let asksLogs = !output.logs.isEmpty && agent.skills.contains(.code) && code?.repositories.isEmpty == false
            guard asksDatabase || asksApi || asksConnector || asksLogs else { break }
            guard isCurrent(worker, of: agent.id) else { return }
            earlier = earlier + Self.usage(of: completion)
            if asksDatabase { readings += await runQueries(output.queries, of: agent) }
            if asksApi { calls += await runCalls(output.calls, of: agent, off: apiOff) }
            if asksConnector { connectorUses += await runConnectorCalls(output.connectorCalls, of: agent, off: apiOff) }
            if asksLogs, let code {
                if logFolder == nil { logFolder = Self.makeLogFolder() }
                logs += await readLogs(output.logs, in: code.repositories, into: logFolder)
            }
            guard isCurrent(worker, of: agent.id) else { return }
            round += 1
        }

        await beginChange()
        defer { endChange() }
        // O agente foi apagado, o usuário parou o turno ou o Helper está encerrando enquanto o modelo respondia.
        guard isCurrent(worker, of: agent.id) else { return }
        if case .failure(let error) = result, error is CancellationError { return }
        // O plano esgotou nesta chamada: as pendências ficam para a volta, e o laço do agente para.
        if case .failure(let error) = result, case ProviderError.planExhausted = error, provider.pause != nil { return }
        if let kaggleFailure, let conversation = pendings.first?.conversationID {
            await notice(Self.kaggleNotice(kaggleFailure), in: conversation)
        }
        // O pedido de abrir que sobrou na saída final não valeu: o motivo vai para o agente e para o usuário.
        var refusals: [String] = []
        if case .success(let completion) = result, !completion.output.open.isEmpty {
            refusals = Self.openRefusals(completion.output.open, packs: packs, files: prompt.files, alreadyOpened: hasOpened)
                + Self.lessonOpenRefusals(completion.output.open.lessons, among: lessonIndex, shown: prompt.lessons, alreadyOpened: hasOpened)
        }
        await finishTurn(
            of: agent.id, pendings: pendings, prompt: prompt, model: caller.model.model, startedAt: startedAt, result: result,
            uses: uses, readings: readings, calls: calls, connectorUses: connectorUses, logs: logs, earlier: earlier, refusals: refusals
        )
    }

    static func usage(of completion: Completion<TurnOutput>) -> UsageTotals {
        UsageTotals(
            calls: 1, inputTokens: completion.inputTokens, cacheReadTokens: completion.cacheReadTokens,
            cacheWriteTokens: completion.cacheWriteTokens, outputTokens: completion.outputTokens
        )
    }

    /// Confere e aplica cada item da saída. O que não vale é recusado com o motivo, que fica no
    /// registro do turno e num aviso na conversa; o resto segue.
    /// As demandas de que um turno tratou, para a conta do consumo: as das pendências e as das
    /// conversas delas; sem nenhuma, as que o turno criou.
    private func demands(of pendings: [Pending], created: [Demand]) async -> [UUID] {
        var found: [UUID] = []
        var seen: Set<UUID> = []
        for pending in pendings {
            guard seen.insert(pending.conversationID).inserted else { continue }
            let demand: UUID? = if let id = pending.demandID { id } else {
                (try? await database.conversations.get(pending.conversationID))?.demandID
            }
            if let demand, !found.contains(demand) { found.append(demand) }
        }
        return found.isEmpty ? created.map(\.id) : found
    }

    private func finishTurn(
        of agentID: AgentID, pendings: [Pending], prompt: TurnAssembler.AgentPrompt, model: String, startedAt: Date,
        result: Result<Completion<TurnOutput>, any Error>, uses: [ToolUse] = [],
        readings: [TurnAssembler.QueryReading] = [], calls: [TurnAssembler.ApiCallResult] = [],
        connectorUses: [TurnAssembler.ConnectorUse] = [], logs: [TurnAssembler.LogReading] = [],
        earlier: UsageTotals = UsageTotals(), refusals early: [String] = []
    ) async {
        let turnID = UUID()
        let planet = agents.first { $0.id == agentID }?.planet ?? agentID.rawValue
        var applied = Applied(touched: Set(pendings.map(\.conversationID)))
        early.forEach { applied.refuse($0) }
        var outcome = AgentTurn.Outcome.ok
        // As rodadas de consulta deste turno já foram cobradas: entram no registro dele.
        var usage = earlier

        // O que ele consultou no banco fica dito na conversa do turno, dê o turno certo ou não.
        if !readings.isEmpty, let conversation = pendings.first?.conversationID {
            await notice(Self.querySummary(readings, by: planet), in: conversation, turn: turnID)
        }
        // E o que ele chamou nas APIs também: uma chamada que deu certo já mudou o sistema de fora.
        if !calls.isEmpty, let conversation = pendings.first?.conversationID {
            await notice(Self.callSummary(calls, by: planet), in: conversation, turn: turnID)
        }
        if !connectorUses.isEmpty, let conversation = pendings.first?.conversationID {
            await notice(Self.connectorSummary(connectorUses, by: planet), in: conversation, turn: turnID)
        }
        if !logs.isEmpty, let conversation = pendings.first?.conversationID {
            await notice(Self.logSummary(logs, by: planet), in: conversation, turn: turnID)
        }

        switch result {
        case .success(let completion):
            usage = earlier + Self.usage(of: completion)
            // O que ele fez na pasta de trabalho fica dito na conversa da demanda, antes do que ele escreveu.
            if let grant = prompt.grants.first, let summary = Self.workSummary(uses),
               let demand = try? await database.demands.get(grant.demandID) {
                await notice("\(planet) trabalhou na pasta de trabalho da \(demand.ref): \(summary).", in: demand.conversationID, turn: turnID)
                applied.touched.insert(demand.conversationID)
            }
            if let agent = agents.first(where: { $0.id == agentID }) {
                await apply(completion.output, of: agent, prompt: prompt, turn: turnID, into: &applied)
            }
            // O que a equipe aprendeu neste turno fica dito na conversa: o usuário vê e corrige na tela Aprendizados.
            if !applied.learned.isEmpty, let conversation = pendings.first?.conversationID {
                await notice(applied.learned.joined(separator: "\n"), in: conversation, turn: turnID)
            }
            // O usuário perguntou e ficou sem resposta: a conversa diz isso, em vez de ficar muda.
            for conversation in Set(pendings.filter(\.isDirect).map(\.conversationID)).subtracting(applied.answered) {
                await notice("\(planet) terminou o turno sem responder aqui.", in: conversation, isError: true, turn: turnID)
            }
            // O que foi recusado aparece na conversa do turno: o agente lê na próxima vez, e o usuário vê.
            let refusals = applied.rejections.filter(\.isRefusal).map(\.text)
            if !refusals.isEmpty, let conversation = pendings.first?.conversationID {
                await notice(
                    "O Órbita recusou neste turno de \(planet):\n" + refusals.map { "- \($0)" }.joined(separator: "\n"),
                    in: conversation, turn: turnID
                )
            }
            failures[agentID] = nil
        case .failure(let error):
            let reason = Self.text(of: error)
            outcome = .failed(reason)
            failures[agentID] = reason
            for conversation in Set(pendings.map(\.conversationID)) {
                await notice(reason, in: conversation, isError: true, turn: turnID)
            }
            Self.log.error("Turno falhou: \(String(describing: type(of: error)), privacy: .public)")
        }

        // A revisão que este turno deixou em aberto se resolve aqui: nenhuma demanda fica presa nela.
        var broken: String?
        if case .failed(let reason) = outcome { broken = reason }
        await settleReviews(after: pendings, of: agentID, turn: turnID, failure: broken)

        // O que o Lume pediu volta para a conversa com ele, que conclui. Antes de as pendências
        // saírem: a conversa com o Lume segue "respondendo" do pedido até a conclusão, sem intervalo.
        var failure: String?
        if case .failed(let reason) = outcome { failure = reason }
        await reportToLume(from: agentID, pendings: pendings, turn: turnID, failure: failure)

        // As pendências saem mesmo quando o turno falha: tentar de novo sozinho repetiria a falha
        // sem ninguém pedir. O usuário vê o motivo na conversa e manda de novo.
        do {
            try await database.pendings.consume(pendings.map(\.id), by: turnID)
            try await database.turns.insert(AgentTurn(
                id: turnID, agent: agentID, pendings: pendings.map(\.id), model: model, startedAt: startedAt,
                endedAt: now(), outcome: outcome, rejections: applied.rejections.map(\.text), usage: usage,
                demands: await demands(of: pendings, created: applied.created)
            ))
        } catch {
            Self.log.error("Turno não pôde ser registrado: \(String(describing: type(of: error)), privacy: .public)")
            // Sem consumir, o mesmo turno rodaria para sempre: o agente para até a próxima pendência.
            workers[agentID]?.task.cancel()
        }
        for conversation in applied.touched { await broadcastConversation(conversation) }
        await broadcastSnapshot()
    }
}
