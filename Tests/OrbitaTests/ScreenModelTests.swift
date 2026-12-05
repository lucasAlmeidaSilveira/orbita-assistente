import Foundation
import Testing
import OrbitaCore
import OrbitaDesign
@testable import Orbita

private let ana: ContactID = "5511900000001@s.whatsapp.net"
private let thiago: ContactID = "5511900000002@s.whatsapp.net"
private let marina: ContactID = "5511900000003@s.whatsapp.net"
private let producao: ContactID = "120363000000000001@g.us"
private let vip: ContactID = "120363000000000002@g.us"

@MainActor
private func manifest(_ id: AgentID, in client: DemoRuntimeClient) async -> AgentManifest? {
    guard case .snapshot(let snapshot) = await client.send(.snapshot) else { return nil }
    return snapshot.agents.first { $0.id == id }
}

@MainActor
@Suite("AgentConfigModel")
struct AgentConfigModelTests {
    private func loaded(_ sample: DemoSystem = .design, hub: UpdateHub? = nil) async -> (AgentConfigModel, DemoRuntimeClient) {
        let client = DemoRuntimeClient(sample: sample)
        let model = AgentConfigModel(agent: sample.agents[0], client: client, hub: hub, previewDelay: .milliseconds(10), dismissals: .inMemory())
        await model.load()
        return (model, client)
    }

    @Test("Carrega conexão, conversas, projetos, privacidade e a prévia de hoje")
    func loads() async {
        let (model, _) = await loaded()
        #expect(model.status.state == .connected)
        #expect(model.maskedNumber == "+55 11 •••• ••42")
        #expect(model.listeningCount == 4)
        #expect(model.contacts.map(\.name) == ["Ana", "Grupo Produção", "Clientes VIP", "Thiago", "Família"])
        #expect(model.sendersLabel(of: producao) == "Só Thiago e Ana")
        #expect(model.sendersLabel(of: vip) == "Tudo")
        #expect(model.project(of: ana)?.name == "Loja")
        #expect(model.projects.map(\.name) == ["Loja", "Site novo"])
        #expect(model.retentionDays == 7)
        #expect(model.preview.count == 5)
        #expect(model.previewTasks == 3)
        #expect(model.previewIgnored == 2)
        #expect(model.previewPending == 0 && model.previewPendingText == nil)
        #expect(!model.hasChanges)

        model.tab = .people
        #expect(model.contacts.map(\.name) == ["Ana", "Thiago", "Marina", "Carlos (fornecedor)"])
        model.tab = .blocked
        #expect(model.contacts.map(\.name) == ["Família"])
        model.tab = .groups
        model.search = "vip"
        #expect(model.contacts.map(\.name) == ["Clientes VIP"])
    }

    @Test("Mudar uma regra deixa as mensagens sem prévia; atualizar mostra a decisão nova; descartar volta ao que estava")
    func previewFollowsTheDraft() async throws {
        let (model, client) = await loaded()
        let rule = try #require(model.rules(.ignore).first { $0.text == "O pedido é para outra pessoa" })

        model.removeRule(rule.id)
        #expect(model.changeCount == 1)
        // A regra mudou: nada roda sozinho, as cinco mensagens ficam sem prévia.
        await eventually { model.previewPending == 5 }
        #expect(model.preview.isEmpty)
        #expect(model.previewPendingText == "5 de 5 mensagens sem prévia")
        await model.refreshPreview()
        #expect(model.previewTasks == 4 && model.previewIgnored == 1)
        #expect(model.previewPending == 0)
        // Nada foi gravado: o agente no runtime continua com as seis regras.
        #expect(await manifest(proxima, in: client)?.rules.count == 6)

        model.sensitivity = .conservative
        #expect(model.changeCount == 2)
        await eventually { model.previewPending == 5 }
        await model.refreshPreview()
        #expect(model.preview.contains { $0.detail == "sem pedido explícito" })

        // As regras gravadas já tinham prévia: descartar não precisa do botão.
        model.discard()
        #expect(!model.hasChanges)
        #expect(model.sensitivity == .balanced)
        await eventually { model.previewTasks == 3 && model.previewIgnored == 2 }
        #expect(model.previewPending == 0)
        #expect(await manifest(proxima, in: client)?.rules.count == 6)
    }

    @Test("Salvar grava manifesto, projetos e privacidade de uma vez")
    func saves() async throws {
        let (model, client) = await loaded()
        model.addRule("  Áudios do Thiago sempre viram tarefa  ", kind: .create)
        model.addRule("   ", kind: .create)
        model.sensitivity = .attentive
        model.retentionDays = 3
        model.saveProject(Project(name: "Eventos", people: [thiago], signals: ["feira"]))
        let loja = try #require(model.projects.first { $0.name == "Loja" })
        model.removeProject(loja.id)
        #expect(model.changeCount == 5)

        await model.save()
        #expect(model.notice == nil)
        #expect(!model.hasChanges)

        let stored = try #require(await manifest(proxima, in: client))
        #expect(stored.rules.map(\.text).last == "Áudios do Thiago sempre viram tarefa")
        #expect(stored.rules.count == 7)
        #expect(stored.sensitivity == .attentive)
        guard case .projects(let projects) = await client.send(.projects) else { Issue.record("sem projetos"); return }
        #expect(projects.map(\.name) == ["Site novo", "Eventos"])
        guard case .privacy(let privacy) = await client.send(.privacy) else { Issue.record("sem privacidade"); return }
        #expect(privacy.retentionDays == 3)
        #expect(!privacy.transcribeAudio)
    }

    @Test("Projeto novo com pasta: depois de salvar, a tela fica com o que o Helper gravou")
    func savesProjectAsStored() async throws {
        let client = StagedClient(DemoRuntimeClient(sample: .design))
        client.detectedStack = "Swift (SwiftPM)"
        let model = AgentConfigModel(agent: DemoSystem.design.agents[0], client: client, previewDelay: .milliseconds(10), dismissals: .inMemory())
        await model.load()

        model.saveProject(Project(name: "Órbita", repositoryPath: "~/Dev/orbita"))
        #expect(model.changeCount == 1)
        await model.save()

        #expect(model.notice == nil)
        #expect(!model.hasChanges)
        #expect(client.writes == ["projeto"])
        let stored = try #require(model.projects.first { $0.name == "Órbita" })
        #expect(stored.stack == "Swift (SwiftPM)")
        #expect(stored.repositoryPath == "~/Dev/orbita")
    }

    @Test("Transcrever áudios: liga e grava quando o Mac transcreve")
    func turnsTranscriptionOn() async throws {
        let (model, client) = await loaded()
        #expect(model.transcription == .ready)
        #expect(!model.transcribeAudio)
        #expect(model.canToggleTranscription)
        #expect(model.transcriptionDetail == "Áudios das pessoas escutadas viram texto antes da análise")

        model.transcribeAudio = true
        #expect(model.changeCount == 1)
        await model.save()
        #expect(model.notice == nil)
        #expect(!model.hasChanges)
        guard case .privacy(let privacy) = await client.send(.privacy) else { Issue.record("sem privacidade"); return }
        #expect(privacy.transcribeAudio)
    }

    @Test("Transcrever áudios: sem permissão o toggle volta, o motivo aparece e o resto continua por salvar")
    func transcriptionRefused() async throws {
        var sample = DemoSystem.design
        sample.transcription = TranscriptionStatus(state: .needsPermission, reason: "O macOS ainda não perguntou.")
        let (model, client) = await loaded(sample)
        #expect(model.canToggleTranscription)
        #expect(model.transcriptionDetail.hasSuffix("· ao salvar, o macOS pede a permissão de fala"))

        model.transcribeAudio = true
        model.retentionDays = 3
        await model.save()
        #expect(model.notice == "O macOS ainda não perguntou.")
        #expect(!model.transcribeAudio)
        // O prazo de retenção não se perde: fica no rascunho para o próximo Salvar.
        #expect(model.retentionDays == 3)
        #expect(model.hasChanges)
        guard case .privacy(let kept) = await client.send(.privacy) else { Issue.record("sem privacidade"); return }
        #expect(kept == PrivacySettings())

        await model.save()
        #expect(model.notice == nil)
        guard case .privacy(let saved) = await client.send(.privacy) else { Issue.record("sem privacidade"); return }
        #expect(saved == PrivacySettings(retentionDays: 3, transcribeAudio: false))
    }

    @Test("Transcrever áudios: a linha diz por que não liga, e ligada sem permissão avisa que está parada")
    func transcriptionDetail() async throws {
        let denied = TranscriptionStatus(state: .denied, reason: "Permita o reconhecimento de fala.")
        let unavailable = TranscriptionStatus(state: .unavailable, reason: "Este Mac não tem reconhecimento local em português.")
        #expect(AgentConfigModel.transcriptionDetail(denied, isOn: false) == "Permita o reconhecimento de fala.")
        #expect(AgentConfigModel.transcriptionDetail(unavailable, isOn: false) == "Este Mac não tem reconhecimento local em português.")
        #expect(AgentConfigModel.transcriptionDetail(denied, isOn: true) == "Ligada, mas parada. Permita o reconhecimento de fala.")
        #expect(AgentConfigModel.transcriptionDetail(nil, isOn: false).hasPrefix("Áudios das pessoas escutadas"))
        #expect(AgentConfigModel.transcriptionDetail(.ready, isOn: true).hasPrefix("Áudios das pessoas escutadas"))
        #expect(!AgentConfigModel.canTurnOn(denied))
        #expect(!AgentConfigModel.canTurnOn(unavailable))
        #expect(AgentConfigModel.canTurnOn(nil))
        #expect(AgentConfigModel.canTurnOn(.ready))

        // Ligada e sem permissão: o toggle continua aceitando desligar.
        var sample = DemoSystem.design
        sample.privacy.transcribeAudio = true
        sample.transcription = denied
        let (model, _) = await loaded(sample)
        #expect(model.transcribeAudio)
        #expect(model.canToggleTranscription)
        model.transcribeAudio = false
        #expect(!model.canToggleTranscription)
        await model.save()
        #expect(model.notice == nil)
        #expect(!model.transcribeAudio)
    }

    @Test("Editar regra: texto vazio remove, texto igual não conta como alteração")
    func editsRules() async throws {
        let (model, _) = await loaded()
        let rule = try #require(model.rules(.create).first)
        model.updateRule(rule.id, text: rule.text)
        #expect(!model.hasChanges)
        model.updateRule(rule.id, text: "Alguém me pede algo, com ou sem prazo")
        #expect(model.changeCount == 1)
        #expect(model.rules(.create).first?.text == "Alguém me pede algo, com ou sem prazo")
        model.updateRule(rule.id, text: " ")
        #expect(model.rules(.create).count == 2)
    }

    @Test("Escutar, escolher pessoas do grupo e bloquear mexem só no rascunho")
    func listening() async {
        let (model, client) = await loaded()
        model.setListening(marina, true)
        #expect(model.isListening(marina))
        #expect(model.listeningCount == 5)

        model.setSenders(of: producao, nil)
        #expect(model.sendersLabel(of: producao) == "Tudo")
        model.toggleSender(thiago, in: producao)
        #expect(model.sendersLabel(of: producao) == "Só Thiago")
        model.toggleSender(thiago, in: producao)
        #expect(model.senders(of: producao) == nil)

        // Bloquear tira da escuta, apaga a lista de pessoas e some com as mensagens da prévia.
        model.setBlocked(vip, true)
        #expect(model.isBlocked(vip))
        #expect(!model.isListening(vip))
        #expect(model.draft.filters.contains(.never(vip)))
        #expect(!model.draft.filters.contains(.chat(vip)))
        await eventually { !model.preview.contains { $0.message?.chat == vip } }

        model.setBlocked(vip, false)
        #expect(!model.isBlocked(vip))
        #expect(!model.isListening(vip))

        model.setListening(producao, false)
        #expect(model.senders(of: producao) == nil)
        #expect(await manifest(proxima, in: client)?.filters.count == 6)
    }

    @Test("Desconectado: mostra quem está no manifesto pelo identificador e conecta pelo QR")
    func disconnected() async {
        var sample = DemoSystem.design
        sample.whatsapp = WhatsAppStatus(state: .disconnected)
        let (model, _) = await loaded(sample)
        #expect(model.maskedNumber == nil)
        #expect(model.preview.isEmpty)
        #expect(model.contacts.map(\.name) == ["+5511900000001", "Grupo sem nome", "Grupo sem nome", "+5511900000002", "Grupo sem nome"])

        await model.connect()
        #expect(model.status.state == .waitingForQR)
        #expect(model.status.qrCode != nil)
        #expect(model.connectionMessage == nil)

        await model.disconnect()
        #expect(model.status.state == .disconnected)
    }

    @Test("Regra criada por fora entra na tela; com rascunho aberto, o rascunho fica")
    func followsOutsideChanges() async {
        let hub = UpdateHub()
        let (model, _) = await loaded(hub: hub)
        model.start()
        defer { model.stop() }
        try? await Task.sleep(for: .milliseconds(50))

        var changed = model.saved
        changed.rules.append(Rule(kind: .create, text: "Menção a mim é comigo", origin: .correction(UUID())))
        hub.send(.snapshot(SystemSnapshot(agents: [changed], trajectories: [], agentStatus: [:], pendingApprovals: [])))
        await eventually { model.saved.rules.count == 7 }
        #expect(model.draft.rules.count == 7)
        #expect(!model.hasChanges)

        model.addRule("Outra regra minha", kind: .ignore)
        changed.rules.removeLast()
        hub.send(.snapshot(SystemSnapshot(agents: [changed], trajectories: [], agentStatus: [:], pendingApprovals: [])))
        await eventually { model.saved.rules.count == 6 }
        #expect(model.draft.rules.map(\.text).last == "Outra regra minha")
        #expect(model.hasChanges)
    }

    @Test("Reabrir a tela relê o manifesto: regra criada com ela fechada aparece e o Salvar não a apaga")
    func reopeningReloadsTheManifest() async throws {
        let hub = UpdateHub()
        let (model, client) = await loaded(hub: hub)
        model.start()
        try? await Task.sleep(for: .milliseconds(50))
        // Saiu da tela: ela deixa de ouvir os avisos.
        model.stop()

        var changed = try #require(await manifest(model.saved.id, in: client))
        changed.rules.append(Rule(kind: .create, text: "Menção a mim é comigo", origin: .correction(UUID())))
        guard case .ok = await client.send(.upsertManifest(changed)) else {
            Issue.record("o manifesto não foi gravado")
            return
        }
        hub.send(.snapshot(SystemSnapshot(agents: [changed], trajectories: [], agentStatus: [:], pendingApprovals: [])))
        try? await Task.sleep(for: .milliseconds(30))
        #expect(model.saved.rules.count == 6)

        // Voltou: `start()` carrega de novo.
        await model.load()
        #expect(model.rules(.create).contains { $0.text == "Menção a mim é comigo" })
        #expect(!model.hasChanges)

        model.setBlocked(marina, true)
        await model.save()
        #expect(model.notice == nil)
        let stored = try #require(await manifest(model.saved.id, in: client))
        #expect(stored.rules.contains { $0.text == "Menção a mim é comigo" })
        #expect(stored.filters.contains(.never(marina)))
    }

    @Test("Mudança por fora durante a prévia não deixa a tela presa em “carregando”")
    func previewSurvivesOutsideChange() async throws {
        let hub = UpdateHub()
        let client = StagedClient(DemoRuntimeClient(sample: .design))
        let model = AgentConfigModel(agent: DemoSystem.design.agents[0], client: client, hub: hub, previewDelay: .milliseconds(10), dismissals: .inMemory())
        await model.load()
        model.start()
        defer { model.stop() }
        // O `start()` carrega de novo em segundo plano, e a última coisa desse carregamento é conferir
        // a prévia: só depois desse pedido sair as prévias passam a ser seguradas. Um prazo fixo aqui
        // falhava com a suíte carregada, e o pedido atrasado entrava na conta das seguradas.
        await eventually { client.previewRefreshes.count == 2 }

        client.holdsPreview = true
        let rule = try #require(model.rules(.ignore).first)
        model.removeRule(rule.id)
        // A conferência depois da mudança não chama o modelo e não mostra "atualizando".
        await eventually { client.heldPreviews == 1 }
        #expect(model.previewState == .idle)
        let refresh = Task { await model.refreshPreview() }
        await eventually { client.heldPreviews == 2 }
        #expect(model.previewState == .loading)

        // Enquanto o modelo responde, o agente é pausado por outra tela: o rascunho recebe o que mudou.
        var paused = model.saved
        paused.isEnabled = false
        paused.version += 1
        hub.send(.snapshot(SystemSnapshot(agents: [paused], trajectories: [], agentStatus: [:], pendingApprovals: [])))
        await eventually { !model.isEnabled }

        client.holdsPreview = false
        client.releasePreviews()
        await refresh.value
        await eventually { model.previewState == .idle }
        #expect(model.hasChanges)
    }

    @Test("Só o botão “Atualizar prévia” pede a prévia com o modelo: abrir a tela e editar não pedem")
    func onlyTheButtonCallsTheModel() async throws {
        let client = StagedClient(DemoRuntimeClient(sample: .design))
        let model = AgentConfigModel(agent: DemoSystem.design.agents[0], client: client, previewDelay: .milliseconds(10), dismissals: .inMemory())
        await model.load()
        #expect(client.previewRefreshes == [false])

        model.addRule("Qualquer pedido com prazo", kind: .create)
        await eventually { model.previewPending == 5 }
        model.sensitivity = .conservative
        model.setBlocked(vip, true)
        await eventually { model.previewPending == 4 }
        await model.save()
        try? await Task.sleep(for: .milliseconds(60))
        #expect(!client.previewRefreshes.contains(true))
        #expect(model.previewPendingText == "4 de 4 mensagens sem prévia")

        await model.refreshPreview()
        #expect(client.previewRefreshes.filter { $0 } == [true])
        #expect(model.previewPending == 0 && model.preview.count == 4)
        #expect(model.previewState == .idle)
    }

    @Test("Uma mensagem só sem prévia tem a frase no singular")
    func pendingText() async throws {
        var sample = DemoSystem.design
        sample.previewCached = false
        sample.preview = Array(sample.preview.prefix(1))
        let (model, _) = await loaded(sample)
        #expect(model.preview.isEmpty && model.previewPending == 1)
        #expect(model.previewPendingText == "1 mensagem sem prévia")
    }

    @Test("Manifesto recusado: nenhum projeto é apagado; aceito, o manifesto vai primeiro")
    func saveWritesTheManifestFirst() async throws {
        let demo = DemoRuntimeClient(sample: .design)
        let client = StagedClient(demo)
        let model = AgentConfigModel(agent: DemoSystem.design.agents[0], client: client, previewDelay: .milliseconds(10), dismissals: .inMemory())
        await model.load()
        let project = try #require(model.projects.first)

        client.refusesManifest = true
        model.addRule("Qualquer pedido com prazo", kind: .create)
        model.removeProject(project.id)
        await model.save()
        #expect(model.notice == "Manifesto recusado no teste.")
        #expect(client.writes == ["manifesto"])
        guard case .projects(let kept) = await demo.send(.projects) else {
            Issue.record("sem projetos")
            return
        }
        #expect(kept.contains { $0.id == project.id })
        #expect(model.hasChanges)

        client.refusesManifest = false
        await model.save()
        #expect(model.notice == nil)
        #expect(client.writes == ["manifesto", "manifesto", "apagar projeto"])
        #expect(!model.hasChanges)
    }

    @Test("Sem Helper a tela diz o motivo ao conectar e ao salvar")
    func dead() async {
        let model = AgentConfigModel(agent: DemoSystem.design.agents[0], client: DeadRuntimeClient(), previewDelay: .milliseconds(10), dismissals: .inMemory())
        await model.load()
        #expect(model.previewState == .failed("O Helper do Órbita não respondeu."))
        await model.connect()
        #expect(model.connectionMessage == "O Helper do Órbita não respondeu.")
        model.addRule("Qualquer", kind: .create)
        await model.save()
        #expect(model.notice == "O Helper do Órbita não respondeu.")
        #expect(model.hasChanges)
    }

    @Test("Tempo desde a sincronização em poucas letras")
    func elapsed() {
        let now = Date(timeIntervalSince1970: 1_796_212_800)
        #expect(AgentConfigModel.elapsed(since: now.addingTimeInterval(-12), now: now) == "há 12 s")
        #expect(AgentConfigModel.elapsed(since: now.addingTimeInterval(-185), now: now) == "há 3 min")
        #expect(AgentConfigModel.elapsed(since: now.addingTimeInterval(-7_300), now: now) == "há 2 h")
        #expect(AgentConfigModel.elapsed(since: now.addingTimeInterval(-200_000), now: now) == "há 2 d")
        #expect(AgentConfigModel.elapsed(since: now.addingTimeInterval(30), now: now) == "há 0 s")
    }
}

@MainActor
@Suite("TasksModel")
struct TasksModelTests {
    @Test("Agrupa por projeto, com a Caixa geral por último, e filtra por aba")
    func groups() async {
        let model = TasksModel(client: DemoRuntimeClient())
        await model.load()
        #expect(model.summary == "7 abertas · 3 com código")
        #expect(model.groups.map(\.title) == ["Loja", "Site novo", "Caixa geral"])
        #expect(model.groups.map(\.tasks.count) == [4, 2, 1])
        #expect(model.selected?.title == "Trocar banner da home e mostrar frete grátis acima de R$ 199")
        #expect(model.selected.flatMap(model.project(of:))?.name == "Loja")

        model.tab = .code
        #expect(model.groups.map(\.tasks.count) == [1, 2])
        model.tab = .done
        #expect(model.groups.isEmpty)
    }

    @Test("Concluir tira das abertas e põe nas feitas; reabrir desfaz")
    func done() async throws {
        let model = TasksModel(client: DemoRuntimeClient())
        await model.load()
        let task = try #require(model.selected)

        await model.setDone(task, true)
        #expect(model.notice == nil)
        #expect(model.openCount == 6)
        await model.load()
        model.tab = .done
        let finished = try #require(model.groups.first?.tasks.first)
        #expect(finished.id == task.id)
        #expect(finished.completedAt != nil)

        await model.setDone(finished, false)
        await model.load()
        #expect(model.openCount == 7)
        #expect(model.tasks.first { $0.id == task.id }?.completedAt == nil)
    }

    @Test("Avisos do Helper criam, trocam e removem tarefas na lista")
    func updates() async throws {
        let hub = UpdateHub()
        let model = TasksModel(client: DemoRuntimeClient(), hub: hub)
        model.start()
        await eventually { model.tasks.count == 7 && model.selection != nil }
        let first = try #require(model.selection)

        hub.send(.taskChanged(TaskItem(title: "Nova do WhatsApp")))
        await eventually { model.tasks.count == 8 }
        #expect(model.groups.last?.tasks.first?.title == "Nova do WhatsApp")

        hub.send(.taskRemoved(first))
        await eventually { model.tasks.count == 7 }
        #expect(model.selection == nil)

        hub.send(.projectsChanged([]))
        await eventually { model.groups.map(\.title) == ["Caixa geral"] }
        #expect(model.groups.first?.tasks.count == 7)
    }

    @Test("Sem Helper a lista fica vazia e diz o motivo")
    func dead() async {
        let model = TasksModel(client: DeadRuntimeClient())
        await model.load()
        #expect(model.tasks.isEmpty)
        #expect(model.notice == "O Helper do Órbita não respondeu.")
    }
}

@MainActor
@Suite("DecisionLogModel")
struct DecisionLogModelTests {
    private func loaded(_ sample: DemoSystem = .design) async -> (DecisionLogModel, DemoRuntimeClient) {
        let client = DemoRuntimeClient(sample: sample)
        let model = DecisionLogModel(client: client)
        await model.load()
        return (model, client)
    }

    /// Seleciona a decisão "@Lucas consegue ver isso hoje?" (ignorada) e espera o detalhe.
    private func mention(_ model: DecisionLogModel) async throws -> DecisionEntry {
        let entry = try #require(model.entries.first { $0.message?.mentionsMe == true })
        model.selection = entry.id
        await eventually { model.detail?.entry.id == entry.id }
        return entry
    }

    @Test("Carrega o log por dia, com o resumo de hoje e o detalhe da primeira decisão")
    func loads() async {
        let (model, _) = await loaded()
        #expect(model.entries.count == 8)
        #expect(model.summary == "Hoje: 7 decisões · 4 ações")
        #expect(model.sections.map(\.title) == ["HOJE", "ONTEM"])
        #expect(model.sections.map(\.entries.count) == [7, 1])
        #expect(model.selection == model.entries.first?.id)
        await eventually { model.detail?.entry.id == model.entries.first?.id }
        #expect(model.detail?.rules.map(\.sentence) == ["Ignorar quando o pedido é para outra pessoa"])
    }

    @Test("Filtros por agente, veredito, confiança, corrigidas e busca")
    func filters() async {
        let (model, _) = await loaded()
        model.quick = .ignored
        await eventually { model.entries.count == 3 }
        #expect(model.entries.allSatisfy { $0.decision.verdict == .ignored })

        model.quick = .lowConfidence
        await eventually { model.entries.count == 3 && model.entries.allSatisfy { $0.decision.confidence == .medium } }

        model.quick = .corrected
        await eventually { model.entries.count == 1 }
        #expect(model.entries.first?.isCorrected == true)

        model.quick = .actions
        await eventually { model.entries.count == 5 }

        model.quick = nil
        model.agentFilter = AgentID("kepler")
        await eventually { !model.entries.isEmpty && model.entries.allSatisfy { $0.decision.agent == AgentID("kepler") } }

        model.agentFilter = nil
        model.search = "1043"
        await eventually { model.entries.count == 1 && model.entries.first?.message?.senderName == "Marina" }
        // O resumo do dia não muda com o filtro.
        #expect(model.summary == "Hoje: 7 decisões · 4 ações")
    }

    @Test("Corrigir para tarefa com a regra ligada: grava a correção, cria a regra e a tarefa")
    func correctsWithRule() async throws {
        let (model, client) = await loaded()
        let entry = try await mention(model)
        #expect(model.choices(for: DecisionDetail(entry: entry)) == [.task, .confirm, .right])
        #expect(!model.canApply)

        model.choice = .task
        #expect(!model.canApply)
        await eventually { model.proposalState == .ready }
        #expect(model.ruleText == "Mensagens que me mencionam (@Lucas) nunca contam como pedido para outra pessoa.")
        #expect(model.proposal?.similar.count == 2)
        #expect(model.projectName == "Site novo")

        model.taskTitle = "Revisar arte nova do cliente"
        model.projectName = "Loja"
        model.due = .today
        #expect(model.placement == "Loja · hoje")
        model.reason = "Quando me marcam com @, é comigo."
        #expect(model.canApply)
        // Aplica com a proposta que está na tela, sem esperar a regra nova que o motivo pediria.
        await model.applyCorrection()
        #expect(model.notice == nil)
        #expect(model.choice == nil)

        let corrected = try #require(model.entries.first { $0.id == entry.id })
        #expect(corrected.isCorrected)
        #expect(corrected.correction?.expected == .task)
        #expect(corrected.correction?.reason == "Quando me marcam com @, é comigo.")
        #expect(corrected.correction?.reprocessSimilar == true)
        #expect(corrected.decision == entry.decision)

        // A regra passa a aparecer nas regras do Proxima, marcada como vinda da correção.
        let rule = try #require(await manifest(proxima, in: client)?.rules.last)
        #expect(rule.text == "Mensagens que me mencionam (@Lucas) nunca contam como pedido para outra pessoa.")
        #expect(rule.origin == .correction(entry.id))
        #expect(corrected.correction?.createdRule == rule.id)

        guard case .tasks(let tasks) = await client.send(.tasks(TaskQuery())) else { Issue.record("sem tarefas"); return }
        let task = try #require(tasks.first { $0.title == "Revisar arte nova do cliente" })
        #expect(task.due != nil)
        #expect(task.origin.senderName == "Thiago")
        #expect(model.summary == "Hoje: 7 decisões · 4 ações · 1 corrigida")
    }

    @Test("Com o toggle desligado a correção é gravada sem criar regra")
    func correctsWithoutRule() async throws {
        let (model, client) = await loaded()
        let entry = try await mention(model)
        model.choice = .confirm
        await eventually { model.proposalState == .ready }
        model.taskTitle = "Ver a arte"
        model.makesRule = false
        await model.applyCorrection()

        let corrected = try #require(model.entries.first { $0.id == entry.id })
        #expect(corrected.correction?.expected == .needsApproval)
        #expect(corrected.correction?.createdRule == nil)
        #expect(corrected.correction?.reprocessSimilar == false)
        #expect(await manifest(proxima, in: client)?.rules.count == 6)
    }

    @Test("“Estava certo” grava a confirmação e não propõe regra")
    func confirmsRight() async throws {
        let (model, client) = await loaded()
        let entry = try await mention(model)
        model.choice = .right
        #expect(model.proposalState == .none)
        #expect(model.canApply)
        await model.applyCorrection()

        let confirmed = try #require(model.entries.first { $0.id == entry.id })
        #expect(confirmed.correction?.expected == .ignored)
        #expect(!confirmed.isCorrected)
        #expect(await manifest(proxima, in: client)?.rules.count == 6)
    }

    @Test("Sem modelo para propor, o motivo escrito vira a regra")
    func reasonBecomesTheRule() async throws {
        var sample = DemoSystem.design
        sample.proposal = nil
        let (model, client) = await loaded(sample)
        let entry = try #require(model.entries.first { $0.decision.verdict == .task })
        model.selection = entry.id
        await eventually { model.detail?.entry.id == entry.id }
        #expect(model.choices(for: DecisionDetail(entry: entry)) == [.ignore, .confirm, .right])

        model.choice = .ignore
        await eventually {
            model.proposalState == .unavailable("Não deu para propor uma regra agora. Escreva o motivo da correção para ele virar a regra.")
        }
        #expect(model.canApply)

        // Escrever o motivo não pede nada: a regra com ele sai pelo botão.
        #expect(!model.canProposeAgain)
        model.reason = "Recado de staging não é pedido"
        #expect(model.canProposeAgain)
        model.proposeAgain()
        await eventually { model.proposalState == .ready }
        #expect(!model.canProposeAgain)
        #expect(model.ruleText == "Recado de staging não é pedido")
        #expect(model.proposal?.rule.kind == .ignore)
        await model.applyCorrection()
        #expect(await manifest(proxima, in: client)?.rules.last?.text == "Recado de staging não é pedido")
    }

    /// Seleciona uma decisão do Kepler da demonstração `organizing` e espera o detalhe.
    private func keplerDecision(_ model: DecisionLogModel, _ verdict: Verdict) async throws -> DecisionDetail {
        let entry = try #require(model.entries.first { $0.decision.agent == AgentID("kepler") && $0.decision.verdict == verdict && $0.correction == nil })
        model.selection = entry.id
        await eventually { model.detail?.entry.id == entry.id }
        return try #require(model.detail)
    }

    @Test("Decisão do Kepler que pôs a tarefa num projeto: só “Projeto errado” e “Estava certo”, e a tarefa muda ao aplicar")
    func wrongProject() async throws {
        let (model, client) = await loaded(.organizing)
        let detail = try await keplerDecision(model, .reclassified)
        #expect(detail.mode == .project)
        #expect(model.choices(for: detail) == [.project, .right])
        #expect(model.confirmOnlyHint(for: detail) == nil)

        model.choice = .project
        #expect(!model.needsTask)
        #expect(model.destinationTitle == "Escolher o projeto…")
        // Sem o projeto certo não há o que aplicar nem regra a propor.
        #expect(!model.canApply)
        #expect(model.proposalState == .none)

        // O projeto em que o Kepler pôs a tarefa não está entre os certos.
        #expect(model.destinationChoices.contains(.inbox))
        #expect(!model.destinationChoices.contains(.project("Loja")))
        #expect(model.destinationChoices.contains(.project("Site novo")))

        model.reason = "Orçamento de site é do Site novo"
        #expect(!model.canProposeAgain)
        model.destination = .project("Site novo")
        #expect(model.destinationTitle == "Site novo")
        #expect(model.canApply)
        await eventually { model.proposalState == .ready }
        #expect(model.proposal?.rule.kind == .condition)
        #expect(model.proposal?.similar.isEmpty == true)
        await model.applyCorrection()
        #expect(model.notice == nil)
        #expect(model.choice == nil && model.destination == nil)

        let corrected = try #require(model.entries.first { $0.id == detail.entry.id })
        #expect(corrected.isCorrected)
        // O veredito esperado é o mesmo: o que a correção leva é o projeto.
        #expect(corrected.correction?.expected == .reclassified)
        #expect(corrected.correction?.taskOverride?.projectHint == "Site novo")
        #expect(corrected.correction?.taskOverride?.title == "Enviar orçamento revisado")
        #expect(corrected.correction?.reprocessSimilar == false)
        #expect(await manifest(AgentID("kepler"), in: client)?.rules.last?.text == "Orçamento de site é do Site novo")

        guard case .tasks(let tasks) = await client.send(.tasks(TaskQuery())) else { Issue.record("sem tarefas"); return }
        guard case .projects(let projects) = await client.send(.projects) else { Issue.record("sem projetos"); return }
        let site = try #require(projects.first { $0.name == "Site novo" })
        #expect(tasks.filter { $0.title == "Enviar orçamento revisado" }.map(\.project) == [site.id])
        #expect(DecisionLogDetailText.summary(of: try #require(corrected.correction), decision: corrected.decision, mode: .project)
            == "Você corrigiu: o projeto certo era “Site novo”.")
    }

    @Test("Projeto errado para a Caixa geral leva o projeto vazio")
    func wrongProjectToInbox() async throws {
        let (model, client) = await loaded(.organizing)
        let detail = try await keplerDecision(model, .reclassified)
        model.choice = .project
        model.destination = .inbox
        #expect(model.destinationTitle == "Caixa geral")
        model.makesRule = false
        await model.applyCorrection()

        let corrected = try #require(model.entries.first { $0.id == detail.entry.id })
        #expect(corrected.isCorrected)
        #expect(corrected.correction?.taskOverride != nil)
        #expect(corrected.correction?.taskOverride?.projectHint == nil)
        guard case .tasks(let tasks) = await client.send(.tasks(TaskQuery())) else { Issue.record("sem tarefas"); return }
        #expect(tasks.first { $0.title == "Enviar orçamento revisado" }?.project == nil)
        #expect(DecisionLogDetailText.summary(of: try #require(corrected.correction), decision: corrected.decision, mode: .project)
            == "Você corrigiu: o lugar certo era a Caixa geral.")
    }

    @Test("Decisão do Kepler que descartou a tarefa: só “Não era duplicata” e “Estava certo”")
    func notADuplicate() async throws {
        let (model, _) = await loaded(.organizing)
        let detail = try await keplerDecision(model, .ignored)
        #expect(detail.mode == .duplicate)
        #expect(model.choices(for: detail) == [.notDuplicate, .right])

        model.choice = .notDuplicate
        #expect(!model.needsTask)
        #expect(model.canApply)
        model.makesRule = false
        await model.applyCorrection()

        let corrected = try #require(model.entries.first { $0.id == detail.entry.id })
        #expect(corrected.isCorrected)
        #expect(corrected.correction?.expected == .task)
        #expect(DecisionLogDetailText.summary(of: try #require(corrected.correction), decision: corrected.decision, mode: .duplicate)
            == "Você corrigiu: não era duplicata.")
    }

    @Test("Pedido de mover tarefas do Kepler só aceita “Estava certo”, e a tela diz por quê")
    func onlyConfirms() async throws {
        let (model, _) = await loaded(.organizing)
        let detail = try await keplerDecision(model, .needsApproval)
        #expect(detail.mode == .confirmOnly)
        #expect(model.choices(for: detail) == [.right])
        #expect(model.confirmOnlyHint(for: detail) == "Mover ou mesclar tarefas se decide em “Aguardando você”.")

        model.choice = .right
        #expect(model.canApply)
        await model.applyCorrection()
        let confirmed = try #require(model.entries.first { $0.id == detail.entry.id })
        #expect(confirmed.correction?.expected == .needsApproval)
        #expect(!confirmed.isCorrected)
    }

    @Test("Trocar de decisão ou cancelar limpa o formulário")
    func resets() async throws {
        let (model, _) = await loaded()
        _ = try await mention(model)
        model.choice = .task
        model.taskTitle = "Algo"
        model.reason = "porque sim"
        model.cancelCorrection()
        #expect(model.choice == nil)
        #expect(model.taskTitle.isEmpty)
        #expect(model.reason.isEmpty)
        #expect(model.proposalState == .none)

        model.choice = .task
        model.taskTitle = "Algo"
        model.selection = model.entries.first?.id
        #expect(model.choice == nil)
        #expect(model.taskTitle.isEmpty)
    }

    @Test("“Ver no log” de uma tarefa abre no agente e na decisão que a criou")
    func showsTheDecisionOfATask() async throws {
        let (model, client) = await loaded()
        guard case .tasks(let tasks) = await client.send(.tasks(TaskQuery())) else { Issue.record("sem tarefas"); return }
        let task = try #require(tasks.first { $0.title == "Enviar orçamento revisado" })

        model.quick = .ignored
        model.show(agent: proxima, correlation: task.correlationID)
        await eventually { model.detail?.entry.decision.correlationID == task.correlationID }
        #expect(model.quick == nil)
        #expect(model.agentFilter == proxima)
        #expect(model.entries.allSatisfy { $0.decision.agent == proxima })
        #expect(model.detail?.entry.message?.text == "Consegue me mandar o orçamento revisado até amanhã?")
    }

    @Test("Sem Helper o log fica vazio e diz o motivo")
    func dead() async {
        let model = DecisionLogModel(client: DeadRuntimeClient())
        await model.load()
        #expect(model.entries.isEmpty)
        #expect(model.notice == "O Helper do Órbita não respondeu.")
        #expect(model.detail == nil)
    }
}

@MainActor
@Suite("Navegação e apresentação da fase 2")
struct Phase2PresentationTests {
    @Test("O repartidor entrega cada aviso a todas as telas que ouvem")
    func hub() async {
        let hub = UpdateHub()
        var first = hub.stream().makeAsyncIterator()
        var second = hub.stream().makeAsyncIterator()
        let id = UUID()
        hub.send(.taskRemoved(id))
        for update in [await first.next(), await second.next()] {
            guard case .taskRemoved(let received)? = update else { Issue.record("aviso errado"); continue }
            #expect(received == id)
        }
    }

    @Test("O SystemModel repassa os avisos do Helper para as outras telas")
    func systemModelFeedsTheHub() async throws {
        let client = DemoRuntimeClient()
        let model = SystemModel(client: client, retryDelay: .milliseconds(20))
        let tasks = TasksModel(client: client, hub: model.hub)
        model.start()
        tasks.start()
        await eventually { model.connection == .connected && tasks.tasks.count == 7 }

        // Uma tarefa concluída por outra tela chega aqui pelo aviso, com a hora de conclusão.
        let other = TasksModel(client: client)
        await other.load()
        await other.setDone(try #require(other.tasks.first), true)
        await eventually { tasks.tasks.contains { $0.completedAt != nil } }
        model.stop()
    }

    @Test("Opções de captura das telas novas")
    func launchOptions() {
        let log = LaunchOptions(arguments: ["--screen=log", "--click=10,20", "--click=30,40", "--size=1412x2000"])
        #expect(log.detail == .log)
        #expect(log.route == .sistema)
        #expect(log.clicks == [CGPoint(x: 10, y: 20), CGPoint(x: 30, y: 40)])
        #expect(log.size == CGSize(width: 1412, height: 2000))

        let config = LaunchOptions(arguments: ["--screen=config:proxima", "--scroll=regras"])
        #expect(config.detail == .config(proxima))
        #expect(config.scroll == "regras")
        #expect(LaunchOptions(arguments: ["--screen=tarefas"]).route == .tarefas)
        #expect(LaunchOptions(arguments: ["--screen=tarefas"]).detail == nil)
    }

    @Test("Etiquetas, iniciais e regra por extenso")
    func presentation() {
        #expect(Verdict.task.tagStyle() == .task)
        #expect(Verdict.ignored.tagStyle() == .ignored)
        #expect(Verdict.ignored.tagStyle(isCorrected: true) == .corrected)
        #expect(Verdict.alert.tagStyle(urgency: .urgent) == .urgent)
        #expect(Verdict.alert.tagStyle(urgency: .attention) == .attention)
        #expect(Verdict.alert.tagStyle() == .alert)
        #expect(Verdict.needsApproval.tagStyle() == .asksYou)
        #expect(Verdict.failed.tagStyle().title == "FALHOU")
        #expect(VerdictTag.Style.asksYou.title == "PEDE VOCÊ")

        #expect(ContactAvatar.initials(of: "Ana", isGroup: false) == "A")
        #expect(ContactAvatar.initials(of: "Grupo Produção", isGroup: true) == "GP")
        #expect(ContactAvatar.initials(of: "Clientes VIP", isGroup: true) == "VIP")
        #expect(ContactAvatar.initials(of: "  ", isGroup: false) == "?")

        #expect(Rule(kind: .ignore, text: "O pedido é para outra pessoa").sentence == "Ignorar quando o pedido é para outra pessoa")
        #expect(Rule(kind: .create, text: "Há um prazo.").sentence == "Criar tarefa quando há um prazo")
        #expect(Rule(kind: .condition, text: "RAM passa de 85%").sentence == "Pedir confirmação quando RAM passa de 85%")
        #expect(Sensitivity.balanced.hint == "Na dúvida, pergunta antes de criar.")
        #expect(Verdict.ignored.headline(planet: "Proxima") == "Proxima ignorou uma mensagem")
        // Quem organiza tarefas decide sobre uma tarefa: o título do detalhe diz isso.
        let discarded = Decision(
            agent: AgentID("kepler"), input: UUID(), correlationID: UUID(), verdict: .ignored, confidence: .high, summary: "Duplicada",
            steps: [], rulesApplied: [], usage: Usage(model: ModelRef(provider: .anthropic, model: "claude-sonnet-5-5"), inputTokens: 0, outputTokens: 0, latencyMs: 0),
            outputs: [], createdAt: Date()
        )
        #expect(DecisionLogDetailText.headline(of: discarded, planet: "Kepler", mode: .duplicate) == "Kepler descartou uma tarefa repetida")
        #expect(DecisionLogDetailText.headline(of: discarded, planet: "Kepler", mode: .confirmOnly) == "Kepler ignorou uma tarefa")
        #expect(DecisionLogDetailText.headline(of: discarded, planet: "Proxima", mode: .verdict) == "Proxima ignorou uma mensagem")
        #expect(QRCodeView.render("2@abc,def") != nil)
    }
}

@MainActor
@Suite("TasksModel · prompt")
struct TasksPromptModelTests {
    private let marker = "⟨local da arte: aguardando você⟩"

    private func loaded(_ sample: DemoSystem = .design) async -> (TasksModel, Clipboard) {
        let clipboard = Clipboard()
        let model = TasksModel(client: DemoRuntimeClient(sample: sample), copyText: { clipboard.text = $0 })
        await model.load()
        return (model, clipboard)
    }

    @MainActor final class Clipboard {
        var text: String?
    }

    @Test("Responder a lacuna troca o marcador e sobe a versão; a resposta escrita também vale")
    func answer() async throws {
        let (model, _) = await loaded()
        let task = try #require(model.selected)
        let gap = try #require(task.prompt?.gaps.first { $0.answer == nil })
        #expect(model.openGaps(of: task) == 1)

        await model.answer(task, gap: gap, with: "public/banners/home.png")
        await model.load()
        let updated = try #require(model.selected)
        #expect(model.notice == nil)
        #expect(updated.prompt?.version == 3)
        #expect(updated.prompt?.markdown.contains(marker) == false)
        #expect(updated.prompt?.markdown.contains("pela nova arte: public/banners/home.png") == true)
        #expect(model.openGaps(of: updated) == 0)

        await model.answer(updated, gap: gap, with: "outra")
        #expect(model.notice?.contains("já foi respondida") == true)
    }

    @Test("O texto editado fica como rascunho até gravar; gravar sobe a versão e limpa o rascunho")
    func editAndCommit() async throws {
        let (model, _) = await loaded()
        let task = try #require(model.selected)
        let original = try #require(task.prompt?.markdown)

        model.edit(task, text: original + "\nRode os testes também.")
        #expect(model.hasUnsavedEdit)
        #expect(model.promptText(of: task).hasSuffix("Rode os testes também."))
        model.edit(task, text: original)
        #expect(!model.hasUnsavedEdit)

        model.edit(task, text: original + "\nRode os testes também.")
        #expect(await model.commitDraft(task))
        await model.load()
        let saved = try #require(model.selected)
        #expect(!model.hasUnsavedEdit)
        #expect(saved.prompt?.version == 3)
        #expect(saved.prompt?.markdown.hasSuffix("Rode os testes também.") == true)
    }

    @Test("Responder com rascunho aberto grava o rascunho antes, sem perder a edição")
    func answerKeepsDraft() async throws {
        let (model, _) = await loaded()
        let task = try #require(model.selected)
        let gap = try #require(task.prompt?.gaps.first { $0.answer == nil })
        model.edit(task, text: (task.prompt?.markdown ?? "") + "\nNota minha.")

        await model.answer(task, gap: gap, with: "public/")
        await model.load()
        let updated = try #require(model.selected)
        #expect(updated.prompt?.markdown.hasSuffix("Nota minha.") == true)
        #expect(updated.prompt?.markdown.contains("pela nova arte: public/") == true)
        #expect(!model.hasUnsavedEdit)
    }

    @Test("Copiar leva o texto do editor, com o rascunho, e confirma")
    func copy() async throws {
        let (model, clipboard) = await loaded()
        let task = try #require(model.selected)
        model.edit(task, text: "# Contexto\nEditado")
        model.copy(task)
        #expect(clipboard.text == "# Contexto\nEditado")
        #expect(model.confirmation == "Prompt copiado")
    }

    @Test("Modo plano é gravado na tarefa")
    func planMode() async throws {
        let (model, _) = await loaded()
        let task = try #require(model.selected)
        #expect(task.prompt?.startInPlanMode == true)
        await model.setPlanMode(task, false)
        await model.load()
        #expect(model.selected?.prompt?.startInPlanMode == false)
        #expect(model.selected?.prompt?.version == 2)
    }

    @Test("Abrir no Claude Code põe a tarefa em implementação; sem repositório diz o que falta")
    func open() async throws {
        let (model, _) = await loaded()
        let task = try #require(model.selected)
        await model.openInClaudeCode(task)
        await model.load()
        #expect(model.selected?.status == .inProgress)
        #expect(model.confirmation?.contains("Terminal") == true)

        var sample = DemoSystem.design
        sample.projects[0].repositoryPath = nil
        let (bare, _) = await loaded(sample)
        let other = try #require(bare.selected)
        await bare.openInClaudeCode(other)
        #expect(bare.notice?.contains("Configure o repositório") == true)
        #expect(bare.confirmation == nil)
    }

    @Test("Gerar de novo descarta o rascunho e põe a tarefa gerando")
    func regenerate() async throws {
        let (model, _) = await loaded()
        let task = try #require(model.selected)
        model.edit(task, text: "rascunho")
        await model.regenerate(task)
        await model.load()
        #expect(!model.hasUnsavedEdit)
        #expect(model.selected?.status == .generatingPrompt)
        #expect(model.busy.isEmpty)
    }
}
