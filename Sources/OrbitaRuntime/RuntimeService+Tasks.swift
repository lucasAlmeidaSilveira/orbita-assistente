import Foundation
import OrbitaConnectors
import OrbitaCore
import OrbitaStore

/// Tarefas e projetos: o consumidor interno que transforma cada evento `task` publicado em
/// `TaskItem`, os pedidos de projeto e o contexto que vai para o prompt.
extension RuntimeService {
    /// Tamanho do trecho da mensagem guardado na tarefa. Ele sobrevive à retenção.
    static let quoteLimit = 280

    // MARK: Consumidor de tarefas

    /// Chamado pelo barramento para todo evento publicado, isto é, que já passou pelo
    /// `PermissionGuard` e pelo `AutonomyGate` (ou foi aprovado em "Aguardando você").
    func materialize(_ event: OrbitEvent) async {
        guard case .task(let draft) = event.payload else { return }
        do {
            let task = try await store(draft, from: event)
            broadcast(.taskChanged(task))
        } catch {
            Self.log.error("Tarefa não pôde ser gravada: \(String(describing: type(of: error)), privacy: .public)")
        }
    }

    /// A tarefa tem o mesmo id do evento que a criou: publicar o mesmo evento de novo não duplica,
    /// e as saídas de uma decisão levam direto às tarefas dela.
    private func store(_ draft: TaskDraft, from event: OrbitEvent) async throws -> TaskItem {
        var agent: AgentID?
        if case .agent(let id) = event.emitter { agent = id }
        let project = try await project(named: draft.projectHint)
        let related = try await database.tasks.tasks(for: event.correlationID)

        var task: TaskItem
        if let same = related.first(where: { $0.id == event.id }) {
            task = same
            task.title = draft.title
            task.project = project ?? task.project
        } else if let agent, let earlier = Self.earlierTask(in: related, for: draft, by: agent) {
            // Outro agente já criou a tarefa desta mensagem (ex.: Proxima, e agora o Kepler organiza):
            // é a mesma tarefa, atualizada, com mais um agente na origem.
            task = earlier
            task.title = draft.title
            task.project = project ?? task.project
            task.origin.agents.append(agent)
        } else {
            let origin = try await database.messages.origin(of: event.correlationID)
            task = TaskItem(
                id: event.id, title: draft.title, project: project,
                origin: TaskOrigin(
                    agents: agent.map { [$0] } ?? [],
                    messageIDs: draft.sourceMessageIDs.isEmpty ? (origin.map { [$0.id] } ?? []) : draft.sourceMessageIDs,
                    quote: origin.map { String($0.text.prefix(Self.quoteLimit)) },
                    senderName: origin?.senderName
                ),
                correlationID: event.correlationID, createdAt: now()
            )
        }
        task.due = draft.due
        task.urgency = draft.urgency
        task.needsCode = draft.needsCode
        try await database.tasks.upsert(task)
        return task
    }

    private static func earlierTask(in related: [TaskItem], for draft: TaskDraft, by agent: AgentID) -> TaskItem? {
        let candidates = related.filter { $0.status != .done && !$0.origin.agents.contains(agent) }
        let title = draft.title.foldedForMatching
        return candidates.first { $0.title.foldedForMatching == title } ?? candidates.first
    }

    /// `projectHint` é o nome que o modelo devolveu: vale o projeto de mesmo nome, sem ligar para
    /// acento e maiúsculas. Sem correspondência, Caixa geral (`nil`).
    func project(named hint: String?) async throws -> Project.ID? {
        guard let name = hint?.foldedForMatching, !name.isEmpty else { return nil }
        return try await database.projects.all().first { $0.name.foldedForMatching == name }?.id
    }

    /// Apaga as tarefas que uma decisão criou e que ninguém começou ainda.
    func removeUntouchedTasks(of decision: Decision) async throws {
        for id in decision.outputs {
            guard let task = try await database.tasks.get(id), task.status != .done, task.status != .inProgress else { continue }
            if try await database.tasks.delete(id) { broadcast(.taskRemoved(id)) }
        }
    }

    // MARK: Projetos

    func respondToProjects(_ request: RuntimeRequest) async throws -> RuntimeResponse {
        switch request {
        case .projects:
            return .projects(try await database.projects.all())

        case .upsertProject(var project):
            project.name = project.name.trimmingCharacters(in: .whitespacesAndNewlines)
            project.signals = project.signals
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
            guard !project.name.isEmpty else {
                return .failure(message: "Dê um nome ao projeto.")
            }
            let existing = try await database.projects.all()
            let name = project.name.foldedForMatching
            guard !existing.contains(where: { $0.id != project.id && $0.name.foldedForMatching == name }) else {
                return .failure(message: "Já existe um projeto chamado “\(project.name)”.")
            }
            let reader = RepositoryReader()
            let typedPath = project.repositoryPath?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let typedStack = project.stack?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            project.repositoryPath = nil
            project.stack = typedStack.isEmpty ? nil : typedStack
            if !typedPath.isEmpty {
                guard reader.isDirectory(typedPath) else {
                    return .failure(message: "A pasta “\(typedPath)” não existe.")
                }
                project.repositoryPath = RepositoryReader.display(typedPath)
                // Stack digitada vale; em branco, é detectada pelos arquivos da raiz.
                if project.stack == nil { project.stack = reader.detectStack(at: typedPath) }
            }
            try await database.projects.upsert(project)
            broadcast(.projectsChanged(try await database.projects.all()))
            return .ok

        case .deleteProject(let id):
            for task in try await database.projects.delete(id) {
                broadcast(.taskChanged(task))
            }
            broadcast(.projectsChanged(try await database.projects.all()))
            return .ok

        default:
            return .failure(message: "Pedido fora de projetos.")
        }
    }

    // MARK: Contexto do prompt

    static func openTitles(_ tasks: [TaskItem]?, where keep: (TaskItem) -> Bool) -> [String] {
        Array((tasks ?? []).filter(keep).prefix(PromptContext.maxOpenTasks).map(\.title))
    }

    /// O que o prompt leva além do manifesto e do evento. Só lê o banco: serve ao agente
    /// que está decidindo e à prévia.
    ///
    /// - Parameter filter: quem o agente escuta agora. As mensagens anteriores que ele não deixaria
    ///   passar ficam de fora; as minhas entram se a conversa é escutada.
    static func promptContext(
        for manifest: AgentManifest, event: OrbitEvent, database: OrbitaDatabase,
        previous known: [IncomingMessage]? = nil, filter: ListenFilter? = nil
    ) async -> PromptContext {
        let projects = (try? await database.projects.all()) ?? []
        let corrections = (try? await database.corrections.recent(for: manifest.id, limit: PromptContext.maxExamples)) ?? []
        let origins = (try? await database.messages.origins(of: corrections.map(\.decision.correlationID))) ?? [:]
        let examples = corrections.map { item in
            let origin = origins[item.decision.correlationID]
            return PromptContext.Example(
                sender: origin?.senderName, message: origin?.text,
                decided: item.decision.verdict, expected: item.correction.expected,
                taskTitle: item.correction.taskOverride?.title, reason: item.correction.reason
            )
        }
        var previous = known ?? []
        if known == nil, case .message(let message) = event.payload {
            let stored = (try? await database.messages.context(
                chat: message.chat, before: message.sentAt, excluding: message.id, limit: PromptContext.maxPrevious
            )) ?? []
            previous = stored.filter { item in
                guard let filter else { return true }
                return item.isMine ? filter.listens(to: item.message.chat) : filter.allows(item.message)
            }.map(\.message)
        }
        // A tarefa que esta mesma mensagem já criou não conta como "tarefa igual aberta": ao refazer
        // uma decisão, o agente não deve ignorar o pedido por causa do que ele próprio criou antes.
        let openTasks = manifest.outputs.contains(.task)
            ? Self.openTitles(try? await database.tasks.open(limit: PromptContext.maxOpenTasks * 2)) {
                $0.correlationID != event.correlationID
            }
            : []
        return PromptContext(projects: projects, examples: examples, previous: previous, openTasks: openTasks)
    }
}
