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

    /// Algum agente ativo, com provedor, vai escrever o prompt desta tarefa agora.
    func willWriteCode(for event: OrbitEvent) -> Bool {
        trajectories.contains { route in
            guard route.accepts(event), let agent = agents.first(where: { $0.id == route.to }) else { return false }
            return agent.isEnabled && Self.writesCode(agent) && providers[agent.model.provider] != nil
        }
    }

    /// A tarefa de código passa a "gerando prompt…" quando o evento vai para quem escreve o prompt.
    func markGenerating(_ task: TaskItem, for event: OrbitEvent) async throws -> TaskItem {
        guard task.needsCode, task.status == .open || task.status == .promptReady,
              task.prompt == nil, willWriteCode(for: event) else { return task }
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
        await settleGeneration(correlationID: decision.correlationID)
    }

    func settleGeneration(correlationID: UUID? = nil) async {
        do {
            let tasks = if let correlationID {
                try await database.tasks.tasks(for: correlationID)
            } else {
                try await database.tasks.query(TaskQuery(status: [.generatingPrompt]))
            }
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
        try await database.tasks.upsert(task)
        broadcast(.taskChanged(task))
    }

    // MARK: Contexto

    /// A tarefa que vai receber o prompt: a do próprio evento, ou a tarefa de código aberta da mesma mensagem.
    static func codeTask(for event: OrbitEvent, database: OrbitaDatabase) async -> TaskItem? {
        let related = (try? await database.tasks.tasks(for: event.correlationID)) ?? []
        let open = related.filter { $0.status != .done }
        return open.first { $0.id == event.id } ?? open.first { $0.needsCode }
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

    // MARK: Carga inicial

    static let seedRevisionKey = "seedRevision"
    static let seedRevision = 2

    /// Leva ao banco já semeado o que a carga inicial ganhou depois (fase 3): o Galileo, a trajetória
    /// Kepler → Galileo e o Kepler em `act`, lendo a mensagem de origem. Roda uma vez.
    func reviseSeed(_ seed: SeedData) async throws {
        let stored = try await database.settings.value(for: Self.seedRevisionKey).flatMap(Int.init) ?? 1
        guard stored < Self.seedRevision else { return }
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
        try await database.settings.set(String(Self.seedRevision), for: Self.seedRevisionKey)
    }
}
