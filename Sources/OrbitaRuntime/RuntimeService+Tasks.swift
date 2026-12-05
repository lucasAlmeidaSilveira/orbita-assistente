import Foundation
import OrbitaConnectors
import OrbitaCore
import OrbitaStore

/// Tarefas e projetos: o consumidor interno que transforma cada evento `task` publicado em
/// `TaskItem` (e avisa o app de cada alerta publicado), os pedidos de projeto e o contexto que
/// vai para o prompt.
extension RuntimeService {
    /// Tamanho do trecho da mensagem guardado na tarefa. Ele sobrevive à retenção.
    static let quoteLimit = 280

    // MARK: Consumidor de tarefas

    /// Chamado pelo barramento para todo evento publicado, isto é, que já passou pelo
    /// `PermissionGuard` e pelo `AutonomyGate` (ou foi aprovado em "Aguardando você").
    func materialize(_ event: OrbitEvent) async {
        if case .action(let action) = event.payload {
            perform(action, from: event)
            return
        }
        if case .alert(let alert) = event.payload {
            // O alerta não vira nada no banco além do evento e da decisão: o app é avisado e
            // decide se notifica (só o nível urgente).
            var agent: AgentID?
            if case .agent(let id) = event.emitter { agent = id }
            broadcast(.alertRaised(AlertNotice(
                id: event.id, agent: agent, title: alert.title, level: alert.level,
                correlationID: event.correlationID, createdAt: event.createdAt
            )))
            return
        }
        do {
            if case .codePrompt(let payload) = event.payload {
                try await attach(payload, from: event)
                return
            }
            guard case .task(let draft) = event.payload else { return }
            if draft.replaces.isEmpty {
                let task = try await markGenerating(try await store(draft, from: event), for: event)
                broadcast(.taskChanged(task))
            } else {
                try await replace(with: draft, from: event)
            }
        } catch {
            Self.log.error("Tarefa não pôde ser gravada: \(String(describing: type(of: error)), privacy: .public)")
        }
    }

    /// Quem organiza tarefas (o Kepler): `AgentManifest.organizesTasks`.
    static func organizes(_ manifest: AgentManifest) -> Bool {
        manifest.organizesTasks
    }

    /// Mover, renomear ou mesclar tarefas que já existem (`TaskDraft.replaces`). Só chega aqui
    /// depois de aprovado em "Aguardando você": o portão nunca publica isto sozinho.
    private func replace(with draft: TaskDraft, from event: OrbitEvent) async throws {
        let targets = try await replaced(by: draft)
        guard var kept = targets.first else { return }
        kept.title = draft.title
        kept.details = draft.details ?? kept.details
        kept.project = try await project(named: draft.projectHint)
        kept.due = draft.due ?? kept.due
        kept.urgency = draft.urgency ?? kept.urgency
        kept.needsCode = draft.needsCode
        for other in targets.dropFirst() {
            kept.origin.messageIDs += other.origin.messageIDs.filter { !kept.origin.messageIDs.contains($0) }
            kept.origin.agents += other.origin.agents.filter { !kept.origin.agents.contains($0) }
            kept.origin.quote = kept.origin.quote ?? other.origin.quote
            kept.details = kept.details ?? other.details
            kept.origin.senderName = kept.origin.senderName ?? other.origin.senderName
            kept.due = kept.due ?? other.due
            kept.urgency = kept.urgency ?? other.urgency
        }
        if case .agent(let agent) = event.emitter, !kept.origin.agents.contains(agent) {
            kept.origin.agents.append(agent)
        }
        try await database.tasks.upsert(kept)
        for other in targets.dropFirst() where try await database.tasks.delete(other.id) {
            broadcast(.taskRemoved(other.id))
        }
        // Tarefa de código movida ou mesclada: o evento segue para quem escreve o prompt.
        kept = try await markGenerating(kept, for: event)
        broadcast(.taskChanged(kept))
    }

    /// As tarefas que um `replaces` aponta, na ordem, sem repetir: a primeira fica, as outras saem.
    /// Entre o pedido e a aprovação a tarefa pode ter sido concluída ou apagada: ela fica de fora.
    private func replaced(by draft: TaskDraft) async throws -> [TaskItem] {
        var targets: [TaskItem] = []
        for id in draft.replaces where !targets.contains(where: { $0.id == id }) {
            if let task = try await database.tasks.get(id), task.status != .done { targets.append(task) }
        }
        return targets
    }

    /// Pedido de mesclar em que uma tarefa que sai tem prompt: aprovar descarta esse prompt.
    /// Conta a cada snapshot, porque o prompt pode ficar pronto depois de o pedido ser aberto.
    func mergeNotice(_ approval: ApprovalRequest) async -> String? {
        var titles: [String] = []
        for event in approval.proposed {
            guard case .task(let draft) = event.payload, draft.replaces.count > 1,
                  let targets = try? await replaced(by: draft) else { continue }
            titles += targets.dropFirst().filter { $0.prompt != nil }.map(\.title)
        }
        return Self.mergeNotice(titles)
    }

    /// O aviso de um pedido, escrito em código: o que uma mesclagem descarta e o que cada ação faz,
    /// para você aprovar vendo o comando ou o arquivo, não só o resumo do modelo.
    func approvalNotice(_ approval: ApprovalRequest) async -> String? {
        var parts = [await mergeNotice(approval)].compactMap { $0 }
        for event in approval.proposed {
            if case .action(let action) = event.payload { parts.append(Self.actionNotice(action)) }
        }
        return parts.isEmpty ? nil : parts.joined(separator: " ")
    }

    /// Quanto do comando vai no aviso; o inteiro fica no log.
    static let actionNoticeLimit = 200

    /// "Roda “npm run build” em site." ou "Grava notas/hoje.md em site (1.234 caracteres)."
    static func actionNotice(_ action: AgentAction) -> String {
        let folder = (action.folder as NSString).lastPathComponent
        switch action.kind {
        case .writeFile:
            return "Grava \(action.path) em \(folder) (\(UsageMeter.grouped(action.content.count)) caracteres)."
        case .runCommand:
            var command = action.command.split(whereSeparator: \.isNewline).joined(separator: " ⏎ ")
            if command.count > actionNoticeLimit { command = String(command.prefix(actionNoticeLimit)) + "…" }
            return "Roda “\(command)” em \(folder)."
        }
    }

    static func mergeNotice(_ titles: [String]) -> String? {
        let quoted = titles.map { "“\($0)”" }
        guard let last = quoted.last else { return nil }
        guard quoted.count > 1 else { return "O prompt de \(last) sai junto." }
        return "Os prompts de \(quoted.dropLast().joined(separator: ", ")) e \(last) saem junto."
    }

    /// Um organizador em `act` devolveu `ignored`: a tarefa que o evento de entrada criou é
    /// duplicata e sai, se ninguém mexeu nela. O motivo fica na decisão, no log.
    /// Se o evento chegou por uma trajetória com condição ligada, `ignored` pode ser só a condição
    /// que não vale (fase 5, D3): aí nada é apagado.
    /// Com confiança baixa também não: a tarefa fica, e a decisão leva o passo que diz isso (fase 6).
    func removeDuplicate(after decision: Decision) async {
        guard decision.verdict == .ignored, decision.confidence != .low,
              let manifest = agents.first(where: { $0.id == decision.agent }),
              manifest.autonomy == .act, Self.organizes(manifest) else { return }
        do {
            if let event = try await database.events.get(decision.input),
               let condition = condition(for: event, at: decision.agent), condition.rule.isEnabled {
                return
            }
            // A tarefa tem o id do evento que a criou, e esse evento é a entrada da decisão.
            guard let task = try await database.tasks.get(decision.input),
                  task.correlationID == decision.correlationID,
                  task.status == .open, task.prompt == nil else { return }
            if try await database.tasks.delete(task.id) { broadcast(.taskRemoved(task.id)) }
        } catch {
            Self.log.error("Duplicata não pôde ser apagada: \(String(describing: type(of: error)), privacy: .public)")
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
        } else if let agent, let earlier = try await Self.lineage(of: event, in: related, database: database)
                    ?? Self.earlierTask(in: related, for: draft, by: agent) {
            // Outro agente já criou a tarefa desta mensagem (ex.: Proxima, e agora o Kepler organiza):
            // é a mesma tarefa, atualizada, com mais um agente na origem.
            task = earlier
            task.title = draft.title
            // A palavra de quem organiza é final: sem projeto que combine, Caixa geral.
            let isOrganizer = agents.first { $0.id == agent }.map(Self.organizes) ?? false
            task.project = isOrganizer ? project : (project ?? task.project)
            task.origin.agents.append(agent)
        } else {
            task = try await newTask(for: draft, from: event, by: agent, project: project)
        }
        task.details = draft.details ?? task.details
        task.due = draft.due
        task.urgency = draft.urgency
        task.needsCode = draft.needsCode
        try await database.tasks.upsert(task)
        return task
    }

    /// A tarefa como o evento a cria: com o id dele e a origem tirada da mensagem da correlação.
    private func newTask(
        for draft: TaskDraft, from event: OrbitEvent, by agent: AgentID?, project: Project.ID?
    ) async throws -> TaskItem {
        let origin = try await database.messages.origin(of: event.correlationID)
        return TaskItem(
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

    /// "Não era duplicata": a tarefa que o organizador apagou volta como o evento de entrada a
    /// criou, com o mesmo id. O evento não é publicado de novo (voltaria ao organizador, que a
    /// apagaria outra vez). Se a tarefa nunca saiu, nada muda.
    func restoreTask(from input: OrbitEvent, draft: TaskDraft) async throws {
        guard try await database.tasks.get(input.id) == nil else { return }
        var agent: AgentID?
        if case .agent(let id) = input.emitter { agent = id }
        var task = try await newTask(for: draft, from: input, by: agent, project: try await project(named: draft.projectHint))
        task.details = draft.details
        task.due = draft.due
        task.urgency = draft.urgency
        task.needsCode = draft.needsCode
        try await database.tasks.upsert(task)
        broadcast(.taskChanged(task))
    }

    /// A tarefa de onde este evento descende: o evento saiu de uma decisão cuja entrada foi o
    /// evento que criou a tarefa (a tarefa tem o id dele). Com duas tarefas na mesma mensagem, é
    /// isso que liga cada saída do Kepler, e depois o prompt do Galileo, à tarefa certa.
    static func lineage(of event: OrbitEvent, in related: [TaskItem], database: OrbitaDatabase) async throws -> TaskItem? {
        var id = event.id
        // Proxima → Kepler → Galileo: três saltos bastam; o limite só evita laço.
        for _ in 0..<4 {
            if let task = related.first(where: { $0.id == id }) { return task.status == .done ? nil : task }
            guard let decision = try await database.decisions.producing(id, correlationID: event.correlationID) else { return nil }
            id = decision.input
        }
        return nil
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

    /// A mensagem de onde uma tarefa ou uma decisão descende, como ela pode ir ao modelo de um
    /// agente: só para quem tem `readMessages`, e só se a conversa e o remetente não estão em
    /// "Nunca ler". Vale para a mensagem de origem, para os exemplos de correção e para a regra proposta.
    static func readable(_ message: IncomingMessage?, by manifest: AgentManifest, blocked: Set<ContactID>) -> IncomingMessage? {
        guard let message, manifest.permissions.contains(.readMessages),
              !blocked.contains(message.chat), !blocked.contains(message.sender) else { return nil }
        return message
    }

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
        previous known: [IncomingMessage]? = nil, filter: ListenFilter? = nil,
        blocked: Set<ContactID> = []
    ) async -> PromptContext {
        let projects = (try? await database.projects.all()) ?? []
        let corrections = ((try? await database.corrections.recent(for: manifest.id, limit: PromptContext.maxExamples)) ?? [])
            // "Estava certo" num aviso do próprio Órbita não ensina nada ao agente.
            .filter { !$0.decision.isSystemNotice }
        let origins = (try? await database.messages.origins(of: corrections.map(\.decision.correlationID))) ?? [:]
        let examples = corrections.map { item in
            // A mensagem do exemplo passa pelas mesmas conferências da mensagem de origem.
            let origin = readable(origins[item.decision.correlationID], by: manifest, blocked: blocked)
            // "Projeto errado": o veredito era o mesmo; o que o usuário corrigiu foi o projeto.
            let placement: PromptContext.Example.Placement? = item.correction.movesProject(of: item.decision)
                ? (item.correction.taskOverride?.projectHint).map { .project($0) } ?? .inbox : nil
            return PromptContext.Example(
                sender: origin?.senderName, message: origin?.text,
                decided: item.decision.verdict, expected: item.correction.expected,
                taskTitle: item.correction.taskOverride?.title, reason: item.correction.reason, placement: placement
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
        let open = manifest.outputs.contains(.task)
            ? ((try? await database.tasks.open(limit: PromptContext.maxOpenTasks * 2)) ?? [])
            : []
        let openTasks = Self.openTitles(open) { $0.correlationID != event.correlationID }

        // Quem organiza tarefas vê as abertas com id e projeto, para apontar duplicata, mover e mesclar.
        var knownTasks: [PromptContext.KnownTask] = []
        if organizes(manifest) {
            let names = Dictionary(projects.map { ($0.id, $0.name) }, uniquingKeysWith: { first, _ in first })
            knownTasks = open.filter { $0.correlationID != event.correlationID }.map { task in
                PromptContext.KnownTask(id: task.id, title: task.title, project: task.project.flatMap { names[$0] })
            }
        }

        // A mensagem de origem de um evento que não é a própria mensagem (tarefa, prompt): só para
        // quem pode ler mensagens, só se ainda está guardada e não é de contato em "Nunca ler".
        var origin: IncomingMessage?
        if case .message = event.payload {} else {
            origin = readable(try? await database.messages.origin(of: event.correlationID), by: manifest, blocked: blocked)
        }
        let code = await codeContext(
            for: manifest, event: event, projects: projects, hasOrigin: origin != nil, database: database
        )
        // O que os agentes anteriores concluíram: quem propôs a tarefa, quem a organizou.
        var lineage: [Decision] = []
        if case .task = event.payload {
            lineage = await Self.lineage(of: event, database: database)
        }
        // Quem escreve o prompt vê também a conversa antes da mensagem de origem, como o agente
        // que a escutou a viu.
        if code.target != nil, let origin {
            previous = await Self.conversation(
                before: origin, heardBy: lineage.first?.agent, reader: manifest, database: database, blocked: blocked
            )
        }
        let handoffs = await Self.handoffs(lineage.filter { $0.agent != manifest.id }, database: database)
        // A lista de projetos só serve a quem aponta um projeto: quem cria tarefa. Quem escreve o
        // prompt recebe só o projeto da tarefa.
        let listed: [Project]
        if manifest.outputs.contains(.task) {
            listed = projects
        } else if manifest.outputs.contains(.codePrompt) {
            listed = code.project.map { [$0] } ?? []
        } else {
            listed = []
        }
        return PromptContext(
            projects: listed, examples: examples, previous: previous, openTasks: openTasks,
            knownTasks: knownTasks, origin: origin, handoffs: handoffs,
            repository: code.repository, codeTask: code.target, answers: code.answers
        )
    }

    /// As decisões de onde o evento descende, da mais antiga à mais nova: Proxima → Kepler, para o
    /// evento que chega ao Galileo. O pedido de gerar o prompt de novo vem do usuário e aponta a
    /// tarefa em `replaces`: a linhagem sai da decisão que criou a tarefa e de quem a recebeu.
    static func lineage(of event: OrbitEvent, database: OrbitaDatabase) async -> [Decision] {
        guard let all = try? await database.decisions.correlated(event.correlationID), !all.isEmpty else { return [] }
        func walk(from start: OrbitEvent.ID) -> [Decision] {
            var chain: [Decision] = []
            var id = start
            // Três saltos bastam (Proxima → Kepler → Galileo); o limite só evita laço.
            for _ in 0..<4 {
                guard let decision = all.first(where: { $0.outputs.contains(id) }) else { break }
                chain.insert(decision, at: 0)
                id = decision.input
            }
            return chain
        }
        let chain = walk(from: event.id)
        guard chain.isEmpty, case .task(let draft) = event.payload, let task = draft.replaces.first else { return chain }
        let received = all.filter { $0.input == task && !$0.outputs.isEmpty }
        return walk(from: task) + received
    }

    /// A linhagem como vai ao prompt: o nome do planeta, o veredito e o resumo. Falha e aviso do
    /// Órbita não contam; ficam as `maxHandoffs` mais recentes.
    static func handoffs(_ lineage: [Decision], database: OrbitaDatabase) async -> [PromptContext.Handoff] {
        let useful = lineage.filter { $0.verdict != .failed && !$0.isSystemNotice }
        guard !useful.isEmpty else { return [] }
        let names = Dictionary(((try? await database.manifests.all()) ?? []).map { ($0.id, $0.planet) }, uniquingKeysWith: { first, _ in first })
        return useful.suffix(PromptContext.maxHandoffs).map {
            PromptContext.Handoff(agent: names[$0.agent] ?? $0.agent.rawValue, verdict: $0.verdict, summary: $0.summary)
        }
    }

    /// Até `maxPrevious` mensagens antes da de origem, na mesma conversa. Passam pelo filtro de
    /// agora de quem escutou a conversa (as minhas entram se ela é escutada) e pelas mesmas
    /// conferências da mensagem de origem; sem saber quem escutou, só por essas.
    static func conversation(
        before origin: IncomingMessage, heardBy listener: AgentID?, reader: AgentManifest,
        database: OrbitaDatabase, blocked: Set<ContactID>
    ) async -> [IncomingMessage] {
        let stored = (try? await database.messages.context(
            chat: origin.chat, before: origin.sentAt, excluding: origin.id, limit: PromptContext.maxPrevious
        )) ?? []
        var filter: ListenFilter?
        if let listener, let manifest = try? await database.manifests.get(listener),
           manifest.sources.contains(where: { $0.source == .whatsapp }) {
            filter = ListenFilter(manifest.filters, blocked: blocked)
        }
        return stored.filter { item in
            guard readable(item.message, by: reader, blocked: blocked) != nil else { return false }
            guard let filter else { return true }
            return item.isMine ? filter.listens(to: item.message.chat) : filter.allows(item.message)
        }.map(\.message)
    }
}

// MARK: Ações dos planetas com ferramentas

extension RuntimeService {
    /// A ação chegou ao barramento: aprovada em "Aguardando você" ou publicada em Agir. O
    /// `PermissionGuard` confere de novo com o manifesto de agora (a pasta pode ter perdido a escrita
    /// depois do pedido), e ela roda fora do barramento, sem segurar quem publicou. O resultado vai
    /// ao log do agente como decisão do Órbita, sem tokens.
    func perform(_ action: AgentAction, from event: OrbitEvent) {
        guard case .agent(let id) = event.emitter, let manifest = agents.first(where: { $0.id == id }) else { return }
        if let reason = PermissionGuard.denial(of: action, manifest: manifest) {
            Task { await recordAction(ActionExecutor.Outcome(done: false, summary: reason, steps: []), event: event, manifest: manifest) }
            return
        }
        let executor = actionExecutor
        let timeout = TimeInterval((manifest.tools?.maxMinutes ?? AgentTools.defaultMinutes) * 60)
        Task { [weak self] in
            let outcome = await executor.run(action, timeout: timeout)
            await self?.recordAction(outcome, event: event, manifest: manifest)
        }
    }

    static let actionStep = "Executado pelo Órbita, sem chamar o modelo."

    func recordAction(_ outcome: ActionExecutor.Outcome, event: OrbitEvent, manifest: AgentManifest) async {
        let decision = Decision(
            agent: manifest.id, input: event.id, correlationID: event.correlationID,
            verdict: outcome.done ? .acted : .failed, confidence: .high, summary: outcome.summary,
            steps: [ReasoningStep(kind: .info, text: Self.actionStep)] + outcome.steps,
            rulesApplied: [], usage: Usage(model: manifest.model, inputTokens: 0, outputTokens: 0, latencyMs: 0),
            outputs: [], error: outcome.done ? nil : outcome.summary, createdAt: now()
        )
        do {
            try await database.decisions.record(decision)
        } catch {
            Self.log.error("Resultado da ação não pôde ser gravado: \(String(describing: type(of: error)), privacy: .public)")
            return
        }
        await didDecide(decision, approval: nil)
    }
}
