import Foundation
import OrbitaConnectors
import OrbitaCore
import OrbitaProviders
import OrbitaStore

/// Prévia ao vivo: o que o rascunho do manifesto decidiria sobre as mensagens de hoje.
/// Nada daqui é gravado: nem evento, nem decisão, nem tarefa.
extension RuntimeService {
    static let previewLimit = 20
    private static let previewConcurrency = 4
    private static let previewCacheLimit = 200

    func preview(_ draft: AgentManifest) async throws -> RuntimeResponse {
        .preview(try await previewItems(draft, since: today().start))
    }

    /// O que o rascunho decidiria sobre as mensagens a partir de `since` (até as 20 mais recentes).
    /// Serve à prévia (hoje) e ao teste no histórico (7 dias).
    func previewItems(_ draft: AgentManifest, since start: Date) async throws -> [PreviewItem] {
        guard let provider = providers[draft.model.provider] else {
            throw ProviderError.unavailable(draft.model.provider)
        }
        let messages = try await previewMessages(for: draft, since: start)
        guard !messages.chosen.isEmpty else { return [] }

        let moment = now()
        let day = today().start
        let projects = try await database.projects.all()
        var shared = await Self.promptContext(
            for: draft, event: OrbitEvent(emitter: .user, payload: .tick(ScheduledTick(firedAt: moment, label: "previa"))),
            database: database, previous: []
        )

        // Cada mensagem é vista como se chegasse agora: a tarefa que ela mesma já criou hoje não
        // entra como "tarefa igual aberta", ou a prévia diria "ignorada" para o que virou tarefa.
        let open = draft.outputs.contains(.task)
            ? try await database.tasks.open(limit: PromptContext.maxOpenTasks + Self.previewLimit) : []

        struct Job: Sendable {
            let index: Int
            let key: Int
            let message: IncomingMessage
            let request: CompletionRequest
        }
        var items = [PreviewItem?](repeating: nil, count: messages.chosen.count)
        var jobs: [Job] = []
        for (index, message) in messages.chosen.enumerated() {
            shared.previous = Array(messages.all.filter {
                $0.chat == message.chat && $0.sentAt <= message.sentAt && $0.id != message.id
            }.suffix(PromptContext.maxPrevious))
            shared.openTasks = Self.openTitles(open) { !$0.origin.messageIDs.contains(message.id) }
            let event = OrbitEvent(emitter: .source(.whatsapp), payload: .message(message), createdAt: message.sentAt)
            let prompt = assembler.assemble(manifest: draft, event: event, context: shared, now: moment)

            // A hora atual muda a cada pedido e não entra na chave; o dia entra, porque "amanhã" depende dele.
            var hasher = Hasher()
            hasher.combine(prompt.system)
            hasher.combine(draft.model)
            hasher.combine(message)
            hasher.combine(shared)
            hasher.combine(day)
            let key = hasher.finalize()
            if let cached = previewCache[key] {
                items[index] = cached
            } else {
                jobs.append(Job(index: index, key: key, message: message, request: CompletionRequest(
                    model: draft.model.model, system: prompt.system, user: prompt.user, schema: AgentOutput.jsonSchema
                )))
            }
        }

        let guardian = self.guardian
        let calendar = self.calendar
        let fresh = await withTaskGroup(of: (Job, PreviewItem).self) { group in
            var results: [(Job, PreviewItem)] = []
            var running = 0
            for job in jobs {
                if running >= Self.previewConcurrency, let done = await group.next() {
                    results.append(done)
                    running -= 1
                }
                group.addTask {
                    (job, await Self.previewItem(
                        for: job.message, request: job.request, draft: draft, provider: provider,
                        projects: projects, guardian: guardian, now: moment, calendar: calendar
                    ))
                }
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
        return items.compactMap { $0 }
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
        for message: IncomingMessage, request: CompletionRequest, draft: AgentManifest,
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
            try AgentRunner.checkRulesApplied(output, manifest: draft)
            // As mesmas permissões valem na prévia: saída que o manifesto não permite aparece como bloqueada.
            let proposed = try output.outputs.map {
                OrbitEvent(emitter: .agent(draft.id), payload: try $0.payload(), createdAt: now)
            }
            let checked = guardian.check(proposed, manifest: draft)
            let levels = checked.allowed.compactMap(RuntimeService.urgency(of:))
            return PreviewItem(message: message, verdict: output.verdict, detail: detail(
                output, allowed: checked.allowed, blocked: checked.blocked.first?.reason,
                projects: projects, now: now, calendar: calendar
            ), urgency: levels.contains(.urgent) ? .urgent : levels.first)
        } catch {
            let text = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
            return PreviewItem(message: message, verdict: .failed, detail: text)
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
