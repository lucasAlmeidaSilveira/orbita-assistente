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
        // Mensagens moram em `messages`, que tem retenção; o resto dos eventos é só de inserção.
        let input = OrbitEvent(emitter: .agent(AgentID("proxima")), payload: .task(TaskDraft(title: "Enviar orçamento")), createdAt: baseDate)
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

@Suite("Mensagens, projetos e correções")
struct MessageStoreTests {
    private func message(_ id: String, chat: String = "a@s.whatsapp.net", text: String = "oi", at date: Date = baseDate) -> OrbitEvent {
        OrbitEvent(
            emitter: .source(.whatsapp),
            payload: .message(IncomingMessage(
                id: id, chat: chat, chatName: "Ana", isGroup: false, sender: chat, senderName: "Ana", text: text, sentAt: date
            )),
            createdAt: date
        )
    }

    private func text(_ event: OrbitEvent?) -> String? {
        if case .message(let message)? = event?.payload { return message.text }
        return nil
    }

    @Test("Mensagem vai para messages, não para events, e é lida pelo EventStore")
    func separateTable() async throws {
        let db = try OrbitaDatabase.inMemory()
        let input = message("M1")
        let output = OrbitEvent(
            emitter: .agent(AgentID("proxima")), payload: .task(TaskDraft(title: "Responder")),
            correlationID: input.correlationID, createdAt: baseDate.addingTimeInterval(1)
        )
        try await db.events.append([input, output])

        #expect(try await db.messages.count() == 1)
        let inEvents = try await db.queue.read { try Int.fetchOne($0, sql: "SELECT COUNT(*) FROM events") }
        #expect(inEvents == 1)
        #expect(try await db.events.get(input.id) == input)
        #expect(try await db.events.chain(input.correlationID) == [input, output])
        #expect(try await db.messages.origin(of: input.correlationID)?.id == "M1")
    }

    @Test("A mesma mensagem do WhatsApp não é gravada duas vezes")
    func deduplicates() async throws {
        let db = try OrbitaDatabase.inMemory()
        #expect(try await db.messages.insert(message("M1")) != nil)
        #expect(try await db.messages.insert(message("M1")) == nil)
        // O mesmo id em outra conversa é outra mensagem.
        #expect(try await db.messages.insert(message("M1", chat: "b@s.whatsapp.net")) != nil)
        #expect(try await db.messages.count() == 2)
    }

    @Test("Texto enorme é cortado antes de gravar")
    func trimsText() async throws {
        let db = try OrbitaDatabase.inMemory()
        let stored = try await db.messages.insert(message("M1", text: String(repeating: "a", count: 9_000)))
        #expect(text(stored)?.count == MessageStore.maxText)
        #expect(text(try await db.events.get(try #require(stored).id))?.count == MessageStore.maxText)
    }

    @Test("Contexto traz as anteriores da mesma conversa, em ordem, sem a própria mensagem")
    func context() async throws {
        let db = try OrbitaDatabase.inMemory()
        for index in 1...8 {
            try await db.messages.insert(message("M\(index)", text: "texto \(index)", at: baseDate.addingTimeInterval(Double(index))))
        }
        try await db.messages.insert(message("X", chat: "b@s.whatsapp.net", at: baseDate.addingTimeInterval(7.5)))
        let context = try await db.messages.context(chat: "a@s.whatsapp.net", before: baseDate.addingTimeInterval(8), excluding: "M8")
        #expect(context.map(\.message.id) == ["M3", "M4", "M5", "M6", "M7"])
        #expect(context.allSatisfy { !$0.isMine })

        let today = try await db.messages.messages(in: ["a@s.whatsapp.net"], since: baseDate.addingTimeInterval(6))
        #expect(today.map(\.message.id) == ["M6", "M7", "M8"])
        #expect(try await db.messages.messages(in: [], since: baseDate).isEmpty)
    }

    /// Uma mensagem enviada numa hora e entregue ao Mac em outra (bridge fora do ar, celular sem rede).
    private func late(_ id: String, sentAt: Date, arrivedAt: Date) -> OrbitEvent {
        OrbitEvent(
            emitter: .source(.whatsapp),
            payload: .message(IncomingMessage(
                id: id, chat: "a@s.whatsapp.net", chatName: "Ana", isGroup: false, sender: "a@s.whatsapp.net", senderName: "Ana",
                text: "oi", sentAt: sentAt
            )),
            createdAt: arrivedAt
        )
    }

    @Test("A busca por chegada acha a mensagem entregue com atraso, que a busca por envio deixa de fora")
    func arrival() async throws {
        let db = try OrbitaDatabase.inMemory()
        // M1 foi enviada no instante 0 e só chegou aos 120 s; M2 foi enviada e chegou aos 60 s.
        try await db.messages.insert(late("M1", sentAt: baseDate, arrivedAt: baseDate.addingTimeInterval(120)))
        try await db.messages.insert(message("M2", at: baseDate.addingTimeInterval(60)))
        let chats: [ContactID] = ["a@s.whatsapp.net"]

        let after = baseDate.addingTimeInterval(90)
        #expect(try await db.messages.messages(in: chats, since: after).isEmpty)
        #expect(try await db.messages.messages(in: chats, arrivedSince: after).map(\.message.id) == ["M1"])
        // A ordem continua a de envio, que é a da conversa.
        #expect(try await db.messages.messages(in: chats, arrivedSince: baseDate).map(\.message.id) == ["M1", "M2"])
        #expect(try await db.messages.messages(in: chats, arrivedSince: baseDate.addingTimeInterval(121)).isEmpty)
        #expect(try await db.messages.messages(in: [], arrivedSince: baseDate).isEmpty)
        // A retenção segue pela hora de envio.
        #expect(try await db.messages.purge(olderThan: baseDate.addingTimeInterval(30)) == 1)
        #expect(try await db.messages.messages(in: chats, arrivedSince: baseDate).map(\.message.id) == ["M2"])
    }

    @Test("A migração v9 dá às mensagens já guardadas a hora de envio como hora de chegada")
    func backfillsArrival() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("orbita-v9-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = folder.appendingPathComponent("orbita.sqlite")
        do {
            let old = try OrbitaDatabase(url: url, upTo: "v8")
            // Gravada antes da v9: o evento diz que chegou aos 500 s, mas a coluna não existia.
            try await old.messages.insertRowBeforeArrival(late("M1", sentAt: baseDate.addingTimeInterval(10), arrivedAt: baseDate.addingTimeInterval(500)))
        }

        let current = try OrbitaDatabase(url: url)
        let chats: [ContactID] = ["a@s.whatsapp.net"]
        #expect(try await current.messages.messages(in: chats, arrivedSince: baseDate.addingTimeInterval(5)).map(\.message.id) == ["M1"])
        #expect(try await current.messages.messages(in: chats, arrivedSince: baseDate.addingTimeInterval(11)).isEmpty)
        // As novas entram com a hora em que chegaram.
        try await current.messages.insert(late("M2", sentAt: baseDate, arrivedAt: baseDate.addingTimeInterval(600)))
        #expect(try await current.messages.messages(in: chats, arrivedSince: baseDate.addingTimeInterval(11)).map(\.message.id) == ["M2"])
    }

    @Test("Retenção, teto e desconexão apagam mensagens; decisões e demais eventos ficam")
    func retention() async throws {
        let db = try OrbitaDatabase.inMemory()
        var inputs: [OrbitEvent] = []
        for index in 0..<10 {
            let input = message("M\(index)", at: baseDate.addingTimeInterval(Double(index) * 86_400))
            inputs.append(input)
            try await db.messages.insert(input)
        }
        let kept = Decision(
            agent: AgentID("proxima"), input: inputs[0].id, correlationID: inputs[0].correlationID,
            verdict: .ignored, confidence: .high, summary: "Conversa casual", steps: [], rulesApplied: [],
            usage: Usage(model: ModelRef(provider: .anthropic, model: "claude-sonnet-5-5"), inputTokens: 1, outputTokens: 1, latencyMs: 1),
            outputs: [], createdAt: baseDate
        )
        try await db.decisions.append(kept)

        #expect(try await db.messages.purge(olderThan: baseDate.addingTimeInterval(3 * 86_400)) == 3)
        #expect(try await db.messages.count() == 7)
        #expect(try await db.events.get(inputs[0].id) == nil)
        #expect(try await db.decisions.get(kept.id) == kept)

        #expect(try await db.messages.enforceCap(4) == 3)
        let rest = try await db.messages.messages(in: ["a@s.whatsapp.net"], since: baseDate)
        #expect(rest.map(\.message.id) == ["M6", "M7", "M8", "M9"])
        #expect(try await db.messages.enforceCap(4) == 0)

        #expect(try await db.messages.purgeAll() == 4)
        #expect(try await db.messages.count() == 0)
        #expect(try await db.decisions.get(kept.id) == kept)
    }

    @Test("Projetos gravam, listam por nome e, apagados, devolvem as tarefas à Caixa geral")
    func projects() async throws {
        let db = try OrbitaDatabase.inMemory()
        var loja = Project(name: "Loja", people: ["a@s.whatsapp.net"], signals: ["orçamento"])
        let app = Project(name: "app do cliente")
        try await db.projects.upsert(loja)
        try await db.projects.upsert(app)
        #expect(try await db.projects.all().map(\.name) == ["app do cliente", "Loja"])

        loja.signals.append("frete")
        try await db.projects.upsert(loja)
        #expect(try await db.projects.all().last == loja)

        let task = TaskItem(title: "Enviar orçamento", project: loja.id, createdAt: baseDate)
        let other = TaskItem(title: "Outra", project: app.id, createdAt: baseDate)
        try await db.tasks.upsert(task)
        try await db.tasks.upsert(other)
        let moved = try await db.projects.delete(loja.id)
        #expect(moved.map(\.id) == [task.id])
        #expect(try await db.tasks.get(task.id)?.project == nil)
        #expect(try await db.tasks.get(other.id)?.project == app.id)
        #expect(try await db.projects.all() == [app])
    }

    @Test("Tarefas: títulos abertos, busca por correlação e exclusão")
    func taskHelpers() async throws {
        let db = try OrbitaDatabase.inMemory()
        let correlation = UUID()
        let open = TaskItem(title: "Enviar orçamento", correlationID: correlation, createdAt: baseDate)
        let done = TaskItem(title: "Feita", status: .done, createdAt: baseDate.addingTimeInterval(1))
        let newer = TaskItem(title: "Marcar reunião", createdAt: baseDate.addingTimeInterval(2))
        for task in [open, done, newer] { try await db.tasks.upsert(task) }

        #expect(try await db.tasks.open().map(\.title) == ["Marcar reunião", "Enviar orçamento"])
        #expect(try await db.tasks.open(limit: 1).map(\.title) == ["Marcar reunião"])
        #expect(try await db.tasks.tasks(for: correlation).map(\.id) == [open.id])
        #expect(try await db.tasks.delete(open.id))
        #expect(try await db.tasks.delete(open.id) == false)
        #expect(try await db.tasks.get(open.id) == nil)
    }

    @Test("Correções: a mais recente por decisão, as recentes do agente e o filtro só corrigidas")
    func corrections() async throws {
        let db = try OrbitaDatabase.inMemory()
        let wrong = decision(verdict: .ignored, summary: "Conversa casual")
        let right = decision(summary: "Tarefa criada", at: baseDate.addingTimeInterval(1))
        let other = decision(agent: "draugr", verdict: .alert, summary: "Alerta", at: baseDate.addingTimeInterval(2))
        for item in [wrong, right, other] { try await db.decisions.append(item) }

        let first = Correction(decision: wrong.id, expected: .needsApproval, reason: "primeira", createdAt: baseDate.addingTimeInterval(10))
        let second = Correction(decision: wrong.id, expected: .task, taskOverride: TaskDraft(title: "Enviar orçamento"), reason: "era pedido", createdAt: baseDate.addingTimeInterval(20))
        let confirmed = Correction(decision: right.id, expected: .task, createdAt: baseDate.addingTimeInterval(30))
        let foreign = Correction(decision: other.id, expected: .ignored, createdAt: baseDate.addingTimeInterval(40))
        for item in [first, second, confirmed, foreign] { try await db.corrections.insert(item) }

        let latest = try await db.corrections.latest(for: [wrong.id, right.id, UUID()])
        #expect(latest == [wrong.id: second, right.id: confirmed])

        let recent = try await db.corrections.recent(for: AgentID("proxima"), limit: 2)
        #expect(recent.map(\.correction.id) == [confirmed.id, second.id])
        #expect(recent.map(\.decision.id) == [right.id, wrong.id])
        #expect(try await db.corrections.count(from: baseDate, to: baseDate.addingTimeInterval(35)) == 3)

        // "Estava certo" não entra em "só corrigidas".
        #expect(try await db.decisions.query(DecisionQuery(onlyCorrected: true)).map(\.id) == [other.id, wrong.id])
        #expect(try await db.decisions.query(DecisionQuery(maxConfidence: .medium)).isEmpty)
    }

    @Test("A busca do log acha pelo texto, remetente e conversa da mensagem de origem")
    func searchByMessage() async throws {
        let db = try OrbitaDatabase.inMemory()
        let input = message("M1", text: "Consegue me mandar o orçamento até amanhã?")
        try await db.messages.insert(input)
        let made = Decision(
            agent: AgentID("proxima"), input: input.id, correlationID: input.correlationID,
            verdict: .task, confidence: .high, summary: "Tarefa criada", steps: [], rulesApplied: [],
            usage: Usage(model: ModelRef(provider: .anthropic, model: "claude-sonnet-5-5"), inputTokens: 1, outputTokens: 1, latencyMs: 1),
            outputs: [], createdAt: baseDate
        )
        try await db.decisions.append(made)
        try await db.decisions.append(decision(verdict: .ignored, summary: "Outra coisa"))

        #expect(try await db.decisions.query(DecisionQuery(search: "orçamento")).map(\.id) == [made.id])
        #expect(try await db.decisions.query(DecisionQuery(search: "ana")).map(\.id) == [made.id])
        #expect(try await db.decisions.query(DecisionQuery(search: "inexistente")).isEmpty)
        let counts = try await db.decisions.counts(from: baseDate, to: baseDate.addingTimeInterval(60))
        #expect(counts.total == 2)
        #expect(counts.actions == 1)
    }

    @Test("Fila da entrega agrupada: ordem de chegada, descarte por trajetória, retenção e desconexão")
    func deliveries() async throws {
        let db = try OrbitaDatabase.inMemory()
        let first = UUID(), second = UUID()
        let tick = OrbitEvent(emitter: .source(.system), payload: .tick(ScheduledTick(firedAt: baseDate, label: "t")), createdAt: baseDate)
        try await db.deliveries.hold(event("um"), trajectory: first, at: baseDate)
        try await db.deliveries.hold(event("dois"), trajectory: first, at: baseDate.addingTimeInterval(60))
        try await db.deliveries.hold(tick, trajectory: second, at: baseDate.addingTimeInterval(30))

        let pending = try await db.deliveries.pending()
        #expect(pending.map(\.trajectory) == [first, second])
        #expect(pending.map(\.count) == [2, 1])
        #expect(pending.first?.oldest == baseDate)

        let taken = try await db.deliveries.take(first)
        #expect(taken.compactMap { if case .message(let m) = $0.payload { m.text } else { nil } } == ["um", "dois"])
        #expect(try await db.deliveries.take(first).isEmpty)

        // Desconectar leva as mensagens; o resto fica.
        try await db.deliveries.hold(event("três"), trajectory: second, at: baseDate)
        try await db.deliveries.discardMessages()
        #expect(try await db.deliveries.pending().map(\.count) == [1])

        // Retenção: o que espera desde antes do corte sai.
        try await db.deliveries.discard(heldBefore: baseDate.addingTimeInterval(31))
        #expect(try await db.deliveries.pending().isEmpty)

        // Trajetória removida: a fila dela vai junto.
        try await db.deliveries.hold(event("quatro"), trajectory: first, at: baseDate)
        try await db.deliveries.hold(event("cinco"), trajectory: second, at: baseDate)
        try await db.deliveries.discard(keeping: [second])
        #expect(try await db.deliveries.pending().map(\.trajectory) == [second])
        try await db.deliveries.discard(keeping: [])
        #expect(try await db.deliveries.pending().isEmpty)
    }

    @Test("Eventos de hoje por agente e tipo; chegadas por emissor contam só o que veio por ele")
    func flowCounts() async throws {
        let db = try OrbitaDatabase.inMemory()
        let input = message("M1", text: "Atrasou")
        try await db.messages.insert(input)
        let task = OrbitEvent(
            emitter: .agent(AgentID("draugr")),
            payload: .task(TaskDraft(title: "Ver", projectHint: nil, due: nil, needsCode: false, sourceMessageIDs: [])),
            correlationID: input.correlationID, createdAt: baseDate
        )
        let old = OrbitEvent(
            emitter: .agent(AgentID("draugr")),
            payload: .task(TaskDraft(title: "Antiga", projectHint: nil, due: nil, needsCode: false, sourceMessageIDs: [])),
            createdAt: baseDate.addingTimeInterval(-86_400)
        )
        func made(_ agent: String, input: OrbitEvent.ID, summary: String, at date: Date = baseDate) -> Decision {
            Decision(
                agent: AgentID(agent), input: input, correlationID: input, verdict: .task, confidence: .high, summary: summary,
                steps: [], rulesApplied: [],
                usage: Usage(model: ModelRef(provider: .anthropic, model: "claude-haiku-5-5"), inputTokens: 1, outputTokens: 1, latencyMs: 1),
                outputs: [], createdAt: date
            )
        }
        // Uma terceira saída ficou num pedido: gravada com a decisão, nunca publicada.
        let held = OrbitEvent(
            emitter: .agent(AgentID("draugr")),
            payload: .task(TaskDraft(title: "No pedido", projectHint: nil, due: nil, needsCode: false, sourceMessageIDs: [])),
            correlationID: input.correlationID, createdAt: baseDate
        )
        try await db.decisions.record(made("draugr", input: input.id, summary: "Do WhatsApp"), outputs: [task, old, held])
        try await db.events.append([task])
        for event in [task, old] { try await db.events.markPublished(event.id, at: event.createdAt) }
        try await db.events.markPublished(task.id, at: baseDate)   // publicar de novo não muda nada
        try await db.decisions.append(made("kepler", input: task.id, summary: "Da tarefa", at: baseDate.addingTimeInterval(10)))

        #expect(try await db.events.produced(since: baseDate.addingTimeInterval(-1)) == [AgentID("draugr"): [.task: 1]])
        #expect(try await db.events.published(.task, since: baseDate.addingTimeInterval(-1), limit: 20).map(\.id) == [task.id])
        #expect(try await db.events.published(.task, since: baseDate.addingTimeInterval(-1), limit: 20, excluding: .agent(AgentID("draugr"))).isEmpty)

        // O limite vale depois do filtro: a tarefa de código mais antiga aparece mesmo com outras mais novas.
        func draft(_ title: String, code: Bool, at date: Date) -> OrbitEvent {
            OrbitEvent(
                emitter: .agent(AgentID("kepler")),
                payload: .task(TaskDraft(title: title, projectHint: nil, due: nil, needsCode: code, sourceMessageIDs: [])),
                createdAt: date
            )
        }
        let code = draft("Código", code: true, at: baseDate.addingTimeInterval(1))
        let newer = (2...4).map { draft("Sem código \($0)", code: false, at: baseDate.addingTimeInterval(Double($0))) }
        try await db.events.append([code] + newer)
        for event in [code] + newer { try await db.events.markPublished(event.id, at: event.createdAt) }
        #expect(try await db.events.published(.task, since: baseDate, limit: 1, onlyCode: true).map(\.id) == [code.id])
        let fromWhatsApp = try await db.decisions.arrivals(at: AgentID("draugr"), from: .source(.whatsapp), kinds: [.message], since: baseDate)
        #expect(fromWhatsApp.map(\.summary) == ["Do WhatsApp"])
        #expect(try await db.decisions.arrivalCount(at: AgentID("kepler"), from: .agent(AgentID("draugr")), kinds: [.task], since: baseDate) == 1)
        // Outro emissor ou outro tipo não conta.
        #expect(try await db.decisions.arrivalCount(at: AgentID("kepler"), from: .agent(AgentID("proxima")), kinds: [.task], since: baseDate) == 0)
        #expect(try await db.decisions.arrivalCount(at: AgentID("kepler"), from: .agent(AgentID("draugr")), kinds: [.alert], since: baseDate) == 0)
        #expect(try await db.decisions.arrivalCount(at: AgentID("kepler"), from: .agent(AgentID("draugr")), kinds: [.task], since: baseDate.addingTimeInterval(11)) == 0)
    }
}

@Suite("Migrações")
struct MigrationTests {
    @Test("A v6 marca como publicado o que se sabe que saiu: tarefa que existe e pedido aprovado")
    func publishedBackfill() async throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("orbita-v6-\(UUID().uuidString).sqlite")
        defer { try? FileManager.default.removeItem(at: url) }
        func task(_ title: String) -> OrbitEvent {
            OrbitEvent(
                emitter: .agent(AgentID("proxima")),
                payload: .task(TaskDraft(title: title, projectHint: nil, due: nil, needsCode: false, sourceMessageIDs: [])),
                createdAt: baseDate
            )
        }
        let became = task("Virou tarefa"), approved = task("Pedido aprovado"), rejected = task("Pedido recusado"), observed = task("Em Observar")
        do {
            let old = try OrbitaDatabase(url: url, upTo: "v5")
            try await old.events.append([became, approved, rejected, observed])
            try await old.tasks.upsertRow(TaskItem(id: became.id, title: "Virou tarefa", createdAt: baseDate))
            for (event, status) in [(approved, ApprovalRequest.Status.approved), (rejected, .rejected)] {
                try await old.approvals.insert(ApprovalRequest(
                    agent: AgentID("kepler"), decision: UUID(), title: "Pedido", proposed: [event], status: status, createdAt: baseDate
                ))
            }
        }

        let current = try OrbitaDatabase(url: url)
        let published = try await current.events.published(.task, since: baseDate.addingTimeInterval(-1), limit: 20)
        #expect(Set(published.map(\.id)) == [became.id, approved.id])
    }

    @Test("A migração v8 leva ao histórico, sem data, o prompt que cada tarefa já tinha")
    func backfillsPromptVersions() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("orbita-v8-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = folder.appendingPathComponent("orbita.sqlite")

        let gap = Gap(question: "Onde está a arte?", options: ["public/", "Drive"], placeholder: "⟨local da arte: aguardando você⟩")
        let prompt = CodePrompt(version: 3, markdown: "# Contexto\nTrocar o banner.", gaps: [gap], context: [.stack("Next.js")], startInPlanMode: false)
        let withPrompt = TaskItem(title: "Trocar banner", needsCode: true, prompt: prompt, status: .promptReady, createdAt: baseDate)
        let plain = TaskItem(title: "Ligar para a Ana", createdAt: baseDate)
        do {
            let old = try OrbitaDatabase(url: url, upTo: "v7")
            try await old.tasks.upsertRow(withPrompt)
            try await old.tasks.upsertRow(plain)
        }

        let current = try OrbitaDatabase(url: url)
        #expect(try await current.tasks.promptVersions(of: withPrompt.id) == [PromptVersion(version: 3, savedAt: nil)])
        #expect(try await current.tasks.prompt(of: withPrompt.id, version: 3) == prompt)
        #expect(try await current.tasks.promptVersions(of: plain.id).isEmpty)
    }

    @Test("O histórico do prompt guarda uma linha por versão, as 10 últimas, e sai com a tarefa")
    func promptHistory() async throws {
        let database = try OrbitaDatabase.inMemory()
        var task = TaskItem(
            title: "Trocar banner", needsCode: true, prompt: CodePrompt(version: 1, markdown: "primeiro"),
            status: .promptReady, createdAt: baseDate
        )
        try await database.tasks.upsert(task, at: baseDate)
        // A mesma versão de novo, com outro modo plano e outro andamento: nada muda no histórico.
        task.prompt?.startInPlanMode = false
        task.status = .inProgress
        try await database.tasks.upsert(task, at: baseDate.addingTimeInterval(60))
        #expect(try await database.tasks.promptVersions(of: task.id) == [PromptVersion(version: 1, savedAt: baseDate)])
        #expect(try await database.tasks.prompt(of: task.id, version: 1)?.startInPlanMode == true)

        for version in 2...12 {
            task.prompt = CodePrompt(version: version, markdown: "texto \(version)")
            try await database.tasks.upsert(task, at: baseDate.addingTimeInterval(Double(version) * 60))
        }
        let kept = try await database.tasks.promptVersions(of: task.id)
        #expect(kept.map(\.version) == Array((3...12).reversed()))
        #expect(kept.first?.savedAt == baseDate.addingTimeInterval(720))
        #expect(try await database.tasks.prompt(of: task.id, version: 2) == nil)
        #expect(try await database.tasks.prompt(of: task.id, version: 7)?.markdown == "texto 7")

        // O número de versão repetido com outro texto (a tarefa voltou depois de apagada) vale o texto novo.
        task.prompt = CodePrompt(version: 12, markdown: "outro texto")
        try await database.tasks.upsert(task)
        #expect(try await database.tasks.prompt(of: task.id, version: 12)?.markdown == "outro texto")
        #expect(try await database.tasks.promptVersions(of: task.id).first == PromptVersion(version: 12, savedAt: nil))

        let other = TaskItem(title: "Outra", needsCode: true, prompt: CodePrompt(version: 1, markdown: "x"), createdAt: baseDate)
        try await database.tasks.upsert(other, at: baseDate)
        #expect(try await database.tasks.delete(task.id))
        #expect(try await database.tasks.promptVersions(of: task.id).isEmpty)
        #expect(try await database.tasks.promptVersions(of: other.id).count == 1)
    }
}
