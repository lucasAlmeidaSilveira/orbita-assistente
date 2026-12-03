import Foundation
import OrbitaCore
import OrbitaProviders

/// Testar no histórico e lançar (fase 4, decisões 13 a 15).
extension RuntimeService {
    static let testDays = 1...7
    static let untested = "Teste no histórico antes de lançar."

    /// O que o rascunho decidiria nas mensagens dos últimos `days` dias. Não grava nada.
    /// Guarda o comportamento testado, que é o que `launch` exige.
    func testOnHistory(_ incoming: AgentManifest, days: Int) async throws -> [PreviewItem] {
        guard Self.testDays.contains(days) else {
            throw RuntimeFailure("Teste de \(Self.testDays.lowerBound) a \(Self.testDays.upperBound) dias.")
        }
        let manifest = AgentManifestDraft(incoming).manifest(now: now(), previous: incoming)
        // Mensagem e tarefa têm histórico a reproduzir; os outros gatilhos contam o teste como feito, sem itens.
        var items: [PreviewItem] = []
        let since = now().addingTimeInterval(-Double(days) * 86_400)
        if manifest.trigger == .event(.message) {
            items = try await previewItems(manifest, since: since, purpose: .test)
        } else if manifest.trigger == .event(.task) {
            items = try await taskPreviewItems(manifest, since: since, purpose: .test)
        }
        // Teste em que tudo falhou (rede, chave) não vale como teste.
        if items.isEmpty || items.contains(where: { $0.verdict != .failed }) {
            testedBehaviours.insert(AgentManifestDraft(manifest))
        }
        return items
    }

    func launch(_ incoming: AgentManifest, trajectories proposed: [Trajectory]) async throws -> RuntimeResponse {
        var manifest = AgentManifestDraft(incoming).manifest(now: now(), previous: incoming)
        guard providers[manifest.model.provider] != nil else {
            return .failure(message: ProviderError.unavailable(manifest.model.provider).localizedDescription)
        }
        let issues = validator.validate(manifest, existing: agents, mode: .create)
        guard issues.isEmpty else { return .invalid(issues) }
        let behaviour = AgentManifestDraft(manifest)
        guard testedBehaviours.contains(behaviour) else { return .failure(message: Self.untested) }
        for trajectory in proposed where !isValid(trajectory, newAgent: manifest) {
            // A explicação do Fluxo quando os tipos não casam; senão, o formato da conexão.
            let rules = TrajectoryRules(agents: agents + [manifest])
            let shape = "A conexão de “\(rules.name(of: trajectory.from))” para “\(rules.name(of: trajectory.to))” não vale: no Lançar, cada conexão liga o agente novo a um que já existe e leva um tipo só."
            return .failure(message: rules.refusal(for: trajectory) ?? shape)
        }

        // Fonte → agente: o WhatsApp leva mensagens. As conexões aceitas vêm do Lançar.
        let fromSources = manifest.sources.filter { $0.source == .whatsapp }.map { _ in
            Trajectory(from: .source(.whatsapp), to: manifest.id, carries: [.message])
        }
        let added = fromSources + proposed.map { Trajectory(from: $0.from, to: $0.to, carries: $0.carries) }
        // As mesmas regras do Fluxo: ligação repetida e ciclo também valem para o agente novo.
        if let reason = TrajectoryRules(agents: agents + [manifest]).refusal(for: trajectories + added, current: trajectories) {
            return .failure(message: reason)
        }
        manifest.isEnabled = true
        try await save(manifest)
        try await setTrajectories(trajectories + added)
        testedBehaviours.remove(behaviour)
        await broadcastSnapshot()
        return .ok
    }

    /// Conexão do agente novo com um que existe: o destino precisa ter gatilho para o que a origem produz.
    func isValid(_ trajectory: Trajectory, newAgent: AgentManifest) -> Bool {
        guard trajectory.carries.count == 1, let kind = trajectory.carries.first else { return false }
        if trajectory.from == .agent(newAgent.id) {
            return isValid(LumeTurn.Connection(agent: trajectory.to, direction: .out, carries: kind), draft: newAgent)
        }
        guard trajectory.to == newAgent.id, case .agent(let other) = trajectory.from else { return false }
        return isValid(LumeTurn.Connection(agent: other, direction: .in, carries: kind), draft: newAgent)
    }
}

/// Falha de pedido com texto para o usuário.
struct RuntimeFailure: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}
