import Foundation
import os
import OrbitaCore
import OrbitaProviders
import OrbitaStore

/// Um actor por agente: processa os eventos da caixa de entrada em série e nunca bloqueia os outros.
public actor AgentRunner {
    /// Chamado depois de cada decisão gravada, com o pedido de aprovação se o portão criou um.
    public typealias DecisionHandler = @Sendable (Decision, ApprovalRequest?) async -> Void
    /// Junta o que o prompt precisa além do evento: projetos, correções recentes, conversa anterior.
    public typealias ContextProvider = @Sendable (AgentManifest, OrbitEvent) async -> PromptContext
    /// Última conferência antes de decidir, com o manifesto de agora. O evento pode ter esperado na
    /// fila enquanto o filtro mudava ou a mensagem era apagada; `false` descarta sem gravar nem chamar modelo.
    public typealias Admission = @Sendable (AgentManifest, OrbitEvent) async -> Bool
    /// Chamado depois de cada registro que o próprio Órbita põe no log do agente, sem modelo:
    /// quantos eventos ficaram de fora enquanto o plano do Claude Code estava esgotado.
    public typealias NoticeHandler = @Sendable (Decision) async -> Void
    /// Chamado para cada evento que saiu sem decisão nenhuma: chegou com o plano do Claude Code
    /// esgotado, depois do que foi ao log.
    public typealias SkipHandler = @Sendable (OrbitEvent) async -> Void

    public private(set) var manifest: AgentManifest
    private var provider: (any LLMProvider)?
    private var isStopped = false
    /// Quando este agente chamou o modelo pela última vez. Decide se o próximo pedido usa o cache
    /// de prompt: só numa rajada, quando o SYSTEM gravado ainda vai ser lido.
    private var lastCall: Date?
    private let bus: EventBus
    private let events: EventStore
    private let decisions: DecisionStore
    private let gate: AutonomyGate
    private let guardian = PermissionGuard()
    private let assembler: PromptAssembler
    private let now: @Sendable () -> Date
    private let onDecision: DecisionHandler
    private let onNotice: NoticeHandler
    private let onSkip: SkipHandler
    private let context: ContextProvider
    private let admits: Admission
    /// `nil` só em teste que não olha consumo: no runtime toda chamada passa pelo medidor.
    private let meter: UsageMeter?
    /// Parado pelo plano do Claude Code esgotado (fase 8): quantos eventos ficaram sem decisão
    /// depois do que foi ao log. `nil`: não está parado.
    private var planMissed: Int?
    /// Onde ficam as pastas das execuções com ferramentas, e a pasta pessoal (as protegidas saem dela).
    private let toolRoot: URL
    private let home: String

    private static let log = Logger(subsystem: OrbitaXPC.appBundleID, category: "agente")

    public init(
        manifest: AgentManifest,
        provider: (any LLMProvider)?,
        bus: EventBus,
        events: EventStore,
        decisions: DecisionStore,
        gate: AutonomyGate,
        assembler: PromptAssembler,
        meter: UsageMeter? = nil,
        toolRoot: URL? = nil,
        home: String = NSHomeDirectory(),
        now: @escaping @Sendable () -> Date = { Date() },
        context: @escaping ContextProvider = { _, _ in .empty },
        admits: @escaping Admission = { _, _ in true },
        onDecision: @escaping DecisionHandler = { _, _ in },
        onNotice: @escaping NoticeHandler = { _ in },
        onSkip: @escaping SkipHandler = { _ in }
    ) {
        self.manifest = manifest
        self.provider = provider
        self.bus = bus
        self.events = events
        self.decisions = decisions
        self.gate = gate
        self.assembler = assembler
        self.now = now
        self.onDecision = onDecision
        self.onNotice = onNotice
        self.onSkip = onSkip
        self.context = context
        self.admits = admits
        self.meter = meter
        self.toolRoot = toolRoot ?? ToolRunSetup.root()
        self.home = home
    }

    /// Assina o barramento e consome a caixa de entrada até ela ser encerrada ou a tarefa cancelada.
    public func run() async {
        await run(inbox: await bus.subscribe(manifest.id))
    }

    /// Consome uma caixa de entrada já aberta. Quem sobe o agente assina antes de criar a tarefa,
    /// para que nenhum evento publicado nesse intervalo se perca.
    public func run(inbox: AsyncStream<OrbitEvent>) async {
        for await event in inbox {
            guard !isStopped, !Task.isCancelled else { return }
            await handle(event)
        }
    }

    /// Quantos eventos ficaram de fora parado pelo plano; `nil` se não está parado.
    var planMissedCount: Int? { planMissed }

    static func missedText(_ count: Int) -> String {
        count == 1 ? "1 evento ficou sem decisão" : "\(UsageMeter.grouped(count)) eventos ficaram sem decisão"
    }

    /// O plano do Claude Code voltou (passou a hora, ou o acesso mudou para a chave): se o agente
    /// estava parado por ele, o log ganha quantos eventos ficaram de fora. Devolve se estava parado,
    /// para o runtime tirar o "falhando".
    @discardableResult
    public func resumePlan() async -> Bool {
        guard let missed = planMissed, provider?.pause == nil else { return false }
        planMissed = nil
        if missed > 0 {
            await recordNotice("\(Self.missedText(missed)) enquanto o plano do Claude Code estava esgotado.", manifest: manifest)
        }
        return true
    }

    /// Troca o manifesto sem fechar a caixa de entrada: o evento em andamento termina com o
    /// manifesto antigo, os da fila já usam o novo, e nenhum se perde.
    public func update(manifest: AgentManifest, provider: (any LLMProvider)?) {
        self.manifest = manifest
        self.provider = provider
    }

    /// Pausa: o evento em andamento termina e vira decisão; os que estavam na fila são
    /// descartados, porque um agente em eclipse não escuta.
    public func stop() {
        isStopped = true
    }

    /// O agente só decide sobre eventos do seu gatilho. O resto que chega por trajetória
    /// (ex.: mensagens para um agente agendado) é fonte de dados, não disparo.
    func isTrigger(_ event: OrbitEvent) -> Bool {
        switch manifest.trigger {
        // O planeta com ferramentas também roda pelo pedido do Lume (com o seu clique), qualquer que
        // seja o gatilho.
        case .event(let kind): event.kind == kind || (manifest.usesTools && event.kind == .tick && event.emitter == .lume)
        case .schedule, .continuous: event.kind == .tick
        case .manual: event.emitter == .user || event.emitter == .lume
        }
    }

    /// Processa um evento do começo ao fim. Devolve a decisão gravada, ou `nil` se o evento
    /// não é gatilho deste agente ou se nem a falha pôde ser gravada.
    @discardableResult
    public func handle(_ event: OrbitEvent) async -> Decision? {
        guard isTrigger(event) else { return nil }
        // O manifesto pode ser trocado enquanto o modelo responde: o evento inteiro usa o de agora.
        let manifest = self.manifest
        let provider = self.provider
        guard await admits(manifest, event) else { return nil }
        var context = await context(manifest, event)
        // O que o código decide sozinho não chama o modelo nem gasta tokens.
        if let quick = CodeDecision.make(for: event, context: context) {
            return await record(quick, event: event, manifest: manifest)
        }
        context = CodeDecision.settled(context, for: event)
        do {
            // O plano do Claude Code esgotado: só o primeiro evento vai ao log, com
            // o motivo, e deixa o agente "falhando"; os seguintes são contados e saem sem gravar nem
            // chamar o modelo, até a hora de volta.
            if let pause = provider?.pause {
                if let missed = planMissed {
                    planMissed = missed + 1
                    await onSkip(event)
                    return nil
                }
                planMissed = 0
                try await events.append([event])
                return await recordFailure(pause.error, event: event, manifest: manifest)
            }
            await resumePlan()
            try await events.append([event])
            let (decision, outputs) = try await decide(on: event, manifest: manifest, provider: provider, context: context)
            let outcome = gate.release(outputs, decision: decision, manifest: manifest)
            try await decisions.record(decision, outputs: outputs, approval: outcome.approval)

            await onDecision(decision, outcome.approval)
            for output in outcome.published {
                await bus.publish(output)
            }
            return decision
        } catch is CancellationError {
            return nil
        } catch {
            // Foi esta chamada que achou o plano esgotado: ela é a do log, e as próximas são contadas.
            if case .planExhausted? = error as? ProviderError, planMissed == nil { planMissed = 0 }
            return await recordFailure(error, event: event, manifest: manifest)
        }
    }

    /// Chama o provedor e transforma a saída estruturada em decisão + eventos já filtrados
    /// pelo `PermissionGuard`.
    /// `rulesApplied` só pode citar regra ativa do manifesto (fase 4, D3): id inventado é saída inválida.
    /// A condição da trajetória por onde o evento chegou também conta como regra ativa (fase 5, D3).
    static func checkRulesApplied(_ output: AgentOutput, manifest: AgentManifest, condition: TrajectoryCondition? = nil) throws {
        var active = Set(manifest.rules.filter(\.isEnabled).map(\.id))
        if let condition, condition.rule.isEnabled { active.insert(condition.rule.id) }
        if let unknown = output.rulesApplied.first(where: { !active.contains($0) }) {
            throw ProviderError.invalidOutput("“rulesApplied” cita uma regra que não está ativa: \(unknown.uuidString)")
        }
    }

    /// O passo que a decisão ganha quando a duplicata fica (fase 6, decisão 12).
    static let doubtfulDuplicate = "Possível duplicata, mantida por confiança baixa."

    /// Quem organiza tarefas, em `act`, disse "duplicata" com confiança baixa: a tarefa não é
    /// apagada, e a decisão diz isso. Com condição ligada na trajetória de chegada, `ignored` pode
    /// ser só a condição que não vale, e aí nada seria apagado de qualquer jeito.
    static func keepsDoubtfulDuplicate(
        _ output: AgentOutput, manifest: AgentManifest, condition: TrajectoryCondition? = nil
    ) -> Bool {
        guard output.verdict == .ignored, output.confidence == .low,
              manifest.autonomy == .act, RuntimeService.organizes(manifest) else { return false }
        return !(condition?.rule.isEnabled ?? false)
    }

    /// Toda chamada passa pelo medidor, que soma o gasto.
    private func metered(_ provider: (any LLMProvider)?, manifest: AgentManifest, purpose: UsagePurpose) throws -> any LLMProvider {
        guard let base = provider else { throw ProviderError.unavailable(manifest.model.provider) }
        return meter.map {
            MeteredProvider(base: base, meter: $0, account: manifest.id, purpose: purpose)
        } ?? base
    }

    private func decide(
        on event: OrbitEvent, manifest: AgentManifest, provider: (any LLMProvider)?, context: PromptContext
    ) async throws -> (Decision, [OrbitEvent]) {
        let provider = try metered(provider, manifest: manifest, purpose: .decision)
        if manifest.usesTools {
            let (run, used) = try await withToolFolder(manifest: manifest, context: context) { context, access, folder in
                let prompt = self.assembler.assembleTools(manifest: manifest, event: event, context: context, access: access, now: self.now())
                let request = Self.toolRequest(manifest, prompt: prompt, schema: AgentOutput.toolsJSONSchema, folder: folder, access: access)
                return (try await provider.runTools(request, returning: AgentOutput.self), context)
            }
            return try finish(
                run.completion.output, usage: Self.usage(run.completion, manifest: manifest),
                toolSteps: ToolRunSetup.steps(for: run.uses), event: event, manifest: manifest, context: used
            )
        }
        let prompt = assembler.assemble(manifest: manifest, event: event, context: context, now: now())
        // Evento isolado não marca o cache: gravar custa mais que mandar e ninguém leria. Com outro
        // pedido há menos de 5 minutos o agente está numa rajada, e o SYSTEM passa a ser lido do cache.
        let moment = now()
        let inBurst = lastCall.map { moment.timeIntervalSince($0) < ModelCalls.cacheWindow } ?? false
        lastCall = moment
        let request = ModelCalls.decision(manifest, prompt: prompt, cachesSystem: inBurst)
        let completion = try await provider.complete(request, returning: AgentOutput.self)
        return try finish(
            completion.output, usage: Self.usage(completion, manifest: manifest), toolSteps: [],
            event: event, manifest: manifest, context: context
        )
    }

    private static func usage<Output>(_ completion: Completion<Output>, manifest: AgentManifest) -> Usage {
        Usage(
            model: manifest.model, inputTokens: completion.promptTokens,
            outputTokens: completion.outputTokens, latencyMs: completion.latencyMs
        )
    }

    /// O pedido de uma execução com ferramentas, com o prazo do manifesto.
    static func toolRequest(
        _ manifest: AgentManifest, prompt: PromptAssembler.Prompt, schema: String, folder: URL, access: ToolRunAccess
    ) -> ToolRunRequest {
        let minutes = manifest.tools?.maxMinutes ?? AgentTools.defaultMinutes
        return ToolRunRequest(
            model: manifest.model.model, effort: ModelCalls.effort(for: manifest), system: prompt.fullSystem,
            user: prompt.user, schema: schema, workingDirectory: folder, access: access,
            timeout: TimeInterval(minutes * 60)
        )
    }

    /// Cria a pasta da execução com as conversas exportadas, roda e apaga a pasta, dê certo ou não.
    private func withToolFolder<Result: Sendable>(
        manifest: AgentManifest, context: PromptContext,
        _ body: @Sendable (PromptContext, ToolRunAccess, URL) async throws -> Result
    ) async throws -> Result {
        let access = ToolRunSetup.access(for: manifest, home: home)
        let made: (folder: URL, chats: [ToolRunSetup.ExportedChat])
        do {
            made = try ToolRunSetup.makeFolder(root: toolRoot, messages: context.toolMessages, timeZone: assembler.timeZone)
        } catch {
            throw ToolRunFolderError()
        }
        defer { ToolRunSetup.remove(made.folder) }
        var context = context
        context.exportedChats = made.chats
        return try await body(context, access, made.folder)
    }

    /// Confere a saída do modelo e a transforma em decisão + eventos já filtrados pelo
    /// `PermissionGuard`. Igual para a decisão, a execução com ferramentas e o chat.
    private func finish(
        _ output: AgentOutput, usage: Usage, toolSteps: [ReasoningStep],
        event: OrbitEvent, manifest: AgentManifest, context: PromptContext
    ) throws -> (Decision, [OrbitEvent]) {
        guard output.verdict != .failed else {
            throw ProviderError.invalidOutput("o veredito “failed” não pode vir do modelo")
        }
        guard output.verdict != .acted || manifest.usesTools else {
            throw ProviderError.invalidOutput("o veredito “acted” só vale para planeta com ferramentas")
        }
        // "Ignorada" com saída publicaria algo que o log diz não ter acontecido.
        guard output.verdict != .ignored || output.outputs.isEmpty else {
            throw ProviderError.invalidOutput("o veredito “ignored” veio com saídas")
        }

        try Self.checkRulesApplied(output, manifest: manifest, condition: context.condition)

        // `replaces` só vale para tarefa que o runtime mostrou ao agente, com id, neste pedido.
        let known = Set(context.knownTasks.map(\.id))
        for case .task(let draft) in output.outputs {
            if let stranger = draft.replaces.first(where: { !known.contains($0) }) {
                throw ProviderError.invalidOutput("“replaces” aponta uma tarefa que não está entre as abertas: \(stranger.uuidString)")
            }
        }

        let createdAt = now()
        // A tarefa que sai leva adiante os detalhes da que chegou, se o agente não escreveu outros.
        var received: TaskDraft?
        if case .task(let draft) = event.payload { received = draft }
        let proposed = try output.outputs.map { item in
            var item = item
            if case .task(let draft) = item { item = .task(draft.handedOn(from: received)) }
            return OrbitEvent(
                emitter: .agent(manifest.id), payload: try item.payload(codeTask: context.codeTask),
                correlationID: event.correlationID, createdAt: createdAt
            )
        }
        let checked = guardian.check(proposed, manifest: manifest)
        let blockedSteps = checked.blocked.map { ReasoningStep(kind: .warning, text: $0.reason) }
        let keptStep = Self.keepsDoubtfulDuplicate(output, manifest: manifest, condition: context.condition)
            ? [ReasoningStep(kind: .warning, text: Self.doubtfulDuplicate)] : []

        let decision = Decision(
            agent: manifest.id, input: event.id, correlationID: event.correlationID,
            verdict: output.verdict, confidence: output.confidence, summary: output.summary,
            steps: toolSteps + output.steps + blockedSteps + keptStep, rulesApplied: output.rulesApplied,
            usage: usage, outputs: checked.allowed.map(\.id), createdAt: createdAt
        )
        return (decision, checked.allowed)
    }

    // MARK: Chat

    /// O tique de uma mensagem no chat: emissor `user`, o texto em `request`.
    static let chatLabel = "conversa"
    /// O rótulo do tique de `runAgent`, o pedido do Lume confirmado por você.
    static let lumeRunLabel = "pedido do Lume"

    public struct ChatReply: Sendable {
        public let text: String
        public let edit: AgentSelfEdit?
        /// A decisão gravada, quando a resposta fez alguma coisa: saídas, um veredito que não é
        /// "ignorada" ou ferramentas que criam, editam ou rodam.
        public let decision: Decision?
    }

    /// Uma mensagem no chat do agente. A resposta passa pelas mesmas conferências de uma decisão
    /// (permissões, autonomia), e só vai ao log quando fez alguma coisa. Falha não vai ao log nem
    /// deixa o agente "falhando": volta para o chat.
    public func chat(_ text: String, history: [AgentChatMessage]) async throws -> ChatReply {
        guard !isStopped else { throw AgentChatError.eclipse(manifest.planet) }
        let manifest = self.manifest
        if let pause = provider?.pause { throw pause.error }
        let provider = try metered(self.provider, manifest: manifest, purpose: .chat)
        let moment = now()
        let event = OrbitEvent(
            emitter: .user, payload: .tick(ScheduledTick(firedAt: moment, label: Self.chatLabel, request: text)),
            createdAt: moment
        )
        let context = await context(manifest, event)
        let turn: AgentChatTurn
        let usage: Usage
        var toolSteps: [ReasoningStep] = []
        var touched = false
        var used = context
        if manifest.usesTools {
            let (run, runContext) = try await withToolFolder(manifest: manifest, context: context) { context, access, folder in
                let prompt = self.assembler.assembleChat(
                    manifest: manifest, event: event, context: context, history: history, access: access, now: moment
                )
                let request = Self.toolRequest(manifest, prompt: prompt, schema: AgentChatTurn.jsonSchema(tools: true), folder: folder, access: access)
                return (try await provider.runTools(request, returning: AgentChatTurn.self), context)
            }
            turn = run.completion.output
            usage = Self.usage(run.completion, manifest: manifest)
            toolSteps = ToolRunSetup.steps(for: run.uses)
            touched = ToolRunSetup.touches(run.uses)
            used = runContext
        } else {
            let prompt = assembler.assembleChat(manifest: manifest, event: event, context: context, history: history, access: nil, now: moment)
            let request = CompletionRequest(
                model: manifest.model.model, system: prompt.system, user: prompt.user,
                schema: AgentChatTurn.jsonSchema(tools: false), maxTokens: ModelCalls.chatMaxTokens(for: manifest),
                effort: ModelCalls.effort(for: manifest), timeout: ClaudeCodeTimeouts.lume
            )
            let completion = try await provider.complete(request, returning: AgentChatTurn.self)
            turn = completion.output
            usage = Self.usage(completion, manifest: manifest)
        }
        let (decision, outputs) = try finish(
            turn.output, usage: usage, toolSteps: toolSteps, event: event, manifest: manifest, context: used
        )
        let records = !turn.output.outputs.isEmpty || turn.output.verdict != .ignored || touched
        guard records else { return ChatReply(text: turn.reply, edit: turn.edit, decision: nil) }
        try await events.append([event])
        let outcome = gate.release(outputs, decision: decision, manifest: manifest)
        try await decisions.record(decision, outputs: outputs, approval: outcome.approval)
        await onDecision(decision, outcome.approval)
        for output in outcome.published {
            await bus.publish(output)
        }
        return ChatReply(text: turn.reply, edit: turn.edit, decision: decision)
    }

    /// Grava a decisão que o código tomou. É uma decisão como as outras (vai ao log, pode ser
    /// corrigida), só que sem saída e sem custo.
    private func record(_ quick: CodeDecision, event: OrbitEvent, manifest: AgentManifest) async -> Decision? {
        let decision = quick.decision(for: event, manifest: manifest, at: now())
        do {
            try await events.append([event])
            try await decisions.record(decision)
            await onDecision(decision, nil)
            return decision
        } catch {
            return await recordFailure(error, event: event, manifest: manifest)
        }
    }

    private func recordFailure(_ error: any Error, event: OrbitEvent, manifest: AgentManifest) async -> Decision? {
        let message = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
        do {
            let decision = try await decisions.recordFailure(
                message, event: event, agent: manifest.id, model: manifest.model, at: now()
            )
            await onDecision(decision, nil)
            return decision
        } catch {
            // Nunca registre o conteúdo do evento: só o agente e o tipo do erro.
            Self.log.error("Falha de \(manifest.id.rawValue, privacy: .public) não pôde ser gravada: \(String(describing: type(of: error)), privacy: .public)")
            return nil
        }
    }

    /// Um registro do próprio Órbita no log do agente: decisão "ignorada" sobre um tique do sistema,
    /// com zero tokens, que diz o que aconteceu sem o modelo.
    private func recordNotice(_ summary: String, manifest: AgentManifest) async {
        let moment = now()
        let event = OrbitEvent(
            emitter: .source(.system), payload: .tick(ScheduledTick(firedAt: moment, label: Self.noticeLabel)),
            createdAt: moment
        )
        let decision = Decision(
            agent: manifest.id, input: event.id, correlationID: event.correlationID,
            verdict: .ignored, confidence: .high, summary: summary,
            steps: [ReasoningStep(kind: .info, text: Self.noticeStep)],
            rulesApplied: [], usage: Usage(model: manifest.model, inputTokens: 0, outputTokens: 0, latencyMs: 0),
            outputs: [], createdAt: moment
        )
        do {
            try await events.append([event])
            try await decisions.record(decision)
            await onNotice(decision)
        } catch {
            Self.log.error("Aviso de \(manifest.id.rawValue, privacy: .public) não pôde ser gravado: \(String(describing: type(of: error)), privacy: .public)")
        }
    }

    static let noticeLabel = "aviso do sistema"
    static let noticeStep = "Registrado pelo Órbita, sem chamar o modelo."
}

/// A pasta da execução não pôde ser criada.
struct ToolRunFolderError: LocalizedError {
    var errorDescription: String? { "A pasta da execução não pôde ser criada." }
}

/// O chat recusado antes de chamar o modelo.
enum AgentChatError: LocalizedError, Equatable {
    case eclipse(String)

    var errorDescription: String? {
        switch self {
        case .eclipse(let planet): "\(planet) está em eclipse. Retome para conversar."
        }
    }
}

extension Decision {
    /// Um registro que o próprio Órbita pôs no log do agente (eventos de fora com o plano esgotado):
    /// não é decisão dele sobre mensagem nem tarefa.
    var isSystemNotice: Bool {
        steps.map(\.text) == [AgentRunner.noticeStep]
    }
}
