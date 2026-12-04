import Foundation
import OrbitaConnectors
import OrbitaCore
import OrbitaProviders
import OrbitaStore

/// Prévia: o que o rascunho do manifesto decidiria sobre as mensagens de hoje. Também serve ao
/// teste no histórico, com mensagens ou tarefas. Nada daqui é gravado: nem evento, nem decisão,
/// nem tarefa.
///
/// A prévia só chama o modelo quando a tela pede (`refresh`, o botão "Atualizar prévia"): abrir a
/// tela ou editar uma regra devolve o que já está no cache e quantas mensagens faltam. Antes, cada
/// pausa na digitação de uma regra custava até 20 chamadas.
extension RuntimeService {
    static let previewLimit = 20
    private static let previewConcurrency = 4
    private static let previewCacheLimit = 200

    func preview(_ draft: AgentManifest, refresh: Bool) async throws -> RuntimeResponse {
        .preview(try await previewResult(draft, since: today().start, purpose: .preview, refresh: refresh))
    }

    /// O que o rascunho decidiria sobre as mensagens a partir de `since` (até as 20 mais recentes),
    /// chamando o modelo para todas as que não estão no cache: é o teste no histórico (7 dias).
    func previewItems(_ draft: AgentManifest, since start: Date, purpose: UsagePurpose) async throws -> [PreviewItem] {
        try await previewResult(draft, since: start, purpose: purpose, refresh: true).items
    }

    /// O provedor do rascunho com o medidor na frente, na conta de quem paga a chamada.
    private func previewProvider(for draft: AgentManifest, purpose: UsagePurpose) throws -> (provider: any LLMProvider, account: AgentID, budget: Budget) {
        guard let provider = providers[draft.model.provider] else {
            throw ProviderError.unavailable(draft.model.provider)
        }
        let payer = account(for: draft)
        return (metered(provider, account: payer.id, budget: payer.budget, purpose: purpose), payer.id, payer.budget)
    }

    /// As decisões do rascunho sobre as mensagens a partir de `since` (até as 20 mais recentes).
    /// - Parameter refresh: `false` não chama o modelo: devolve o que o cache e o código já
    ///   decidem e conta as que faltam.
    func previewResult(
        _ draft: AgentManifest, since start: Date, purpose: UsagePurpose, refresh: Bool
    ) async throws -> PreviewResult {
        let (provider, account, budget) = try previewProvider(for: draft, purpose: purpose)
        let messages = try await previewMessages(for: draft, since: start)
        guard !messages.chosen.isEmpty else { return PreviewResult(items: []) }

        let moment = now()
        let day = today().start
        let projects = try await database.projects.all()
        // Os exemplos de correção passam pelo "Nunca ler" de agora, como no runtime.
        let blocked = ListenFilter.blocked(in: agents.filter { $0.id != draft.id } + [draft])
        var shared = await Self.promptContext(
            for: draft, event: OrbitEvent(emitter: .user, payload: .tick(ScheduledTick(firedAt: moment, label: "previa"))),
            database: database, previous: [], blocked: blocked
        )

        // Cada mensagem é vista como se chegasse agora: a tarefa que ela mesma já criou hoje não
        // entra como "tarefa igual aberta", ou a prévia diria "ignorada" para o que virou tarefa.
        let open = draft.outputs.contains(.task)
            ? try await database.tasks.open(limit: PromptContext.maxOpenTasks + Self.previewLimit) : []

        var items = [PreviewItem?](repeating: nil, count: messages.chosen.count)
        var jobs: [PreviewJob] = []
        for (index, message) in messages.chosen.enumerated() {
            shared.previous = Array(messages.all.filter {
                $0.chat == message.chat && $0.sentAt <= message.sentAt && $0.id != message.id
            }.suffix(PromptContext.maxPrevious))
            shared.openTasks = Self.openTitles(open) { !$0.origin.messageIDs.contains(message.id) }
            let event = OrbitEvent(emitter: .source(.whatsapp), payload: .message(message), createdAt: message.sentAt)
            // A condição da trajetória por onde a mensagem chegaria (rascunho de agente novo não tem nenhuma).
            shared.condition = condition(for: event, at: draft.id)
            // O que o runtime decidiria em código (figurinha, áudio sem transcrição, condição pronta
            // que não vale) sai igual aqui, sem modelo.
            if let quick = CodeDecision.make(for: event, context: shared) {
                items[index] = PreviewItem(message: message, task: nil, verdict: .ignored, detail: quick.summary)
                continue
            }
            let context = CodeDecision.settled(shared, for: event)
            let prompt = assembler.assemble(manifest: draft, event: event, context: context, now: moment)

            // A hora atual muda a cada pedido e não entra na chave; o dia entra, porque "amanhã" depende dele.
            var hasher = Hasher()
            hasher.combine(prompt.fullSystem)
            hasher.combine(draft.model)
            hasher.combine(message)
            hasher.combine(context)
            hasher.combine(day)
            let key = hasher.finalize()
            if let cached = previewCache[key] {
                items[index] = cached
            } else {
                jobs.append(PreviewJob(index: index, key: key, message: message, task: nil, prompt: prompt, condition: context.condition))
            }
        }
        guard refresh, !jobs.isEmpty else {
            return PreviewResult(items: items.compactMap { $0 }, total: messages.chosen.count, pending: jobs.count)
        }
        // Com o orçamento do dia ou o plano do Claude Code esgotado a prévia não roda: responde o
        // motivo, em vez de 20 falhas.
        try await meter.ensureOpen(account, budget: budget)
        if let pause = provider.pause { throw pause.error }
        await run(jobs, into: &items, draft: draft, provider: provider, projects: projects, now: moment)
        return PreviewResult(items: items.compactMap { $0 }, total: messages.chosen.count)
    }

    /// O que o rascunho decidiria sobre as tarefas que os agentes publicaram desde `start` (até as 20
    /// mais recentes): o teste no histórico de quem tem gatilho `event(task)`. O contexto é o mesmo
    /// do runtime, então a mensagem de origem só entra para quem pode ler mensagens e se o contato
    /// não está em "Nunca ler". Nada é gravado.
    func taskPreviewItems(_ draft: AgentManifest, since start: Date, purpose: UsagePurpose) async throws -> [PreviewItem] {
        let (provider, account, budget) = try previewProvider(for: draft, purpose: purpose)
        // Quem escreve prompt só trabalha em tarefa que exige código, como no runtime.
        let events = try await database.events.published(
            .task, since: start, limit: Self.previewLimit, excluding: .agent(draft.id), onlyCode: Self.writesCode(draft)
        )
        guard !events.isEmpty else { return [] }

        let moment = now()
        let day = today().start
        let projects = try await database.projects.all()
        let blocked = ListenFilter.blocked(in: agents.filter { $0.id != draft.id } + [draft])
        var items = [PreviewItem?](repeating: nil, count: events.count)
        var jobs: [PreviewJob] = []
        for (index, event) in events.enumerated() {
            guard case .task(let task) = event.payload else { continue }
            var context = await Self.promptContext(
                for: draft, event: event, database: database,
                filter: ListenFilter(draft.filters, blocked: blocked), blocked: blocked
            )
            context.condition = condition(for: event, at: draft.id)
            // A condição pronta que não vale é decidida em código, como no runtime.
            if let quick = CodeDecision.make(for: event, context: context) {
                items[index] = PreviewItem(message: context.origin, task: task, verdict: .ignored, detail: quick.summary)
                continue
            }
            context = CodeDecision.settled(context, for: event)
            let prompt = assembler.assemble(manifest: draft, event: event, context: context, now: moment)
            var hasher = Hasher()
            hasher.combine(prompt.fullSystem)
            hasher.combine(draft.model)
            hasher.combine(event.id)
            hasher.combine(context)
            hasher.combine(day)
            let key = hasher.finalize()
            if let cached = previewCache[key] {
                items[index] = cached
            } else {
                jobs.append(PreviewJob(
                    index: index, key: key, message: context.origin, task: task, prompt: prompt,
                    codeTask: context.codeTask, condition: context.condition
                ))
            }
        }
        if !jobs.isEmpty {
            try await meter.ensureOpen(account, budget: budget)
            if let pause = provider.pause { throw pause.error }
        }
        await run(jobs, into: &items, draft: draft, provider: provider, projects: projects, now: moment)
        return items.compactMap { $0 }
    }

    /// Um pedido da prévia ou do teste: o que está sendo decidido e o pedido ao modelo.
    struct PreviewJob: Sendable {
        let index: Int
        let key: Int
        let message: IncomingMessage?
        let task: TaskDraft?
        let prompt: PromptAssembler.Prompt
        /// A tarefa que receberia o prompt de código: sem ela, toda saída `codePrompt` seria recusada.
        var codeTask: CodePromptTarget?
        /// A condição da trajetória de chegada: o modelo pode citá-la em `rulesApplied`.
        var condition: TrajectoryCondition?
    }

    /// Roda os pedidos que não estavam no cache e guarda no cache o que não falhou.
    ///
    /// Num lote o SYSTEM é o mesmo em todos os pedidos, então ele vai para o cache de prompt do
    /// provedor: o primeiro pedido roda sozinho e grava, os outros leem, 4 por vez. Lançados todos
    /// juntos, os quatro primeiros pagariam o SYSTEM inteiro, porque nenhum acharia o cache pronto.
    private func run(
        _ jobs: [PreviewJob], into items: inout [PreviewItem?], draft: AgentManifest,
        provider: any LLMProvider, projects: [Project], now moment: Date
    ) async {
        let guardian = self.guardian
        let calendar = self.calendar
        let cachesSystem = jobs.count > 1
        let decide: @Sendable (PreviewJob) async -> (PreviewJob, PreviewItem) = { job in
            (job, await Self.previewItem(
                message: job.message, task: job.task, codeTask: job.codeTask, condition: job.condition,
                request: ModelCalls.decision(draft, prompt: job.prompt, cachesSystem: cachesSystem),
                draft: draft, provider: provider, projects: projects, guardian: guardian, now: moment, calendar: calendar
            ))
        }
        var fresh: [(PreviewJob, PreviewItem)] = []
        if let first = jobs.first { fresh.append(await decide(first)) }
        fresh += await withTaskGroup(of: (PreviewJob, PreviewItem).self) { group in
            var results: [(PreviewJob, PreviewItem)] = []
            var running = 0
            for job in jobs.dropFirst() {
                if running >= Self.previewConcurrency, let done = await group.next() {
                    results.append(done)
                    running -= 1
                }
                group.addTask { await decide(job) }
                running += 1
            }
            for await done in group { results.append(done) }
            return results
        }

        if previewCache.count + fresh.count > Self.previewCacheLimit { previewCache.removeAll() }
        for (job, item) in fresh {
            items[job.index] = item
            // Falha não fica guardada: a próxima prévia tenta de novo.
            if item.verdict != .failed { previewCache[job.key] = item }
        }
    }

    /// Mensagens desde `start` das conversas que o rascunho escuta: as já gravadas mais as que o bridge
    /// tem em memória (conversa recém-ligada na tela, ainda sem nada no banco). Sem as minhas.
    private func previewMessages(for draft: AgentManifest, since start: Date) async throws -> (all: [IncomingMessage], chosen: [IncomingMessage]) {
        let others = agents.filter { $0.id != draft.id }
        let filter = ListenFilter(draft.filters, blocked: ListenFilter.blocked(in: others + [draft]))
        var chats: [ContactID] = []
        for case .chat(let chat) in draft.filters where filter.listens(to: chat) && !chats.contains(chat) {
            chats.append(chat)
        }
        let stored = try await database.messages.messages(in: chats, since: start, limit: 400)
        // "Minha" vem do banco: não depende de o bridge estar no ar para dizer quem sou eu.
        let mine = Set(stored.filter(\.isMine).map { "\($0.message.chat)|\($0.message.id)" })
        var found = stored.map(\.message)
        var me: String?
        if let whatsapp {
            me = await whatsapp.status.me
            if let recent = try? await whatsapp.history(filters: draft.filters, since: start, limit: 200) {
                found += recent
            }
        }
        let myID = me
        let isMine: (IncomingMessage) -> Bool = { message in
            mine.contains("\(message.chat)|\(message.id)") || (myID != nil && message.sender == myID)
        }
        var seen = Set<String>()
        // O contexto também respeita o rascunho: quem ele deixou de escutar não entra nem como conversa anterior.
        let all = found
            .filter { seen.insert("\($0.chat)|\($0.id)").inserted }
            .filter { isMine($0) ? filter.listens(to: $0.chat) : filter.allows($0) }
            .sorted { $0.sentAt < $1.sentAt }
        // O corte por data é refeito aqui, responda o bridge o que responder.
        let candidates = all.filter { $0.sentAt >= start && filter.allows($0) && !isMine($0) }
        return (all, Array(candidates.suffix(Self.previewLimit)))
    }

    private static func previewItem(
        message: IncomingMessage?, task: TaskDraft?, codeTask: CodePromptTarget?, condition: TrajectoryCondition?,
        request: CompletionRequest, draft: AgentManifest,
        provider: any LLMProvider, projects: [Project], guardian: PermissionGuard,
        now: Date, calendar: Calendar
    ) async -> PreviewItem {
        do {
            let output = try await provider.complete(request, returning: AgentOutput.self).output
            guard output.verdict != .failed else {
                throw ProviderError.invalidOutput("o veredito “failed” não pode vir do modelo")
            }
            guard output.verdict != .ignored || output.outputs.isEmpty else {
                throw ProviderError.invalidOutput("o veredito “ignored” veio com saídas")
            }
            try AgentRunner.checkRulesApplied(output, manifest: draft, condition: condition)
            // As mesmas permissões valem na prévia: saída que o manifesto não permite aparece como bloqueada.
            let proposed = try output.outputs.map {
                OrbitEvent(emitter: .agent(draft.id), payload: try $0.payload(codeTask: codeTask), createdAt: now)
            }
            let checked = guardian.check(proposed, manifest: draft)
            let levels = checked.allowed.compactMap(RuntimeService.urgency(of:))
            return PreviewItem(message: message, task: task, verdict: output.verdict, detail: detail(
                output, allowed: checked.allowed, blocked: checked.blocked.first?.reason,
                projects: projects, now: now, calendar: calendar
            ), urgency: levels.contains(.urgent) ? .urgent : levels.first)
        } catch {
            let text = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
            return PreviewItem(message: message, task: task, verdict: .failed, detail: text)
        }
    }

    /// "Loja · “Enviar orçamento revisado” · amanhã" para tarefa; o resumo do modelo para o resto.
    static func detail(
        _ output: AgentOutput, allowed: [OrbitEvent], blocked: String?,
        projects: [Project], now: Date, calendar: Calendar
    ) -> String {
        for event in allowed {
            guard case .task(let draft) = event.payload else { continue }
            let hint = draft.projectHint?.foldedForMatching
            let project = projects.first { $0.name.foldedForMatching == hint }?.name ?? "Caixa geral"
            var parts = [project, "“\(draft.title)”"]
            if let due = draft.due {
                parts.append(DayLabel.text(for: due, relativeTo: now, calendar: calendar))
            }
            return parts.joined(separator: " · ")
        }
        return blocked ?? output.summary
    }
}
