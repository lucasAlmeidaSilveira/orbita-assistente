import Foundation
import OrbitaCore
import OrbitaProviders

/// A conversa do painel do Lume: ele lê o sistema, responde, cria agentes como no Lançar e propõe
/// mudanças em cartões. Nada muda sem o clique em Confirmar (`RuntimeService+LumeActions`).
extension RuntimeService {
    static let lumeModelKey = "lumeModel"

    // MARK: Modelo da conversa

    func loadLumeModel() async {
        guard let text = try? await database.settings.value(for: Self.lumeModelKey),
              let stored = try? OrbitaJSON.decode(ModelRef.self, from: text),
              ModelCatalog.entries.contains(where: { $0.model == stored })
        else { return }
        lumeModel = stored
    }

    func setLumeModel(_ model: ModelRef) async throws -> RuntimeResponse {
        guard ModelCatalog.entries.contains(where: { $0.model == model }) else {
            return .failure(message: "Esse modelo não está na lista do Órbita.")
        }
        guard model != lumeModel else { return .ok }
        try await database.settings.set(try OrbitaJSON.encodeString(model), for: Self.lumeModelKey)
        lumeModel = model
        await broadcastSnapshot()
        return .ok
    }

    // MARK: Rodadas

    /// Chama o Lume até ele responder: cada leitura (ou a busca de nomes) volta para ele com o
    /// resultado, até `LumeLimits.assistantRounds` rodadas. Só a última resposta vai ao app, com as
    /// ações dela em cartões.
    func runAssistant(_ id: UUID) async {
        var toolResult: LumePromptInput.ToolResult?
        var reading: String?
        var searchWarning: String?
        var tested: LumeTestOutcome?
        var last: LumeAssistantTurn?
        defer {
            if lumeConversations[id] != nil {
                lumeConversations[id]?.task = nil
                lumeConversations[id]?.lastActive = now()
            }
        }

        for round in 1...LumeLimits.assistantRounds {
            guard let conversation = lumeConversations[id], !Task.isCancelled else { return }
            let model = lumeModel
            guard let base = providers[model.provider] else {
                return finishLume(id, error: ProviderError.unavailable(model.provider).localizedDescription)
            }
            // A conversa gasta do orçamento do Lume, como o Lançar.
            let provider = metered(base, account: .lume, budget: lumeBudget, purpose: .lume)
            let input = await assistantInput(conversation, toolResult: toolResult, reading: reading, round: round)
            let prompt = assembler.lumeAssistant(input, now: now())
            let turn: LumeAssistantTurn
            do {
                turn = try await provider.complete(CompletionRequest(
                    model: model.model, system: prompt.system, user: prompt.user,
                    schema: LumeAssistantTurn.jsonSchema, maxTokens: LumeLimits.maxTokens,
                    effort: ModelCalls.lumeEffort, cachesSystem: true, timeout: ClaudeCodeTimeouts.lume
                ), returning: LumeAssistantTurn.self).output
            } catch ProviderError.invalidOutput {
                return finishLume(id, error: Self.lumeOutOfFormat)
            } catch let error as BudgetError {
                return finishLume(id, error: "O Lume parou por hoje. \(error.localizedDescription)")
            } catch ProviderError.planExhausted(let resetsAt) {
                return finishLume(id, error: lumePlanText(resetsAt))
            } catch {
                guard !Task.isCancelled else { return }
                let reason = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
                return finishLume(id, error: "O Lume não respondeu: \(reason)")
            }
            guard var current = lumeConversations[id], !Task.isCancelled else { return }
            if let problem = lumeProblem(turn.creation, in: current) ?? assistantProblem(turn) {
                Self.log.error("Turno do Lume inválido: \(problem, privacy: .public)")
                return finishLume(id, error: Self.lumeOutOfFormat)
            }
            apply(turn.creation, to: &current)
            lumeConversations[id] = current
            last = turn
            toolResult = nil
            reading = nil

            let isLast = round == LumeLimits.assistantRounds
            if turn.read.kind != .none, !isLast {
                reading = await lumeRead(turn.read)
                continue
            }
            switch turn.tool {
            case .none:
                break
            case .searchPlanetNames:
                guard !isLast else { break }
                let query = PlanetNameQuery(idea: turn.idea ?? "", avoid: agents.map(\.planet))
                let searcher = metered(base, account: .lume, budget: lumeBudget, purpose: .names)
                switch await PlanetNameSearch(provider: searcher, model: ModelCatalog.planetNames.model).run(query) {
                case .found(let found):
                    toolResult = .names(found)
                    for candidate in found where !current.candidates.contains(candidate) {
                        lumeConversations[id]?.candidates.append(candidate)
                    }
                case .unavailable(let reason):
                    toolResult = .namesUnavailable(reason)
                    searchWarning = reason == ClaudeCodeSearchUnavailable.reason ? Self.lumeNoSearch : Self.lumeOffline
                }
            case .searchChats:
                guard !isLast else { break }
                toolResult = await lumeSearchChats(turn.idea ?? "", in: id)
            case .testOnHistory:
                tested = await lumeTest(current)
            }
            if toolResult == nil { break }
        }

        guard let last, lumeConversations[id] != nil, !Task.isCancelled else { return }
        let cards = await propose(last, in: id)
        guard let conversation = lumeConversations[id], !Task.isCancelled else { return }
        var text = last.text
        if let searchWarning { text += "\n\n" + searchWarning }
        if let tested { text += "\n\n" + LumeTestSummary.text(tested) }
        var testResult: [PreviewItem]?
        if case .tested(let items, _, _) = tested { testResult = items }
        let options = last.nameOptions.compactMap { option in
            conversation.candidates.first { $0.name == option.name && $0.source == option.source }
        }
        let message = LumeMessage(
            role: .lume, text: text, questions: conversation.questions, manifestDraft: conversation.draft,
            inferredFields: conversation.inferred.map(\.rawValue), issues: conversation.issues, nameOptions: options,
            connections: last.editsAgent ? [] : lumeTrajectories(last.connections, draft: conversation.draft),
            replies: last.replies,
            testResult: testResult.flatMap { items in
                conversation.draft.map { testedBehaviours.contains(AgentManifestDraft($0)) } == true ? items : nil
            },
            actions: cards,
            chats: lumeFoundChats(conversation)
        )
        // Na conversa fica o que o app mostrou: o aviso, o resumo do teste e os cartões com o estado
        // de cada um, para o Lume saber na mensagem seguinte o que já propôs.
        var stored = text
        if !cards.isEmpty {
            stored += "\n[cartões: " + cards.map { card in
                card.state == .failed ? "\(card.title) (não deu: \(card.error ?? ""))" : "\(card.title) (esperando o clique)"
            }.joined(separator: "; ") + "]"
        }
        if stored != last.text, var updated = lumeConversations[id], let index = updated.lines.lastIndex(where: { $0.role == .lume }) {
            updated.lines[index] = .init(role: .lume, text: stored)
            lumeConversations[id] = updated
        }
        broadcast(.lumeMessage(conversationID: id, message))
    }

    /// Conferência em código do que a conversa acrescenta ao turno do Lançar. Ação com id errado
    /// não invalida o turno: vira um cartão "não deu" com o motivo (`propose`).
    func assistantProblem(_ turn: LumeAssistantTurn) -> String? {
        if turn.actions.count > LumeLimits.actions { return "mais de \(LumeLimits.actions) ações" }
        let edits = turn.actions.filter { $0.kind == .editAgent }
        if edits.count > 1 { return "mais de uma edição de agente" }
        if !edits.isEmpty, turn.draft == nil { return "edição sem o manifesto" }
        if !edits.isEmpty, turn.tool != .none { return "edição com ferramenta de criar agente" }
        if turn.read.kind == .decisions, !(1...7).contains(turn.read.days) { return "leitura de decisões fora de 1 a 7 dias" }
        if turn.read.kind != .none, turn.tool != .none { return "leitura e ferramenta na mesma rodada" }
        return nil
    }

    private func assistantInput(
        _ conversation: LumeConversation, toolResult: LumePromptInput.ToolResult?, reading: String?, round: Int
    ) async -> LumeAssistantInput {
        let snapshot = await snapshot()
        var whatsappState: WhatsAppStatus.State?
        if whatsapp != nil, case .whatsapp(let status)? = try? await respondToWhatsApp(.whatsappStatus) {
            whatsappState = status.state
        }
        let anthropic = providerStatus(.anthropic)
        let access = (anthropic.access == .claudeCode ? "Claude Code" : "chave de API")
            + (anthropic.isReady ? ", pronto" : ", não está pronto")
        return LumeAssistantInput(
            creation: await lumeInput(conversation, toolResult: toolResult, round: round),
            status: snapshot.agentStatus,
            trajectories: trajectories,
            approvals: snapshot.pendingApprovals,
            usage: await usageReport(),
            lumeBudget: lumeBudget,
            lumeModel: lumeModel,
            privacy: await privacy(),
            whatsapp: whatsappState,
            access: access,
            plan: plan.state,
            reading: reading
        )
    }

    // MARK: Leituras

    /// A leitura pedida, em texto escapado para os dados não confiáveis. Só lê: nada aqui chama o
    /// modelo nem grava.
    func lumeRead(_ read: LumeAssistantTurn.Read) async -> String {
        let E = PromptAssembler.escape
        let line = { (text: String, limit: Int) in E(PromptAssembler.oneLine(text, limit: limit)) }
        switch read.kind {
        case .none:
            return ""

        case .agent:
            guard let agent = agents.first(where: { $0.id.rawValue == read.agent }) else {
                return "agente \(line(read.agent, 40)): não existe"
            }
            let json = (try? OrbitaJSON.promptString(AgentManifestDraft(agent))) ?? "?"
            let disabled = agent.rules.filter { !$0.isEnabled }.count
            return [
                "agente \(agent.id.rawValue), manifesto no formato do rascunho:",
                E(json),
                "limite: \(agent.budget.maxTokensPerDay) tokens por dia, \(agent.budget.maxCallsPerMinute) chamadas por minuto",
                disabled > 0 ? "regras desligadas (ficam como estão): \(disabled)" : "",
            ].filter { !$0.isEmpty }.joined(separator: "\n")

        case .decisions:
            let agent = read.agent.isEmpty ? nil : agents.first { $0.id.rawValue == read.agent }
            if !read.agent.isEmpty, agent == nil { return "decisões de \(line(read.agent, 40)): o agente não existe" }
            let since = now().addingTimeInterval(-Double(read.days) * 86_400)
            let search = read.search.trimmingCharacters(in: .whitespaces)
            let query = DecisionQuery(
                agents: agent.map { [$0.id] }, search: search.isEmpty ? nil : search, limit: LumeLimits.readDecisions * 3
            )
            guard case .decisionLog(let entries)? = try? await respondToLog(.decisionLog(query)) else {
                return "decisões: não consegui ler o log"
            }
            let recent = entries.filter { $0.decision.createdAt >= since }.prefix(LumeLimits.readDecisions)
            guard !recent.isEmpty else { return "decisões dos últimos \(read.days) dias: nenhuma" }
            // O texto de quem está em "Nunca ler" não vai ao modelo, mesmo de decisão antiga.
            let blocked = blockedContacts()
            let time = Date.ISO8601FormatStyle(timeZoneSeparator: .colon, includingFractionalSeconds: false, timeZone: assembler.timeZone)
            var lines = ["decisões dos últimos \(read.days) dias (\(recent.count), da mais recente):"]
            for entry in recent {
                let decision = entry.decision
                var text = "- \(decision.createdAt.formatted(time)) · \(decision.agent.rawValue) · \(decision.verdict.rawValue)"
                    + " · confiança \(decision.confidence.rawValue) · \(line(decision.summary, 200))"
                if let error = decision.error { text += " · erro: \(line(error, 120))" }
                if entry.correction != nil { text += " · corrigida" }
                if let message = entry.message {
                    if blocked.contains(message.sender) || blocked.contains(message.chat) {
                        text += " | mensagem de um contato em “Nunca ler”"
                    } else {
                        text += " | mensagem de \(line(message.senderName, 40)) em \(line(message.chatName, 40)): \(line(message.text, 200))"
                    }
                }
                lines.append(text)
            }
            return lines.joined(separator: "\n")

        case .tasks:
            guard let all = try? await database.tasks.query(TaskQuery()) else { return "tarefas: não consegui ler" }
            let projects = (try? await database.projects.all()) ?? []
            let search = read.search.trimmingCharacters(in: .whitespaces).foldedForMatching
            let found = all
                .filter { search.isEmpty || $0.title.foldedForMatching.contains(search) }
                .sorted { ($0.status == .done ? 1 : 0, $1.createdAt) < ($1.status == .done ? 1 : 0, $0.createdAt) }
                .prefix(LumeLimits.readTasks)
            guard !found.isEmpty else { return search.isEmpty ? "tarefas: nenhuma" : "tarefas com “\(line(read.search, 40))”: nenhuma" }
            let day = Date.ISO8601FormatStyle(timeZone: assembler.timeZone).year().month().day()
            var lines = ["tarefas (\(found.count), as abertas primeiro):"]
            for task in found {
                let project = task.project.flatMap { id in projects.first { $0.id == id }?.name } ?? "Caixa geral"
                var text = "- id \(task.id.uuidString) · \(line(task.title, 160)) · projeto \(line(project, 60)) · \(task.status.rawValue)"
                if let due = task.due { text += " · prazo \(due.formatted(day))" }
                if let urgency = task.urgency { text += " · urgência \(urgency.rawValue)" }
                if task.needsCode { text += " · pede código" }
                lines.append(text)
            }
            return lines.joined(separator: "\n")

        case .activity:
            guard let activity = try? await flowActivity() else { return "atividade de hoje: não consegui ler" }
            var lines = ["hoje, por ligação:"]
            for trajectory in trajectories {
                var text = "- \(PromptAssembler.emitterText(trajectory.from)) → \(trajectory.to.rawValue): \(activity.trajectories[trajectory.id] ?? 0)"
                if let pending = activity.pending[trajectory.id] { text += " · \(pending.count) esperando a entrega agrupada" }
                lines.append(text)
            }
            if trajectories.isEmpty { lines.append("(nenhuma ligação)") }
            lines.append("hoje, o que cada agente publicou:")
            let published = activity.outputs.sorted { $0.key.rawValue < $1.key.rawValue }
            for (agent, kinds) in published {
                let counts = kinds.sorted { $0.key.rawValue < $1.key.rawValue }.map { "\($0.value) \($0.key.rawValue)" }
                lines.append("- \(agent.rawValue): \(counts.joined(separator: ", "))")
            }
            if published.isEmpty { lines.append("(nada)") }
            return lines.joined(separator: "\n")
        }
    }

    // MARK: Lançar na conversa

    /// "Lançar em órbita" no painel do Lume: lança o rascunho que a conversa guarda, pelo mesmo
    /// pedido do Lançar (teste exigido, validação, ligações). Lançado, a conversa segue sem rascunho.
    func launchFromLume(_ id: UUID, trajectories proposed: [Trajectory]) async -> RuntimeResponse {
        guard let conversation = lumeConversations[id], conversation.kind == .assistant else {
            return .failure(message: Self.lumeLost)
        }
        guard conversation.task == nil else { return .failure(message: "Espere o Lume terminar de responder.") }
        guard let draft = conversation.draft else { return .failure(message: "Não há rascunho para lançar.") }
        let response = await handle(.launch(draft, trajectories: proposed))
        guard case .ok = response, var current = lumeConversations[id] else { return response }
        current.draft = nil
        current.inferred = []
        current.questions = []
        current.issues = []
        current.userDefined = []
        current.asked = []
        current.lines.append(.init(role: .user, text: "Lancei \(draft.planet) em órbita."))
        current.lines = Array(current.lines.suffix(LumeLimits.storedLines))
        current.lastActive = now()
        lumeConversations[id] = current
        return response
    }
}
