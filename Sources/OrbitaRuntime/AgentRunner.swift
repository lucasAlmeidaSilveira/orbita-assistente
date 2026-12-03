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
    private let context: ContextProvider
    private let admits: Admission

    private static let log = Logger(subsystem: OrbitaXPC.appBundleID, category: "agente")

    public init(
        manifest: AgentManifest,
        provider: (any LLMProvider)?,
        bus: EventBus,
        events: EventStore,
        decisions: DecisionStore,
        gate: AutonomyGate,
        assembler: PromptAssembler,
        now: @escaping @Sendable () -> Date = { Date() },
        context: @escaping ContextProvider = { _, _ in .empty },
        admits: @escaping Admission = { _, _ in true },
        onDecision: @escaping DecisionHandler = { _, _ in }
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
        self.context = context
        self.admits = admits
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
        case .event(let kind): event.kind == kind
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
        do {
            try await events.append([event])
            let (decision, outputs) = try await decide(on: event, manifest: manifest, provider: provider)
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

    private func decide(
        on event: OrbitEvent, manifest: AgentManifest, provider: (any LLMProvider)?
    ) async throws -> (Decision, [OrbitEvent]) {
        guard let provider else { throw ProviderError.unavailable(manifest.model.provider) }

        let context = await context(manifest, event)
        let prompt = assembler.assemble(manifest: manifest, event: event, context: context, now: now())
        // Evento isolado não marca o cache: gravar custa mais que mandar e ninguém leria. Com outro
        // pedido há menos de 5 minutos o agente está numa rajada, e o SYSTEM passa a ser lido do cache.
        let moment = now()
        let inBurst = lastCall.map { moment.timeIntervalSince($0) < ModelCalls.cacheWindow } ?? false
        lastCall = moment
        let request = ModelCalls.decision(manifest, prompt: prompt, cachesSystem: inBurst)
        let completion = try await provider.complete(request, returning: AgentOutput.self)
        let output = completion.output
        guard output.verdict != .failed else {
            throw ProviderError.invalidOutput("o veredito “failed” não pode vir do modelo")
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
        let proposed = try output.outputs.map { item in
            OrbitEvent(
                emitter: .agent(manifest.id), payload: try item.payload(codeTask: context.codeTask),
                correlationID: event.correlationID, createdAt: createdAt
            )
        }
        let checked = guardian.check(proposed, manifest: manifest)
        let blockedSteps = checked.blocked.map { ReasoningStep(kind: .warning, text: $0.reason) }

        let decision = Decision(
            agent: manifest.id, input: event.id, correlationID: event.correlationID,
            verdict: output.verdict, confidence: output.confidence, summary: output.summary,
            steps: output.steps + blockedSteps, rulesApplied: output.rulesApplied,
            usage: Usage(
                model: manifest.model, inputTokens: completion.promptTokens,
                outputTokens: completion.outputTokens, latencyMs: completion.latencyMs
            ),
            outputs: checked.allowed.map(\.id), createdAt: createdAt
        )
        return (decision, checked.allowed)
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
}
