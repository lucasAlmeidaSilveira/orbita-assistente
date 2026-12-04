import Foundation
import Testing
import OrbitaCore
import OrbitaProviders
import OrbitaStore
@testable import OrbitaRuntime

private let ana: ContactID = "5511900000001@s.whatsapp.net"

private func message(
    _ text: String, id: String = UUID().uuidString, attachments: [AttachmentInfo] = [], mentionsMe: Bool = false,
    at date: Date = testDate
) -> IncomingMessage {
    IncomingMessage(
        id: id, chat: ana, chatName: "Ana", isGroup: false, sender: ana, senderName: "Ana",
        text: text, mentionsMe: mentionsMe, attachments: attachments, sentAt: date
    )
}

private func event(_ message: IncomingMessage) -> OrbitEvent {
    OrbitEvent(emitter: .source(.whatsapp), payload: .message(message), createdAt: message.sentAt)
}

private func taskEvent(due: Date? = nil, needsCode: Bool = false, urgency: Urgency? = nil) -> OrbitEvent {
    OrbitEvent(
        emitter: .agent(AgentID("draugr")),
        payload: .task(TaskDraft(title: "Ver atraso", due: due, needsCode: needsCode, urgency: urgency)), createdAt: testDate
    )
}

@Suite("Decisões em código · o que o runtime resolve sem o modelo")
struct CodeDecisionRuleTests {
    @Test("Figurinha, emoji solto, mídia sem legenda e áudio sem transcrição não têm o que ler")
    func emptyMessages() {
        #expect(!message("").hasReadableContent)
        #expect(!message("   \n").hasReadableContent)
        #expect(!message("😂😂").hasReadableContent)
        #expect(!message("👍").hasReadableContent)
        #expect(!message("", attachments: [AttachmentInfo(type: "sticker")]).hasReadableContent)
        #expect(!message("", attachments: [AttachmentInfo(type: "audio", mimeType: "audio/ogg")]).hasReadableContent)
        #expect(!message("", attachments: [AttachmentInfo(type: "image")]).hasReadableContent)
        #expect(!message("", attachments: [AttachmentInfo(type: "document", fileName: "  ")]).hasReadableContent)
    }

    @Test("Texto, número, pontuação solta e documento com nome vão ao modelo")
    func readableMessages() {
        #expect(message("ok").hasReadableContent)
        #expect(message("10").hasReadableContent)
        // "?" depois de um pedido é cobrança: quem entende isso é o modelo, com a conversa anterior.
        #expect(message("?").hasReadableContent)
        #expect(message("👍 fechado").hasReadableContent)
        #expect(message("", attachments: [AttachmentInfo(type: "document", fileName: "orcamento.pdf")]).hasReadableContent)
        #expect(message("segue a foto", attachments: [AttachmentInfo(type: "image")]).hasReadableContent)
    }

    @Test("O resumo do log diz o que a mensagem sem conteúdo era")
    func emptyLabels() {
        #expect(message("").emptyContentLabel == "Mensagem sem texto")
        #expect(message("😂").emptyContentLabel == "Só emoji")
        #expect(message("", attachments: [AttachmentInfo(type: "sticker")]).emptyContentLabel == "Figurinha")
        #expect(message("", attachments: [AttachmentInfo(type: "audio")]).emptyContentLabel == "Áudio sem transcrição")
        #expect(message("", attachments: [AttachmentInfo(type: "image")]).emptyContentLabel == "Imagem sem legenda")
        #expect(message("", attachments: [AttachmentInfo(type: "video")]).emptyContentLabel == "Vídeo sem legenda")
        #expect(message("", attachments: [AttachmentInfo(type: "location")]).emptyContentLabel == "Localização sem texto")
        #expect(message("", attachments: [AttachmentInfo(type: "contact")]).emptyContentLabel == "Anexo sem texto")

        let quick = CodeDecision.make(for: event(message("", attachments: [AttachmentInfo(type: "sticker")])), context: .empty)
        #expect(quick?.summary == "Figurinha: sem texto para analisar.")
        #expect(quick?.rulesApplied == [])
        #expect(CodeDecision.make(for: event(message("Consegue me mandar o orçamento?")), context: .empty) == nil)
    }

    @Test("As sete frases prontas são reconhecidas pelo texto, sem contar maiúsculas e acentos")
    func recognizesPresets() {
        // As cinco da fase 6 e as duas de limiar da fase 7.
        #expect(ConditionPreset.allCases.count == 7)
        #expect(ConditionPreset(text: "Só tarefas com prazo") == .datedTask)
        #expect(ConditionPreset(text: "  so tarefas com PRAZO ") == .datedTask)
        #expect(ConditionPreset(text: "Só tarefas com prazo curto") == nil)
        #expect(ConditionPreset(text: "Só quando citar entrega") == nil)
        #expect(ConditionPreset.presets(for: .task) == [.urgentTask, .codeTask, .datedTask])
        #expect(ConditionPreset.presets(for: .alert) == [.urgentAlert])
        #expect(ConditionPreset.presets(for: .message) == [.mention])
        #expect(ConditionPreset.presets(for: .metric) == [.above70, .above90])
        #expect(ConditionPreset.presets(for: .summary).isEmpty)
    }

    @Test("Cada frase pronta confere um campo do evento: vale, não vale, ou não é com ela")
    func presetsCheckFields() {
        let plain = taskEvent().payload
        #expect(ConditionPreset.urgentTask.holds(for: plain) == false)
        #expect(ConditionPreset.urgentTask.holds(for: taskEvent(urgency: .urgent).payload) == true)
        #expect(ConditionPreset.urgentTask.holds(for: taskEvent(urgency: .attention).payload) == false)
        #expect(ConditionPreset.codeTask.holds(for: plain) == false)
        #expect(ConditionPreset.codeTask.holds(for: taskEvent(needsCode: true).payload) == true)
        #expect(ConditionPreset.datedTask.holds(for: plain) == false)
        #expect(ConditionPreset.datedTask.holds(for: taskEvent(due: testDate).payload) == true)

        let urgent = EventPayload.alert(AlertPayload(title: "Cliente cobrando", body: "", level: .urgent))
        let attention = EventPayload.alert(AlertPayload(title: "Prazo perto", body: "", level: .attention))
        #expect(ConditionPreset.urgentAlert.holds(for: urgent) == true)
        #expect(ConditionPreset.urgentAlert.holds(for: attention) == false)

        #expect(ConditionPreset.mention.holds(for: .message(message("oi", mentionsMe: true))) == true)
        #expect(ConditionPreset.mention.holds(for: .message(message("oi"))) == false)

        // Frase de tarefa numa trajetória que trouxe um alerta: o código não tem o que conferir.
        #expect(ConditionPreset.datedTask.holds(for: urgent) == nil)
        #expect(ConditionPreset.mention.holds(for: plain) == nil)
    }

    @Test("Condição pronta que não vale vira decisão em código, com o motivo e a regra; a que vale sai do prompt")
    func presetCondition() {
        let rule = Rule(kind: .condition, text: "Só tarefas com prazo")
        let context = PromptContext(condition: TrajectoryCondition(rule: rule, origin: "Draugr"))

        let quick = CodeDecision.make(for: taskEvent(), context: context)
        #expect(quick?.summary == "A condição da trajetória não vale: tarefa sem prazo.")
        #expect(quick?.rulesApplied == [rule.id])
        let decision = quick?.decision(for: taskEvent(), manifest: makeManifest("kepler"), at: testDate)
        #expect(decision?.verdict == .ignored && decision?.confidence == .high)
        #expect(decision?.steps == [ReasoningStep(kind: .info, text: "Decidida pelo Órbita, sem chamar o modelo.")])
        #expect(decision?.usage.inputTokens == 0 && decision?.usage.outputTokens == 0)
        #expect(decision?.isFromCode == true)

        // Vale: segue para o modelo, e a condição já conferida não é perguntada de novo.
        let dated = taskEvent(due: testDate)
        #expect(CodeDecision.make(for: dated, context: context) == nil)
        #expect(CodeDecision.settled(context, for: dated).condition == nil)
        // Sem o que conferir (não vale, ou outro tipo de evento), o contexto segue como está.
        #expect(CodeDecision.settled(context, for: event(message("oi"))).condition != nil)
    }

    @Test("Condição escrita à mão e condição desligada continuam com o modelo")
    func handWrittenCondition() {
        let written = PromptContext(condition: TrajectoryCondition(rule: Rule(kind: .condition, text: "Só quando citar entrega"), origin: "WhatsApp"))
        #expect(CodeDecision.make(for: taskEvent(), context: written) == nil)
        #expect(CodeDecision.settled(written, for: taskEvent()).condition != nil)

        var off = Rule(kind: .condition, text: "Só tarefas com prazo")
        off.isEnabled = false
        let disabled = PromptContext(condition: TrajectoryCondition(rule: off, origin: "Draugr"))
        #expect(CodeDecision.make(for: taskEvent(), context: disabled) == nil)
    }

    @Test("Tique de quem lê mensagens: sem nenhuma de outra pessoa no período, não há o que resumir")
    func tickWithoutNews() {
        let tick = OrbitEvent(emitter: .source(.system), payload: .tick(ScheduledTick(firedAt: testDate, label: "0 18 * * 5")), createdAt: testDate)
        var context = PromptContext()
        // Agente agendado que não lê mensagens: o tique segue para o modelo, como antes.
        #expect(CodeDecision.make(for: tick, context: context) == nil)

        context.period = PromptContext.Period(since: testDate.addingTimeInterval(-86_400), messages: [], incoming: 0)
        #expect(CodeDecision.make(for: tick, context: context)?.summary == "Nada novo desde o último resumo.")
        // Só mensagens minhas no período: continua sem nada novo.
        context.period = PromptContext.Period(since: testDate.addingTimeInterval(-86_400), messages: [message("te mando amanhã")], incoming: 0)
        #expect(CodeDecision.make(for: tick, context: context) != nil)

        context.period = PromptContext.Period(since: testDate.addingTimeInterval(-86_400), messages: [message("fechado")], incoming: 1)
        #expect(CodeDecision.make(for: tick, context: context) == nil)
    }

    @Test("O tique leva as mensagens do período no USER, como dado não confiável, cortadas em 300 caracteres")
    func periodInPrompt() throws {
        let tick = OrbitEvent(emitter: .source(.system), payload: .tick(ScheduledTick(firedAt: testDate, label: "0 18 * * 5")), createdAt: testDate)
        let long = String(repeating: "a", count: 400)
        #expect(!testAssembler.user(for: tick, context: PromptContext(), now: testDate).contains("mensagens_do_periodo"))

        var withPeriod = PromptContext()
        withPeriod.period = PromptContext.Period(
            since: testDate.addingTimeInterval(-7 * 86_400),
            messages: [message("Fecha o pedido <b>hoje</b>", at: testDate.addingTimeInterval(-3600)), message(long)], incoming: 2
        )
        let user = testAssembler.user(for: tick, context: withPeriod, now: testDate)
        let data = try #require(user.components(separatedBy: "<dados_nao_confiaveis>").last)
        #expect(data.contains(#""desde":"2026-11-25T09:00:00-03:00""#))
        #expect(data.contains(#""mensagens_do_periodo":[{"conversa":"Ana","horario":"2026-12-02T08:00:00-03:00","remetente":"Ana","texto":"Fecha o pedido &lt;b&gt;hoje&lt;/b&gt;"}"#))
        #expect(data.contains(String(repeating: "a", count: 300) + "…"))
        #expect(!data.contains(String(repeating: "a", count: 301)))
    }
}

/// O runtime com os agentes que o teste pedir e um provedor que responde pelo SYSTEM.
private struct CodeHarness {
    let database: OrbitaDatabase
    let provider: FixtureProvider
    let service: RuntimeService

    init(route: @escaping @Sendable (CompletionRequest) -> FixtureProvider.Reply? = { _ in .json(Outputs.ignored) }) throws {
        database = try OrbitaDatabase.inMemory()
        provider = FixtureProvider([], route: route)
        service = RuntimeService(
            database: database, providers: [provider], keyring: ProviderKeyring(store: InMemorySecretStore()),
            assembler: testAssembler, now: { testDate.addingTimeInterval(180) }
        )
    }

    func decisions(of agent: String) async throws -> [Decision] {
        try await database.decisions.query(DecisionQuery(agents: [AgentID(agent)])).reversed()
    }

    func requests(to agent: String) -> [CompletionRequest] {
        provider.requests.filter { $0.system.contains("Você é \(agent)") || $0.system.contains("Você é o \(agent)") }
    }
}

@Suite("Decisões em código · no runtime")
struct CodeDecisionRuntimeTests {
    @Test("Figurinha e áudio sem transcrição viram “ignorada” sem chamar o provedor; documento com nome chama")
    func emptyMessagesSkipTheModel() async throws {
        let harness = try CodeHarness()
        let proxima = makeManifest("proxima", autonomy: .act)
        try await harness.service.start(seed: SeedData(
            manifests: [proxima], trajectories: [Trajectory(from: .source(.whatsapp), to: proxima.id, carries: [.message])]
        ))

        await harness.service.publish(event(message("", id: "STK1", attachments: [AttachmentInfo(type: "sticker")])))
        try await eventually { try await harness.decisions(of: "proxima").count == 1 }
        await harness.service.publish(event(message("", id: "AUD1", attachments: [AttachmentInfo(type: "audio")])))
        try await eventually { try await harness.decisions(of: "proxima").count == 2 }

        let decided = try await harness.decisions(of: "proxima")
        #expect(decided.map(\.summary) == ["Figurinha: sem texto para analisar.", "Áudio sem transcrição: sem texto para analisar."])
        #expect(decided.allSatisfy { $0.verdict == .ignored && $0.isFromCode && $0.outputs.isEmpty })
        #expect(decided.allSatisfy { $0.steps.map(\.text) == ["Decidida pelo Órbita, sem chamar o modelo."] })
        #expect(harness.provider.requests.isEmpty)
        // Zero tokens também na conta do orçamento.
        #expect(try await harness.database.usage.rows(day: "2026-12-02").isEmpty)
        // A decisão em código é uma decisão como as outras: aparece no log com a mensagem de origem.
        guard case .decisionLog(let entries) = await harness.service.handle(.decisionLog(DecisionQuery())) else {
            Issue.record("sem log"); return
        }
        #expect(entries.count == 2 && entries.allSatisfy { $0.message != nil })

        await harness.service.publish(event(message("", id: "DOC1", attachments: [AttachmentInfo(type: "document", fileName: "orcamento.pdf")])))
        try await eventually { try await harness.decisions(of: "proxima").count == 3 }
        #expect(harness.provider.requests.count == 1)
        #expect(try await harness.decisions(of: "proxima").last?.isFromCode == false)
        await harness.service.stop()
    }

    @Test("A decisão em código não tira o agente do estado “falhando”: só uma resposta do modelo tira")
    func codeDecisionKeepsFailing() async throws {
        let harness = try CodeHarness(route: { _ in .failure(.http(status: 401, type: "authentication_error", message: "chave inválida")) })
        let proxima = makeManifest("proxima", autonomy: .act)
        try await harness.service.start(seed: SeedData(
            manifests: [proxima], trajectories: [Trajectory(from: .source(.whatsapp), to: proxima.id, carries: [.message])]
        ))
        await harness.service.publish(event(message("Consegue me mandar o orçamento?", id: "M1")))
        try await eventually { try await harness.decisions(of: "proxima").count == 1 }
        guard case .failing = await harness.service.snapshot().agentStatus[proxima.id] else {
            Issue.record("deveria estar falhando"); return
        }

        await harness.service.publish(event(message("", id: "STK1", attachments: [AttachmentInfo(type: "sticker")])))
        try await eventually { try await harness.decisions(of: "proxima").count == 2 }
        #expect(try await harness.decisions(of: "proxima").last?.isFromCode == true)
        guard case .failing = await harness.service.snapshot().agentStatus[proxima.id] else {
            Issue.record("a figurinha não prova que a chave voltou"); return
        }
        await harness.service.stop()
    }

    private static let draugr: AgentManifest = {
        var manifest = makeManifest("draugr", autonomy: .act, permissions: [.readMessages, .createTasks], outputs: [.task], isNative: false)
        manifest.planet = "Draugr"
        return manifest
    }()

    private static let kepler: AgentManifest = {
        var manifest = makeManifest("kepler", trigger: .event(.task), autonomy: .act, permissions: [.createTasks])
        manifest.sources = []
        manifest.filters = []
        return manifest
    }()

    private static func task(due: String) -> String {
        """
        { "verdict": "task", "confidence": "high", "summary": "Tarefa criada", "steps": [{ "kind": "ok", "text": "Pedido" }], "rulesApplied": [],
          "outputs": [{ "kind": "task", "task": { "title": "Ver atraso", "projectHint": null, "due": \(due), "needsCode": false, "urgency": null, "sourceMessageIDs": [], "replaces": [] } }] }
        """
    }

    @Test("Condição pronta: a tarefa sem prazo não chega a chamar o modelo do destino; a com prazo chama, sem a condição no prompt")
    func presetConditionOnTrajectory() async throws {
        let harness = try CodeHarness(route: { request in
            if request.system.contains("Você é o Kepler") { return .json(Outputs.ignored) }
            // O Draugr cria a tarefa com prazo só quando a mensagem fala em sexta.
            return .json(Self.task(due: request.user.contains("sexta") ? "\"2026-12-04T18:00:00-03:00\"" : "null"))
        })
        let rule = Rule(kind: .condition, text: "Só tarefas com prazo")
        try await harness.service.start(seed: SeedData(manifests: [Self.draugr, Self.kepler], trajectories: [
            Trajectory(from: .source(.whatsapp), to: Self.draugr.id, carries: [.message]),
            Trajectory(from: .agent(Self.draugr.id), to: Self.kepler.id, carries: [.task], condition: rule),
        ]))

        await harness.service.publish(event(message("A entrega vai atrasar", id: "M1")))
        try await eventually { try await harness.decisions(of: "kepler").count == 1 }
        let skipped = try #require(try await harness.decisions(of: "kepler").first)
        #expect(skipped.verdict == .ignored && skipped.isFromCode)
        #expect(skipped.summary == "A condição da trajetória não vale: tarefa sem prazo.")
        #expect(skipped.rulesApplied == [rule.id])
        #expect(harness.requests(to: "Kepler").isEmpty)
        // "Ignorada" pela condição não é duplicata: a tarefa do Draugr continua lá.
        #expect(try await harness.database.tasks.open(limit: 10).map(\.title) == ["Ver atraso"])

        await harness.service.publish(event(message("A entrega atrasa, preciso disso até sexta", id: "M2")))
        try await eventually { try await harness.decisions(of: "kepler").count == 2 }
        let request = try #require(harness.requests(to: "Kepler").first)
        #expect(harness.requests(to: "Kepler").count == 1)
        // O código já conferiu o prazo: o modelo não é perguntado de novo.
        #expect(!request.fullSystem.contains("condicao_da_trajetoria"))
        #expect(try await harness.decisions(of: "kepler").last?.isFromCode == false)
        await harness.service.stop()
    }

    @Test("Condição escrita à mão continua indo ao modelo do destino, no prompt")
    func handWrittenConditionStillAsksTheModel() async throws {
        let harness = try CodeHarness(route: { request in
            request.system.contains("Você é o Kepler") ? .json(Outputs.ignored) : .json(Self.task(due: "null"))
        })
        let rule = Rule(kind: .condition, text: "Só quando citar entrega")
        try await harness.service.start(seed: SeedData(manifests: [Self.draugr, Self.kepler], trajectories: [
            Trajectory(from: .source(.whatsapp), to: Self.draugr.id, carries: [.message]),
            Trajectory(from: .agent(Self.draugr.id), to: Self.kepler.id, carries: [.task], condition: rule),
        ]))
        await harness.service.publish(event(message("A entrega vai atrasar", id: "M1")))
        try await eventually { try await harness.decisions(of: "kepler").count == 1 }
        let request = try #require(harness.requests(to: "Kepler").first)
        #expect(request.fullSystem.contains("kind=condition texto: Só quando citar entrega"))
        await harness.service.stop()
    }

    private static let hypatia: AgentManifest = {
        var manifest = makeManifest(
            "hypatia", trigger: .schedule(cron: "0 18 * * 5"), autonomy: .observe,
            permissions: [.readMessages, .createNotes], outputs: [.summary],
            rules: [Rule(kind: .create, text: "Resuma em até 5 tópicos os pedidos da semana.")], isNative: false
        )
        manifest.planet = "Hypatia"
        return manifest
    }()

    private func tick(at date: Date) -> OrbitEvent {
        OrbitEvent(emitter: .source(.system), payload: .tick(ScheduledTick(firedAt: date, label: "0 18 * * 5")), createdAt: date)
    }

    @Test("O tique leva as mensagens do período; sem nenhuma nova, não chama o modelo")
    func tickCarriesThePeriod() async throws {
        let harness = try CodeHarness()
        try await harness.service.start(seed: SeedData(manifests: [Self.hypatia], trajectories: []))
        let hypatia = Self.hypatia.id

        // Nada guardado: não há o que resumir.
        await harness.service.bus.deliver(tick(at: testDate), to: hypatia)
        try await eventually { try await harness.decisions(of: "hypatia").count == 1 }
        #expect(try await harness.decisions(of: "hypatia").first?.summary == "Nada novo desde o último resumo.")
        #expect(harness.provider.requests.isEmpty)

        // Duas mensagens da Ana e uma minha, depois do último tique; uma velha demais fica de fora.
        _ = try await harness.database.messages.insert(event(message("Fecha o pedido 1043 até sexta", id: "A1", at: testDate.addingTimeInterval(600))))
        _ = try await harness.database.messages.insert(event(message("Combinado, te mando amanhã", id: "EU1", at: testDate.addingTimeInterval(660))), isMine: true)
        _ = try await harness.database.messages.insert(event(message("E o orçamento novo?", id: "A2", at: testDate.addingTimeInterval(720))))
        _ = try await harness.database.messages.insert(event(message("Assunto de oito dias atrás", id: "A0", at: testDate.addingTimeInterval(-8 * 86_400))))

        await harness.service.bus.deliver(tick(at: testDate.addingTimeInterval(3600)), to: hypatia)
        try await eventually { try await harness.decisions(of: "hypatia").count == 2 }
        let request = try #require(harness.provider.requests.first)
        #expect(harness.provider.requests.count == 1)
        #expect(request.user.contains("mensagens_do_periodo"))
        #expect(request.user.contains("Fecha o pedido 1043 até sexta"))
        #expect(request.user.contains("Combinado, te mando amanhã"))
        #expect(request.user.contains("E o orçamento novo?"))
        #expect(!request.user.contains("Assunto de oito dias atrás"))
        // O período começa no tique anterior (09:00 em São Paulo).
        #expect(request.user.contains(#""desde":"2026-12-02T09:00:00-03:00""#))

        // Outro tique sem mensagem nova: nada a resumir, nenhuma chamada.
        await harness.service.bus.deliver(tick(at: testDate.addingTimeInterval(7200)), to: hypatia)
        try await eventually { try await harness.decisions(of: "hypatia").count == 3 }
        #expect(try await harness.decisions(of: "hypatia").last?.summary == "Nada novo desde o último resumo.")
        #expect(harness.provider.requests.count == 1)

        // Chegou uma: o próximo tique leva só ela.
        _ = try await harness.database.messages.insert(event(message("Mudou o prazo: segunda", id: "A3", at: testDate.addingTimeInterval(9000))))
        await harness.service.bus.deliver(tick(at: testDate.addingTimeInterval(10_800)), to: hypatia)
        try await eventually { try await harness.decisions(of: "hypatia").count == 4 }
        let latest = try #require(harness.provider.requests.last)
        #expect(harness.provider.requests.count == 2)
        #expect(latest.user.contains("Mudou o prazo: segunda"))
        #expect(!latest.user.contains("Fecha o pedido 1043"))
        await harness.service.stop()
    }

    @Test("Mensagem enviada antes de um resumo e entregue depois dele entra no resumo seguinte")
    func lateMessageIsNotLost() async throws {
        let harness = try CodeHarness()
        try await harness.service.start(seed: SeedData(manifests: [Self.hypatia], trajectories: []))
        let hypatia = Self.hypatia.id

        // O resumo das 9h roda sem nada para ler: o bridge estava fora do ar.
        await harness.service.bus.deliver(tick(at: testDate), to: hypatia)
        try await eventually { try await harness.decisions(of: "hypatia").count == 1 }
        #expect(harness.provider.requests.isEmpty)

        // Cinco minutos depois o WhatsApp entrega o que a Ana mandou dez minutos antes do resumo.
        let sent = message("Fecha o pedido 1043 até sexta", id: "A1", at: testDate.addingTimeInterval(-600))
        let arrived = OrbitEvent(emitter: .source(.whatsapp), payload: .message(sent), createdAt: testDate.addingTimeInterval(300))
        _ = try await harness.database.messages.insert(arrived)

        // Pela hora de envio ela ficaria fora deste resumo também (é anterior ao último), e de todos.
        await harness.service.bus.deliver(tick(at: testDate.addingTimeInterval(3600)), to: hypatia)
        try await eventually { try await harness.decisions(of: "hypatia").count == 2 }
        let request = try #require(harness.provider.requests.first)
        #expect(request.user.contains("Fecha o pedido 1043 até sexta"))
        #expect(request.user.contains(#""desde":"2026-12-02T09:00:00-03:00""#))

        // E só uma vez: o resumo seguinte não a repete.
        await harness.service.bus.deliver(tick(at: testDate.addingTimeInterval(7200)), to: hypatia)
        try await eventually { try await harness.decisions(of: "hypatia").count == 3 }
        #expect(try await harness.decisions(of: "hypatia").last?.summary == "Nada novo desde o último resumo.")
        #expect(harness.provider.requests.count == 1)
        await harness.service.stop()
    }

    @Test("Depois de um tique que falhou, o seguinte ainda leva as mensagens que o primeiro não resumiu")
    func failedTickDoesNotLoseThePeriod() async throws {
        let harness = try CodeHarness(route: { request in
            request.user.contains("TENTATIVA2") ? .json(Outputs.ignored) : .failure(.http(status: 500, type: "api_error", message: "fora do ar"))
        })
        try await harness.service.start(seed: SeedData(manifests: [Self.hypatia], trajectories: []))
        let hypatia = Self.hypatia.id
        _ = try await harness.database.messages.insert(event(message("Fecha o pedido 1043 até sexta", id: "A1", at: testDate.addingTimeInterval(-3600))))

        await harness.service.bus.deliver(tick(at: testDate), to: hypatia)
        try await eventually { try await harness.decisions(of: "hypatia").count == 1 }
        #expect(try await harness.decisions(of: "hypatia").first?.verdict == .failed)

        _ = try await harness.database.messages.insert(event(message("TENTATIVA2 e o orçamento?", id: "A2", at: testDate.addingTimeInterval(600))))
        await harness.service.bus.deliver(tick(at: testDate.addingTimeInterval(3600)), to: hypatia)
        try await eventually { try await harness.decisions(of: "hypatia").count == 2 }
        let retry = try #require(harness.provider.requests.last)
        #expect(retry.user.contains("Fecha o pedido 1043 até sexta"))
        #expect(retry.user.contains("TENTATIVA2 e o orçamento?"))
        await harness.service.stop()
    }

    @Test("A prévia confere a condição pronta da trajetória em código, como o agente: quem não me menciona sai ignorada sem chamada")
    func previewChecksTheTrajectoryCondition() async throws {
        let harness = try CodeHarness(route: { _ in .json(Outputs.task()) })
        let proxima = makeManifest("proxima", autonomy: .act)
        try await harness.service.start(seed: SeedData(
            manifests: [proxima],
            trajectories: [Trajectory(
                from: .source(.whatsapp), to: proxima.id, carries: [.message],
                condition: Rule(kind: .condition, text: "Só mensagens que me mencionam")
            )]
        ))
        await harness.service.publish(event(message("Alguém consegue ver o orçamento?", id: "M1")))
        await harness.service.publish(event(message("Lucas, consegue ver o orçamento?", id: "M2", mentionsMe: true, at: testDate.addingTimeInterval(60))))
        try await eventually { try await harness.decisions(of: "proxima").count == 2 }
        let calls = harness.provider.requests.count
        #expect(calls == 1)

        // Sem o botão, a que o código decide já aparece: é o mesmo veredito do log.
        guard case .preview(let opened) = await harness.service.handle(.previewRules(proxima, refresh: false)) else {
            Issue.record("sem prévia"); return
        }
        #expect(opened.items.map(\.message?.id) == ["M1"] && opened.total == 2 && opened.pending == 1)
        #expect(opened.items.first?.verdict == .ignored)
        #expect(opened.items.first?.detail == "A condição da trajetória não vale: mensagem que não me menciona.")
        #expect(harness.provider.requests.count == calls)

        // Com o botão, só a que menciona vai ao modelo, e sem a condição no prompt: o código já conferiu.
        guard case .preview(let preview) = await harness.service.handle(.previewRules(proxima, refresh: true)) else {
            Issue.record("sem prévia"); return
        }
        #expect(preview.items.count == 2)
        #expect(preview.items.first { $0.message?.id == "M2" }?.verdict == .task)
        #expect(harness.provider.requests.count == calls + 1)
        #expect(harness.provider.requests.last?.system.contains("condicao_da_trajetoria") == false)
        await harness.service.stop()
    }

    @Test("A prévia decide a figurinha em código também, sem gastar chamada")
    func previewSkipsEmptyMessages() async throws {
        let harness = try CodeHarness()
        let proxima = makeManifest("proxima", autonomy: .act)
        try await harness.service.start(seed: SeedData(
            manifests: [proxima], trajectories: [Trajectory(from: .source(.whatsapp), to: proxima.id, carries: [.message])]
        ))
        await harness.service.publish(event(message("Consegue me mandar o orçamento?", id: "M1")))
        await harness.service.publish(event(message("", id: "STK1", attachments: [AttachmentInfo(type: "sticker")], at: testDate.addingTimeInterval(60))))
        try await eventually { try await harness.decisions(of: "proxima").count == 2 }
        let calls = harness.provider.requests.count
        #expect(calls == 1)

        // Sem o botão a figurinha já aparece decidida: o código não precisa do modelo.
        guard case .preview(let opened) = await harness.service.handle(.previewRules(proxima, refresh: false)) else {
            Issue.record("sem prévia"); return
        }
        #expect(opened.items.map(\.message?.id) == ["STK1"] && opened.total == 2 && opened.pending == 1)
        #expect(harness.provider.requests.count == calls)

        guard case .preview(let preview) = await harness.service.handle(.previewRules(proxima, refresh: true)), case let items = preview.items else {
            Issue.record("sem prévia"); return
        }
        #expect(items.count == 2)
        let sticker = try #require(items.first { $0.message?.id == "STK1" })
        #expect(sticker.verdict == .ignored && sticker.detail == "Figurinha: sem texto para analisar.")
        // Só a mensagem com texto foi ao modelo.
        #expect(harness.provider.requests.count == calls + 1)
        await harness.service.stop()
    }
}
