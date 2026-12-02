import Foundation
import Testing
import OrbitaCore
import OrbitaDesign
@testable import Orbita

/// Fase 5, decisão 16: o menu "Modelo de cada agente" na tela Modelos.
@MainActor
@Suite("Modelos · modelo de cada agente")
struct AgentModelChoiceTests {
    private func connected() async -> (SystemModel, StagedClient) {
        let client = StagedClient(DemoRuntimeClient())
        let system = SystemModel(client: client, retryDelay: .milliseconds(20))
        system.start()
        await eventually { system.connection == .connected && !system.agents.isEmpty }
        return (system, client)
    }

    @Test("Escolher outro modelo manda o mesmo manifesto só com o modelo trocado")
    func sendsManifestWithNewModel() async throws {
        let (system, client) = await connected()
        let before = try #require(system.agents.first { $0.id == proxima })
        let new = try #require(ModelCatalog.entries.map(\.model).first { $0 != before.model })

        await system.setModel(proxima, new)

        let sent = try #require(client.sentManifests.last)
        var expected = before
        expected.model = new
        #expect(sent == expected)
        #expect(system.agents.first { $0.id == proxima }?.model == new, "o inspetor mostra o modelo novo pelo snapshot")
        #expect(system.notice == nil)
    }

    @Test("Escolher o modelo que já está não manda nada")
    func sameModelIsNoOp() async throws {
        let (system, client) = await connected()
        let current = try #require(system.agents.first { $0.id == proxima }).model
        await system.setModel(proxima, current)
        #expect(client.sentManifests.isEmpty)
    }

    @Test("Recusa do Helper aparece no aviso e o modelo fica o de antes")
    func refusal() async throws {
        let (system, client) = await connected()
        let before = try #require(system.agents.first { $0.id == proxima }).model
        let new = try #require(ModelCatalog.entries.map(\.model).first { $0 != before })
        client.refusesManifest = true
        await system.setModel(proxima, new)
        #expect(system.notice == "Manifesto recusado no teste.")
        #expect(system.agents.first { $0.id == proxima }?.model == before)
    }

    @Test("Sem a chave, o menu avisa qual falta")
    func missingKeyText() {
        #expect(ProviderID.anthropic.missingKeyText == "Falta a chave da Anthropic")
        #expect(ProviderID.local.missingKeyText == nil)
    }
}
