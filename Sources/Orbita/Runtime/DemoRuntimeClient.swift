import Foundation
import OrbitaCore

/// Runtime de mentira, em memória, com o sistema desenhado em `Orbital.dc.html`.
/// Serve às prévias, aos testes dos modelos de tela e ao modo `--demo` (comparar com o design).
/// Atende só o que a fase 1 usa; nada aqui chega perto do Helper de verdade.
actor DemoRuntimeClient: RuntimeClient {
    private var agents: [AgentManifest]
    private var trajectories: [Trajectory]
    private var approvals: [ApprovalRequest]
    private var decisions: [Decision]
    private var keys: Set<ProviderID>
    private var subscribers: [UUID: AsyncStream<RuntimeUpdate>.Continuation] = [:]

    init(sample: DemoSystem = .design) {
        agents = sample.agents
        trajectories = sample.trajectories
        approvals = sample.approvals
        decisions = sample.decisions
        keys = sample.keys
    }

    func subscribe() -> AsyncStream<RuntimeUpdate> {
        let id = UUID()
        let (stream, continuation) = AsyncStream.makeStream(of: RuntimeUpdate.self)
        subscribers[id] = continuation
        continuation.onTermination = { [weak self] _ in Task { await self?.remove(id) } }
        return stream
    }

    func send(_ request: RuntimeRequest) -> RuntimeResponse {
        switch request {
        case .snapshot:
            return .snapshot(snapshot)

        case .setEnabled(let id, let isEnabled):
            guard let index = agents.firstIndex(where: { $0.id == id }) else {
                return .failure(message: "Esse agente não existe.")
            }
            agents[index].isEnabled = isEnabled
            broadcast()
            return .ok

        case .upsertManifest(let manifest):
            let issues = ManifestValidator().validate(manifest, existing: agents)
            guard issues.isEmpty else { return .invalid(issues) }
            if let index = agents.firstIndex(where: { $0.id == manifest.id }) {
                agents[index] = manifest
            } else {
                agents.append(manifest)
            }
            broadcast()
            return .ok

        case .decisions(let query):
            let wanted = query.agents.map(Set.init)
            return .decisions(Array(decisions.filter { wanted?.contains($0.agent) ?? true }.prefix(query.limit)))

        case .resolveApproval(let id, _):
            guard approvals.contains(where: { $0.id == id }) else {
                return .failure(message: "Esse pedido não existe ou já foi resolvido.")
            }
            approvals.removeAll { $0.id == id }
            broadcast()
            return .ok

        case .providerStatus:
            return .providers(ProviderID.allCases.map {
                ProviderStatus(provider: $0, isAvailable: $0 == .anthropic, hasKey: keys.contains($0))
            })

        case .setProviderKey(let provider, let key):
            guard provider == .anthropic else {
                return .failure(message: "Esse provedor ainda não está disponível nesta versão.")
            }
            if key == nil { keys.remove(provider) } else { keys.insert(provider) }
            return .ok

        default:
            return .failure(message: "Isso ainda não está disponível: chega numa próxima fase.")
        }
    }

    private var snapshot: SystemSnapshot {
        var status: [AgentID: AgentStatus] = [:]
        for agent in agents {
            if !agent.isEnabled {
                status[agent.id] = .eclipse
            } else if approvals.contains(where: { $0.agent == agent.id }) {
                status[agent.id] = .waitingForYou
            } else {
                status[agent.id] = .orbiting
            }
        }
        return SystemSnapshot(agents: agents, trajectories: trajectories, agentStatus: status, pendingApprovals: approvals)
    }

    private func broadcast() {
        let update = RuntimeUpdate.snapshot(snapshot)
        subscribers.values.forEach { $0.yield(update) }
    }

    private func remove(_ id: UUID) {
        subscribers.removeValue(forKey: id)
    }
}

/// Dados fictícios do sistema de demonstração.
struct DemoSystem: Sendable {
    var agents: [AgentManifest]
    var trajectories: [Trajectory]
    var approvals: [ApprovalRequest]
    var decisions: [Decision]
    var keys: Set<ProviderID> = []

    /// O sistema da imagem `docs/design/orbital.png`: Proxima em órbita, Kepler pedindo você,
    /// Hypatia em eclipse e Janssen na órbita Máquina.
    static let design: DemoSystem = {
        let day = Calendar.current.startOfDay(for: Date(timeIntervalSince1970: 1_796_212_800))
        let created = day.addingTimeInterval(9 * 3600)
        let sonnet = ModelRef(provider: .anthropic, model: "claude-sonnet-5-5")
        let ana: ContactID = "5511900000001@s.whatsapp.net"

        let proxima = AgentManifest(
            id: AgentID("proxima"), planet: "Proxima", planetMeaning: "A estrela mais próxima do Sol.",
            role: "Escuta WhatsApp", summary: "Lê mensagens e cria tarefas quando detecta um pedido ou compromisso.",
            orbit: .comunicacao, trigger: .event(.message), sources: [SourceRef(source: .whatsapp)],
            filters: [.chat("120363000000000001@g.us"), .chat(ana)],
            rules: [Rule(kind: .create, text: "Crie tarefa quando houver um pedido.")],
            model: sonnet, autonomy: .suggest, permissions: [.readMessages, .createTasks], outputs: [.task],
            isEnabled: true, createdAt: created, updatedAt: created
        )
        let hypatia = AgentManifest(
            id: AgentID("hypatia"), planet: "Hypatia", planetMeaning: "Exoplaneta com nome da matemática de Alexandria.",
            role: "Resumo da Ana", summary: "Resume as mensagens da Ana toda sexta.",
            orbit: .comunicacao, trigger: .schedule(cron: "0 18 * * 5"), sources: [SourceRef(source: .whatsapp)],
            filters: [.chat(ana)], model: sonnet, autonomy: .observe,
            permissions: [.readMessages, .createNotes], outputs: [.summary],
            isEnabled: false, createdAt: created.addingTimeInterval(60), updatedAt: created
        )
        let kepler = AgentManifest(
            id: AgentID("kepler"), planet: "Kepler", planetMeaning: "O telescópio que encontrou milhares de planetas.",
            role: "Organizador", summary: "Coloca cada tarefa no projeto certo.",
            orbit: .projetos, trigger: .event(.task), model: sonnet, autonomy: .suggest,
            permissions: [.createTasks], outputs: [.task],
            isEnabled: true, createdAt: created.addingTimeInterval(120), updatedAt: created
        )
        let janssen = AgentManifest(
            id: AgentID("janssen"), planet: "Janssen", planetMeaning: "Exoplaneta 55 Cancri e.",
            role: "Monitor de RAM", summary: "Acompanha a memória do Mac e avisa quando aperta.",
            orbit: .maquina, trigger: .continuous(everySeconds: 60), sources: [SourceRef(source: .system)],
            model: ModelRef(provider: .local, model: "llama3.2"), autonomy: .act,
            permissions: [.readSystemMetrics, .notify], outputs: [.metric, .alert],
            isEnabled: true, createdAt: created.addingTimeInterval(180), updatedAt: created
        )

        func decision(_ agent: AgentID, at offset: TimeInterval, _ verdict: Verdict, _ summary: String) -> Decision {
            Decision(
                agent: agent, input: UUID(), correlationID: UUID(), verdict: verdict, confidence: .high,
                summary: summary, steps: [ReasoningStep(kind: .ok, text: summary)], rulesApplied: [],
                usage: Usage(model: sonnet, inputTokens: 512, outputTokens: 64, latencyMs: 840),
                outputs: [], createdAt: day.addingTimeInterval(offset)
            )
        }
        let keplerDecision = decision(kepler.id, at: 14 * 3600 + 5 * 60, .needsApproval, "Mover 2 tarefas para “Loja”")

        return DemoSystem(
            agents: [proxima, hypatia, kepler, janssen],
            trajectories: [
                Trajectory(from: .source(.whatsapp), to: proxima.id, carries: [.message]),
                Trajectory(from: .agent(proxima.id), to: kepler.id, carries: [.task]),
                Trajectory(from: .source(.whatsapp), to: hypatia.id, carries: [.message]),
                Trajectory(from: .source(.system), to: janssen.id, carries: [.metric]),
            ],
            approvals: [
                ApprovalRequest(
                    agent: kepler.id, decision: keplerDecision.id, title: "Mover 2 tarefas para “Loja”",
                    proposed: [], createdAt: keplerDecision.createdAt
                ),
            ],
            decisions: [
                keplerDecision,
                decision(proxima.id, at: 14 * 3600 + 2 * 60, .task, "“Enviar orçamento revisado”"),
                decision(proxima.id, at: 13 * 3600 + 47 * 60, .ignored, "conversa casual"),
            ]
        )
    }()
}
