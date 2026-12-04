import Foundation
import Testing
import OrbitaCore
import OrbitaDesign
@testable import Orbita

/// A conversa do painel do Lume (`LaunchModel` com `kind: .assistant`) ligada ao runtime de demonstração.
@MainActor
private func conversation(_ client: DemoRuntimeClient = DemoRuntimeClient(lumeDelay: .zero)) async -> (LaunchModel, DemoRuntimeClient) {
    let hub = UpdateHub()
    let updates = await client.subscribe()
    Task { @MainActor in for await update in updates { hub.send(update) } }
    let model = LaunchModel(client: client, hub: hub, kind: .assistant)
    model.start()
    await eventually { !model.chats.isEmpty && !model.agents.isEmpty }
    return (model, client)
}

@MainActor
private func lastCard(_ model: LaunchModel) -> LumeActionCard? {
    for entry in model.entries.reversed() {
        if case .lume(let message) = entry, let card = message.actions.first { return model.current(card) }
    }
    return nil
}

@MainActor
@Suite("Conversa com o Lume")
struct LumeConversationTests {
    @Test("Pedir uma mudança traz um cartão esperando o clique, e nada muda antes dele")
    func proposes() async throws {
        let (model, client) = await conversation()
        await model.send("Pause o Kepler")
        await eventually { lastCard(model) != nil }
        let card = try #require(lastCard(model))
        #expect(card.title == "Pausar Kepler")
        #expect(card.state == .pending)
        let snapshot = try #require(await snapshot(client))
        #expect(snapshot.agents.first { $0.id == AgentID("kepler") }?.isEnabled == true)
    }

    @Test("Confirmar faz a mudança e marca feito; o segundo clique não faz de novo")
    func confirms() async throws {
        let (model, client) = await conversation()
        await model.send("Pause o Kepler")
        await eventually { lastCard(model) != nil }
        let card = try #require(lastCard(model))

        #expect(await model.resolve(card, approve: true) == nil)
        #expect(model.current(card).state == .done)
        let paused = try #require(await snapshot(client))
        #expect(paused.agents.first { $0.id == AgentID("kepler") }?.isEnabled == false)

        // Retomar por fora e clicar de novo no mesmo cartão: ele já foi resolvido, nada é pedido.
        _ = try await client.send(.setEnabled(AgentID("kepler"), true))
        #expect(await model.resolve(card, approve: true) == nil)
        let after = try #require(await snapshot(client))
        #expect(after.agents.first { $0.id == AgentID("kepler") }?.isEnabled == true)
    }

    @Test("Recusar marca recusado e o agente fica")
    func declines() async throws {
        let (model, client) = await conversation()
        await model.send("Exclua o Kepler")
        await eventually { lastCard(model) != nil }
        let card = try #require(lastCard(model))
        #expect(card.isDestructive)

        await model.resolve(card, approve: false)
        #expect(model.current(card).state == .declined)
        let snapshot = try #require(await snapshot(client))
        #expect(snapshot.agents.contains { $0.id == AgentID("kepler") })
    }

    @Test("O cartão Abrir devolve o destino para a casca navegar")
    func opens() async throws {
        let (model, _) = await conversation()
        await model.send("Quero corrigir o log do Kepler")
        await eventually { lastCard(model) != nil }
        let card = try #require(lastCard(model))
        #expect(card.kind == .open)
        #expect(await model.resolve(card, approve: true) == .log(AgentID("kepler")))
    }

    @Test("Nova conversa troca a conversa no Helper e limpa a tela")
    func resets() async throws {
        let (model, _) = await conversation()
        await model.send("Pause o Kepler")
        await eventually { lastCard(model) != nil }
        let before = model.conversationID

        model.reset()
        #expect(model.conversationID != before)
        #expect(model.entries.isEmpty)
        #expect(model.cards.isEmpty)
        #expect(model.draft == nil)
    }

    @Test("Criar agente na conversa: lança pelo Helper e a conversa segue, com a nota e sem rascunho")
    func createsAndLaunches() async throws {
        let (model, client) = await conversation()
        model.open(script: ["Quero um radar de atrasos do grupo Produção.", "Só o grupo Produção · Notificação + tarefa · Só urgências claras"])
        await eventually { model.isReadyToLaunch }

        let launched = try #require(await model.launch())
        #expect(launched.planet == "Draugr")
        #expect(model.draft == nil)
        guard case .note(_, let text)? = model.entries.last else { Issue.record("a última linha é a nota"); return }
        #expect(text == "✓ Draugr entrou em órbita.")
        let snapshot = try #require(await snapshot(client))
        #expect(snapshot.agents.contains { $0.id == launched.id })

        // A mesma conversa continua: a próxima mensagem vai por ela.
        let id = model.conversationID
        await model.send("Como está o sistema hoje?")
        await eventually { !model.isThinking }
        #expect(model.conversationID == id)
    }

    @Test("Helper reiniciado: a conversa se perde e os cartões não mandam nada")
    func helperRestart() async throws {
        let (model, _) = await conversation()
        await model.send("Pause o Kepler")
        await eventually { lastCard(model) != nil }
        let card = try #require(lastCard(model))
        model.helperRestarted()
        #expect(model.isLost)
        #expect(await model.resolve(card, approve: true) == nil)
        #expect(model.current(card).state == .pending)
    }

    @Test("O modelo da conversa vem no snapshot e muda por setLumeModel")
    func lumeModel() async throws {
        let (_, client) = await conversation()
        #expect(try #require(await snapshot(client)).lumeModel == ModelCatalog.lumeConversation)
        let haiku = try #require(ModelCatalog.entries.first { $0.model.model.contains("haiku") }).model
        #expect(isOK(try await client.send(.setLumeModel(haiku))))
        #expect(try #require(await snapshot(client)).lumeModel == haiku)
        let unknown = ModelRef(provider: .anthropic, model: "claude-inventado")
        guard case .failure = try await client.send(.setLumeModel(unknown)) else {
            Issue.record("modelo fora da lista é recusado")
            return
        }
    }

    private func snapshot(_ client: DemoRuntimeClient) async -> SystemSnapshot? {
        if case .snapshot(let snapshot)? = try? await client.send(.snapshot) { return snapshot }
        return nil
    }

    private func isOK(_ response: RuntimeResponse) -> Bool {
        if case .ok = response { true } else { false }
    }
}
