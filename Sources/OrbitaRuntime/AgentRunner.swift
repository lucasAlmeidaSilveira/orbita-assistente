import Foundation
import os
import OrbitaCore
import OrbitaProviders
import OrbitaStore

/// Um actor por agente: processa os eventos da caixa de entrada em série e nunca bloqueia os outros.
public actor AgentRunner {
    /// Chamado depois de cada decisão gravada, com o pedido de aprovação se o portão criou um.
    public typealias DecisionHandler = @Sendable (Decision, ApprovalRequest?) async -> Void

    public let manifest: AgentManifest
    private let provider: (any LLMProvider)?
    private let bus: EventBus
    private let events: EventStore
    private let decisions: DecisionStore
    private let gate: AutonomyGate
    private let guardian = PermissionGuard()
    private let assembler: PromptAssembler
    private let now: @Sendable () -> Date
    private let onDecision: DecisionHandler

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
    }

    /// Assina o barramento e consome a caixa de entrada até ela ser encerrada ou a tarefa cancelada.
    public func run() async {
        await run(inbox: await bus.subscribe(manifest.id))
    }

    /// Consome uma caixa de entrada já aberta. Quem sobe o agente assina antes de criar a tarefa,
    /// para que nenhum evento publicado nesse intervalo se perca.
    public func run(inbox: AsyncStream<OrbitEvent>) async {
        for await event in inbox {
            guard !Task.isCancelled else { return }
            await handle(event)
        }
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
        do {
            try await events.append([event])
            let (decision, outputs) = try await decide(on: event)
            try await events.append(outputs)
            try await decisions.append(decision)

            let outcome = try await gate.release(outputs, decision: decision, manifest: manifest)
            await onDecision(decision, outcome.approval)
            for output in outcome.published {
                await bus.publish(output)
            }
            return decision
        } catch is CancellationError {
            return nil
        } catch {
            return await recordFailure(error, event: event)
        }
    }

    /// Chama o provedor e transforma a saída estruturada em decisão + eventos já filtrados
    /// pelo `PermissionGuard`.
    private func decide(on event: OrbitEvent) async throws -> (Decision, [OrbitEvent]) {
        guard let provider else { throw ProviderError.unavailable(manifest.model.provider) }

        let prompt = assembler.assemble(manifest: manifest, event: event, now: now())
        let request = CompletionRequest(
            model: manifest.model.model, system: prompt.system, user: prompt.user,
            schema: AgentOutput.jsonSchema
        )
        let completion = try await provider.complete(request, returning: AgentOutput.self)
        let output = completion.output
        guard output.verdict != .failed else {
            throw ProviderError.invalidOutput("o veredito “failed” não pode vir do modelo")
        }

        let createdAt = now()
        let proposed = output.outputs.map { item in
            OrbitEvent(
                emitter: .agent(manifest.id), payload: item.payload,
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
                model: manifest.model, inputTokens: completion.inputTokens,
                outputTokens: completion.outputTokens, latencyMs: completion.latencyMs
            ),
            outputs: checked.allowed.map(\.id), createdAt: createdAt
        )
        return (decision, checked.allowed)
    }

    private func recordFailure(_ error: any Error, event: OrbitEvent) async -> Decision? {
        let message = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
        do {
            let decision = try await decisions.recordFailure(
                message, event: event, agent: manifest.id, model: manifest.model, at: now()
            )
            await onDecision(decision, nil)
            return decision
        } catch {
            // Nunca registre o conteúdo do evento: só o agente e o tipo do erro.
            Self.log.error("Falha de \(self.manifest.id.rawValue, privacy: .public) não pôde ser gravada: \(String(describing: type(of: error)), privacy: .public)")
            return nil
        }
    }
}
