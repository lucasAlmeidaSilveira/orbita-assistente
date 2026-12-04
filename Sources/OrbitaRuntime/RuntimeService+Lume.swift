import Foundation
import OrbitaConnectors
import OrbitaCore
import OrbitaProviders

/// Uma conversa com o Lume (fase 4, decisões 2 a 6). Só na memória do Helper.
struct LumeConversation: Sendable {
    /// No Lançar ele só cria agentes; no painel do Lume ele também lê o sistema e propõe mudanças.
    enum Kind: Sendable { case launch, assistant }

    var kind: Kind = .launch
    var lines: [LumePromptInput.Line] = []
    var draft: AgentManifest?
    var inferred: [ManifestField] = []
    var questions: [OpenQuestion] = []
    /// Perguntas já feitas (texto comparado sem acento): contam para o limite de 3 por conversa.
    var asked: Set<String> = []
    /// Campos que o usuário corrigiu à mão: o nome dele não precisa estar na lista de planetas.
    var userDefined: Set<ManifestField> = []
    /// Nomes que `searchPlanetNames` confirmou nesta conversa, com a fonte.
    var candidates: [PlanetNameCandidate] = []
    /// Conversas que `searchChats` achou nesta conversa: continuam conhecidas nas mensagens seguintes.
    var foundChats: [ChatSummary] = []
    var issues: [ManifestIssue] = []
    var lastActive: Date
    /// A resposta em andamento; com ela, a conversa não aceita outra mensagem nem correção.
    var task: Task<Void, Never>?
    /// Painel do Lume: as ações propostas, pelo id do cartão. Só o clique em Confirmar as executa.
    var actions: [UUID: LumeProposal] = [:]

    var questionsLeft: Int { max(0, LumeLimits.questions - asked.count) }
}

extension RuntimeService {
    static let lumeLost = "A conversa com o Lume foi perdida. Comece de novo com o rascunho atual."
    static let lumeOffline = "Sem acesso à internet: escolhi da lista de partida."
    /// Pelo Claude Code não há busca na web (fase 8, decisão 12).
    static let lumeNoSearch = "Pelo Claude Code não há busca de nomes: escolhi da lista de partida."
    static let lumeOutOfFormat = "O Lume respondeu fora do formato; tente de novo."

    func respondToLume(_ request: RuntimeRequest) async throws -> RuntimeResponse {
        pruneLumeConversations()
        switch request {
        case .lumeSend(let id, let text):
            return startLume(id, text: text, kind: .launch)

        case .lumeAsk(let id, let text):
            return startLume(id, text: text, kind: .assistant)

        case .lumeConfirm(let id, let action, let approve):
            return await resolveLumeAction(action, in: id, approve: approve)

        case .lumeLaunch(let id, let trajectories):
            return await launchFromLume(id, trajectories: trajectories)

        case .lumeUpdateDraft(let id, let incoming):
            guard var conversation = lumeConversations[id] else { return .failure(message: Self.lumeLost) }
            guard conversation.task == nil else { return .failure(message: "Espere o Lume terminar de responder.") }
            // Pelo formato do rascunho: o id sai do nome, o agente não está ativo e não é nativo.
            let manifest = AgentManifestDraft(incoming).manifest(now: now(), previous: conversation.draft)
            let changed = ManifestField.changed(from: conversation.draft, to: manifest)
            conversation.userDefined.formUnion(changed)
            conversation.inferred.removeAll(where: changed.contains)
            conversation.questions.removeAll { question in
                ManifestField(rawValue: question.field).map(changed.contains) ?? false
            }
            conversation.draft = manifest
            conversation.issues = lumeIssues(manifest, in: conversation)
            conversation.lastActive = now()
            lumeConversations[id] = conversation
            return conversation.issues.isEmpty ? .ok : .invalid(conversation.issues)

        case .lumeCancel(let id):
            lumeConversations.removeValue(forKey: id)?.task?.cancel()
            return .ok

        default:
            return .failure(message: "Pedido fora do Lume.")
        }
    }

    /// Guarda a mensagem do usuário e põe o Lume para responder. A conversa nasce com o tipo do
    /// primeiro pedido e não troca: o Lançar e o painel do Lume não dividem conversa.
    private func startLume(_ id: UUID, text: String, kind: LumeConversation.Kind) -> RuntimeResponse {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            return .failure(message: kind == .launch ? "Escreva o que o agente deve fazer." : "Escreva o que você quer do Lume.")
        }
        guard trimmed.count <= LumeLimits.messageLength else {
            return .failure(message: "Mensagem longa demais: use até \(LumeLimits.messageLength) caracteres.")
        }
        var conversation = lumeConversations[id] ?? LumeConversation(kind: kind, lastActive: now())
        guard conversation.kind == kind else { return .failure(message: "Essa conversa é de outra tela.") }
        guard conversation.task == nil else { return .failure(message: "O Lume ainda está respondendo.") }
        conversation.lines.append(.init(role: .user, text: trimmed))
        conversation.lines = Array(conversation.lines.suffix(LumeLimits.storedLines))
        conversation.lastActive = now()
        conversation.task = Task {
            switch kind {
            case .launch: await self.runLume(id)
            case .assistant: await self.runAssistant(id)
            }
        }
        lumeConversations[id] = conversation
        return .ok
    }

    /// Conversa parada há mais de 2 h sai; acima de 8, saem as mais antigas. Nunca a que está respondendo.
    private func pruneLumeConversations() {
        let limit = now().addingTimeInterval(-LumeLimits.idle)
        lumeConversations = lumeConversations.filter { $0.value.task != nil || $0.value.lastActive >= limit }
        let idle = lumeConversations.filter { $0.value.task == nil }.sorted { $0.value.lastActive < $1.value.lastActive }
        for (id, _) in idle.prefix(max(0, lumeConversations.count - LumeLimits.conversations)) {
            lumeConversations[id] = nil
        }
    }

    // MARK: Rodadas

    /// Chama o Lume e, se ele pedir uma busca (de nomes ou de conversa), chama de novo com o resultado:
    /// até 2 rodadas.
    /// O teste no histórico não volta para ele: o runtime roda e escreve o resumo depois da fala.
    /// Só a última resposta vai ao app; o rascunho de cada rodada fica na conversa.
    func runLume(_ id: UUID) async {
        var toolResult: LumePromptInput.ToolResult?
        var searchWarning: String?
        var tested: LumeTestOutcome?
        var last: LumeTurn?
        defer {
            if lumeConversations[id] != nil {
                lumeConversations[id]?.task = nil
                lumeConversations[id]?.lastActive = now()
            }
        }

        for round in 1...LumeLimits.rounds {
            guard let conversation = lumeConversations[id], !Task.isCancelled else { return }
            guard let base = providers[ModelCatalog.lume.provider] else {
                return finishLume(id, error: ProviderError.unavailable(ModelCatalog.lume.provider).localizedDescription)
            }
            // A conversa e a busca de nomes gastam do orçamento do próprio Lume.
            let provider = metered(base, account: .lume, budget: lumeBudget, purpose: .lume)
            let input = await lumeInput(conversation, toolResult: toolResult, round: round)
            let prompt = assembler.lume(input, now: now())
            let turn: LumeTurn
            do {
                // Criar um agente leva várias falas em poucos minutos, com o mesmo SYSTEM: vale o cache.
                turn = try await provider.complete(CompletionRequest(
                    model: ModelCatalog.lume.model, system: prompt.system, user: prompt.user,
                    schema: LumeTurn.jsonSchema, maxTokens: LumeLimits.maxTokens,
                    effort: ModelCalls.lumeEffort, cachesSystem: true, timeout: ClaudeCodeTimeouts.lume
                ), returning: LumeTurn.self).output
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
            if let problem = lumeProblem(turn, in: current) {
                Self.log.error("Turno do Lume inválido: \(problem, privacy: .public)")
                return finishLume(id, error: Self.lumeOutOfFormat)
            }
            apply(turn, to: &current)
            lumeConversations[id] = current
            last = turn
            toolResult = nil

            switch turn.tool {
            case .none:
                break
            case .searchPlanetNames:
                // O resultado da busca só serve se houver outra rodada para o Lume escolher.
                guard round < LumeLimits.rounds else { break }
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
                guard round < LumeLimits.rounds else { break }
                toolResult = await lumeSearchChats(turn.idea ?? "", in: id)
            case .testOnHistory:
                tested = await lumeTest(current)
            }
            if toolResult == nil { break }
        }

        guard let conversation = lumeConversations[id], let last, !Task.isCancelled else { return }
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
            connections: lumeTrajectories(last.connections, draft: conversation.draft), replies: last.replies,
            // O resultado só acompanha o rascunho que ele testou de verdade: se tudo falhou, o app não
            // pode mostrá-lo como pronto para lançar.
            testResult: testResult.flatMap { items in
                conversation.draft.map { testedBehaviours.contains(AgentManifestDraft($0)) } == true ? items : nil
            },
            chats: lumeFoundChats(conversation)
        )
        // O que o runtime acrescentou à fala fica na conversa: na próxima mensagem o Lume sabe que o
        // teste já rodou e o que deu.
        if text != last.text, var stored = lumeConversations[id], let index = stored.lines.lastIndex(where: { $0.role == .lume }) {
            stored.lines[index] = .init(role: .lume, text: text)
            lumeConversations[id] = stored
        }
        broadcast(.lumeMessage(conversationID: id, message))
    }

    /// O turno falhou: o app mostra o erro e continua com o rascunho de antes.
    func finishLume(_ id: UUID, error: String) {
        let conversation = lumeConversations[id]
        broadcast(.lumeMessage(conversationID: id, LumeMessage(
            role: .lume, text: error, questions: conversation?.questions ?? [], manifestDraft: conversation?.draft,
            inferredFields: conversation?.inferred.map(\.rawValue) ?? [], issues: conversation?.issues ?? [], error: error
        )))
    }

    /// Conferência do turno em código. Saída que viola um limite é inválida: não é consertada.
    func lumeProblem(_ turn: LumeTurn, in conversation: LumeConversation) -> String? {
        if let draft = turn.draft {
            if draft.openQuestions.contains(where: { !(2...4).contains($0.options.count) }) {
                return "pergunta sem 2 a 4 opções"
            }
            let new = Set(draft.openQuestions.map(\.question.foldedForMatching)).subtracting(conversation.asked)
            if new.count > conversation.questionsLeft {
                return "\(new.count) pergunta(s) nova(s) com \(conversation.questionsLeft) restante(s)"
            }
        }
        if turn.nameOptions.count > LumeLimits.nameOptions { return "mais de 3 opções de nome" }
        if turn.nameOptions.contains(where: { option in
            !conversation.candidates.contains { $0.name == option.name && $0.source == option.source }
        }) {
            return "opção de nome fora dos candidatos pesquisados"
        }
        if turn.replies.count > LumeLimits.replies { return "mais de 3 respostas prontas" }
        if turn.tool == .searchPlanetNames, (turn.idea ?? "").trimmingCharacters(in: .whitespaces).isEmpty {
            return "busca de nomes sem ideia"
        }
        if turn.tool == .searchChats, (turn.idea ?? "").trimmingCharacters(in: .whitespaces).isEmpty {
            return "busca de conversa sem nome"
        }
        if !turn.connections.isEmpty {
            guard let draft = turn.draft?.manifest(now: now(), previous: conversation.draft) ?? conversation.draft else {
                return "conexão sem rascunho"
            }
            if turn.connections.contains(where: { !isValid($0, draft: draft) }) { return "conexão incompatível" }
        }
        return nil
    }

    /// Uma conexão vale se a origem produz o tipo e o destino o recebe (`TrajectoryRules`).
    func isValid(_ connection: LumeTurn.Connection, draft: AgentManifest) -> Bool {
        guard connection.agent != draft.id, agents.contains(where: { $0.id == connection.agent }) else { return false }
        let rules = TrajectoryRules(agents: agents.filter { $0.id != draft.id } + [draft])
        let (from, to): (AgentID, AgentID) = switch connection.direction {
        case .out: (draft.id, connection.agent)
        case .in: (connection.agent, draft.id)
        }
        return rules.carries(from: .agent(from), to: to).contains(connection.carries)
    }

    func lumeTrajectories(_ connections: [LumeTurn.Connection], draft: AgentManifest?) -> [Trajectory] {
        guard let draft else { return [] }
        return connections.filter { isValid($0, draft: draft) }.map { connection in
            switch connection.direction {
            case .out: Trajectory(from: .agent(draft.id), to: connection.agent, carries: [connection.carries])
            case .in: Trajectory(from: .agent(connection.agent), to: draft.id, carries: [connection.carries])
            }
        }
    }

    func apply(_ turn: LumeTurn, to conversation: inout LumeConversation) {
        conversation.lines.append(.init(role: .lume, text: turn.text))
        conversation.lines = Array(conversation.lines.suffix(LumeLimits.storedLines))
        guard let draft = turn.draft else { return }
        let manifest = draft.manifest(now: now(), previous: conversation.draft)
        // O campo que o Lume mudou deixa de ser "definido por você".
        conversation.userDefined.subtract(ManifestField.changed(from: conversation.draft, to: manifest))
        conversation.draft = manifest
        conversation.inferred = draft.inferredFields.filter { !conversation.userDefined.contains($0) }
        conversation.questions = draft.openQuestions
        conversation.asked.formUnion(draft.openQuestions.map(\.question.foldedForMatching))
        conversation.issues = lumeIssues(manifest, in: conversation)
    }

    /// Problemas do rascunho: o validador em modo `create`, o nome de planeta real e a autonomia.
    func lumeIssues(_ manifest: AgentManifest, in conversation: LumeConversation) -> [ManifestIssue] {
        var issues = validator.validate(manifest, existing: agents, mode: .create)
        let name = manifest.planet.foldedForMatching
        if let source = manifest.planetSource {
            if !conversation.candidates.contains(where: { $0.name.foldedForMatching == name && $0.source == source }) {
                issues.append(ManifestIssue(field: "planetSource", message: "A fonte não confirma “\(manifest.planet)”."))
            }
        } else if !conversation.userDefined.contains(.name),
                  !PlanetNames.starter.contains(where: { $0.name.foldedForMatching == name }) {
            issues.append(ManifestIssue(field: "planet", message: "Não confirmei que “\(manifest.planet)” é um planeta real."))
        }
        if manifest.autonomy == .act, !conversation.userDefined.contains(.autonomy) {
            issues.append(ManifestIssue(
                field: "autonomy", message: "O Lume começa em observar ou sugerir; para agir, troque a autonomia no painel."
            ))
        }
        return issues
    }

    // MARK: Prompt

    /// Os modelos que o Lume pode oferecer: os de um provedor com o acesso pronto (fase 8).
    func lumeModels() -> [ModelCatalog.Entry] {
        ModelCatalog.entries.filter { isReady($0.model.provider) }
    }

    func lumeInput(_ conversation: LumeConversation, toolResult: LumePromptInput.ToolResult?, round: Int) async -> LumePromptInput {
        LumePromptInput(
            namesInUse: agents.map(\.planet),
            models: lumeModels(),
            agents: agents,
            projects: (try? await database.projects.all()) ?? [],
            questionsLeft: conversation.questionsLeft,
            draft: conversation.draft,
            inferred: conversation.inferred,
            questions: conversation.questions,
            issues: conversation.issues,
            userDefined: conversation.userDefined,
            lines: conversation.lines,
            chats: await knownChats(adding: conversation.foundChats),
            candidates: conversation.candidates,
            toolResult: toolResult,
            round: round
        )
    }

    /// Até 50 conversas: do bridge quando está no ar, senão as que têm mensagem guardada, mais as que
    /// `searchChats` achou nesta conversa. As da lista "Nunca ler" não aparecem.
    func knownChats(adding found: [ChatSummary] = []) async -> [ChatSummary] {
        let blocked = ListenFilter.blocked(in: agents)
        var chats: [ChatSummary] = []
        if let whatsapp, let live = try? await whatsapp.listChats(query: nil) { chats = live }
        if chats.isEmpty { chats = (try? await database.messages.knownChats()) ?? [] }
        let known = Set(chats.map(\.id))
        chats += found.filter { !known.contains($0.id) }
        return chats.filter { !blocked.contains($0.id) }
    }

    /// `searchChats` pedido pelo Lume: a busca do bridge (nome salvo, do perfil, assunto ou número);
    /// sem ele, ou sem nada achado, as conversas com mensagem guardada cujo nome tem todas as palavras.
    /// Sem modelo.
    /// As da lista "Nunca ler" não voltam; as achadas ficam conhecidas pelo resto da conversa.
    func lumeSearchChats(_ query: String, in id: UUID) async -> LumePromptInput.ToolResult {
        let query = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let blocked = ListenFilter.blocked(in: agents)
        var found: [ChatSummary] = []
        if let whatsapp, let live = try? await whatsapp.listChats(query: query, limit: LumeLimits.chatResults) {
            found = live
        }
        // Bridge fora, ou no ar mas ainda sem a lista (a conexão não abriu): as conversas guardadas.
        if found.isEmpty {
            let words = query.foldedForMatching.split(whereSeparator: \.isWhitespace)
            let stored = (try? await database.messages.knownChats(limit: 500)) ?? []
            found = stored.filter { chat in
                let name = chat.name.foldedForMatching
                return words.allSatisfy { name.contains($0) }
            }
        }
        found = Array(found.filter { !blocked.contains($0.id) }.prefix(LumeLimits.chatResults))
        if var conversation = lumeConversations[id] {
            let previous = conversation.foundChats.filter { old in !found.contains { $0.id == old.id } }
            conversation.foundChats = Array((found + previous).prefix(LumeLimits.foundChats))
            lumeConversations[id] = conversation
        }
        return .chats(query: query, found)
    }

    /// As conversas achadas nesta conversa, para o app dar nome a elas no rascunho; sem as de "Nunca ler".
    func lumeFoundChats(_ conversation: LumeConversation) -> [ChatSummary] {
        let blocked = ListenFilter.blocked(in: agents)
        return conversation.foundChats.filter { !blocked.contains($0.id) }
    }

    /// `testOnHistory` pedido pelo Lume: só com o rascunho válido e sem perguntas abertas.
    func lumeTest(_ conversation: LumeConversation) async -> LumeTestOutcome {
        guard let draft = conversation.draft, conversation.issues.isEmpty, conversation.questions.isEmpty else {
            return .unavailable("o rascunho ainda tem problemas ou perguntas abertas")
        }
        let days = Self.testDays.upperBound
        do {
            return .tested(try await testOnHistory(draft, days: days), trigger: draft.trigger, days: days)
        } catch {
            var reason = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
            while let last = reason.last, last == "." || last == " " { reason.removeLast() }
            return .unavailable(reason)
        }
    }
}
