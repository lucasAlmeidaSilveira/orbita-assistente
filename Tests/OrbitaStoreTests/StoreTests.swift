import Foundation
import Testing
import OrbitaCore
@testable import OrbitaStore

private let baseDate = Date(timeIntervalSince1970: 1_796_212_800)

private func manifest(_ id: String, enabled: Bool = true, createdAt: Date = baseDate) -> AgentManifest {
    AgentManifest(
        id: AgentID(id), planet: id.capitalized, planetMeaning: "sentido", role: "Função",
        summary: "Resumo", orbit: .comunicacao, trigger: .manual,
        model: ModelRef(provider: .anthropic, model: "claude-sonnet-5-5"),
        isEnabled: enabled, createdAt: createdAt, updatedAt: createdAt
    )
}

private func event(_ text: String = "oi", correlationID: UUID = UUID(), at date: Date = baseDate) -> OrbitEvent {
    OrbitEvent(
        emitter: .source(.whatsapp),
        payload: .message(IncomingMessage(
            id: UUID().uuidString, chat: "a@s.whatsapp.net", chatName: "Ana", isGroup: false,
            sender: "a@s.whatsapp.net", senderName: "Ana", text: text, sentAt: date
        )),
        correlationID: correlationID, createdAt: date
    )
}

private func decision(
    agent: String = "proxima", verdict: Verdict = .task, confidence: Confidence = .high,
    summary: String = "Tarefa criada", at date: Date = baseDate
) -> Decision {
    Decision(
        agent: AgentID(agent), input: UUID(), correlationID: UUID(), verdict: verdict,
        confidence: confidence, summary: summary,
        steps: [ReasoningStep(kind: .ok, text: "passo")], rulesApplied: [UUID()],
        usage: Usage(model: ModelRef(provider: .anthropic, model: "claude-sonnet-5-5"), inputTokens: 120, outputTokens: 40, latencyMs: 800),
        outputs: [UUID()], createdAt: date
    )
}

@Suite("Manifestos, trajetórias e tarefas")
struct SystemStoreTests {
    @Test("Manifesto grava, atualiza, lista em ordem de criação e apaga")
    func manifests() async throws {
        let db = try OrbitaDatabase.inMemory()
        #expect(try await db.manifests.isEmpty())

        try await db.manifests.insert([
            manifest("kepler", createdAt: baseDate.addingTimeInterval(10)),
            manifest("proxima"),
        ])
        #expect(try await db.manifests.all().map(\.id.rawValue) == ["proxima", "kepler"])

        var changed = try #require(try await db.manifests.get(AgentID("proxima")))
        changed.isEnabled = false
        changed.version += 1
        try await db.manifests.upsert(changed)
        #expect(try await db.manifests.get(AgentID("proxima")) == changed)
        #expect(try await db.manifests.all().count == 2)

        #expect(try await db.manifests.delete(AgentID("proxima")))
        #expect(try await db.manifests.delete(AgentID("proxima")) == false)
        #expect(try await db.manifests.get(AgentID("proxima")) == nil)
    }

    @Test("Carga inicial não sobrescreve manifesto existente")
    func seedDoesNotOverwrite() async throws {
        let db = try OrbitaDatabase.inMemory()
        try await db.manifests.upsert(manifest("proxima", enabled: false))
        try await db.manifests.insert([manifest("proxima", enabled: true)])
        #expect(try await db.manifests.get(AgentID("proxima"))?.isEnabled == false)
    }

    @Test("Trajetórias são substituídas em conjunto e mantêm a ordem")
    func trajectories() async throws {
        let db = try OrbitaDatabase.inMemory()
        let first = Trajectory(from: .source(.whatsapp), to: AgentID("proxima"), carries: [.message])
        let second = Trajectory(from: .agent(AgentID("proxima")), to: AgentID("kepler"), carries: [.task], delivery: .batched(everySeconds: 60))
        try await db.trajectories.replaceAll([first, second])
        #expect(try await db.trajectories.all() == [first, second])
        try await db.trajectories.replaceAll([second])
        #expect(try await db.trajectories.all() == [second])
    }

    @Test("Tarefas filtram por estado, código e projeto")
    func tasks() async throws {
        let db = try OrbitaDatabase.inMemory()
        let project = UUID()
        let open = TaskItem(title: "Enviar orçamento", createdAt: baseDate)
        let code = TaskItem(title: "Ajustar frete", project: project, needsCode: true, status: .promptReady, createdAt: baseDate.addingTimeInterval(5))
        try await db.tasks.upsert(open)
        try await db.tasks.upsert(code)

        #expect(try await db.tasks.query(TaskQuery()).map(\.id) == [code.id, open.id])
        #expect(try await db.tasks.query(TaskQuery(status: [.open])).map(\.id) == [open.id])
        #expect(try await db.tasks.query(TaskQuery(needsCode: true)).map(\.id) == [code.id])
        #expect(try await db.tasks.query(TaskQuery(project: project)).map(\.id) == [code.id])
        #expect(try await db.tasks.query(TaskQuery(status: [])).isEmpty)

        var done = open
        done.status = .done
        try await db.tasks.upsert(done)
        #expect(try await db.tasks.get(open.id)?.status == .done)
        #expect(try await db.tasks.query(TaskQuery(status: [.open])).isEmpty)
    }

    @Test("Decisão, saídas e pedido entram juntos ou não entra nada")
    func atomicRecord() async throws {
        let db = try OrbitaDatabase.inMemory()
        let output = event("saída")
        let stored = decision()
        let approval = ApprovalRequest(
            agent: AgentID("proxima"), decision: stored.id, title: "Criar tarefa", proposed: [output], createdAt: baseDate
        )
        try await db.decisions.record(stored, outputs: [output], approval: approval)
        #expect(try await db.decisions.get(stored.id) == stored)
        #expect(try await db.events.get(output.id) == output)
        #expect(try await db.approvals.pending() == [approval])

        // O pedido repetido faz a gravação falhar: a segunda decisão e a saída dela não ficam.
        let other = decision(summary: "Outra")
        let otherOutput = event("outra saída")
        await #expect(throws: (any Error).self) {
            try await db.decisions.record(other, outputs: [otherOutput], approval: approval)
        }
        #expect(try await db.decisions.get(other.id) == nil)
        #expect(try await db.events.get(otherOutput.id) == nil)
    }

    @Test("Pedidos pendentes de um agente expiram juntos")
    func expireApprovals() async throws {
        let db = try OrbitaDatabase.inMemory()
        let mine = ApprovalRequest(agent: AgentID("kepler"), decision: UUID(), title: "A", proposed: [event()], createdAt: baseDate)
        let other = ApprovalRequest(agent: AgentID("proxima"), decision: UUID(), title: "B", proposed: [event()], createdAt: baseDate)
        try await db.approvals.insert(mine)
        try await db.approvals.insert(other)

        #expect(try await db.approvals.expirePending(of: AgentID("kepler")).map(\.id) == [mine.id])
        #expect(try await db.approvals.get(mine.id)?.status == .expired)
        #expect(try await db.approvals.pending() == [other])
        #expect(try await db.approvals.expirePending(of: AgentID("kepler")).isEmpty)
    }

    @Test("Aprovação pendente é resolvida uma única vez")
    func approvals() async throws {
        let db = try OrbitaDatabase.inMemory()
        let approval = ApprovalRequest(
            agent: AgentID("kepler"), decision: UUID(), title: "Mover 2 tarefas para “Loja”",
            proposed: [event()], createdAt: baseDate
        )
        try await db.approvals.insert(approval)
        #expect(try await db.approvals.pending() == [approval])

        let resolved = try #require(try await db.approvals.resolve(approval.id, as: .approved))
        #expect(resolved.status == .approved)
        #expect(resolved.proposed == approval.proposed)
        #expect(try await db.approvals.pending().isEmpty)
        #expect(try await db.approvals.resolve(approval.id, as: .rejected) == nil)
        #expect(try await db.approvals.get(approval.id)?.status == .approved)
    }
}

@Suite("Log de eventos e decisões")
struct LogStoreTests {
    @Test("Eventos gravam uma vez e voltam pela correlação")
    func events() async throws {
        let db = try OrbitaDatabase.inMemory()
        let correlation = UUID()
        let first = event("primeira", correlationID: correlation)
        let second = event("segunda", correlationID: correlation, at: baseDate.addingTimeInterval(1))
        try await db.events.append([first, second, event("outra conversa")])
        try await db.events.append([first]) // repetir não duplica nem falha

        #expect(try await db.events.get(first.id) == first)
        #expect(try await db.events.chain(correlation) == [first, second])
    }

    @Test("Decisões filtram por agente, veredito, confiança, busca e data")
    func decisionQueries() async throws {
        let db = try OrbitaDatabase.inMemory()
        let task = decision(summary: "Tarefa criada: enviar orçamento")
        let ignored = decision(verdict: .ignored, confidence: .low, summary: "Conversa casual 100%", at: baseDate.addingTimeInterval(10))
        let alert = decision(agent: "draugr", verdict: .alert, confidence: .medium, summary: "Cliente cobrando", at: baseDate.addingTimeInterval(20))
        for item in [task, ignored, alert] { try await db.decisions.append(item) }

        #expect(try await db.decisions.query(DecisionQuery()).map(\.id) == [alert.id, ignored.id, task.id])
        #expect(try await db.decisions.query(DecisionQuery(agents: [AgentID("proxima")])).map(\.id) == [ignored.id, task.id])
        #expect(try await db.decisions.query(DecisionQuery(verdicts: [.alert, .task])).map(\.id) == [alert.id, task.id])
        #expect(try await db.decisions.query(DecisionQuery(minConfidence: .medium)).map(\.id) == [alert.id, task.id])
        #expect(try await db.decisions.query(DecisionQuery(search: "orçamento")).map(\.id) == [task.id])
        #expect(try await db.decisions.query(DecisionQuery(search: "100%")).map(\.id) == [ignored.id])
        #expect(try await db.decisions.query(DecisionQuery(search: "%")).map(\.id) == [ignored.id])
        #expect(try await db.decisions.query(DecisionQuery(before: baseDate.addingTimeInterval(10))).map(\.id) == [task.id])
        #expect(try await db.decisions.query(DecisionQuery(limit: 1)).map(\.id) == [alert.id])
        #expect(try await db.decisions.query(DecisionQuery(agents: [])).isEmpty)
        #expect(try await db.decisions.get(task.id) == task)
    }

    @Test("Falha vira decisão failed com o erro")
    func failure() async throws {
        let db = try OrbitaDatabase.inMemory()
        let input = event()
        let model = ModelRef(provider: .anthropic, model: "claude-sonnet-5-5")
        let failed = try await db.decisions.recordFailure("Sem chave de API", event: input, agent: AgentID("proxima"), model: model)
        let stored = try #require(try await db.decisions.get(failed.id))
        #expect(stored.verdict == .failed)
        #expect(stored.error == "Sem chave de API")
        #expect(stored.input == input.id)
        #expect(stored.correlationID == input.correlationID)
    }

    @Test("Eventos e decisões não aceitam alteração")
    func insertOnly() async throws {
        let db = try OrbitaDatabase.inMemory()
        let stored = decision()
        let input = event()
        try await db.decisions.append(stored)
        try await db.events.append([input])

        await #expect(throws: (any Error).self) {
            try await db.queue.write { try $0.execute(sql: "UPDATE decisions SET summary = 'adulterada'") }
        }
        await #expect(throws: (any Error).self) {
            try await db.queue.write { try $0.execute(sql: "DELETE FROM events") }
        }
        #expect(try await db.events.get(input.id) == input)
        await #expect(throws: (any Error).self) {
            try await db.queue.write { try $0.execute(sql: "DELETE FROM decisions") }
        }
        await #expect(throws: (any Error).self) {
            try await db.queue.write { try $0.execute(sql: "UPDATE events SET kind = 'task'") }
        }
        await #expect(throws: (any Error).self) { try await db.decisions.append(stored) }
        #expect(try await db.decisions.get(stored.id) == stored)
        #expect(try await db.events.get(input.id) == input)
    }

    @Test("Banco em disco persiste entre aberturas e fica restrito ao usuário")
    func onDisk() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("orbita-store-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = folder.appendingPathComponent("orbita.sqlite")

        let stored = decision()
        do {
            let db = try OrbitaDatabase(url: url)
            try await db.manifests.upsert(manifest("proxima"))
            try await db.decisions.append(stored)
        }
        let reopened = try OrbitaDatabase(url: url)
        #expect(try await reopened.manifests.all().map(\.id.rawValue) == ["proxima"])
        #expect(try await reopened.decisions.get(stored.id) == stored)

        let permissions = try FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions] as? Int
        #expect(permissions == 0o600)
    }
}
