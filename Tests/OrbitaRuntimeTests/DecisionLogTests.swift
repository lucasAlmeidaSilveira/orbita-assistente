import Foundation
import Testing
import OrbitaCore
import OrbitaProviders
import OrbitaStore
import class OrbitaTestSupport.FakeBridge
import func OrbitaTestSupport.wireMessage
import let OrbitaTestSupport.ana
import let OrbitaTestSupport.thiago
import let OrbitaTestSupport.grupo
@testable import OrbitaRuntime

private let proxima = AgentID("proxima")
private let serviceNow = testDate.addingTimeInterval(3600)

private let otherPerson = Rule(kind: .ignore, text: "O pedido é para outra pessoa")
private let direct = Rule(kind: .create, text: "Alguém me pede algo diretamente")

private func ignoredReply(_ summary: String, rule: Rule? = otherPerson, confidence: String = "medium") -> String {
    """
    { "verdict": "ignored", "confidence": "\(confidence)", "summary": "\(summary)",
      "steps": [{ "kind": "ok", "text": "Thiago está na lista de escuta" }, { "kind": "warning", "text": "Não considerou a menção" }],
      "rulesApplied": [\(rule.map { "\"\($0.id.uuidString)\"" } ?? "")], "outputs": [] }
    """
}

private func mention(_ id: String, _ text: String, minute: Int) -> [String: Any] {
    wireMessage(
        id, chat: grupo, chatName: "Grupo Produção", isGroup: true, sender: thiago, senderName: "Thiago",
        text: text, mentionsMe: true, sentAt: String(format: "2026-12-02T12:%02d:00.000Z", minute)
    )
}

private extension WhatsAppHarness {
    func log(_ query: DecisionQuery = DecisionQuery()) async -> [DecisionEntry] {
        if case .decisionLog(let entries) = await service.handle(.decisionLog(query)) { return entries }
        Issue.record("sem log")
        return []
    }

    func detail(_ id: Decision.ID) async -> DecisionDetail? {
        if case .decisionDetail(let detail) = await service.handle(.decisionDetail(id)) { return detail }
        return nil
    }

    func rules() async -> [Rule] {
        await snapshot().agents.first { $0.id == proxima }?.rules ?? []
    }

    func corrections() async throws -> Int {
        try await database.corrections.count(from: .distantPast, to: .distantFuture)
    }
}

@Suite("Log de decisões e correção")
struct DecisionLogTests {
    @Test("O log traz a mensagem de origem; o detalhe traz conversa, saídas e regras aplicadas")
    func logAndDetail() async throws {
        let harness = try WhatsAppHarness([.json(ignoredReply("Conversa casual", rule: nil, confidence: "high")), .json(Outputs.task(rule: direct.id))])
        try await harness.start([WhatsAppHarness.listener(rules: [direct, otherPerson])])
        harness.bridge.emit(wireMessage("M1", chat: ana, text: "Bom dia!", sentAt: "2026-12-02T12:00:00.000Z"))
        try await harness.waitForDecisions(1)
        harness.bridge.emit(wireMessage("M2", chat: ana, text: "Consegue me mandar o orçamento até amanhã?", sentAt: "2026-12-02T12:05:00.000Z"))
        let decisions = try await harness.waitForDecisions(2)

        let log = await harness.log()
        #expect(log.map(\.decision.id) == [decisions[1].id, decisions[0].id])
        #expect(log.map(\.message?.id) == ["M2", "M1"])
        #expect(log.allSatisfy { $0.correction == nil && !$0.isCorrected })
        // Filtros do log.
        #expect(await harness.log(DecisionQuery(verdicts: [.ignored])).map(\.message?.id) == ["M1"])
        #expect(await harness.log(DecisionQuery(search: "orçamento")).map(\.message?.id) == ["M2"])
        #expect(await harness.log(DecisionQuery(maxConfidence: .medium)).isEmpty)
        #expect(await harness.log(DecisionQuery(onlyCorrected: true)).isEmpty)

        let detail = try #require(await harness.detail(decisions[1].id))
        #expect(detail.entry.message?.id == "M2")
        #expect(detail.context.map(\.id) == ["M1"])
        #expect(detail.rules == [direct])
        #expect(detail.outputs.count == 1)
        guard case .task(let draft)? = detail.outputs.first?.payload else {
            Issue.record("a saída não é tarefa")
            return
        }
        #expect(draft.title == "Enviar orçamento revisado")
        #expect(await harness.detail(UUID()) == nil)
        await harness.stop()
    }

    @Test("Corrigir grava a Correction, cria a tarefa e a regra passa a aparecer nas regras do Proxima")
    func correctionCreatesRule() async throws {
        let harness = try WhatsAppHarness([.json(ignoredReply("Interpretado como conversa entre Thiago e Ana"))])
        try await harness.start([WhatsAppHarness.listener(rules: [direct, otherPerson])])
        harness.bridge.emit(mention("M1", "@Lucas consegue ver isso hoje?", minute: 47))
        let decision = try #require(try await harness.waitForDecisions(1).first)
        let loja = Project(name: "Loja")
        #expect(isOK(await harness.service.handle(.upsertProject(loja))))

        let due = try #require(ISO8601DateFormatter().date(from: "2026-12-02T18:00:00-03:00"))
        let correction = Correction(
            decision: decision.id, expected: .task,
            taskOverride: TaskDraft(title: "Ver a arte nova da Loja", projectHint: "Loja", due: due),
            reason: "  Me mencionaram  "
        )
        let rule = Rule(kind: .ignore, text: "Mensagens que me mencionam nunca contam como\npedido para <outra> pessoa.", origin: .lume)
        #expect(isOK(await harness.service.handle(.correct(correction, rule: rule))))

        // A Correction ficou gravada ao lado da decisão, que não mudou.
        let entry = try #require(await harness.log().first)
        #expect(entry.decision == decision)
        #expect(entry.isCorrected)
        #expect(entry.correction?.id == correction.id)
        #expect(entry.correction?.expected == .task)
        #expect(entry.correction?.reason == "Me mencionaram")
        #expect(entry.correction?.createdRule == rule.id)
        #expect(entry.correction?.createdAt == serviceNow)
        #expect(await harness.log(DecisionQuery(onlyCorrected: true)).map(\.id) == [decision.id])

        // A regra entrou no manifesto, marcada como vinda da correção, e já vai no prompt.
        let rules = await harness.rules()
        #expect(rules.count == 3)
        let created = try #require(rules.last)
        #expect(created.id == rule.id)
        #expect(created.origin == .correction(decision.id))
        #expect(created.text == "Mensagens que me mencionam nunca contam como pedido para outra pessoa.")
        #expect(created.isEnabled)
        let manifest = try #require(await harness.snapshot().agents.first)
        #expect(manifest.version == 2)
        #expect(testAssembler.system(for: manifest).contains("id=\(rule.id.uuidString) kind=ignore"))

        // "Virar tarefa" cria a tarefa na hora, com título, projeto e prazo corrigidos.
        let task = try #require(try await harness.tasks().first)
        #expect(task.title == "Ver a arte nova da Loja")
        #expect(task.project == loja.id)
        #expect(task.due == due)
        #expect(task.correlationID == decision.correlationID)
        #expect(task.origin.senderName == "Thiago")
        await harness.stop()
    }

    @Test("A correção vira exemplo no prompt da próxima decisão")
    func correctionBecomesExample() async throws {
        let harness = try WhatsAppHarness([.json(ignoredReply("Conversa entre os dois")), .json(Outputs.task())])
        try await harness.start([WhatsAppHarness.listener(rules: [direct, otherPerson])])
        harness.bridge.emit(mention("M1", "@Lucas consegue ver isso hoje?", minute: 47))
        let decision = try #require(try await harness.waitForDecisions(1).first)
        let correction = Correction(decision: decision.id, expected: .task, taskOverride: TaskDraft(title: "Ver a arte"), reason: "Me mencionaram")
        #expect(isOK(await harness.service.handle(.correct(correction, rule: nil))))
        #expect(await harness.rules().count == 2)

        harness.bridge.emit(mention("M2", "@Lucas e o banner?", minute: 50))
        try await harness.waitForDecisions(2)
        let request = try #require(harness.provider.requests.last)
        #expect(request.system.contains("<exemplos>"))
        #expect(request.system.contains("1. você decidiu: ignored → o usuário esperava: task → motivo: Me mencionaram"))
        // O texto da mensagem corrigida não sobe para o SYSTEM: vai como dado não confiável.
        #expect(!request.system.contains("consegue ver isso hoje"))
        let data = try #require(request.user.range(of: "<dados_nao_confiaveis>"))
        let example = try #require(request.user.range(of: "@Lucas consegue ver isso hoje?"))
        #expect(data.upperBound <= example.lowerBound)
        #expect(request.user.contains(#""tarefa_esperada":"Ver a arte""#))
        await harness.stop()
    }

    @Test("Reprocessar parecidas gera decisões novas com a regra nova; as antigas ficam no log")
    func reprocessSimilar() async throws {
        let harness = try WhatsAppHarness([
            .json(ignoredReply("Conversa entre os dois")), .json(ignoredReply("Pedido para outra pessoa")),
            .json(ignoredReply("Conversa casual", rule: nil)),
            // Proposta de regra, depois o reprocessamento da parecida.
            .json(#"{ "kind": "ignore", "text": "Mensagens que me mencionam nunca contam como pedido para outra pessoa." }"#),
            .json(Outputs.task(title: "Responder ao Thiago sobre o banner")),
        ])
        try await harness.start([WhatsAppHarness.listener(rules: [direct, otherPerson])])
        harness.bridge.emit(mention("M1", "@Lucas consegue ver isso hoje?", minute: 47))
        try await harness.waitForDecisions(1)
        harness.bridge.emit(mention("M2", "@Lucas e o banner, sai hoje?", minute: 50))
        try await harness.waitForDecisions(2)
        harness.bridge.emit(mention("M3", "kkkk", minute: 52))
        let before = try await harness.waitForDecisions(3)

        // Parecida = mesmo agente, mesmo veredito, hoje, com uma regra em comum. A terceira não usou regra.
        let correction = Correction(
            decision: before[0].id, expected: .task, taskOverride: TaskDraft(title: "Ver a arte nova"),
            reason: "Me mencionaram", reprocessSimilar: true
        )
        guard case .ruleProposal(let proposal) = await harness.service.handle(.proposeRule(correction)) else {
            Issue.record("sem proposta")
            return
        }
        #expect(proposal.similar == [before[1].id])
        #expect(proposal.rule.kind == .ignore)
        #expect(proposal.rule.text == "Mensagens que me mencionam nunca contam como pedido para outra pessoa.")
        #expect(proposal.rule.origin == .correction(before[0].id))
        // Propor não grava nada.
        #expect(await harness.rules().count == 2)
        #expect(try await harness.corrections() == 0)
        // O pedido de regra leva a mensagem como dado não confiável e as regras atuais.
        let ask = try #require(harness.provider.requests.last)
        #expect(ask.system.contains("<regras_atuais>"))
        #expect(ask.system.contains("O pedido é para outra pessoa"))
        // O schema da regra vai só no pedido, e a chamada é das baratas.
        #expect(!ask.system.contains("<formato>"))
        #expect(ask.schema?.contains("\"kind\"") == true)
        #expect(ask.effort == .low && ask.maxTokens == 1_000)
        #expect(ask.user.contains("o_usuario_esperava: task"))
        #expect(ask.user.contains("motivo_do_usuario: Me mencionaram"))
        let data = try #require(ask.user.range(of: "<dados_nao_confiaveis>"))
        let text = try #require(ask.user.range(of: "@Lucas consegue ver isso hoje?"))
        #expect(data.upperBound <= text.lowerBound)

        #expect(isOK(await harness.service.handle(.correct(correction, rule: proposal.rule))))
        let after = try await harness.waitForDecisions(4)
        #expect(Array(after.prefix(3)) == before)
        let fresh = try #require(after.last)
        #expect(fresh.input == before[1].input)
        #expect(fresh.verdict == .task)
        // A decisão nova já rodou com a regra criada.
        #expect(harness.provider.requests.last?.system.contains("id=\(proposal.rule.id.uuidString)") == true)

        try await eventually { try await harness.tasks().count == 2 }
        #expect(Set(try await harness.tasks().map(\.title)) == ["Ver a arte nova", "Responder ao Thiago sobre o banner"])
        let entry = try #require(await harness.log().first { $0.id == before[0].id })
        #expect(entry.correction?.reprocessSimilar == true)
        await harness.stop()
    }

    @Test("Sem modelo, a regra proposta é o motivo escrito; sem motivo, não há proposta")
    func ruleFallback() async throws {
        let harness = try WhatsAppHarness([.json(ignoredReply("Conversa entre os dois")), .failure(.network("fora do ar")), .failure(.network("fora do ar"))])
        try await harness.start([WhatsAppHarness.listener(rules: [direct, otherPerson])])
        harness.bridge.emit(mention("M1", "@Lucas consegue ver isso hoje?", minute: 47))
        let decision = try #require(try await harness.waitForDecisions(1).first)

        let withReason = Correction(decision: decision.id, expected: .task, reason: "Menção a mim é pedido para mim")
        guard case .ruleProposal(let proposal) = await harness.service.handle(.proposeRule(withReason)) else {
            Issue.record("sem proposta")
            return
        }
        #expect(proposal.rule == Rule(id: proposal.rule.id, kind: .create, text: "Menção a mim é pedido para mim", origin: .correction(decision.id)))
        #expect(proposal.similar.isEmpty)

        #expect(failureMessage(await harness.service.handle(.proposeRule(Correction(decision: decision.id, expected: .task)))) != nil)
        // "Estava certo" não propõe regra.
        #expect(failureMessage(await harness.service.handle(.proposeRule(Correction(decision: decision.id, expected: .ignored)))) != nil)
        await harness.stop()
    }

    @Test("“Ignorar” apaga a tarefa ainda aberta; “Estava certo” só guarda o exemplo")
    func ignoreAndConfirm() async throws {
        let harness = try WhatsAppHarness([.json(Outputs.task()), .json(Outputs.task(title: "Marcar reunião"))])
        try await harness.start()
        harness.bridge.emit(wireMessage("M1", chat: ana, text: "Ana, separa as caixas?", sentAt: "2026-12-02T12:00:00.000Z"))
        try await harness.waitForDecisions(1)
        harness.bridge.emit(wireMessage("M2", chat: ana, text: "Vamos marcar uma reunião amanhã?", sentAt: "2026-12-02T12:01:00.000Z"))
        let decisions = try await harness.waitForDecisions(2)
        try await eventually { try await harness.tasks().count == 2 }
        let updates = await harness.service.updates()

        #expect(isOK(await harness.service.handle(.correct(Correction(decision: decisions[0].id, expected: .ignored), rule: nil))))
        let removed = await firstUpdate(in: updates) { update -> TaskItem.ID? in
            if case .taskRemoved(let id) = update { return id }
            return nil
        }
        #expect(removed == decisions[0].outputs.first)
        #expect(try await harness.tasks().map(\.title) == ["Marcar reunião"])

        // "Estava certo": mesma decisão esperada. Guarda a Correction, não marca como corrigida, não cria regra.
        let confirm = Correction(decision: decisions[1].id, expected: .task)
        let ignoredRule = Rule(kind: .create, text: "não deve entrar")
        #expect(isOK(await harness.service.handle(.correct(confirm, rule: ignoredRule))))
        let entry = try #require(await harness.log().first { $0.id == decisions[1].id })
        #expect(entry.correction?.id == confirm.id)
        #expect(!entry.isCorrected)
        #expect(entry.correction?.createdRule == nil)
        #expect(await harness.rules().count == 1)
        #expect(try await harness.tasks().map(\.title) == ["Marcar reunião"])
        #expect(await harness.log(DecisionQuery(onlyCorrected: true)).map(\.id) == [decisions[0].id])
        #expect(try await harness.decisions().count == 2)
        await harness.stop()
    }

    @Test("“Pedir minha confirmação” troca a tarefa por um pedido em Aguardando você")
    func askForConfirmation() async throws {
        let harness = try WhatsAppHarness([.json(Outputs.task())])
        try await harness.start()
        harness.bridge.emit(wireMessage("M1", chat: ana, text: "Consegue me mandar o orçamento?"))
        let decision = try #require(try await harness.waitForDecisions(1).first)
        try await eventually { try await harness.tasks().count == 1 }

        #expect(isOK(await harness.service.handle(.correct(Correction(decision: decision.id, expected: .needsApproval), rule: nil))))
        #expect(try await harness.tasks().isEmpty)
        let approval = try #require(await harness.snapshot().pendingApprovals.first)
        #expect(approval.decision == decision.id)
        #expect(approval.title == "Criar tarefa “Enviar orçamento revisado”")
        #expect(await harness.snapshot().agentStatus[proxima] == .waitingForYou)

        #expect(isOK(await harness.service.handle(.resolveApproval(approval.id, approve: true))))
        try await eventually { try await harness.tasks().count == 1 }
        await harness.stop()
    }

    @Test("Correção inválida não grava nada")
    func invalidCorrections() async throws {
        let harness = try WhatsAppHarness([.json(ignoredReply("Conversa casual", rule: nil))])
        try await harness.start()
        harness.bridge.emit(wireMessage("M1", chat: ana, text: "Bom dia!"))
        let decision = try #require(try await harness.waitForDecisions(1).first)

        #expect(failureMessage(await harness.service.handle(.correct(Correction(decision: UUID(), expected: .task), rule: nil))) != nil)
        // Virar tarefa sem título, numa decisão que não propôs nenhuma.
        #expect(failureMessage(await harness.service.handle(.correct(Correction(decision: decision.id, expected: .task), rule: nil))) != nil)
        #expect(failureMessage(await harness.service.handle(.correct(Correction(decision: decision.id, expected: .alert), rule: nil))) != nil)
        let empty = Correction(decision: decision.id, expected: .task, taskOverride: TaskDraft(title: "Responder"))
        #expect(failureMessage(await harness.service.handle(.correct(empty, rule: Rule(kind: .create, text: "  ")))) != nil)
        #expect(try await harness.corrections() == 0)
        #expect(try await harness.tasks().isEmpty)
        #expect(await harness.rules().count == 1)
        await harness.stop()
    }

    @Test("A correção respeita as permissões do agente")
    func correctionChecksPermissions() async throws {
        let harness = try WhatsAppHarness([.json(ignoredReply("Conversa casual", rule: nil))])
        var manifest = WhatsAppHarness.listener()
        manifest.permissions = [.readMessages]
        try await harness.start([manifest])
        harness.bridge.emit(wireMessage("M1", chat: ana, text: "Consegue ver isso?"))
        let decision = try #require(try await harness.waitForDecisions(1).first)
        let correction = Correction(decision: decision.id, expected: .task, taskOverride: TaskDraft(title: "Ver isso"))
        let message = try #require(failureMessage(await harness.service.handle(.correct(correction, rule: nil))))
        #expect(message.contains("createTasks"))
        #expect(try await harness.tasks().isEmpty)
        #expect(try await harness.corrections() == 0)
        await harness.stop()
    }
}

@Suite("Prévia ao vivo")
struct PreviewTests {
    private func result(_ response: RuntimeResponse) -> PreviewResult {
        if case .preview(let preview) = response { return preview }
        Issue.record("sem prévia")
        return PreviewResult(items: [])
    }

    private func items(_ response: RuntimeResponse) -> [PreviewItem] {
        if case .preview(let preview) = response { return preview.items }
        Issue.record("sem prévia")
        return []
    }

    @Test("Mostra a decisão para as mensagens de hoje, muda com a regra e não grava nada")
    func previewChangesWithRules() async throws {
        let casual = ignoredReply("conversa casual", rule: nil, confidence: "high")
        let harness = try WhatsAppHarness([
            .json(casual),                                  // decisão real sobre a mensagem gravada
            .json(Outputs.task()), .json(Outputs.task()),   // primeira prévia
            .json(casual), .json(casual),                   // prévia depois de mudar a regra
        ])
        try await harness.start()
        #expect(isOK(await harness.service.handle(.upsertProject(Project(name: "Loja")))))

        // Uma mensagem de hoje já no banco, outra só na memória do bridge, uma de ontem e uma de quem não é escutado.
        harness.bridge.emit(wireMessage("M1", chat: ana, text: "Consegue me mandar o orçamento revisado até amanhã?", sentAt: "2026-12-02T12:12:00.000Z"))
        try await harness.waitForDecisions(1)
        harness.bridge.setHistory(grupo, [
            wireMessage("G0", chat: grupo, chatName: "Grupo Produção", isGroup: true, sender: thiago, senderName: "Thiago", text: "mensagem de ontem", sentAt: "2026-12-01T20:00:00.000Z"),
            wireMessage("G1", chat: grupo, chatName: "Grupo Produção", isGroup: true, sender: thiago, senderName: "Thiago", text: "Subi o layout novo no staging, dá uma olhada", sentAt: "2026-12-02T12:40:00.000Z"),
            wireMessage("G2", chat: grupo, chatName: "Grupo Produção", isGroup: true, sender: ana, senderName: "Ana", text: "segredo de quem não é escutado", sentAt: "2026-12-02T12:41:00.000Z"),
        ])
        harness.bridge.setHistory(ana, [
            wireMessage("M1", chat: ana, text: "Consegue me mandar o orçamento revisado até amanhã?", sentAt: "2026-12-02T12:12:00.000Z"),
        ])
        let stateBefore = try await harness.dump()
        let draft = try #require(await harness.snapshot().agents.first)

        // Abrir a tela não chama o modelo: o Helper só diz quantas mensagens ainda não têm prévia.
        let opened = result(await harness.service.handle(.previewRules(draft, refresh: false)))
        #expect(opened == PreviewResult(items: [], total: 2, pending: 2))
        #expect(harness.provider.requests.count == 1)

        // O botão "Atualizar prévia" chama, uma vez por mensagem.
        let first = items(await harness.service.handle(.previewRules(draft, refresh: true)))
        #expect(first.map(\.message?.id) == ["M1", "G1"])
        #expect(first.map(\.verdict) == [.task, .task])
        #expect(first.map(\.detail) == ["Loja · “Enviar orçamento revisado” · amanhã", "Loja · “Enviar orçamento revisado” · amanhã"])
        #expect(harness.provider.requests.count == 3)
        #expect(!harness.provider.requests.contains { $0.user.contains("segredo") })
        // A de ontem não é item da prévia, mas é conversa anterior da mensagem do Thiago.
        #expect(harness.provider.requests.filter { $0.user.contains("mensagem de ontem") }.count == 1)

        // O mesmo rascunho não chama o modelo de novo, com ou sem o botão: está tudo no cache.
        #expect(items(await harness.service.handle(.previewRules(draft, refresh: true))) == first)
        #expect(result(await harness.service.handle(.previewRules(draft, refresh: false))) == PreviewResult(items: first))
        #expect(harness.provider.requests.count == 3)

        // Mudou só o filtro: o que já foi decidido continua valendo, sem custo.
        var narrowed = draft
        narrowed.filters = [.chat(ana)]
        let kept = result(await harness.service.handle(.previewRules(narrowed, refresh: false)))
        #expect(kept.items.map(\.message?.id) == ["M1"] && kept.pending == 0)
        #expect(harness.provider.requests.count == 3)

        // Mudou uma regra no rascunho: nada é chamado sozinho, as duas mensagens ficam sem prévia.
        var changed = draft
        changed.rules = [Rule(kind: .ignore, text: "Ignore tudo o que não tiver prazo em dia útil.")]
        #expect(result(await harness.service.handle(.previewRules(changed, refresh: false))) == PreviewResult(items: [], total: 2, pending: 2))
        #expect(harness.provider.requests.count == 3)
        // Com o botão, a prévia roda de novo e a decisão muda.
        let second = items(await harness.service.handle(.previewRules(changed, refresh: true)))
        #expect(second.map(\.verdict) == [.ignored, .ignored])
        #expect(second.map(\.detail) == ["conversa casual", "conversa casual"])
        #expect(harness.provider.requests.count == 5)
        #expect(harness.provider.requests.last?.system.contains("Ignore tudo o que não tiver prazo em dia útil.") == true)

        // Nada foi gravado: nem o rascunho, nem mensagem, evento, decisão ou tarefa.
        #expect(try await harness.dump() == stateBefore)
        #expect(await harness.snapshot().agents.first == draft)
        #expect(try await harness.decisions().count == 1)
        #expect(try await harness.database.messages.count() == 1)
        await harness.stop()
    }

    @Test("Conversa ligada só no rascunho entra na prévia; bloqueada sai")
    func draftFiltersApply() async throws {
        let harness = try WhatsAppHarness([.json(Outputs.ignored)])
        try await harness.start()
        let carlos = "5511900000077@s.whatsapp.net"
        harness.bridge.setHistory(carlos, [wireMessage("C1", chat: carlos, chatName: "Carlos", senderName: "Carlos", text: "Preciso do pedido até sexta", sentAt: "2026-12-02T12:30:00.000Z")])
        harness.bridge.setHistory(ana, [wireMessage("A1", chat: ana, text: "bloqueada no rascunho", sentAt: "2026-12-02T12:31:00.000Z")])

        var draft = try #require(await harness.snapshot().agents.first)
        draft.filters = [.chat(carlos), .chat(ana), .never(ana)]
        let preview = items(await harness.service.handle(.previewRules(draft, refresh: true)))
        #expect(preview.map(\.message?.id) == ["C1"])
        #expect(harness.provider.requests.count == 1)
        #expect(try await harness.database.messages.count() == 0)
        await harness.stop()
    }

    @Test("Falha do modelo aparece no item e não fica em cache; sem mensagens, prévia vazia")
    func failuresAndEmpty() async throws {
        let harness = try WhatsAppHarness([.failure(.missingKey(.anthropic)), .json(Outputs.ignored)])
        try await harness.start()
        let draft = try #require(await harness.snapshot().agents.first)
        #expect(items(await harness.service.handle(.previewRules(draft, refresh: true))).isEmpty)
        #expect(harness.provider.requests.isEmpty)

        harness.bridge.setHistory(ana, [wireMessage("A1", chat: ana, text: "Bom dia!", sentAt: "2026-12-02T12:31:00.000Z")])
        let failed = items(await harness.service.handle(.previewRules(draft, refresh: true)))
        #expect(failed.map(\.verdict) == [.failed])
        #expect(failed.first?.detail.contains("chave de API") == true)
        // A falha não fica guardada: sem o botão, a mensagem volta a contar como sem prévia.
        #expect(result(await harness.service.handle(.previewRules(draft, refresh: false))) == PreviewResult(items: [], total: 1, pending: 1))
        let retried = items(await harness.service.handle(.previewRules(draft, refresh: true)))
        #expect(retried.map(\.verdict) == [.ignored])

        var foreign = draft
        foreign.model = ModelRef(provider: .openai, model: "gpt")
        #expect(failureMessage(await harness.service.handle(.previewRules(foreign, refresh: true))) != nil)
        await harness.stop()
    }
}
