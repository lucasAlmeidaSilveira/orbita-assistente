import Foundation
import Testing
import OrbitaCore
import OrbitaDesign
@testable import Orbita

/// A seção Ferramentas do editor: monta o manifesto do planeta com ferramentas, e o validador
/// diz o que falta antes do Salvar.
@MainActor
@Suite("Editor do planeta · ferramentas")
struct AgentToolsEditorTests {
    private func editor(_ id: AgentID, _ sample: DemoSystem = .design) async throws -> AgentConfigModel {
        let agent = try #require(sample.agents.first { $0.id == id })
        let model = AgentConfigModel(agent: agent, client: DemoRuntimeClient(sample: sample), previewDelay: .milliseconds(10), dismissals: .inMemory())
        await model.load()
        return model
    }

    @Test("Ligar tira o gatilho que ele não aceita; desligar tira as permissões das ferramentas")
    func toggles() async throws {
        let proxima = try await editor(AgentID("proxima"))
        proxima.setUsesTools(true)
        #expect(proxima.draft.tools == AgentTools())
        #expect(proxima.draft.trigger == .manual)
        #expect(proxima.changeLines.contains("Ferramentas: ligadas"))
        proxima.setPermission(.useWeb, true)
        proxima.setUsesTools(false)
        #expect(proxima.draft.tools == nil)
        #expect(!proxima.hasPermission(.useWeb))

        let kepler = try await editor(AgentID("kepler"))
        let trigger = kepler.draft.trigger
        kepler.setUsesTools(true)
        #expect(kepler.draft.trigger == trigger)
    }

    @Test("Pastas, escrita e sites entram como o Helper aceita, e o que falta aparece nos problemas")
    func foldersAndSites() async throws {
        let model = try await editor(AgentID("kepler"))
        model.setUsesTools(true)
        model.setPermission(.writeFiles, true)
        #expect(model.problems.contains("Marque pelo menos uma pasta com escrita para ele criar arquivos ou rodar comandos."))
        let site = URL(fileURLWithPath: NSHomeDirectory() + "/Dev/site/", isDirectory: true)
        model.addFolder(site)
        model.addFolder(site)
        #expect(model.toolFolders == [FolderGrant(path: NSHomeDirectory() + "/Dev/site")])
        model.setFolderWrite(NSHomeDirectory() + "/Dev/site", true)
        #expect(model.toolFolders.first?.canWrite == true)
        #expect(!model.problems.contains { $0.contains("pasta com escrita") })

        #expect(AgentConfigModel.site(from: " https://WWW.Exemplo.com/precos?x=1 ") == "www.exemplo.com")
        #expect(model.addSite("github.com"))
        #expect(!model.addSite("https://github.com/"))
        #expect(model.toolSites == ["github.com"])
        model.maxMinutes = 99
        #expect(model.maxMinutes == 30)
        #expect(AgentConfigModel.toolsLine(AgentTools(), model.draft.tools) == "Ferramentas: + pasta site (escrita), + github.com, 10 → 30 min")
        model.addSite("não é site")
        #expect(model.problems.contains { $0.contains("não é um site") })
    }

    @Test("Agindo, com o WhatsApp e mudando arquivos, o aviso aparece; em Sugerir, a nota diz que ele propõe")
    func warning() async throws {
        let model = try await editor(AgentID("proxima"))
        model.setUsesTools(true)
        #expect(model.toolsWarning == nil && model.toolsAutonomyNote == nil)
        model.setPermission(.runCommands, true)
        model.autonomy = .suggest
        #expect(model.toolsWarning == nil)
        #expect(model.toolsAutonomyNote?.contains("Aguardando você") == true)
        model.autonomy = .act
        #expect(model.toolsWarning?.hasPrefix("Agindo, com o WhatsApp") == true)
    }
}

/// O chat de cada agente pela demonstração: a fala chega pelo aviso, a resposta velha do pedido
/// não apaga a nova, e o cartão só muda com o clique.
@MainActor
@Suite("Chat do agente · tela")
struct AgentChatModelTests {
    private func chat(_ id: AgentID = AgentID("kepler")) async -> (AgentChatModel, DemoRuntimeClient) {
        let client = DemoRuntimeClient(lumeDelay: .zero)
        let hub = UpdateHub()
        let updates = await client.subscribe()
        Task { @MainActor in for await update in updates { hub.send(update) } }
        let model = AgentChatModel(agent: id, client: client, hub: hub)
        model.start()
        return (model, client)
    }

    @Test("Manda, espera e recebe; o cartão de mudança é confirmado pelo clique")
    func conversation() async throws {
        let (model, _) = await chat()
        #expect(await model.send("O que você faz?"))
        await eventually { !model.isThinking && model.state.messages.count == 2 }
        #expect(model.state.messages.map(\.role) == [.user, .agent])

        #expect(await model.send("Mude uma regra sua"))
        await eventually { model.state.messages.last?.card != nil && !model.isThinking }
        let card = try #require(model.state.messages.last?.card)
        #expect(card.state == .pending)
        await model.resolve(card, approve: true)
        #expect(model.state.messages.last?.text == "Confirmei: Editar Kepler. Feito.")
        #expect(model.state.messages.compactMap(\.card).first?.state == .confirmed)

        await model.clear()
        #expect(model.state.messages.isEmpty)
    }

    @Test("Mensagem vazia não sai, e a recusa do Helper aparece no aviso")
    func refusals() async throws {
        let (model, _) = await chat(AgentID("hypatia"))
        #expect(!(await model.send("   ")))
        #expect(!(await model.send("Oi")))
        #expect(model.notice == "Hypatia está em eclipse. Retome para conversar.")
        #expect(model.state.messages.isEmpty)
    }
}
