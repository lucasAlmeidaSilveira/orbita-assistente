import Foundation
import Testing
import OrbitaCore
import OrbitaDesign
@testable import Orbita

/// Um `LaunchModel` ligado ao runtime de demonstração, com os avisos dele chegando pelo hub.
@MainActor
private func launchModel(_ client: DemoRuntimeClient = DemoRuntimeClient(lumeDelay: .zero)) async -> (LaunchModel, DemoRuntimeClient) {
    let hub = UpdateHub()
    let updates = await client.subscribe()
    Task { @MainActor in for await update in updates { hub.send(update) } }
    let model = LaunchModel(client: client, hub: hub)
    model.start()
    await eventually { !model.chats.isEmpty }
    return (model, client)
}

@MainActor
@Suite("LaunchModel")
struct LaunchModelTests {
    @Test("Descrever: o rascunho chega com as perguntas, os campos deduzidos e nada para lançar")
    func describes() async {
        let (model, _) = await launchModel()
        #expect(model.step == .describe)
        #expect(model.state(of: .name) == .answer)

        await model.send("Quero um agente que me avise de atrasos no grupo Produção.")
        #expect(model.isThinking)
        await eventually { model.draft != nil }

        #expect(!model.isThinking)
        #expect(model.entries.count == 2)
        #expect(model.questions.count == 3)
        #expect(model.state(of: .name) == .inferred)
        #expect(model.state(of: .source) == .answer)
        #expect(model.state(of: .role) == .defined)
        #expect(model.value(of: .source) == "WhatsApp · ?")
        #expect(model.value(of: .filter) == "Sensibilidade · ?")
        #expect(model.value(of: .output) == "Notificação · ?")
        #expect(!model.isReadyToLaunch)
        #expect(!model.hasAllAnswers)
    }

    @Test("Confirmar respostas manda as escolhas numa mensagem só e chega ao Ajustar com o teste e a conexão")
    func answersAndAdjusts() async throws {
        let (model, _) = await launchModel()
        await model.send("Radar de atrasos do grupo Produção.")
        await eventually { !model.questions.isEmpty }

        for question in model.questions { model.answers[question.question] = question.options[0] }
        #expect(model.hasAllAnswers)
        await model.confirmAnswers()
        await eventually { !model.suggested.isEmpty }

        guard case .user(_, let text) = model.entries[2] else { Issue.record("a terceira linha é sua"); return }
        #expect(text == "Só o grupo Produção · Notificação · Só urgências claras")
        #expect(model.questions.isEmpty)
        #expect(model.isTested)
        #expect(model.isReadyToLaunch)
        #expect(model.step == .adjust)
        #expect(model.value(of: .source) == "WhatsApp · Grupo Produção")
        #expect(model.testResult?.count == 3)

        let kepler = try #require(model.suggested.first)
        #expect(model.acceptedTrajectories.isEmpty)
        model.accept(kepler)
        #expect(model.value(of: .output) == "Notificação + tarefa → Kepler")
        model.decline(kepler)
        #expect(model.acceptedTrajectories.isEmpty)
    }

    @Test("Corrigir um campo marca como definido por você e pede um teste novo")
    func correctionNeedsNewTest() async throws {
        let (model, _) = await launchModel()
        await model.send("Radar de atrasos.")
        await eventually { !model.questions.isEmpty }
        for question in model.questions { model.answers[question.question] = question.options[0] }
        await model.confirmAnswers()
        await eventually { model.isReadyToLaunch }

        var changed = try #require(model.draft)
        changed.model = ModelRef(provider: .anthropic, model: "claude-sonnet-5-5")
        #expect(await model.update(changed))
        #expect(model.state(of: .model) == .defined)
        #expect(model.userDefined.contains(.model))
        #expect(!model.isTested)
        #expect(!model.isReadyToLaunch)
        #expect(model.step == .adjust)
        #expect(await model.launch() == nil)

        await model.test()
        #expect(model.isTested)
        #expect(model.isReadyToLaunch)
    }

    @Test("Um campo inválido aparece como problema e segura o lançamento")
    func invalidCorrection() async throws {
        let (model, _) = await launchModel()
        await model.send("Radar de atrasos.")
        await eventually { model.draft != nil }

        var broken = try #require(model.draft)
        broken.planet = "Kepler"
        #expect(await model.update(broken) == false)
        #expect(!model.issues.isEmpty)
        guard case .problem = model.state(of: .name) else { Issue.record("o nome repetido é um problema"); return }
    }

    @Test("Lançar põe o agente e a conexão aceita no sistema e descarta a conversa")
    func launches() async throws {
        let (model, client) = await launchModel()
        await model.send("Radar de atrasos.")
        await eventually { !model.questions.isEmpty }
        for question in model.questions { model.answers[question.question] = question.options[1] }
        await model.confirmAnswers()
        await eventually { !model.suggested.isEmpty }
        model.accept(try #require(model.suggested.first))

        let launched = try #require(await model.launch())
        #expect(launched.id == AgentID("draugr"))
        #expect(launched.isEnabled)

        guard case .snapshot(let snapshot) = await client.send(.snapshot) else { Issue.record("sem snapshot"); return }
        #expect(snapshot.agents.contains { $0.id == launched.id && $0.isEnabled })
        #expect(snapshot.trajectories.contains { $0.from == .source(.whatsapp) && $0.to == launched.id })
        #expect(snapshot.trajectories.contains { $0.from == .agent(launched.id) && $0.to == kepler })
        // A conversa foi descartada: corrigir agora diz que ela se perdeu.
        try? await Task.sleep(for: .milliseconds(20))
        var after = launched
        after.role = "Outro"
        #expect(await model.update(after) == false)
        #expect(model.isLost)
    }

    @Test("Escolher um nome aplica nome, significado e fonte sem chamar o Lume")
    func choosesName() async throws {
        let (model, _) = await launchModel()
        await model.send("Radar de atrasos.")
        await eventually { model.draft != nil }
        let before = model.entries.count

        let option = PlanetNameCandidate(name: "Dimidium", meaning: "Metade, em latim.", source: URL(string: "https://exoplanets.nasa.gov/x")!)
        await model.choose(option)
        #expect(model.draft?.planet == "Dimidium")
        #expect(model.draft?.id == AgentID("dimidium"))
        #expect(model.draft?.planetSource == option.source)
        #expect(model.userDefined.contains(.name))
        #expect(model.entries.count == before)
    }

    @Test("Trocar o nome no Ajustar leva o id e as conexões junto; lançar e desfazer acham o agente")
    func renameThenLaunchAndUndo() async throws {
        let client = DemoRuntimeClient(lumeDelay: .zero)
        let hub = UpdateHub()
        let updates = await client.subscribe()
        Task { @MainActor in for await update in updates { hub.send(update) } }
        let system = SystemModel(client: client, retryDelay: .milliseconds(20))
        system.start()
        await eventually { system.connection == .connected }
        let model = LaunchModel(client: client, hub: hub)
        model.start(script: ["Radar de atrasos.", "Só o grupo Produção · Notificação + tarefa · Só urgências claras"])
        await eventually { !model.suggested.isEmpty }
        model.accept(try #require(model.suggested.first))

        await model.choose(PlanetNameCandidate(name: "Dimidium", meaning: "Metade, em latim.", source: URL(string: "https://exoplanets.nasa.gov/x")!))
        let dimidium = AgentID("dimidium")
        #expect(model.acceptedTrajectories.map(\.from) == [.agent(dimidium)])
        #expect(!model.isTested)
        await model.test()
        let launched = try #require(await model.launch())
        #expect(launched.id == dimidium)

        await system.didLaunch(launched, detail: "entrou em órbita")
        #expect(system.selection == dimidium)
        #expect(system.feeds(of: dimidium).map(\.planet) == ["Kepler"])
        await system.undoLaunch()
        await eventually { !system.agents.contains { $0.id == dimidium } }
        #expect(system.undo == nil)
        system.stop()
    }

    @Test("Teste em que tudo falhou não conta como testado")
    func failedTestDoesNotCount() async throws {
        let failing = FailingTestClient(base: DemoRuntimeClient(lumeDelay: .zero))
        let hub = UpdateHub()
        let updates = try await failing.subscribe()
        Task { @MainActor in for await update in updates { hub.send(update) } }
        let model = LaunchModel(client: failing, hub: hub)
        model.start(script: ["Radar de atrasos.", "Só o grupo Produção · Notificação + tarefa · Só urgências claras"])
        await eventually { model.isReadyToLaunch }
        var changed = try #require(model.draft)
        changed.model = ModelRef(provider: .anthropic, model: "claude-sonnet-5-5")
        await model.update(changed)

        await model.test()
        #expect(model.testResult?.allSatisfy { $0.verdict == .failed } == true)
        #expect(!model.isTested)
        #expect(!model.isReadyToLaunch)
        #expect(model.notice != nil)
    }

    @Test("O Helper reiniciou: a tela para de pensar, avisa que a conversa se perdeu e não manda nada até recomeçar")
    func helperRestart() async throws {
        let client = DemoRuntimeClient(lumeDelay: .seconds(60))
        let model = LaunchModel(client: client)
        await model.send("Radar de atrasos.")
        #expect(model.isThinking)
        model.helperRestarted()
        #expect(!model.isThinking)
        #expect(model.isLost)
        let count = model.entries.count
        await model.send("Mais uma")
        #expect(model.entries.count == count)
    }

    @Test("O JSON aponta formato errado e o que o validador recusa; aplicar troca o rascunho")
    func json() async throws {
        let (model, _) = await launchModel()
        await model.send("Radar de atrasos.")
        await eventually { model.draft != nil }
        // Sem conversa escutada o rascunho ainda não passa no validador.
        #expect(model.problems(inJSON: model.json) == ["A fonte WhatsApp exige pelo menos uma conversa escutada."])
        for question in model.questions { model.answers[question.question] = question.options[0] }
        await model.confirmAnswers()
        await eventually { model.isReadyToLaunch }

        #expect(model.problems(inJSON: model.json).isEmpty)
        #expect(model.problems(inJSON: "{ nada").first?.hasPrefix("O JSON não está no formato do manifesto") == true)
        let renamed = model.json.replacingOccurrences(of: "\"Draugr\"", with: "\"Kepler\"")
        #expect(!model.problems(inJSON: renamed).isEmpty)

        let roled = model.json.replacingOccurrences(of: "\"Radar de urgências\"", with: "\"Vigia de atrasos\"")
        #expect(await model.applyJSON(roled))
        #expect(model.draft?.role == "Vigia de atrasos")
        #expect(model.userDefined.contains(.role))
    }

    @Test("Roteiro: as mensagens saem uma depois da resposta à outra")
    func script() async {
        let client = DemoRuntimeClient(lumeDelay: .zero)
        let hub = UpdateHub()
        let updates = await client.subscribe()
        Task { @MainActor in for await update in updates { hub.send(update) } }
        let model = LaunchModel(client: client, hub: hub)
        model.start(script: ["Radar de atrasos.", "Só o grupo Produção · Notificação + tarefa · Só urgências claras"])
        await eventually { model.isReadyToLaunch }
        #expect(model.entries.filter { if case .user = $0 { true } else { false } }.count == 2)
    }

    @Test("Sem Helper o envio vira aviso, sem ficar pensando")
    func offline() async {
        let model = LaunchModel(client: DeadRuntimeClient())
        await model.send("Radar de atrasos.")
        #expect(!model.isThinking)
        #expect(model.notice != nil)
    }
}

/// A volta ao Sistema depois do Lançar (fase 4, etapa 3).
@MainActor
@Suite("Em órbita")
struct LaunchedTests {
    private func launched(window: Duration = .seconds(30)) async throws -> (SystemModel, AgentManifest) {
        let client = DemoRuntimeClient(lumeDelay: .zero)
        let system = SystemModel(client: client, retryDelay: .milliseconds(20))
        system.start()
        await eventually { system.connection == .connected }
        var draugr = DemoLume.draugr(answered: true)
        draugr.isEnabled = true
        let response = await client.send(.launch(draugr, trajectories: [Trajectory(from: .agent(draugr.id), to: kepler, carries: [.task])]))
        guard case .ok = response else { throw RuntimeFailureForTests(response: "\(response)") }
        await system.didLaunch(draugr, detail: "entrou em órbita · escutando Grupo Produção", window: window)
        return (system, draugr)
    }

    @Test("O planeta novo fica selecionado, marcado como novo e com o Desfazer")
    func selectsTheNewPlanet() async throws {
        let (system, draugr) = try await launched()
        #expect(system.selection == draugr.id)
        #expect(system.isNew(draugr.id))
        #expect(system.undo?.planet == "Draugr")
        #expect(system.feeds(of: draugr.id).map(\.planet) == ["Kepler"])
        system.stop()
    }

    @Test("Escolher outro planeta encerra o Desfazer; o planeta continua novo")
    func otherSelectionDismisses() async throws {
        let (system, draugr) = try await launched()
        system.selection = proxima
        #expect(system.undo == nil)
        #expect(system.isNew(draugr.id))
        system.stop()
    }

    @Test("O Desfazer some sozinho depois do prazo")
    func expires() async throws {
        let (system, _) = try await launched(window: .milliseconds(30))
        await eventually { system.undo == nil }
        system.stop()
    }

    @Test("Desfazer apaga o agente e as trajetórias dele")
    func undoes() async throws {
        let (system, draugr) = try await launched()
        await system.undoLaunch()
        await eventually { !system.agents.contains { $0.id == draugr.id } }
        #expect(!system.snapshot.trajectories.contains { $0.to == draugr.id || $0.from == .agent(draugr.id) })
        #expect(!system.isNew(draugr.id))
        #expect(system.undo == nil)
        system.stop()
    }

    @Test("A primeira decisão tira o “novo”")
    func firstDecisionClearsNew() async throws {
        let (system, draugr) = try await launched()
        let decision = Decision(
            agent: draugr.id, input: UUID(), correlationID: UUID(), verdict: .ignored, confidence: .high,
            summary: "Conversa casual", steps: [], rulesApplied: [],
            usage: Usage(model: draugr.model, inputTokens: 0, outputTokens: 0, latencyMs: 0), outputs: []
        )
        system.apply(.decisionAppended(decision))
        #expect(!system.isNew(draugr.id))
        system.stop()
    }

    private func decision(of agent: AgentManifest) -> Decision {
        Decision(
            agent: agent.id, input: UUID(), correlationID: UUID(), verdict: .ignored, confidence: .high,
            summary: "Conversa casual", steps: [], rulesApplied: [],
            usage: Usage(model: agent.model, inputTokens: 0, outputTokens: 0, latencyMs: 0), outputs: []
        )
    }

    @Test("Ao reabrir o app, quem diz que o planeta é novo é o Helper")
    func freshSurvivesReopening() async throws {
        // Um app que acabou de abrir: nada foi lançado nesta sessão.
        let system = SystemModel(client: DeadRuntimeClient(), retryDelay: .seconds(60))
        var draugr = DemoLume.draugr(answered: true)
        draugr.isEnabled = true
        let snapshot = SystemSnapshot(
            agents: [draugr], trajectories: [], agentStatus: [draugr.id: .orbiting], pendingApprovals: [],
            fresh: [draugr.id]
        )
        #expect(!system.isNew(draugr.id))
        system.apply(.snapshot(snapshot))
        #expect(system.isNew(draugr.id))

        // Decidiu: deixa de ser novo, e um estado antigo que chegue atrasado não o traz de volta.
        system.apply(.decisionAppended(decision(of: draugr)))
        #expect(!system.isNew(draugr.id))
        system.apply(.snapshot(snapshot))
        #expect(!system.isNew(draugr.id))

        // Sem o Helper dizer, ninguém é novo.
        let other = SystemModel(client: DeadRuntimeClient(), retryDelay: .seconds(60))
        other.apply(.snapshot(SystemSnapshot(
            agents: [draugr], trajectories: [], agentStatus: [draugr.id: .orbiting], pendingApprovals: []
        )))
        #expect(!other.isNew(draugr.id))
    }

    @Test("O snapshot leva quem é novo no JSON que cruza o XPC")
    func freshTravels() throws {
        let draugr = DemoLume.draugr(answered: true)
        let snapshot = SystemSnapshot(
            agents: [draugr], trajectories: [], agentStatus: [draugr.id: .orbiting], pendingApprovals: [],
            fresh: [draugr.id]
        )
        let decoded = try OrbitaJSON.decode(SystemSnapshot.self, from: try OrbitaJSON.encode(snapshot))
        #expect(decoded.fresh == [draugr.id])
        #expect(decoded.agents.map(\.id) == [draugr.id])
    }
}

private struct RuntimeFailureForTests: Error {
    let response: String
}

/// Responde ao teste no histórico como se todas as chamadas tivessem falhado (rede, chave).
private struct FailingTestClient: RuntimeClient {
    let base: DemoRuntimeClient

    func send(_ request: RuntimeRequest) async throws -> RuntimeResponse {
        if case .testOnHistory = request {
            return .testResult(DemoLume.testItems.map { PreviewItem(message: $0.message, verdict: .failed, detail: "Sem rede") })
        }
        return await base.send(request)
    }

    func subscribe() async throws -> AsyncStream<RuntimeUpdate> {
        await base.subscribe()
    }
}
