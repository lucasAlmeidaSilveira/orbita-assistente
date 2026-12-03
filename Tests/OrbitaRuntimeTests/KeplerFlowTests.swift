import Foundation
import Testing
import OrbitaCore
import OrbitaProviders
import OrbitaStore
@testable import OrbitaRuntime

private let anaJID = "5511900000001@s.whatsapp.net"

/// Resposta do Kepler: uma saída `task` (ou nenhuma, para `ignored`).
private func keplerReply(
    verdict: String = "reclassified", confidence: String = "high", summary: String = "Tarefa organizada",
    title: String = "Enviar orçamento revisado", project: String?, replaces: [UUID] = [], noOutput: Bool = false
) -> String {
    let hint = project.map { "\"\($0)\"" } ?? "null"
    let ids = replaces.map { "\"\($0.uuidString)\"" }.joined(separator: ", ")
    let outputs = noOutput ? "" : """
        { "kind": "task", "task": { "title": "\(title)", "projectHint": \(hint), "due": null, "needsCode": false, "urgency": null, "sourceMessageIDs": ["MSG1"], "replaces": [\(ids)] } }
        """
    return """
        { "verdict": "\(verdict)", "confidence": "\(confidence)", "summary": "\(summary)",
          "steps": [{ "kind": "ok", "text": "Comparei pessoas e sinais" }], "rulesApplied": [], "outputs": [\(outputs)] }
        """
}

private func kepler(autonomy: Autonomy = .act, permissions: Set<Permission> = [.readMessages, .createTasks]) -> AgentManifest {
    var manifest = makeManifest("kepler", trigger: .event(.task), autonomy: autonomy, permissions: permissions)
    manifest.sources = []
    manifest.filters = []
    manifest.orbit = .projetos
    return manifest
}

extension FlowHarness {
    /// Proxima (em `act`, recebendo do WhatsApp) → Kepler.
    func startProximaKepler(_ keplerManifest: AgentManifest = kepler()) async throws {
        let proxima = makeManifest("proxima", autonomy: .act)
        try await service.start(seed: SeedData(
            manifests: [proxima, keplerManifest],
            trajectories: [
                Trajectory(from: .source(.whatsapp), to: proxima.id, carries: [.message]),
                Trajectory(from: .agent(proxima.id), to: keplerManifest.id, carries: [.task]),
            ]
        ))
    }

    func decisions(of agent: String) async throws -> [Decision] {
        try await database.decisions.query(DecisionQuery(agents: [AgentID(agent)]))
    }

    func waitForDecision(of agent: String, count: Int = 1) async throws {
        try await eventually { try await decisions(of: agent).count >= count }
    }

    func allTasks() async throws -> [TaskItem] {
        try await database.tasks.query(TaskQuery())
    }

    func addProject(_ project: Project) async {
        #expect(isOK(await service.handle(.upsertProject(project))))
    }
}

@Suite("Kepler organiza as tarefas")
struct KeplerFlowTests {
    @Test("O projeto do Kepler vale sobre o sugerido, e ele vê pessoas, sinais e quem pediu")
    func keplerChoosesProject() async throws {
        let harness = try FlowHarness([.json(Outputs.task()), .json(keplerReply(project: "Site novo"))])
        let site = Project(name: "Site novo", people: [anaJID], signals: ["banner"])
        await harness.addProject(Project(name: "Loja"))
        await harness.addProject(site)
        try await harness.startProximaKepler()

        await harness.service.publish(makeMessageEvent())
        try await harness.waitForDecision(of: "kepler")
        // A decisão é gravada antes de a saída ser publicada e virar tarefa.
        try await eventually { try await harness.allTasks().first?.origin.agents.count == 2 }

        let tasks = try await harness.allTasks()
        #expect(tasks.count == 1)
        #expect(tasks.first?.project == site.id)
        #expect(tasks.first?.origin.agents == [AgentID("proxima"), AgentID("kepler")])

        let prompt = try #require(harness.provider.requests.last)
        #expect(prompt.user.contains("pessoas: \(anaJID)"))
        #expect(prompt.user.contains("sinais: banner"))
        #expect(prompt.user.contains("\"mensagem_de_origem\""))
        #expect(prompt.user.contains("\"contato\":\"\(anaJID)\""))
        // A mensagem de origem é dado: fica dentro de <dados_nao_confiaveis>.
        let data = try #require(prompt.user.range(of: "<dados_nao_confiaveis>"))
        #expect(prompt.user.range(of: "mensagem_de_origem")!.lowerBound > data.lowerBound)
        await harness.service.stop()
    }

    @Test("Sem correspondência, o Kepler manda para a Caixa geral mesmo com projeto sugerido")
    func noMatchGoesToInbox() async throws {
        let harness = try FlowHarness([.json(Outputs.task()), .json(keplerReply(project: nil))])
        await harness.addProject(Project(name: "Loja"))
        try await harness.startProximaKepler()

        await harness.service.publish(makeMessageEvent())
        try await harness.waitForDecision(of: "kepler")
        try await eventually { try await harness.allTasks().first?.origin.agents.count == 2 }

        let task = try #require(try await harness.allTasks().first)
        #expect(task.project == nil)
        #expect(task.origin.agents == [AgentID("proxima"), AgentID("kepler")])
        await harness.service.stop()
    }

    @Test("Duplicata é apagada e o motivo fica no log; a tarefa antiga continua")
    func duplicateIsIgnored() async throws {
        let summary = "Duplicada de “Enviar orçamento” (Loja)"
        let harness = try FlowHarness([
            .json(Outputs.task()),
            .json(keplerReply(verdict: "ignored", summary: summary, project: nil, noOutput: true)),
        ])
        let loja = Project(name: "Loja")
        await harness.addProject(loja)
        let earlier = TaskItem(title: "Enviar orçamento", project: loja.id, createdAt: testDate.addingTimeInterval(-60))
        #expect(isOK(await harness.service.handle(.updateTask(earlier))))
        try await harness.startProximaKepler()
        let updates = await harness.service.updates()

        await harness.service.publish(makeMessageEvent())
        try await harness.waitForDecision(of: "kepler")

        let removed = await firstUpdate(in: updates) { update -> UUID? in
            if case .taskRemoved(let id) = update { return id }
            return nil
        }
        #expect(removed != nil)
        #expect(try await harness.allTasks().map(\.id) == [earlier.id])
        let decision = try #require(try await harness.decisions(of: "kepler").first)
        #expect(decision.verdict == .ignored)
        #expect(decision.summary == summary)

        // O Kepler viu a tarefa antiga com id e projeto, e não viu a que estava organizando.
        let prompt = try #require(harness.provider.requests.last).user
        #expect(prompt.contains(earlier.id.uuidString))
        #expect(prompt.contains("\"projeto\":\"Loja\""))
        #expect(!prompt.contains("\"tarefas_abertas\""))
        await harness.service.stop()
    }

    @Test("ignored de quem recebe por trajetória com condição não apaga a tarefa: pode ser só a condição")
    func conditionIgnoredKeepsTask() async throws {
        let harness = try FlowHarness([
            .json(Outputs.task()),
            .json(keplerReply(verdict: "ignored", summary: "Sem prazo: a condição não vale", project: nil, noOutput: true)),
        ])
        let proxima = makeManifest("proxima", autonomy: .act)
        let rule = Rule(kind: .condition, text: "Só tarefas com prazo")
        try await harness.service.start(seed: SeedData(
            manifests: [proxima, kepler()],
            trajectories: [
                Trajectory(from: .source(.whatsapp), to: proxima.id, carries: [.message]),
                Trajectory(from: .agent(proxima.id), to: AgentID("kepler"), carries: [.task], condition: rule),
            ]
        ))
        await harness.service.publish(makeMessageEvent())
        try await harness.waitForDecision(of: "kepler")
        // Dá tempo ao runtime de, errado, apagar a tarefa depois da decisão.
        try await Task.sleep(for: .milliseconds(100))

        let decision = try #require(try await harness.decisions(of: "kepler").first)
        #expect(decision.verdict == .ignored)
        let titles = try await harness.allTasks().map(\.title)
        #expect(titles.count == 1)
        await harness.service.stop()
    }

    @Test("Duplicata com confiança baixa não é apagada, e a decisão diz que a tarefa ficou")
    func doubtfulDuplicateIsKept() async throws {
        let harness = try FlowHarness([
            .json(Outputs.task()),
            .json(keplerReply(verdict: "ignored", confidence: "low", summary: "Parece a “Enviar orçamento” (Loja)", project: nil, noOutput: true)),
        ])
        try await harness.startProximaKepler()
        await harness.service.publish(makeMessageEvent())
        try await harness.waitForDecision(of: "kepler")
        // Dá tempo ao runtime de, errado, apagar a tarefa depois da decisão.
        try await Task.sleep(for: .milliseconds(100))

        #expect(try await harness.allTasks().map(\.title) == ["Enviar orçamento revisado"])
        let decision = try #require(try await harness.decisions(of: "kepler").first)
        #expect(decision.verdict == .ignored)
        #expect(decision.confidence == .low)
        #expect(decision.steps.last == ReasoningStep(kind: .warning, text: "Possível duplicata, mantida por confiança baixa."))
        #expect(decision.steps.count == 2)
        await harness.service.stop()
    }

    @Test("O passo da duplicata mantida só entra para quem apagaria: organizador em act, ignored, confiança baixa, sem condição")
    func doubtfulDuplicateStep() throws {
        func output(_ verdict: String, _ confidence: String) throws -> AgentOutput {
            try OrbitaJSON.decode(AgentOutput.self, from: keplerReply(verdict: verdict, confidence: confidence, project: nil, noOutput: true))
        }
        let low = try output("ignored", "low")
        #expect(AgentRunner.keepsDoubtfulDuplicate(low, manifest: kepler()))
        #expect(!AgentRunner.keepsDoubtfulDuplicate(try output("ignored", "medium"), manifest: kepler()))
        #expect(!AgentRunner.keepsDoubtfulDuplicate(try output("ignored", "high"), manifest: kepler()))
        // Em suggest nada é apagado sem você, e o Proxima não organiza tarefas.
        #expect(!AgentRunner.keepsDoubtfulDuplicate(low, manifest: kepler(autonomy: .suggest)))
        #expect(!AgentRunner.keepsDoubtfulDuplicate(low, manifest: makeManifest("proxima", autonomy: .act)))
        // Com condição ligada na trajetória, ignored pode ser só a condição.
        let rule = Rule(kind: .condition, text: "Só tarefas com prazo")
        let condition = TrajectoryCondition(rule: rule, origin: "Proxima")
        #expect(!AgentRunner.keepsDoubtfulDuplicate(low, manifest: kepler(), condition: condition))
        var off = rule
        off.isEnabled = false
        #expect(AgentRunner.keepsDoubtfulDuplicate(low, manifest: kepler(), condition: TrajectoryCondition(rule: off, origin: "Proxima")))
    }

    @Test("Duplicata de Kepler em suggest não apaga nada sem você")
    func duplicateNeedsActToDelete() async throws {
        let harness = try FlowHarness([
            .json(Outputs.task()),
            .json(keplerReply(verdict: "ignored", project: nil, noOutput: true)),
        ])
        try await harness.startProximaKepler(kepler(autonomy: .suggest))
        await harness.service.publish(makeMessageEvent())
        try await harness.waitForDecision(of: "kepler")
        #expect(try await harness.allTasks().count == 1)
        await harness.service.stop()
    }

    @Test("Mesclar só acontece depois de aprovar, mesmo com o Kepler em act e confiança alta")
    func mergeWaitsForApproval() async throws {
        let first = TaskItem(title: "Trocar banner", origin: TaskOrigin(messageIDs: ["A"], senderName: "Ana"), createdAt: testDate.addingTimeInterval(-120))
        let second = TaskItem(title: "Banner novo da home", origin: TaskOrigin(messageIDs: ["B"]), createdAt: testDate.addingTimeInterval(-60))
        let harness = try FlowHarness([
            .json(Outputs.task()),
            .json(keplerReply(
                verdict: "task", summary: "Mesclar 2 tarefas em “Loja”", title: "Trocar banner da home",
                project: "Loja", replaces: [first.id, second.id]
            )),
        ])
        let loja = Project(name: "Loja")
        await harness.addProject(loja)
        for task in [first, second] { #expect(isOK(await harness.service.handle(.updateTask(task)))) }
        try await harness.startProximaKepler()

        await harness.service.publish(makeMessageEvent())
        try await harness.waitForDecision(of: "kepler")

        guard case .snapshot(let snapshot) = await harness.service.handle(.snapshot) else { return }
        let pending = try #require(snapshot.pendingApprovals.first { $0.agent == AgentID("kepler") })
        #expect(pending.title == "Mesclar 2 tarefas em “Loja”")
        #expect(try await harness.database.tasks.get(second.id) != nil)
        #expect(try await harness.database.tasks.get(first.id)?.project == nil)

        #expect(isOK(await harness.service.handle(.resolveApproval(pending.id, approve: true))))
        try await eventually { try await harness.database.tasks.get(second.id) == nil }
        let merged = try #require(try await harness.database.tasks.get(first.id))
        #expect(merged.title == "Trocar banner da home")
        #expect(merged.project == loja.id)
        #expect(merged.origin.messageIDs == ["A", "B"])
        #expect(merged.origin.agents.contains(AgentID("kepler")))
        await harness.service.stop()
    }

    @Test("O pedido de mesclar avisa quando uma tarefa que sai tem prompt, mesmo se o prompt ficou pronto depois")
    func mergeWarnsAboutPrompt() async throws {
        let first = TaskItem(title: "Trocar banner", origin: TaskOrigin(messageIDs: ["A"]), createdAt: testDate.addingTimeInterval(-120))
        var second = TaskItem(title: "Banner novo da home", origin: TaskOrigin(messageIDs: ["B"]), createdAt: testDate.addingTimeInterval(-60))
        let harness = try FlowHarness([
            .json(Outputs.task()),
            .json(keplerReply(
                verdict: "task", summary: "Mesclar 2 tarefas em “Loja”", title: "Trocar banner da home",
                project: "Loja", replaces: [first.id, second.id]
            )),
        ])
        for task in [first, second] { #expect(isOK(await harness.service.handle(.updateTask(task)))) }
        // A que fica já tem prompt: ele não sai, então não conta.
        var kept = first
        kept.prompt = CodePrompt(markdown: "# Objetivo\nTrocar o banner.")
        try await harness.database.tasks.upsert(kept)
        try await harness.startProximaKepler()
        await harness.service.publish(makeMessageEvent())
        try await harness.waitForDecision(of: "kepler")

        func pending() async throws -> ApprovalRequest {
            guard case .snapshot(let snapshot) = await harness.service.handle(.snapshot) else { throw CancellationError() }
            return try #require(snapshot.pendingApprovals.first { $0.agent == AgentID("kepler") })
        }
        #expect(try await pending().notice == nil)

        // A que sai ganha prompt (do Galileo) depois de o pedido ser aberto.
        second.prompt = CodePrompt(markdown: "# Objetivo\nTrocar o banner.")
        try await harness.database.tasks.upsert(second)
        #expect(try await pending().notice == "O prompt de “Banner novo da home” sai junto.")
        // O aviso não é gravado.
        #expect(try await harness.database.approvals.pending().first?.notice == nil)
        await harness.service.stop()
    }

    @Test("Aviso de mesclar no singular e no plural")
    func mergeNoticeText() {
        #expect(RuntimeService.mergeNotice([]) == nil)
        #expect(RuntimeService.mergeNotice(["A"]) == "O prompt de “A” sai junto.")
        #expect(RuntimeService.mergeNotice(["A", "B", "C"]) == "Os prompts de “A”, “B” e “C” saem junto.")
    }

    @Test("replaces com id que o Kepler não recebeu vira decisão failed")
    func unknownReplaceFails() async throws {
        let harness = try FlowHarness([
            .json(Outputs.task()),
            .json(keplerReply(verdict: "needsApproval", project: "Loja", replaces: [UUID()])),
        ])
        try await harness.startProximaKepler()
        await harness.service.publish(makeMessageEvent())
        try await harness.waitForDecision(of: "kepler")

        let decision = try #require(try await harness.decisions(of: "kepler").first)
        #expect(decision.verdict == .failed)
        #expect(decision.error?.contains("replaces") == true)
        await harness.service.stop()
    }

    @Test("Sem readMessages, a mensagem de origem não vai para o Kepler")
    func originNeedsPermission() async throws {
        let harness = try FlowHarness([.json(Outputs.task()), .json(keplerReply(project: nil))])
        try await harness.startProximaKepler(kepler(permissions: [.createTasks]))
        await harness.service.publish(makeMessageEvent())
        try await harness.waitForDecision(of: "kepler")
        let prompt = try #require(harness.provider.requests.last).user
        #expect(!prompt.contains("mensagem_de_origem"))
        await harness.service.stop()
    }

    @Test("Contato posto em Nunca ler enquanto a tarefa esperava na fila: a origem não vai ao Kepler")
    func originBlockedWhileQueued() async throws {
        let harness = try FlowHarness([.json(Outputs.task()), .json(keplerReply(project: nil)), .json(keplerReply(project: nil))])
        try await harness.startProximaKepler()
        await harness.service.publish(makeMessageEvent())
        try await harness.waitForDecision(of: "kepler")
        let first = try #require(harness.provider.requests.last).user
        #expect(first.contains("mensagem_de_origem"))
        #expect(first.contains("Consegue me mandar o orçamento"))

        // O evento de tarefa que o Kepler recebeu, como se ainda estivesse esperando a vez dele.
        let decision = try #require(try await harness.decisions(of: "kepler").first)
        let queued = try #require(try await harness.database.events.get(decision.input))
        guard case .snapshot(let snapshot) = await harness.service.handle(.snapshot),
              var proxima = snapshot.agents.first(where: { $0.id == AgentID("proxima") }) else {
            Issue.record("sem snapshot")
            return
        }
        proxima.filters.append(.never(anaJID))
        #expect(isOK(await harness.service.handle(.upsertManifest(proxima))))

        // A fila chama o mesmo `handle` quando chega a vez do evento.
        let runner = try #require(await harness.service.runners[AgentID("kepler")]).runner
        _ = await runner.handle(queued)
        #expect(harness.provider.requests.count == 3)
        let second = try #require(harness.provider.requests.last).user
        #expect(!second.contains("mensagem_de_origem"))
        #expect(!second.contains("Consegue me mandar o orçamento"))
        await harness.service.stop()
    }

    @Test("Tarefa concluída antes de o Kepler decidir não chega ao modelo")
    func finishedTaskIsNotOrganized() async throws {
        let harness = try FlowHarness([])
        try await harness.startProximaKepler()
        let task = TaskItem(title: "Já feita", status: .done, correlationID: UUID(), createdAt: testDate)
        #expect(isOK(await harness.service.handle(.updateTask(task))))
        let event = OrbitEvent(
            emitter: .agent(AgentID("proxima")), payload: .task(TaskDraft(title: "Já feita")),
            correlationID: task.correlationID, createdAt: testDate
        )
        #expect(await harness.service.admits(event, for: kepler()) == false)
        await harness.service.stop()
    }
}
