import Foundation
import Testing
import OrbitaCore
import OrbitaDesign
@testable import Orbita

@MainActor
@Suite("SystemModel")
struct SystemModelTests {
    private func connected(_ sample: DemoSystem = .design) async -> SystemModel {
        let model = SystemModel(client: DemoRuntimeClient(sample: sample), retryDelay: .milliseconds(20))
        model.start()
        await eventually { model.connection == .connected }
        return model
    }

    @Test("Conecta, seleciona o primeiro agente e carrega as decisões dele")
    func connects() async {
        let model = await connected()
        #expect(model.selection == proxima)
        #expect(model.selectedAgent?.planet == "Proxima")
        await eventually { model.recentDecisions.count == 2 }
        #expect(model.recentDecisions.map(\.verdict) == [.task, .ignored])
        #expect(model.status(of: kepler) == .waitingForYou)
        #expect(model.status(of: AgentID("hypatia")) == .eclipse)
        #expect(model.feeds(of: proxima).map(\.planet) == ["Kepler"])
        #expect(model.isProviderAvailable(.anthropic))
        #expect(!model.isProviderAvailable(.local))
        model.stop()
    }

    @Test("Trocar de planeta troca as decisões recentes")
    func selection() async {
        let model = await connected()
        await eventually { model.recentDecisions.count == 2 }
        model.selection = kepler
        #expect(model.recentDecisions.isEmpty)
        await eventually { model.recentDecisions.map(\.verdict) == [.needsApproval] }
        model.stop()
    }

    @Test("Aprovar o pedido tira o agente de “pede você”")
    func approval() async throws {
        let model = await connected()
        let approval = try #require(model.snapshot.pendingApprovals.first)
        await model.resolve(approval, approve: true)
        await eventually { model.status(of: kepler) == .orbiting }
        #expect(model.snapshot.pendingApprovals.isEmpty)

        // Resolver de novo falha, e a tela mostra o motivo.
        await model.resolve(approval, approve: false)
        #expect(model.notice == "Esse pedido não existe ou já foi resolvido.")
        model.stop()
    }

    @Test("Agente que some do sistema deixa de estar selecionado")
    func selectionFollowsTheSystem() async {
        var sample = DemoSystem.design
        sample.agents.removeAll { $0.id == proxima }
        let model = await connected(sample)
        #expect(model.selection == AgentID("hypatia"))
        model.stop()
    }

    @Test("Helper não registrado: a tela diz o motivo e não finge estar conectada")
    func helperProblem() async {
        let model = SystemModel(
            client: DemoRuntimeClient(), registerHelper: { "Permita o Órbita nos Itens de Início." },
            retryDelay: .milliseconds(20)
        )
        model.start()
        await eventually { model.connection == .unavailable("Permita o Órbita nos Itens de Início.") }
        #expect(model.statusLine == "HELPER INDISPONÍVEL")
        #expect(model.agents.isEmpty)
        model.stop()
    }

    @Test("Helper registrado que não responde: o registro é consertado uma vez e a conexão volta")
    func repairsTheRegistration() async {
        let client = RepairableClient()
        let model = SystemModel(client: client, repairHelper: { client.repair() }, retryDelay: .milliseconds(20))
        model.start()
        await eventually { model.connection == .connected }
        #expect(client.repairs == 1)
        #expect(!model.agents.isEmpty)
        model.stop()
    }

    @Test("Conserto que não adianta não é repetido a cada tentativa")
    func repairsOnlyOnce() async {
        let client = RepairableClient()
        let model = SystemModel(client: client, repairHelper: { client.repairInVain() }, retryDelay: .milliseconds(5))
        model.start()
        await eventually { client.repairs == 1 }
        try? await Task.sleep(for: .milliseconds(120))
        #expect(client.repairs == 1)
        #expect(model.connection == .unavailable("O Helper do Órbita não respondeu."))
        model.stop()
    }

    @Test("Helper que não responde: fica indisponível e as ações avisam")
    func deadHelper() async {
        let model = SystemModel(client: DeadRuntimeClient(), retryDelay: .milliseconds(20))
        model.start()
        await eventually { model.connection == .unavailable("O Helper do Órbita não respondeu.") }
        await model.setEnabled(proxima, false)
        #expect(model.notice == "O Helper do Órbita não respondeu.")
        #expect(model.busy.isEmpty)
        model.stop()
    }
}

@MainActor
@Suite("ProvidersModel")
struct ProvidersModelTests {
    @Test("Salvar e remover a chave atualiza o estado e limpa o campo")
    func saveAndRemove() async {
        let model = ProvidersModel(client: DemoRuntimeClient())
        await model.load()
        #expect(model.providers.first { $0.provider == .anthropic }?.hasKey == false)
        #expect(!model.canSave)

        model.draftKey = "  sk-ant-teste \n"
        #expect(model.canSave)
        await model.saveKey(for: .anthropic)
        #expect(model.draftKey.isEmpty)
        #expect(!model.failed)
        #expect(model.providers.first { $0.provider == .anthropic }?.hasKey == true)

        await model.removeKey(for: .anthropic)
        #expect(model.providers.first { $0.provider == .anthropic }?.hasKey == false)
    }

    @Test("Provedor sem adaptador recusa a chave com mensagem")
    func unavailableProvider() async {
        let model = ProvidersModel(client: DemoRuntimeClient())
        model.draftKey = "x"
        await model.saveKey(for: .local)
        #expect(model.failed)
        #expect(model.message == "Esse provedor ainda não está disponível nesta versão.")
        #expect(model.draftKey == "x")
    }

    @Test("Sem Helper a tela mostra o erro")
    func dead() async {
        let model = ProvidersModel(client: DeadRuntimeClient())
        await model.load()
        #expect(model.failed)
        #expect(model.providers.isEmpty)
    }
}

@Suite("LaunchOptions")
struct LaunchOptionsTests {
    @Test("Lê as opções no formato --chave=valor")
    func parses() {
        let options = LaunchOptions(arguments: [
            "--demo", "--still", "--snapshot=/tmp/a.png", "--select=kepler", "--toggle=proxima",
            "--click=1397.5,108", "--screen=modelos", "-NSDocumentRevisionsDebugMode", "YES",
        ])
        #expect(options.demo)
        #expect(options.still)
        #expect(options.snapshot?.path == "/tmp/a.png")
        #expect(options.select == AgentID("kepler"))
        #expect(options.toggle == proxima)
        #expect(options.click == CGPoint(x: 1397.5, y: 108))
        #expect(options.route == .modelos)
        #expect(!options.crowded)
        let crowded = LaunchOptions(arguments: ["--demo=cheio"])
        #expect(crowded.demo && crowded.crowded)
    }

    @Test("Sem argumentos o app abre normal")
    func defaults() {
        let options = LaunchOptions(arguments: [])
        #expect(!options.demo)
        #expect(options.snapshot == nil)
        #expect(options.route == .sistema)
    }
}
