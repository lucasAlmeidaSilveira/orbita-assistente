import Foundation
import Testing
import OrbitaCore
import OrbitaDesign
@testable import Orbita

/// Fase 9, etapa 3: o modelo e o esforço de cada planeta no inspetor do Sistema.
@MainActor
@Suite("Inspetor · modelo e esforço")
struct InspectorModelTests {
    private let kepler = AgentID("kepler")

    private func connected(_ sample: DemoSystem = .design) async -> (SystemModel, StagedClient) {
        let client = StagedClient(DemoRuntimeClient(sample: sample))
        let system = SystemModel(client: client, retryDelay: .milliseconds(20))
        system.start()
        await eventually { system.connection == .connected && !system.agents.isEmpty && !system.providers.isEmpty }
        return (system, client)
    }

    @Test("O menu oferece só os modelos com adaptador, e o cartão diz o modelo e o esforço")
    func choicesAndCard() async throws {
        let (system, _) = await connected()
        #expect(system.modelChoices.map(\.model.model) == ["claude-haiku-5-5", "claude-sonnet-5-5", "claude-fable-5-2"])
        #expect(system.modelChoices.allSatisfy { $0.model.provider == .anthropic })

        let agent = try #require(system.agents.first { $0.id == kepler })
        #expect(agent.model.displayName == "Claude Sonnet")
        #expect(agent.model.effort == nil)
        #expect(agent.effortLine == "Esforço \(agent.defaultEffort.displayName.lowercased())")
        #expect(agent.spokenEffort == "\(agent.defaultEffort.displayName), o padrão")
        let first = try #require(system.modelChoices.first)
        #expect(ModelChoices.title(first) == "Claude Haiku · rápido e barato, para quem roda a cada mensagem · \(UsagePresentation.price(first.price))")
    }

    @Test("Trocar o modelo e o esforço pelo inspetor grava o manifesto na hora, sem abrir Modelos")
    func setsModelAndEffort() async throws {
        let (system, client) = await connected()
        let haiku = try #require(system.modelChoices.first { $0.model.model == "claude-haiku-5-5" }).model

        await system.setModel(kepler, haiku)
        #expect(client.sentManifests.last?.model.model == "claude-haiku-5-5")
        #expect(system.agents.first { $0.id == kepler }?.model.model == "claude-haiku-5-5")

        await system.setEffort(kepler, .high)
        let stored = try #require(system.agents.first { $0.id == kepler })
        #expect(stored.model == ModelRef(provider: .anthropic, model: "claude-haiku-5-5", effort: .high))
        #expect(stored.effortLine == "Esforço alto")
        #expect(stored.spokenEffort == "Alto")
        #expect(client.sentManifests.count == 2)
        #expect(system.notice == nil)
    }

    @Test("O aviso do acesso acompanha o estado dos provedores: o que o Helper avisa e o que se lê ao abrir o Sistema")
    func warningFollowsProviders() async throws {
        let (system, client) = await connected()
        // A demonstração começa sem a chave da Anthropic.
        #expect(system.accessWarning(for: .anthropic) == "Falta a chave da Anthropic")

        // A chave salva em Modelos: o Helper não avisa a outra tela, e o Sistema lê de novo ao abrir.
        let providers = ProvidersModel(client: client)
        providers.draftKey = "sk-ant-demo"
        await providers.saveKey(for: .anthropic)
        #expect(system.accessWarning(for: .anthropic) == "Falta a chave da Anthropic")
        await system.loadProviders()
        #expect(system.accessWarning(for: .anthropic) == nil)

        // O Claude Code escolhido e não pronto, avisado pelo Helper depois de uma chamada.
        system.apply(.providers([
            ProviderStatus(provider: .anthropic, isAvailable: true, hasKey: true, access: .claudeCode, claudeCode: nil),
        ]))
        #expect(system.accessWarning(for: .anthropic) == AccessTexts.claudeCodeNotReady)
        // Antes de o Helper dizer, nada é avisado.
        #expect(system.accessWarning(for: .openai) == nil)
    }
}
