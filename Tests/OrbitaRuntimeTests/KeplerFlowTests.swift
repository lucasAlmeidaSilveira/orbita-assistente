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

private extension FlowHarness {
    func detail(_ id: Decision.ID) async throws -> DecisionDetail {
        guard case .decisionDetail(let detail) = await service.handle(.decisionDetail(id)) else {
            throw ProviderError.invalidOutput("sem o detalhe da decisão")
        }
        return detail
    }

    /// A mensagem vira tarefa pelo Proxima e o Kepler decide sobre ela. Devolve a decisão do Kepler.
    func organized(_ text: String? = nil, count: Int = 1) async throws -> Decision {
        await service.publish(text.map { makeMessageEvent($0) } ?? makeMessageEvent())
        try await waitForDecision(of: "kepler", count: count)
        return try #require(try await decisions(of: "kepler").first)
    }
}

@Suite("Corrigir o Kepler pelo log")
struct OrganizerCorrectionTests {
    private func wrongProject(_ decision: Decision, _ project: String?, reason: String? = nil) -> Correction {
        Correction(decision: decision.id, expected: decision.verdict, taskOverride: TaskDraft(title: "", projectHint: project), reason: reason)
    }

    @Test("Projeto errado: a tarefa muda de projeto na hora, sem modelo, e a correção vira exemplo no prompt do Kepler")
    func wrongProjectMovesTheTask() async throws {
        let harness = try FlowHarness([
            .json(Outputs.task()), .json(keplerReply(project: "Loja")),
            .json(Outputs.task(title: "Revisar layout")), .json(keplerReply(title: "Revisar layout", project: "Site novo")),
        ])
        let loja = Project(name: "Loja"), site = Project(name: "Site novo")
        await harness.addProject(loja)
        await harness.addProject(site)
        try await harness.startProximaKepler()
        let decision = try await harness.organized()
        try await eventually { try await harness.allTasks().first?.project == loja.id }
        let task = try #require(try await harness.allTasks().first)

        #expect(try await harness.detail(decision.id).mode == .project)
        let updates = await harness.service.updates()
        let calls = harness.provider.requests.count
        let correction = wrongProject(decision, "site novo", reason: "É do site,\nnão da loja")
        #expect(isOK(await harness.service.handle(.correct(correction, rule: nil))))

        // A mesma tarefa, no projeto certo, e a tela é avisada.
        let moved = try #require(try await harness.database.tasks.get(task.id))
        #expect(moved.project == site.id)
        #expect(try await harness.allTasks().count == 1)
        let told = await firstUpdate(in: updates) { update -> TaskItem? in
            if case .taskChanged(let changed) = update { return changed }
            return nil
        }
        #expect(told?.project == site.id)
        #expect(harness.provider.requests.count == calls)

        // No log a decisão conta como corrigida, com o projeto certo guardado.
        let entry = try await harness.detail(decision.id).entry
        #expect(entry.isCorrected)
        #expect(entry.correction?.expected == decision.verdict)
        #expect(entry.correction?.taskOverride?.projectHint == "Site novo")
        #expect(entry.correction?.taskOverride?.title == "Enviar orçamento revisado")
        guard case .decisionLog(let corrected) = await harness.service.handle(.decisionLog(DecisionQuery(onlyCorrected: true))) else {
            Issue.record("sem log"); return
        }
        #expect(corrected.map(\.id) == [decision.id])
        #expect(failureMessage(await harness.service.handle(.correct(wrongProject(decision, "Loja"), rule: nil))) == "Essa decisão já foi corrigida.")

        // A próxima decisão do Kepler leva o exemplo: o que o usuário escreveu no SYSTEM, o que veio de fora no USER.
        _ = try await harness.organized("Dá para revisar o layout do site?", count: 2)
        let request = try #require(harness.provider.requests.last)
        #expect(request.system.contains("1. você decidiu: reclassified → o usuário esperava: o mesmo, em outro projeto: “Site novo” → motivo: É do site, não da loja"))
        #expect(request.user.contains("\"tarefa_esperada\":\"Enviar orçamento revisado\""))
        #expect(!request.system.contains("Enviar orçamento revisado"))
        await harness.service.stop()
    }

    @Test("Projeto errado para a Caixa geral; projeto que não existe e o projeto em que a tarefa já está são recusados")
    func wrongProjectEdges() async throws {
        let harness = try FlowHarness([.json(Outputs.task()), .json(keplerReply(project: "Loja"))])
        let loja = Project(name: "Loja")
        await harness.addProject(loja)
        try await harness.startProximaKepler()
        let decision = try await harness.organized()
        try await eventually { try await harness.allTasks().first?.project == loja.id }

        #expect(failureMessage(await harness.service.handle(.correct(wrongProject(decision, "Fantasma"), rule: nil))) == "Esse projeto não existe mais. Escolha outro.")
        #expect(failureMessage(await harness.service.handle(.correct(wrongProject(decision, "LOJA"), rule: nil))) == "A tarefa já está em “Loja”.")
        // Outro veredito não é correção de quem organiza.
        let asVerdict = Correction(decision: decision.id, expected: .ignored)
        #expect(failureMessage(await harness.service.handle(.correct(asVerdict, rule: nil)))?.contains("Projeto errado") == true)
        // A proposta de regra recusa o mesmo, antes de gastar uma chamada.
        let calls = harness.provider.requests.count
        #expect(failureMessage(await harness.service.handle(.proposeRule(asVerdict)))?.contains("Projeto errado") == true)
        #expect(harness.provider.requests.count == calls)
        #expect(try await harness.database.corrections.count(from: .distantPast, to: .distantFuture) == 0)

        #expect(isOK(await harness.service.handle(.correct(wrongProject(decision, nil), rule: nil))))
        #expect(try await harness.allTasks().first?.project == nil)
        let stored = try await harness.detail(decision.id).entry.correction
        #expect(stored?.taskOverride?.projectHint == nil)
        #expect(stored.map { $0.movesProject(of: decision) } == true)

        // Na Caixa geral o exemplo diz isso, sem nome de projeto.
        let context = await RuntimeService.promptContext(for: kepler(), event: makeMessageEvent(), database: harness.database)
        #expect(context.examples.first?.placement == .inbox)
        let system = testAssembler.system(for: kepler(), examples: context.examples)
        #expect(system.contains("o usuário esperava: o mesmo, na Caixa geral (projectHint null)"))
        await harness.service.stop()
    }

    @Test("Estava certo numa decisão do Kepler não mexe na tarefa nem conta como corrigida")
    func confirming() async throws {
        let harness = try FlowHarness([.json(Outputs.task()), .json(keplerReply(project: "Loja"))])
        let loja = Project(name: "Loja")
        await harness.addProject(loja)
        try await harness.startProximaKepler()
        let decision = try await harness.organized()
        try await eventually { try await harness.allTasks().first?.project == loja.id }

        #expect(isOK(await harness.service.handle(.correct(Correction(decision: decision.id, expected: decision.verdict), rule: nil))))
        let entry = try await harness.detail(decision.id).entry
        #expect(entry.correction != nil)
        #expect(!entry.isCorrected)
        #expect(try await harness.allTasks().first?.project == loja.id)
        // Depois de confirmar ainda dá para corrigir.
        #expect(isOK(await harness.service.handle(.correct(wrongProject(decision, nil), rule: nil))))
        await harness.service.stop()
    }

    @Test("Não era duplicata: a tarefa apagada volta com o mesmo id e a origem, e não passa de novo pelo Kepler")
    func notADuplicateRestoresTheTask() async throws {
        let harness = try FlowHarness([
            .json(Outputs.task()),
            .json(keplerReply(verdict: "ignored", summary: "Duplicada de “Enviar orçamento” (Loja)", project: nil, noOutput: true)),
        ])
        let loja = Project(name: "Loja")
        await harness.addProject(loja)
        let earlier = TaskItem(title: "Enviar orçamento", project: loja.id, createdAt: testDate.addingTimeInterval(-60))
        #expect(isOK(await harness.service.handle(.updateTask(earlier))))
        try await harness.startProximaKepler()
        let decision = try await harness.organized()
        try await eventually { try await harness.allTasks().map(\.id) == [earlier.id] }

        #expect(try await harness.detail(decision.id).mode == .duplicate)
        // Outra correção não cabe aqui.
        let wrong = Correction(decision: decision.id, expected: .needsApproval)
        #expect(failureMessage(await harness.service.handle(.correct(wrong, rule: nil))) == "Para esta decisão a correção é “Não era duplicata”.")

        let calls = harness.provider.requests.count
        let correction = Correction(decision: decision.id, expected: .task, reason: "São dois orçamentos diferentes")
        #expect(isOK(await harness.service.handle(.correct(correction, rule: nil))))

        let back = try #require(try await harness.database.tasks.get(decision.input))
        #expect(back.title == "Enviar orçamento revisado")
        #expect(back.project == loja.id)
        #expect(back.status == .open)
        #expect(back.origin.agents == [AgentID("proxima")])
        #expect(back.origin.senderName == "Ana")
        #expect(back.origin.messageIDs == ["MSG1"])
        #expect(back.correlationID == decision.correlationID)
        #expect(try await harness.allTasks().count == 2)

        // Não voltou ao Kepler (que a apagaria de novo) nem chamou modelo algum.
        try await Task.sleep(for: .milliseconds(100))
        #expect(harness.provider.requests.count == calls)
        #expect(try await harness.decisions(of: "kepler").count == 1)
        #expect(try await harness.allTasks().count == 2)

        let entry = try await harness.detail(decision.id).entry
        #expect(entry.isCorrected)
        #expect(entry.correction?.taskOverride?.title == "Enviar orçamento revisado")
        let context = await RuntimeService.promptContext(for: kepler(), event: makeMessageEvent(), database: harness.database)
        #expect(context.examples.first?.placement == nil)
        let system = testAssembler.system(for: kepler(), examples: context.examples)
        #expect(system.contains("1. você decidiu: ignored → o usuário esperava: task → motivo: São dois orçamentos diferentes"))
        await harness.service.stop()
    }

    @Test("Não era duplicata com a tarefa ainda lá (confiança baixa) só grava a correção")
    func notADuplicateWithTheTaskKept() async throws {
        let harness = try FlowHarness([
            .json(Outputs.task()),
            .json(keplerReply(verdict: "ignored", confidence: "low", project: nil, noOutput: true)),
        ])
        try await harness.startProximaKepler()
        let decision = try await harness.organized()
        let before = try await harness.allTasks()
        #expect(before.count == 1)

        #expect(isOK(await harness.service.handle(.correct(Correction(decision: decision.id, expected: .task), rule: nil))))
        #expect(try await harness.allTasks() == before)
        #expect(try await harness.detail(decision.id).entry.isCorrected)
        await harness.service.stop()
    }

    @Test("A correção do Kepler pode virar regra dele: uma condição, sem reprocessar parecidas")
    func correctionBecomesARule() async throws {
        let harness = try FlowHarness([
            .json(Outputs.task()), .json(keplerReply(project: "Loja")),
            .json(#"{ "kind": "condition", "text": "Pedidos sobre o layout do site ficam em Site novo" }"#),
        ])
        await harness.addProject(Project(name: "Loja"))
        await harness.addProject(Project(name: "Site novo"))
        try await harness.startProximaKepler()
        let decision = try await harness.organized()
        try await eventually { try await harness.allTasks().first?.project != nil }

        let correction = wrongProject(decision, "Site novo", reason: "É do site")
        guard case .ruleProposal(let proposal) = await harness.service.handle(.proposeRule(correction)) else {
            Issue.record("sem proposta de regra"); return
        }
        #expect(proposal.rule.kind == .condition)
        #expect(proposal.rule.text == "Pedidos sobre o layout do site ficam em Site novo")
        #expect(proposal.similar.isEmpty)
        let request = try #require(harness.provider.requests.last)
        #expect(request.system.contains("Você escreve regras para Kepler"))
        #expect(request.system.contains("O agente organiza tarefas"))
        #expect(request.user.contains("o_usuario_esperava: a mesma tarefa, no projeto Site novo"))
        #expect(request.user.contains("\"tarefa_esperada\":\"Enviar orçamento revisado\""))

        #expect(isOK(await harness.service.handle(.correct(correction, rule: proposal.rule))))
        guard case .snapshot(let snapshot) = await harness.service.handle(.snapshot) else { Issue.record("sem snapshot"); return }
        let rule = try #require(snapshot.agents.first { $0.id == AgentID("kepler") }?.rules.last)
        #expect(rule.text == "Pedidos sobre o layout do site ficam em Site novo")
        #expect(rule.origin == .correction(decision.id))
        #expect(try await harness.detail(decision.id).entry.correction?.createdRule == rule.id)

        // Sem resposta do modelo, o motivo do usuário vira a regra, como condição.
        let other = try FlowHarness([.json(Outputs.task()), .json(keplerReply(verdict: "ignored", project: nil, noOutput: true))])
        try await other.startProximaKepler()
        let ignored = try await other.organized()
        let notDuplicate = Correction(decision: ignored.id, expected: .task, reason: "Clientes diferentes não são a mesma tarefa")
        guard case .ruleProposal(let fallback) = await other.service.handle(.proposeRule(notDuplicate)) else {
            Issue.record("sem proposta de regra"); return
        }
        #expect(fallback.rule.kind == .condition)
        #expect(fallback.rule.text == "Clientes diferentes não são a mesma tarefa")
        #expect(other.provider.requests.last?.user.contains("o_usuario_esperava: task (não era duplicata: a tarefa recebida deveria ter ficado)") == true)
        await harness.service.stop()
        await other.service.stop()
    }

    @Test("Exemplo e regra proposta só levam a mensagem de origem a quem pode ler mensagens e nunca a de quem está em Nunca ler; a regra é sempre condição")
    func examplesAndRulesRespectPermissions() async throws {
        // Um organizador sem `readMessages`, e o modelo respondendo um tipo de regra que não cabe.
        let harness = try FlowHarness([
            .json(Outputs.task()), .json(keplerReply(project: "Loja")),
            .json(#"{ "kind": "ignore", "text": "Pedidos de orçamento ficam em Site novo" }"#),
            .json(Outputs.task(title: "Revisar layout")), .json(keplerReply(title: "Revisar layout", project: "Site novo")),
        ])
        await harness.addProject(Project(name: "Loja"))
        await harness.addProject(Project(name: "Site novo"))
        try await harness.startProximaKepler(kepler(permissions: [.createTasks]))
        let decision = try await harness.organized()
        try await eventually { try await harness.allTasks().first?.project != nil }

        let correction = wrongProject(decision, "Site novo", reason: "É do site")
        guard case .ruleProposal(let proposal) = await harness.service.handle(.proposeRule(correction)) else {
            Issue.record("sem proposta de regra"); return
        }
        #expect(proposal.rule.kind == .condition)
        let ruleRequest = try #require(harness.provider.requests.last)
        #expect(ruleRequest.system.contains("Você escreve regras para Kepler"))
        #expect(!ruleRequest.user.contains("Consegue me mandar"))

        // O app devolve a regra com outro tipo: no manifesto ela entra como condição.
        let tampered = Rule(id: proposal.rule.id, kind: .ignore, text: proposal.rule.text, origin: proposal.rule.origin)
        #expect(isOK(await harness.service.handle(.correct(correction, rule: tampered))))
        guard case .snapshot(let snapshot) = await harness.service.handle(.snapshot) else { Issue.record("sem snapshot"); return }
        #expect(snapshot.agents.first { $0.id == AgentID("kepler") }?.rules.last?.kind == .condition)

        // A decisão seguinte leva o exemplo, mas sem a mensagem que ele não pode ler.
        _ = try await harness.organized("Dá para revisar o layout do site?", count: 2)
        let request = try #require(harness.provider.requests.last)
        #expect(request.system.contains("o mesmo, em outro projeto: “Site novo”"))
        #expect(!request.user.contains("Consegue me mandar"))

        // O mesmo exemplo, para quem pode ler: a mensagem entra, menos se o contato está em "Nunca ler".
        let reader = kepler()
        let open = await RuntimeService.promptContext(for: reader, event: makeMessageEvent(), database: harness.database)
        #expect(open.examples.map(\.message) == ["Consegue me mandar o orçamento até amanhã?"])
        #expect(open.examples.map(\.sender) == ["Ana"])
        let never = await RuntimeService.promptContext(
            for: reader, event: makeMessageEvent(), database: harness.database, blocked: ["5511900000001@s.whatsapp.net"]
        )
        #expect(never.examples.count == 1 && never.examples[0].message == nil && never.examples[0].sender == nil)
        let blind = await RuntimeService.promptContext(for: kepler(permissions: [.createTasks]), event: makeMessageEvent(), database: harness.database)
        #expect(blind.examples.count == 1 && blind.examples[0].message == nil && blind.examples[0].sender == nil)
        await harness.service.stop()
    }

    @Test("Decisão do Galileo, pedido de mover ou mesclar e ignorada pelo código só aceitam Estava certo")
    func onlyConfirm() async throws {
        let harness = try FlowHarness()
        try await harness.service.start(seed: SeedData(manifests: [kepler(), galileoManifest()]))
        let existing = TaskItem(title: "Trocar banner", createdAt: testDate)
        func record(_ agent: String, _ verdict: Verdict, replaces: [UUID] = [], steps: [ReasoningStep] = []) async throws -> Decision {
            let input = OrbitEvent(
                emitter: .agent(AgentID("proxima")),
                payload: .task(TaskDraft(title: "Trocar banner da home", needsCode: true)), createdAt: testDate
            )
            var outputs: [OrbitEvent] = []
            if !replaces.isEmpty {
                outputs = [OrbitEvent(
                    emitter: .agent(AgentID(agent)), payload: .task(TaskDraft(title: "Trocar banner", projectHint: "Loja", replaces: replaces)),
                    correlationID: input.correlationID, createdAt: testDate
                )]
            }
            let decision = Decision(
                agent: AgentID(agent), input: input.id, correlationID: input.correlationID, verdict: verdict, confidence: .high,
                summary: "Decisão de teste", steps: steps, rulesApplied: [],
                usage: Usage(model: sonnet, inputTokens: 0, outputTokens: 0, latencyMs: 0), outputs: outputs.map(\.id), createdAt: testDate
            )
            try await harness.database.events.append([input])
            try await harness.database.decisions.record(decision, outputs: outputs)
            return decision
        }

        let prompt = try await record("galileo", .promptGenerated)
        let merge = try await record("kepler", .task, replaces: [existing.id])
        let failed = try await record("kepler", .failed)
        for decision in [prompt, merge, failed] {
            #expect(try await harness.detail(decision.id).mode == .confirmOnly)
            let change = Correction(decision: decision.id, expected: .ignored)
            #expect(failureMessage(await harness.service.handle(.correct(change, rule: nil))) == RuntimeService.onlyConfirms)
            #expect(failureMessage(await harness.service.handle(.proposeRule(change))) == RuntimeService.onlyConfirms)
        }
        #expect(isOK(await harness.service.handle(.correct(Correction(decision: prompt.id, expected: .promptGenerated), rule: nil))))
        #expect(try await harness.detail(prompt.id).entry.isCorrected == false)
        // "Projeto errado" não cabe a um pedido de mover ou mesclar.
        let moveFix = Correction(decision: merge.id, expected: .task, taskOverride: TaskDraft(title: "", projectHint: nil))
        #expect(failureMessage(await harness.service.handle(.correct(moveFix, rule: nil))) == RuntimeService.onlyConfirms)

        // Decisão sobre mensagem continua com a correção de veredito.
        let message = makeMessageEvent()
        let onMessage = Decision(
            agent: AgentID("proxima"), input: message.id, correlationID: message.correlationID, verdict: .ignored, confidence: .high,
            summary: "Conversa casual", steps: [], rulesApplied: [],
            usage: Usage(model: sonnet, inputTokens: 0, outputTokens: 0, latencyMs: 0), outputs: [], createdAt: testDate
        )
        try await harness.database.events.append([message])
        try await harness.database.decisions.record(onMessage)
        #expect(try await harness.detail(onMessage.id).mode == .verdict)

        // Sem o evento de entrada guardado, decisão de quem recebe tarefas não ganha a correção de veredito.
        let orphan = Decision(
            agent: AgentID("kepler"), input: UUID(), correlationID: UUID(), verdict: .task, confidence: .high,
            summary: "Tarefa organizada", steps: [], rulesApplied: [],
            usage: Usage(model: sonnet, inputTokens: 0, outputTokens: 0, latencyMs: 0), outputs: [], createdAt: testDate
        )
        try await harness.database.decisions.record(orphan)
        #expect(try await harness.detail(orphan.id).mode == .confirmOnly)
        #expect(failureMessage(await harness.service.handle(.correct(Correction(decision: orphan.id, expected: .ignored), rule: nil))) == RuntimeService.onlyConfirms)
        await harness.service.stop()
    }
}
