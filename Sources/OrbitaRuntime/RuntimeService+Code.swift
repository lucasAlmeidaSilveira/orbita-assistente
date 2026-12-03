import Foundation
import OrbitaConnectors
import OrbitaCore
import OrbitaStore

/// Prompts para Claude Code: quem os escreve, o contexto do repositório, o andamento da tarefa
/// enquanto o prompt é gerado e o anexo do prompt pronto.
extension RuntimeService {
    /// Quem escreve prompts de código (o Galileo): tem `codePrompt` nas saídas. Só é disparado
    /// por tarefa com `needsCode`.
    static func writesCode(_ manifest: AgentManifest) -> Bool {
        manifest.outputs.contains(.codePrompt)
    }

    // MARK: Andamento

    /// Algum agente ativo, com provedor, vai escrever o prompt desta tarefa agora. Trajetória
    /// agrupada não conta: a tarefa só passa a "gerando prompt…" quando a entrega sai.
    func willWriteCode(for event: OrbitEvent) async -> Bool {
        for route in trajectories where route.accepts(event) && route.delivery == .immediate {
            if await writesCodeNow(route.to) { return true }
        }
        return false
    }

    /// Ativo, com provedor e com orçamento. Sem orçamento o evento sai sem decisão, e a tarefa não
    /// pode ficar em "gerando prompt…" à espera de um prompt que não vem.
    private func writesCodeNow(_ id: AgentID) async -> Bool {
        guard let agent = agents.first(where: { $0.id == id }), canWriteCode(agent) else { return false }
        return !(await meter.isExhausted(agent.id, budget: agent.budget))
    }

    private func canWriteCode(_ agent: AgentManifest) -> Bool {
        agent.isEnabled && Self.writesCode(agent) && providers[agent.model.provider] != nil
    }

    /// A entrega agrupada saiu para quem escreve o prompt: agora a tarefa está sendo escrita.
    func markGenerating(delivering event: OrbitEvent, to agent: AgentID) async {
        guard case .task = event.payload, await writesCodeNow(agent),
              var task = await Self.codeTask(for: event, database: database),
              task.needsCode, task.status == .open || task.status == .promptReady, task.prompt == nil else { return }
        task.status = .generatingPrompt
        do {
            try await database.tasks.upsert(task)
            broadcast(.taskChanged(task))
        } catch {
            Self.log.error("Andamento da tarefa não pôde ser gravado: \(String(describing: type(of: error)), privacy: .public)")
        }
    }

    /// A tarefa de código passa a "gerando prompt…" quando o evento vai para quem escreve o prompt.
    func markGenerating(_ task: TaskItem, for event: OrbitEvent) async throws -> TaskItem {
        guard task.needsCode, task.status == .open || task.status == .promptReady,
              task.prompt == nil, await willWriteCode(for: event) else { return task }
        var changed = task
        changed.status = .generatingPrompt
        try await database.tasks.upsert(changed)
        return changed
    }

    /// Volta a tarefa ao estado de antes quando a decisão não publicou prompt (falhou, ignorou,
    /// foi para "Aguardando você" ou o agente só observa).
    func settleGeneration(after decision: Decision, approval: ApprovalRequest?) async {
        guard let manifest = agents.first(where: { $0.id == decision.agent }), Self.writesCode(manifest) else { return }
        let published = decision.verdict != .failed && !decision.outputs.isEmpty
            && approval == nil && manifest.autonomy != .observe
        guard !published else { return }
        // Só a tarefa desta decisão: outra tarefa da mesma mensagem pode estar sendo escrita agora.
        if let input = try? await database.events.get(decision.input),
           let task = await Self.codeTask(for: input, database: database) {
            await settle([task])
        } else {
            await settleGeneration(correlationID: decision.correlationID)
        }
    }

    /// O evento saiu sem decisão (orçamento esgotado ou caixa de entrada cheia). Se era a tarefa
    /// que quem escreve prompt ia receber, ela volta ao estado de antes.
    func didSkip(_ event: OrbitEvent, by agent: AgentID) async {
        guard let manifest = agents.first(where: { $0.id == agent }), Self.writesCode(manifest),
              let task = await Self.codeTask(for: event, database: database) else { return }
        await settle([task])
    }

    func settleGeneration(correlationID: UUID? = nil) async {
        do {
            let tasks = if let correlationID {
                try await database.tasks.tasks(for: correlationID)
            } else {
                try await database.tasks.query(TaskQuery(status: [.generatingPrompt]))
            }
            await settle(tasks)
        } catch {
            Self.log.error("Andamento da tarefa não pôde ser lido: \(String(describing: type(of: error)), privacy: .public)")
        }
    }

    private func settle(_ tasks: [TaskItem]) async {
        do {
            for var task in tasks where task.status == .generatingPrompt {
                task.status = task.prompt == nil ? .open : .promptReady
                try await database.tasks.upsert(task)
                broadcast(.taskChanged(task))
            }
        } catch {
            Self.log.error("Andamento da tarefa não pôde ser gravado: \(String(describing: type(of: error)), privacy: .public)")
        }
    }

    // MARK: Prompt pronto

    /// Anexa o prompt à tarefa: a versão sobe e o modo plano escolhido antes continua.
    func attach(_ payload: CodePromptPayload, from event: OrbitEvent) async throws {
        guard var task = try await database.tasks.get(payload.taskID) else { return }
        var prompt = payload.prompt
        prompt.version = (task.prompt?.version ?? 0) + 1
        prompt.startInPlanMode = task.prompt?.startInPlanMode ?? true
        task.prompt = prompt
        if task.status == .open || task.status == .generatingPrompt { task.status = .promptReady }
        if case .agent(let agent) = event.emitter, !task.origin.agents.contains(agent) {
            task.origin.agents.append(agent)
        }
        try await database.tasks.upsert(task, at: now())
        broadcast(.taskChanged(task))
    }

    // MARK: Contexto

    /// A tarefa que vai receber o prompt: a apontada em `replaces` ("Gerar de novo", ou mover e
    /// mesclar, que apontam tarefas de outras mensagens), senão a tarefa de onde o evento descende.
    /// Sem como saber, a única tarefa de código aberta da mensagem; com mais de uma, nenhuma.
    static func codeTask(for event: OrbitEvent, database: OrbitaDatabase) async -> TaskItem? {
        if case .task(let draft) = event.payload, let id = draft.replaces.first {
            guard let task = try? await database.tasks.get(id), task.status != .done else { return nil }
            return task
        }
        let related = (try? await database.tasks.tasks(for: event.correlationID)) ?? []
        if let task = try? await lineage(of: event, in: related, database: database) { return task }
        let code = related.filter { $0.status != .done && $0.needsCode }
        return code.count == 1 ? code.first : nil
    }

    /// Repositório, stack e respostas já dadas, e o que o runtime forneceu ao modelo.
    static func codeContext(
        for manifest: AgentManifest, event: OrbitEvent, projects: [Project], hasOrigin: Bool, database: OrbitaDatabase
    ) async -> (repository: RepositoryReader.Snapshot?, target: CodePromptTarget?, answers: [PromptContext.Answer]) {
        guard writesCode(manifest), case .task = event.payload,
              let task = await codeTask(for: event, database: database) else { return (nil, nil, []) }
        let project = task.project.flatMap { id in projects.first { $0.id == id } }
        var supplied: [ContextRef] = []
        var repository: RepositoryReader.Snapshot?
        if manifest.permissions.contains(.readRepository), let path = project?.repositoryPath,
           let snapshot = RepositoryReader().snapshot(of: path) {
            repository = snapshot
            supplied.append(.repository(path: snapshot.path))
            if let claude = snapshot.claudeMDPath { supplied.append(.claudeMD(path: claude)) }
        }
        if let stack = project?.stack ?? repository?.stack { supplied.append(.stack(stack)) }
        if hasOrigin { supplied.append(.conversation(correlationID: event.correlationID)) }
        let answers = (task.prompt?.gaps ?? []).compactMap { gap in
            gap.answer.map { PromptContext.Answer(question: gap.question, answer: $0) }
        }
        return (repository, CodePromptTarget(taskID: task.id, supplied: supplied), answers)
    }

    // MARK: Pedidos

    func respondToPrompt(_ request: RuntimeRequest) async throws -> RuntimeResponse {
        switch request {
        case .answerGap(let taskID, let gapID, let answer):
            return try await answerGap(taskID, gap: gapID, answer: answer)
        case .regeneratePrompt(let taskID):
            return try await regeneratePrompt(taskID)
        case .openInClaudeCode(let taskID):
            return try await openInClaudeCode(taskID)
        case .promptVersions(let taskID):
            return .promptVersions(try await database.tasks.promptVersions(of: taskID))
        case .restorePrompt(let taskID, let version, let draft):
            return try await restorePrompt(taskID, version: version, draft: draft)
        default:
            return .failure(message: "Pedido fora do prompt.")
        }
    }

    /// Troca direta: o marcador sai do texto e a resposta entra no lugar, sem chamar o modelo.
    private func answerGap(_ taskID: UUID, gap gapID: UUID, answer raw: String) async throws -> RuntimeResponse {
        guard var task = try await database.tasks.get(taskID), var prompt = task.prompt else {
            return .failure(message: "Essa tarefa não tem prompt.")
        }
        guard task.status != .generatingPrompt else {
            return .failure(message: "O prompt está sendo gerado de novo. Responda quando ele chegar.")
        }
        guard let index = prompt.gaps.firstIndex(where: { $0.id == gapID }) else {
            return .failure(message: "Essa lacuna não existe mais.")
        }
        guard prompt.gaps[index].answer == nil else {
            return .failure(message: "Essa lacuna já foi respondida. Para mudar, edite o texto do prompt.")
        }
        // Uma linha só: a resposta não cria seções novas nem quebra a estrutura do prompt.
        let answer = raw.split(whereSeparator: \.isNewline).joined(separator: " ")
            .trimmingCharacters(in: .whitespaces)
        guard !answer.isEmpty else { return .failure(message: "Escreva uma resposta.") }

        prompt.markdown = prompt.markdown.replacingOccurrences(of: prompt.gaps[index].placeholder, with: answer)
        prompt.gaps[index].answer = answer
        prompt.version += 1
        task.prompt = prompt
        try await database.tasks.upsert(task, at: now())
        broadcast(.taskChanged(task))
        return .ok
    }

    /// Volta ao texto de uma versão guardada: o prompt daquela versão (texto, lacunas e contexto,
    /// como estavam) vira uma versão nova. A atual continua no histórico; nada é apagado, e o
    /// modelo não é chamado.
    /// - Parameter draft: o texto que estava no editor, ainda sem gravar. Vira uma versão antes da
    ///   restaurada, para não se perder. A versão pedida é lida primeiro: com o histórico cheio,
    ///   guardar o rascunho tiraria justamente a mais antiga, que pode ser a pedida.
    private func restorePrompt(_ taskID: UUID, version: Int, draft: String? = nil) async throws -> RuntimeResponse {
        guard var task = try await database.tasks.get(taskID), let current = task.prompt else {
            return .failure(message: "Essa tarefa não tem prompt.")
        }
        guard task.status != .generatingPrompt else {
            return .failure(message: "O prompt está sendo gerado de novo. Restaure quando ele chegar.")
        }
        guard task.status != .done else {
            return .failure(message: "Tarefa concluída não muda de prompt. Reabra a tarefa para restaurar.")
        }
        guard version != current.version else { return .failure(message: "A versão \(version) já é a atual.") }
        guard var restored = try await database.tasks.prompt(of: taskID, version: version) else {
            return .failure(message: "A versão \(version) não está mais guardada: ficam as \(PromptVersion.kept) últimas.")
        }
        var latest = current
        if let draft, draft != current.markdown {
            latest.markdown = draft
            latest.version += 1
            task.prompt = latest
            try await database.tasks.upsert(task, at: now())
        }
        restored.version = latest.version + 1
        restored.startInPlanMode = current.startInPlanMode
        task.prompt = restored
        try await database.tasks.upsert(task, at: now())
        broadcast(.taskChanged(task))
        return .ok
    }

    static func writerOutOfBudget(_ planet: String) -> String {
        "\(planet) gastou o orçamento de hoje. O prompt sai depois da meia-noite, ou suba o limite dele em Modelos."
    }

    /// Entrega a tarefa de novo, direto, a quem escreve prompts. O evento é do usuário e aponta a
    /// tarefa em `replaces`; não passa pelo consumidor de tarefas, então não cria nem muda tarefa.
    private func regeneratePrompt(_ taskID: UUID) async throws -> RuntimeResponse {
        guard var task = try await database.tasks.get(taskID) else {
            return .failure(message: "Essa tarefa não existe mais.")
        }
        guard task.needsCode, task.status != .done else {
            return .failure(message: "Só tarefa de código aberta tem prompt.")
        }
        guard task.status != .generatingPrompt else { return .ok }
        let active = agents.filter { canWriteCode($0) }
        guard !active.isEmpty else {
            return .failure(message: "Nenhum agente ativo escreve prompts. Ligue o Galileo.")
        }
        // Sem orçamento o pedido sairia sem decisão e a tarefa ficaria esperando: recusa com o motivo.
        var writers: [AgentManifest] = []
        for writer in active {
            if !(await meter.isExhausted(writer.id, budget: writer.budget)) { writers.append(writer) }
        }
        guard !writers.isEmpty else {
            return .failure(message: Self.writerOutOfBudget(active[0].planet))
        }
        let projectName = try await project(of: task)?.name
        let event = OrbitEvent(
            emitter: .user,
            payload: .task(TaskDraft(
                title: task.title, projectHint: projectName, due: task.due, needsCode: true,
                urgency: task.urgency, sourceMessageIDs: task.origin.messageIDs, replaces: [task.id]
            )),
            correlationID: task.correlationID, createdAt: now()
        )
        task.status = .generatingPrompt
        try await database.tasks.upsert(task)
        broadcast(.taskChanged(task))
        for writer in writers { await bus.deliver(event, to: writer.id) }
        return .ok
    }

    /// Grava o prompt e o script, abre o Terminal na pasta do repositório e marca a tarefa
    /// como "em implementação".
    private func openInClaudeCode(_ taskID: UUID) async throws -> RuntimeResponse {
        guard var task = try await database.tasks.get(taskID), let prompt = task.prompt else {
            return .failure(message: "Essa tarefa ainda não tem prompt.")
        }
        guard let project = try await project(of: task) else {
            return .failure(message: "A tarefa está na Caixa geral. Mova para um projeto com repositório para abrir no Claude Code.")
        }
        guard let path = project.repositoryPath, RepositoryReader().isDirectory(path) else {
            return .failure(message: "Configure o repositório do projeto “\(project.name)” para abrir no Claude Code.")
        }
        let script = try handoff.prepare(
            prompt: prompt.markdown, repository: RepositoryReader.expand(path),
            planMode: prompt.startInPlanMode, now: now()
        )
        do {
            try terminal.open(script: script)
        } catch {
            // O script não vai rodar: nem ele nem o prompt ficam no disco.
            try? FileManager.default.removeItem(at: script)
            try? FileManager.default.removeItem(at: ClaudeCodeHandoff.promptFile(of: script))
            throw error
        }
        if task.status == .open || task.status == .promptReady {
            task.status = .inProgress
            try await database.tasks.upsert(task)
            broadcast(.taskChanged(task))
        }
        return .ok
    }

    private func project(of task: TaskItem) async throws -> Project? {
        guard let id = task.project else { return nil }
        return try await database.projects.all().first { $0.id == id }
    }

    /// A interface manda a tarefa inteira. O runtime carimba a conclusão, sobe a versão quando o
    /// texto do prompt muda e protege o que só ele escreve (lacunas, contexto, prompt sendo gerado).
    func updateTask(_ incoming: TaskItem) async throws -> RuntimeResponse {
        var task = incoming
        let stored = try await database.tasks.get(task.id)
        if let stored {
            if stored.status == .generatingPrompt, task.status != .done {
                guard task.prompt?.markdown == stored.prompt?.markdown else {
                    return .failure(message: "O prompt está sendo gerado de novo. Edite quando ele chegar.")
                }
                task.status = .generatingPrompt
            }
            if var prompt = stored.prompt {
                if let edited = task.prompt {
                    if edited.markdown != prompt.markdown {
                        prompt.markdown = edited.markdown
                        prompt.version += 1
                    }
                    prompt.startInPlanMode = edited.startInPlanMode
                }
                task.prompt = prompt
            } else {
                task.prompt = nil
            }
        } else {
            task.prompt = nil
        }
        if let stored, task.status != stored.status {
            task.status = Self.status(requested: task.status, stored: stored)
        }
        task.completedAt = task.status == .done ? (task.completedAt ?? now()) : nil
        try await database.tasks.upsert(task, at: now())
        broadcast(.taskChanged(task))
        return .ok
    }

    /// O andamento que a interface pode mudar: concluir e reabrir. Gerar, prompt pronto e em
    /// implementação são do runtime; reabrir volta a "prompt pronto" quando já há prompt.
    static func status(requested: TaskStatus, stored: TaskItem) -> TaskStatus {
        switch requested {
        case .done:
            return .done
        case .open where stored.status == .done:
            return stored.prompt == nil ? .open : .promptReady
        default:
            return stored.status
        }
    }

    // MARK: Carga inicial

    static let seedRevisionKey = "seedRevision"
    static let seedRevision = 6

    /// Leva ao banco já semeado o que a carga inicial ganhou depois. Cada revisão roda uma vez:
    /// - 2 (fase 3): o Galileo, a trajetória Kepler → Galileo e o Kepler em `act`, lendo a mensagem de origem;
    /// - 3 (fase 4): `isNative` nos agentes da carga inicial, para continuarem com o prompt nativo;
    /// - 4 (fase 4): o Galileo passa do Fable para o Haiku, se o modelo dele ainda for o da carga inicial;
    /// - 5 (fase 5): o Janssen da carga inicial sai, com as trajetórias dele (as decisões ficam no log);
    /// - 6 (fase 6): o Proxima e o Kepler passam do Sonnet para o Haiku, se o modelo de cada um ainda
    ///   for o da carga inicial. O esforço escolhido em Modelos fica.
    func reviseSeed(_ seed: SeedData) async throws {
        let stored = try await database.settings.value(for: Self.seedRevisionKey).flatMap(Int.init) ?? 1
        guard stored < Self.seedRevision else { return }
        if stored < 2 { try await reviseSeedToPhase3(seed) }
        if stored < 3 {
            // Não é alteração do usuário: a versão e a data ficam como estavam.
            let natives = Set(seed.manifests.filter(\.isNative).map(\.id))
            for var manifest in try await database.manifests.all() where natives.contains(manifest.id) && !manifest.isNative {
                manifest.isNative = true
                try await database.manifests.upsert(manifest)
            }
        }
        if stored < 4 {
            let galileo = AgentID("galileo")
            if var manifest = try await database.manifests.all().first(where: { $0.id == galileo }),
               manifest.model.isSameModel(as: ModelRef(provider: .anthropic, model: "claude-fable-5-2")),
               let seeded = seed.manifests.first(where: { $0.id == galileo }) {
                manifest.model = seeded.model
                try await database.manifests.upsert(manifest)
            }
        }
        if stored < 5 { try await removeSeededJanssen(installedBeforeNative: stored < 3) }
        if stored < 6 {
            // Quem roda a cada mensagem e a cada tarefa vai no modelo mais barato. Só troca o que
            // ainda está no modelo com que a carga inicial vinha: escolha feita em Modelos fica.
            let sonnet = ModelRef(provider: .anthropic, model: "claude-sonnet-5-5")
            let moved: Set<AgentID> = [AgentID("proxima"), AgentID("kepler")]
            for var manifest in try await database.manifests.all()
            where moved.contains(manifest.id) && manifest.isNative && manifest.model.isSameModel(as: sonnet) {
                guard let seeded = seed.manifests.first(where: { $0.id == manifest.id }) else { continue }
                manifest.model = ModelRef(provider: seeded.model.provider, model: seeded.model.model, effort: manifest.model.effort)
                try await database.manifests.upsert(manifest)
            }
        }
        try await database.settings.set(String(Self.seedRevision), for: Self.seedRevisionKey)
    }

    /// O Janssen saiu do app (fase 5, D1). Só o da carga inicial é apagado: um "janssen" criado
    /// pelo usuário fica. Antes da revisão 3 não havia `isNative`, e nada além da carga criava agentes.
    private func removeSeededJanssen(installedBeforeNative: Bool) async throws {
        let janssen = AgentID("janssen")
        guard let manifest = try await database.manifests.all().first(where: { $0.id == janssen }),
              manifest.isNative || installedBeforeNative else { return }
        try await database.manifests.delete(janssen)
        _ = try await database.approvals.expirePending(of: janssen)
        let routes = try await database.trajectories.all()
        let remaining = routes.filter { $0.to != janssen && $0.from != .agent(janssen) }
        if remaining.count != routes.count {
            try await database.trajectories.replaceAll(remaining)
        }
    }

    private func reviseSeedToPhase3(_ seed: SeedData) async throws {
        let galileo = AgentID("galileo")
        let kepler = AgentID("kepler")
        let current = try await database.manifests.all()

        if !current.contains(where: { $0.id == galileo }), let manifest = seed.manifests.first(where: { $0.id == galileo }) {
            try await database.manifests.insert([manifest])
        }
        if var manifest = current.first(where: { $0.id == kepler }) {
            manifest.permissions.insert(.readMessages)
            manifest.autonomy = .act
            manifest.version += 1
            manifest.updatedAt = now()
            try await database.manifests.upsert(manifest)
        }
        var routes = try await database.trajectories.all()
        let ids = Set(try await database.manifests.all().map(\.id))
        if ids.contains(kepler), ids.contains(galileo),
           !routes.contains(where: { $0.from == .agent(kepler) && $0.to == galileo }),
           let route = seed.trajectories.first(where: { $0.from == .agent(kepler) && $0.to == galileo }) {
            routes.append(route)
            try await database.trajectories.replaceAll(routes)
        }
    }
}
