import Foundation
import os
import OrbitaConnectors
import OrbitaCore
import OrbitaProviders
import OrbitaStore

/// Dados de partida gravados na primeira execução (planetas e trajetórias de exemplo).
public struct SeedData: Sendable {
    public var manifests: [AgentManifest]
    public var trajectories: [Trajectory]

    public init(manifests: [AgentManifest] = [], trajectories: [Trajectory] = []) {
        self.manifests = manifests
        self.trajectories = trajectories
    }

    /// Lê `sample-manifests/*.json` e `sample-trajectories.json` de uma pasta de recursos.
    public static func load(from resources: URL) throws -> SeedData {
        let folder = resources.appendingPathComponent("sample-manifests", isDirectory: true)
        let files = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
            .filter { $0.pathExtension == "json" }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
        let manifests = try files.map { try OrbitaJSON.decode(AgentManifest.self, from: Data(contentsOf: $0)) }

        let trajectoriesURL = resources.appendingPathComponent("sample-trajectories.json")
        let trajectories = FileManager.default.fileExists(atPath: trajectoriesURL.path)
            ? try OrbitaJSON.decode([Trajectory].self, from: Data(contentsOf: trajectoriesURL))
            : []
        return SeedData(manifests: manifests, trajectories: trajectories)
    }
}

/// O runtime inteiro atrás de uma porta só: recebe `RuntimeRequest`, devolve `RuntimeResponse`
/// e avisa mudanças por `RuntimeUpdate`. É o que o Helper expõe por XPC.
public actor RuntimeService {
    // Sem `private` no que as extensões em outros arquivos usam (WhatsApp, tarefas, log, prévia).
    let database: OrbitaDatabase
    let providers: [ProviderID: any LLMProvider]
    /// O roteador da chave e do Claude Code (fase 8), quando o provedor `.anthropic` é ele.
    let anthropicAccess: AnthropicAccessProvider?
    let keyring: ProviderKeyring
    let assembler: PromptAssembler
    let now: @Sendable () -> Date
    let validator = ManifestValidator()
    let bus = EventBus()
    /// Confere o orçamento de cada conta antes de toda chamada ao modelo.
    let meter: BudgetMeter
    /// O orçamento do Lume, que não tem manifesto. Gravado em `settings`.
    var lumeBudget = Budget.lume
    /// O modelo da conversa no painel do Lume. Gravado em `settings`.
    var lumeModel = ModelCatalog.lumeConversation
    var budgetTimer: Task<Void, Never>?
    /// Acorda na hora de volta do plano do Claude Code esgotado (fase 8), e quando.
    var planTimer: Task<Void, Never>?
    var planResumeAt: Date?
    private let gate: AutonomyGate
    let scheduler: Scheduler
    /// `nil` quando o bridge não está instalado (ou nos testes que não usam WhatsApp).
    let whatsapp: WhatsAppSource?
    let handoff: ClaudeCodeHandoff
    let terminal: any TerminalLauncher
    /// A leitura dos limites do plano do Claude Code (fase 7); `nil` nos testes que não a usam.
    let planSource: (any PlanUsageFetching)?
    /// Lê as preferências do Orbita antigo, uma vez (fase 7, decisão 7); `nil` não migra.
    let legacyPlan: (@Sendable () -> LegacyPlanSettings?)?
    /// O estado da fonte Claude Code e o que a leitura agendada precisa lembrar.
    var plan = PlanUsageRuntime()

    var agents: [AgentManifest] = []
    var trajectories: [Trajectory] = []
    var runners: [AgentID: Running] = [:]
    private var intake: Task<Void, Never>?
    private var maintenance: Task<Void, Never>?
    /// Mensagens gravadas desde a última conferência do teto.
    var storedSinceCapCheck = 0
    /// Prévia ao vivo: resultado por (prompt, modelo, mensagem). Só em memória.
    var previewCache: [Int: PreviewItem] = [:]
    /// Conversas com o Lume, só na memória (fase 4, decisão 2).
    var lumeConversations: [UUID: LumeConversation] = [:]
    /// Comportamentos testados no histórico: `launch` só aceita um deles (fase 4, decisão 14).
    var testedBehaviours: Set<AgentManifestDraft> = []
    /// Agentes pausados que ainda terminam o evento em andamento.
    private var draining: [AgentID: Task<Void, Never>] = [:]
    /// Decisões parecidas sendo refeitas depois de uma correção, fora do pedido que as disparou.
    var reprocessing: Task<Void, Never>?
    private var isChanging = false
    private var waitingToChange: [CheckedContinuation<Void, Never>] = []
    var lastFailure: [AgentID: String] = [:]
    /// Quem já decidiu alguma coisa, pelo que este processo viu ou leu do log: nunca mais é "novo".
    private var decided: Set<AgentID> = []
    /// Acorda na próxima entrega agrupada (fase 5, decisão 10). `nil` sem nada à espera.
    var deliveryTimer: Task<Void, Never>?
    private var subscribers: [UUID: AsyncStream<RuntimeUpdate>.Continuation] = [:]

    struct Running {
        let runner: AgentRunner
        let task: Task<Void, Never>
    }

    let guardian = PermissionGuard()

    static let log = Logger(subsystem: OrbitaXPC.appBundleID, category: "runtime")
    private static let seededKey = "seeded"

    public init(
        database: OrbitaDatabase,
        providers: [any LLMProvider],
        keyring: ProviderKeyring,
        assembler: PromptAssembler = PromptAssembler(),
        whatsapp: WhatsAppSource? = nil,
        handoff: ClaudeCodeHandoff = ClaudeCodeHandoff(),
        terminal: any TerminalLauncher = SystemTerminal(),
        planUsage: (any PlanUsageFetching)? = nil,
        legacyPlan: (@Sendable () -> LegacyPlanSettings?)? = nil,
        now: @escaping @Sendable () -> Date = { Date() },
        sleep: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) },
        schedulerSleep: (@Sendable (Duration) async throws -> Void)? = nil
    ) {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = assembler.timeZone
        self.meter = BudgetMeter(store: database.usage, calendar: calendar, now: now, sleep: sleep)
        self.handoff = handoff
        self.terminal = terminal
        self.database = database
        self.providers = Dictionary(providers.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        self.anthropicAccess = self.providers[.anthropic] as? AnthropicAccessProvider
        self.keyring = keyring
        self.assembler = assembler
        self.whatsapp = whatsapp
        self.planSource = planUsage
        self.legacyPlan = legacyPlan
        self.now = now
        self.gate = AutonomyGate(now: now)
        let bus = self.bus
        let fire: Scheduler.Fire = { agent, tick in
            let event = OrbitEvent(emitter: .source(.system), payload: .tick(tick), createdAt: tick.firedAt)
            await bus.deliver(event, to: agent)
        }
        if let schedulerSleep {
            self.scheduler = Scheduler(now: now, sleep: schedulerSleep, fire: fire)
        } else {
            self.scheduler = Scheduler(now: now, fire: fire)
        }
    }

    // MARK: Ciclo de vida

    /// Carrega o sistema do banco (gravando os dados de partida na primeira vez) e põe os agentes ativos para rodar.
    public func start(seed: SeedData? = nil) async throws {
        await beginChange()
        defer { endChange() }
        if let seed, try await database.settings.value(for: Self.seededKey) == nil {
            try await database.manifests.insert(seed.manifests)
            if try await database.trajectories.all().isEmpty {
                try await database.trajectories.replaceAll(seed.trajectories)
            }
            try await database.settings.set("1", for: Self.seededKey)
            try await database.settings.set(String(Self.seedRevision), for: Self.seedRevisionKey)
        }
        if let seed { try await reviseSeed(seed) }
        await loadLumeBudget()
        await loadLumeModel()
        await startAnthropicAccess()
        // A chamada que gasta o último token do dia muda o estado do agente: o app sabe na hora.
        await meter.setOnClosed { [weak self] _ in await self?.broadcastSnapshot() }
        agents = try await database.manifests.all()
        trajectories = try await database.trajectories.all()
        await bus.setRoutes(trajectories)
        await bus.setTap { [weak self] event in await self?.didPublish(event) }
        await bus.setHold { [weak self] route, event in await self?.hold(event, on: route) }
        for manifest in agents {
            await apply(manifest)
        }
        // Um prompt que estava sendo gerado quando o Helper parou não vai chegar. Antes da entrega
        // pendente, que pode pôr uma tarefa a gerar de novo.
        await settleGeneration()
        // O que esperava entrega agrupada quando o Helper parou: o que já passou da hora vai agora.
        // A fila de trajetória que saiu com uma revisão da carga vai junto.
        try? await database.deliveries.discard(keeping: Set(trajectories.map(\.id)))
        await deliverDue()
        await runRetention()
        scheduleBudgetReset()
        maintenance = Task { [weak self] in
            // A retenção é conferida algumas vezes por dia; o Helper dorme no intervalo.
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(6 * 3600))
                guard !Task.isCancelled else { return }
                await self?.runRetention()
            }
        }
        await startPlanUsage()
        if let whatsapp {
            await refreshListeners()
            // Ligada no banco só vale com o reconhecimento pronto agora (a permissão pode ter sido tirada).
            if await privacy().transcribeAudio { await whatsapp.setTranscription(true) }
            let events = whatsapp.events
            intake = Task { [weak self] in
                for await event in events { await self?.receive(event) }
            }
            await whatsapp.start()
        }
    }

    public func stop() async {
        intake?.cancel()
        maintenance?.cancel()
        budgetTimer?.cancel()
        budgetTimer = nil
        planTimer?.cancel()
        planTimer = nil
        planResumeAt = nil
        await whatsapp?.stop()
        await bus.setTap(nil)
        await bus.setHold(nil)
        deliveryTimer?.cancel()
        deliveryTimer = nil
        runners.values.forEach { $0.task.cancel() }
        runners.removeAll()
        draining.values.forEach { $0.cancel() }
        draining.removeAll()
        for manifest in agents { await bus.unsubscribe(manifest.id) }
        await scheduler.cancelAll()
        lumeConversations.values.forEach { $0.task?.cancel() }
        lumeConversations.removeAll()
        // Os processos do Claude Code que ainda rodam (a prévia, uma leitura do estado) são
        // encerrados pelo PID, e nenhum novo sobe.
        for provider in providers.values { await provider.shutdown() }
        subscribers.values.forEach { $0.finish() }
        subscribers.removeAll()
    }

    /// Publica um evento de uma fonte no barramento. Mensagem do WhatsApp é gravada antes, como na
    /// entrada de verdade (`receive`): o agente só decide sobre o que está guardado.
    public func publish(_ event: OrbitEvent) async {
        if case .source(.whatsapp) = event.emitter, case .message = event.payload {
            _ = try? await database.messages.insert(event)
        }
        await bus.publish(event)
    }

    /// Avisos de mudança para um assinante (uma conexão XPC).
    public func updates() -> AsyncStream<RuntimeUpdate> {
        let id = UUID()
        let (stream, continuation) = AsyncStream.makeStream(of: RuntimeUpdate.self, bufferingPolicy: .bufferingNewest(100))
        subscribers[id] = continuation
        continuation.onTermination = { [weak self] _ in
            Task { await self?.removeSubscriber(id) }
        }
        return stream
    }

    private func removeSubscriber(_ id: UUID) {
        subscribers.removeValue(forKey: id)
    }

    func broadcast(_ update: RuntimeUpdate) {
        if case .decisionAppended(let decision) = update { decided.insert(decision.agent) }
        for continuation in subscribers.values { continuation.yield(update) }
    }

    // MARK: Agentes

    /// Uma mudança no sistema por vez. O actor solta a vez a cada `await`, e sem esta fila dois
    /// pedidos se cruzavam no meio de uma gravação (índice velho, agente pausado que voltava a rodar).
    private func beginChange() async {
        guard isChanging else {
            isChanging = true
            return
        }
        await withCheckedContinuation { waitingToChange.append($0) }
    }

    private func endChange() {
        if waitingToChange.isEmpty {
            isChanging = false
        } else {
            waitingToChange.removeFirst().resume()
        }
    }

    /// Põe o agente no estado que o manifesto pede. Chamado sempre dentro de uma mudança.
    ///
    /// Ativo e já rodando, só troca o manifesto: a caixa de entrada continua aberta e nada da fila
    /// se perde. Pausado, termina o evento em andamento e para.
    private func apply(_ manifest: AgentManifest) async {
        guard manifest.isEnabled else {
            await stopRunner(manifest.id)
            return
        }
        let provider = providers[manifest.model.provider]
        if let running = runners[manifest.id] {
            await running.runner.update(manifest: manifest, provider: provider)
            // O limite pode ter subido: quem estava parado pelo orçamento volta agora.
            await running.runner.refreshBudget()
        } else {
            let runner = AgentRunner(
                manifest: manifest, provider: provider, bus: bus,
                events: database.events, decisions: database.decisions,
                gate: gate, assembler: assembler, meter: meter, now: now,
                context: { [weak self, database] manifest, event in
                    // As mensagens anteriores passam pelo filtro de agora: quem deixou de ser escutado
                    // não volta ao modelo como contexto.
                    let blocked = await self?.blockedContacts() ?? []
                    var context = await Self.promptContext(
                        for: manifest, event: event, database: database,
                        filter: ListenFilter(manifest.filters, blocked: blocked), blocked: blocked
                    )
                    context.condition = await self?.condition(for: event, at: manifest.id)
                    context.period = await self?.period(for: manifest, tick: event)
                    return context
                },
                admits: { [weak self] manifest, event in
                    await self?.admits(event, for: manifest) ?? false
                },
                onDecision: { [weak self] decision, approval in
                    await self?.didDecide(decision, approval: approval)
                },
                onNotice: { [weak self] decision in
                    await self?.didNotice(decision)
                },
                onSkip: { [weak self] event in
                    await self?.didSkip(event, by: manifest.id)
                }
            )
            // Assina antes de criar a tarefa: evento publicado logo em seguida já encontra a caixa aberta.
            let inbox = await bus.subscribe(manifest.id)
            // Se o agente acabou de ser pausado, espera o evento antigo terminar: um por vez.
            let previous = draining.removeValue(forKey: manifest.id)
            let task = Task {
                await previous?.value
                await runner.run(inbox: inbox)
            }
            runners[manifest.id] = Running(runner: runner, task: task)
        }
        // Sem adaptador para o provedor, um gatilho de tempo só produziria falhas repetidas.
        if provider != nil {
            await scheduler.schedule(manifest)
        } else {
            await scheduler.cancel(manifest.id)
        }
    }

    private func stopRunner(_ id: AgentID) async {
        await scheduler.cancel(id)
        await bus.unsubscribe(id)
        guard let running = runners.removeValue(forKey: id) else { return }
        await running.runner.stop()
        draining[id] = running.task
    }

    private func didDecide(_ decision: Decision, approval: ApprovalRequest?) async {
        let before = lastFailure[decision.agent]
        if !agents.contains(where: { $0.id == decision.agent }) {
            // O agente foi apagado enquanto decidia: a decisão fica no log, o estado não.
            lastFailure[decision.agent] = nil
        } else if decision.verdict == .failed {
            lastFailure[decision.agent] = decision.error ?? "Falha ao decidir"
            // Falhou com o plano esgotado: na hora de volta, o agente sai do "falhando".
            if let model = agents.first(where: { $0.id == decision.agent })?.model,
               let until = providers[model.provider]?.pause?.until {
                schedulePlanResume(at: until)
            }
        } else if !decision.isFromCode {
            // Só uma resposta do modelo mostra que o agente voltou a funcionar: o que o código
            // decide sozinho não tira ninguém do estado "falhando".
            lastFailure[decision.agent] = nil
        }
        await removeDuplicate(after: decision)
        await settleGeneration(after: decision, approval: approval)
        broadcast(.decisionAppended(decision))
        if let approval { broadcast(.approvalChanged(approval)) }
        if approval != nil || before != lastFailure[decision.agent] {
            await broadcastSnapshot()
        }
    }

    /// Para os testes: se o agente está com a caixa de entrada aberta.
    func isRunning(_ id: AgentID) -> Bool {
        runners[id] != nil
    }

    /// Para os testes: se o agente tem um gatilho de tempo rodando.
    func isScheduled(_ id: AgentID) async -> Bool {
        await scheduler.isScheduled(id)
    }

    // MARK: Snapshot

    public func snapshot() async -> SystemSnapshot {
        var pending = (try? await database.approvals.pending()) ?? []
        for index in pending.indices {
            pending[index].notice = await mergeNotice(pending[index])
        }
        let waiting = Set(pending.map(\.agent))
        var status: [AgentID: AgentStatus] = [:]
        var pauses: [AgentID: BudgetPause] = [:]
        let resumesAt = await meter.resetsAt()
        for manifest in agents {
            if !manifest.isEnabled {
                status[manifest.id] = .eclipse
            } else if await meter.isExhausted(manifest.id, budget: manifest.budget) {
                // Parado até a meia-noite: vale mais que "pede você" ou "falhando", porque nada anda.
                status[manifest.id] = .budgetExceeded
                pauses[manifest.id] = BudgetPause(resumesAt: resumesAt, missed: await meter.missedCount(manifest.id))
            } else if waiting.contains(manifest.id) {
                status[manifest.id] = .waitingForYou
            } else if let failure = lastFailure[manifest.id] {
                status[manifest.id] = .failing(failure)
            } else {
                status[manifest.id] = .orbiting
            }
        }
        // Por último, e sem `await` depois da conta: uma decisão gravada no meio do caminho já entra.
        let fresh = await freshAgents()
        return SystemSnapshot(
            agents: agents, trajectories: trajectories, agentStatus: status, pendingApprovals: pending,
            budgetPauses: pauses, fresh: fresh, lumeModel: lumeModel
        )
    }

    /// Quem é `● NOVO`: agente lançado que ainda não tem decisão no log. Sai do log, não da
    /// memória do app, para o selo continuar depois de reabrir. Quem já decidiu não é consultado de novo.
    private func freshAgents() async -> Set<AgentID> {
        let candidates = agents.filter { !$0.isNative && !decided.contains($0.id) }.map(\.id)
        guard !candidates.isEmpty else { return [] }
        // Sem conseguir ler o log, ninguém é novo: melhor que marcar quem já trabalha.
        guard let known = try? await database.decisions.agentsWithDecisions(among: candidates) else { return [] }
        decided.formUnion(known)
        return Set(candidates).subtracting(decided)
    }

    func broadcastSnapshot() async {
        guard !subscribers.isEmpty else { return }
        broadcast(.snapshot(await snapshot()))
    }

    // MARK: Pedidos

    public func handle(_ request: RuntimeRequest) async -> RuntimeResponse {
        let changes = Self.changesSystem(request)
        if changes { await beginChange() }
        defer { if changes { endChange() } }
        do {
            return try await respond(to: request)
        } catch {
            Self.log.error("Pedido falhou: \(String(describing: type(of: error)), privacy: .public)")
            let message = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
            return .failure(message: message)
        }
    }

    private static func changesSystem(_ request: RuntimeRequest) -> Bool {
        switch request {
        case .setEnabled, .upsertManifest, .deleteAgent, .setTrajectories, .resolveApproval, .setProviderKey,
             .correct, .whatsappConnect, .whatsappDisconnect, .launch, .setAnthropicAccess, .refreshClaudeCode,
             .confirmClaudeCodeAuth:
            true
        default:
            false
        }
    }

    private func respond(to request: RuntimeRequest) async throws -> RuntimeResponse {
        switch request {
        case .snapshot:
            return .snapshot(await snapshot())

        case .setEnabled(let id, let isEnabled):
            guard var manifest = agents.first(where: { $0.id == id }) else {
                return .failure(message: "Não existe um agente “\(id.rawValue)”.")
            }
            guard manifest.isEnabled != isEnabled else { return .ok }
            manifest.isEnabled = isEnabled
            try await save(manifest)
            return .ok

        case .upsertManifest(let manifest):
            guard manifest.id != .lume else {
                return .failure(message: "O manifesto do Lume não é editável pela interface.")
            }
            let issues = validator.validate(manifest, existing: agents, mode: .update)
            guard issues.isEmpty else { return .invalid(issues) }
            if let problem = manifest.budget.problem { return .failure(message: problem) }
            // As ligações acompanham o que o agente recebe e produz (fase 9), conferidas antes de
            // gravar qualquer coisa: recusada a lista, nada muda.
            var linked = trajectories
            if let current = agents.first(where: { $0.id == manifest.id }) {
                let rules = TrajectoryRules(agents: agents.map { $0.id == manifest.id ? manifest : $0 })
                linked = rules.reconcile(trajectories, changing: current)
                if linked != trajectories, let reason = rules.refusal(for: linked, current: trajectories) {
                    return .failure(message: reason)
                }
            }
            try await save(manifest, trajectories: linked)
            return .ok

        case .originalInstructions(var manifest):
            // O prompt nativo segue o que está gravado, como em `save`: o pedido não decide quem é nativo.
            manifest.isNative = agents.first { $0.id == manifest.id }?.isNative ?? false
            return .instructions(assembler.originalInstructions(for: manifest))

        case .deleteAgent(let id):
            guard agents.contains(where: { $0.id == id }) else {
                return .failure(message: "Não existe um agente “\(id.rawValue)”.")
            }
            await stopRunner(id)
            try await database.manifests.delete(id)
            agents.removeAll { $0.id == id }
            lastFailure[id] = nil
            await refreshListeners()
            // Sem o agente não há quem responda pelo pedido: ele sai da fila "Aguardando você".
            for expired in try await database.approvals.expirePending(of: id) {
                broadcast(.approvalChanged(expired))
            }
            let remaining = trajectories.filter { $0.to != id && $0.from != .agent(id) }
            if remaining.count != trajectories.count {
                try await setTrajectories(remaining)
            }
            await broadcastSnapshot()
            return .ok

        case .setTrajectories(let list):
            // Tipo, duplicata e ciclo (fase 5, decisões 1 e 2 e D2), com a explicação para a tela.
            if let reason = TrajectoryRules(agents: agents).refusal(for: list, current: trajectories) {
                return .failure(message: reason)
            }
            try await setTrajectories(list)
            await broadcastSnapshot()
            return .ok

        case .decisions(let query):
            return .decisions(try await database.decisions.query(query))

        case .flowActivity:
            return .flowActivity(try await flowActivity())

        case .trajectoryActivity(let id):
            return try await trajectoryActivity(id)

        case .resolveApproval(let id, let approve):
            guard let pending = try await database.approvals.get(id), pending.status == .pending else {
                return .failure(message: "Esse pedido não existe ou já foi resolvido.")
            }
            guard approve else {
                try await close(pending, as: .rejected)
                return .ok
            }
            // O manifesto pode ter mudado desde o pedido: a permissão é conferida de novo agora.
            guard let manifest = agents.first(where: { $0.id == pending.agent }) else {
                try await close(pending, as: .expired)
                return .failure(message: "O agente que fez esse pedido não existe mais. O pedido expirou.")
            }
            if let blocked = guardian.check(pending.proposed, manifest: manifest).blocked.first {
                try await close(pending, as: .expired)
                return .failure(message: "\(manifest.planet) não pode mais fazer isso. \(blocked.reason) O pedido expirou.")
            }
            try await close(pending, as: .approved)
            for event in pending.proposed { await bus.publish(event) }
            return .ok

        case .tasks(let query):
            return .tasks(try await database.tasks.query(query))

        case .updateTask(let task):
            return try await updateTask(task)

        case .providerStatus:
            return .providers(providerStatuses())

        case .setProviderKey(let provider, let key):
            guard providers[provider] != nil else {
                return .failure(message: ProviderError.unavailable(provider).localizedDescription)
            }
            try keyring.setKey(key, for: provider)
            // A falha guardada pode ser justamente a falta da chave: só a próxima decisão diz. Pelo
            // Claude Code as chamadas não usam a chave, e a falha fica.
            let status = providerStatus(provider)
            if status.access != .claudeCode, status.isReady { await clearFailures(of: provider) }
            return .ok

        case .whatsappStatus, .whatsappConnect, .whatsappDisconnect, .listChats, .privacy, .setPrivacy, .transcription:
            return try await respondToWhatsApp(request)

        case .projects, .upsertProject, .deleteProject:
            return try await respondToProjects(request)

        case .decisionLog, .decisionDetail, .proposeRule, .correct:
            return try await respondToLog(request)

        case .previewRules(let draft, let refresh):
            return try await preview(draft, refresh: refresh)

        case .answerGap, .regeneratePrompt, .openInClaudeCode, .promptVersions, .restorePrompt:
            return try await respondToPrompt(request)

        case .lumeSend, .lumeUpdateDraft, .lumeCancel, .lumeAsk, .lumeConfirm, .lumeLaunch:
            // `lumeConfirm` e `lumeLaunch` não entram na fila de mudanças: eles executam por
            // `handle`, que entra na fila com o pedido de verdade.
            return try await respondToLume(request)

        case .setLumeModel(let model):
            return try await setLumeModel(model)

        case .testOnHistory(let manifest, let days):
            return .testResult(try await testOnHistory(manifest, days: days))

        case .launch(let manifest, let trajectories):
            return try await launch(manifest, trajectories: trajectories)

        case .usage:
            return .usage(await usageReport())

        case .setLumeBudget(let budget):
            return try await setLumeBudget(budget)

        case .planUsageStatus, .planUsageConnect, .planUsageDisconnect, .planUsageRefresh, .setPlanUsagePreferences:
            return try await respondToPlanUsage(request)

        case .setAnthropicAccess, .refreshClaudeCode, .confirmClaudeCodeAuth, .claudeCodeLogin:
            return try await respondToAnthropicAccess(request)
        }
    }

    /// Grava uma alteração de manifesto: preserva a criação, incrementa a versão e aplica ao agente.
    /// Com `next`, troca as trajetórias antes de avisar o app, para a tela não ver o manifesto novo
    /// com ligações que ele já não aceita.
    func save(_ incoming: AgentManifest, trajectories next: [Trajectory]? = nil) async throws {
        var manifest = incoming
        let date = now()
        let current = agents.first { $0.id == manifest.id }
        // Só a carga inicial marca um agente como nativo: nenhum pedido muda isso.
        manifest.isNative = current?.isNative ?? false
        manifest.createdAt = current?.createdAt ?? date
        manifest.version = (current?.version ?? 0) + 1
        manifest.updatedAt = date
        try await database.manifests.upsert(manifest)
        // O índice é procurado depois da gravação: a lista pode ter mudado durante o `await`.
        if let index = agents.firstIndex(where: { $0.id == manifest.id }) {
            agents[index] = manifest
        } else {
            agents.append(manifest)
        }
        lastFailure[manifest.id] = nil
        await apply(manifest)
        if let next, next != trajectories {
            // Também refaz os ouvintes do WhatsApp.
            try await setTrajectories(next)
        } else {
            await refreshListeners()
        }
        await broadcastSnapshot()
    }

    func close(_ approval: ApprovalRequest, as status: ApprovalRequest.Status) async throws {
        guard let closed = try await database.approvals.resolve(approval.id, as: status) else { return }
        broadcast(.approvalChanged(closed))
        await broadcastSnapshot()
    }

    func setTrajectories(_ list: [Trajectory]) async throws {
        try await database.trajectories.replaceAll(list)
        trajectories = list
        await bus.setRoutes(list)
        await refreshListeners()
        // Trajetória removida leva a fila junto; a que voltou a "Imediata" ou foi retomada entrega o que segurava.
        try await database.deliveries.discard(keeping: Set(list.map(\.id)))
        await deliverDue()
    }
}
