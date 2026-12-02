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
        #expect(model.draft?.planetSource == option.source)
        #expect(model.userDefined.contains(.name))
        #expect(model.entries.count == before)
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
