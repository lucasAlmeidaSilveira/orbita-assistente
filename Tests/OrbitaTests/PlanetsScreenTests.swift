import Foundation
import Testing
import OrbitaCore
import OrbitaDesign
@testable import Orbita

/// Fase 9, etapa 4: a tela Planetas, apagar um planeta e a navegação até ela.
@MainActor
@Suite("Planetas · lista e apagar")
struct PlanetsScreenTests {
    private let hypatia = AgentID("hypatia")
    private let galileo = AgentID("galileo")

    private func connected(_ sample: DemoSystem = .design) async -> (SystemModel, StagedClient) {
        let client = StagedClient(DemoRuntimeClient(sample: sample))
        let system = SystemModel(client: client, retryDelay: .milliseconds(20))
        system.start()
        await eventually { system.connection == .connected && !system.agents.isEmpty }
        return (system, client)
    }

    @Test("Os planetas por órbita, de dentro para fora, na ordem do Helper; a órbita vazia continua")
    func sections() {
        let sections = PlanetsScreen.sections(DemoSystem.design.agents)
        #expect(sections.map(\.orbit) == [.comunicacao, .projetos, .maquina])
        #expect(sections.map { $0.agents.map(\.id) } == [[proxima, hypatia], [kepler, galileo], []])
        #expect(PlanetsScreen.sections([]).allSatisfy { $0.agents.isEmpty })
    }

    @Test("Planetas fica entre Sistema e Tarefas na navegação, e --screen=planetas abre nela")
    func navigation() {
        #expect(Route.allCases.map(\.title) == ["Sistema", "Planetas", "Tarefas", "Aguardando você", "Fontes", "Modelos"])
        #expect(LaunchOptions(arguments: ["--demo", "--screen=planetas"]).route == .planetas)
        // O editor aberto por cima de uma tela volta para ela.
        #expect(Route.sistema.backLabel == "Voltar ao Sistema")
        #expect(Route.planetas.backLabel == "Voltar para Planetas")
    }

    @Test("A linha diz o estado, a função, o gatilho e o modelo; o VoiceOver ouve tudo numa frase")
    func row() throws {
        let agent = try #require(DemoSystem.design.agents.first { $0.id == kepler })
        #expect(PlanetRow.details(agent) == "Gatilho: Nova tarefa · Modelo: Claude Sonnet, esforço baixo")
        #expect(PlanetRow.spokenLabel(agent, status: .waitingForYou) ==
            "Kepler, organizador, aguardando você, predefinido. Coloca cada tarefa no projeto certo. Gatilho: Nova tarefa. Modelo: Claude Sonnet, esforço baixo, o padrão.")
        let hypatiaAgent = try #require(DemoSystem.design.agents.first { $0.id == hypatia })
        #expect(PlanetRow.details(hypatiaAgent).hasPrefix("Gatilho: Sexta 18:00 · Modelo: "))
    }

    @Test("A confirmação diz o que sai e o que fica; num predefinido, que ele não volta")
    func confirmation() throws {
        let native = try #require(DemoSystem.design.agents.first { $0.id == kepler })
        #expect(native.isNative)
        #expect(PlanetDeletion.button(native) == "Apagar Kepler…")
        #expect(PlanetDeletion.title(native) == "Apagar Kepler?")
        #expect(PlanetDeletion.message(native) ==
            "As decisões continuam no log; as ligações saem e os pedidos em Aguardando você expiram. Não dá para desfazer. Kepler é um planeta predefinido: apagado, não volta.")

        var launched = native
        launched.isNative = false
        launched.planet = "Draugr"
        #expect(PlanetDeletion.title(launched) == "Apagar Draugr?")
        #expect(PlanetDeletion.message(launched) ==
            "As decisões continuam no log; as ligações saem e os pedidos em Aguardando você expiram. Não dá para desfazer.")
    }

    @Test("Apagar tira o planeta, as ligações e os pedidos dele; as decisões ficam no log")
    func deletes() async throws {
        let (system, client) = await connected()
        #expect(system.snapshot.pendingApprovals.contains { $0.agent == kepler })
        #expect(system.snapshot.trajectories.contains { $0.to == kepler || $0.from == .agent(kepler) })
        guard case .decisions(let before) = try await client.send(.decisions(DecisionQuery(agents: [kepler], limit: 50))) else {
            Issue.record("o log não respondeu")
            return
        }
        #expect(!before.isEmpty)
        system.selection = kepler

        #expect(await system.deleteAgent(kepler))
        #expect(client.deleted == [kepler])
        #expect(!system.agents.contains { $0.id == kepler })
        #expect(!system.snapshot.trajectories.contains { $0.to == kepler || $0.from == .agent(kepler) })
        #expect(!system.snapshot.pendingApprovals.contains { $0.agent == kepler })
        #expect(system.notice == nil)
        // A seleção vai para outro planeta, e o inspetor não fica num planeta que não existe.
        #expect(system.selection == proxima)
        guard case .decisions(let after) = try await client.send(.decisions(DecisionQuery(agents: [kepler], limit: 50))) else {
            Issue.record("o log não respondeu")
            return
        }
        #expect(after.map(\.id) == before.map(\.id))

        // Os outros continuam, com as ligações que não passavam pelo Kepler.
        #expect(system.agents.map(\.id) == [proxima, hypatia, galileo])
        system.stop()
    }

    @Test("O Helper recusa apagar quem não existe: o motivo aparece e nada muda")
    func refused() async throws {
        let (system, client) = await connected()
        let before = system.agents
        #expect(await system.deleteAgent(AgentID("vesta")) == false)
        #expect(client.deleted == [AgentID("vesta")])
        #expect(system.notice == "Não existe um agente “vesta”.")
        #expect(system.agents == before)
        system.stop()
    }

    @Test("Desfazer o lançamento continua apagando pelo mesmo pedido")
    func undoUsesDelete() async throws {
        let (system, client) = await connected()
        let agent = try #require(system.agents.first { $0.id == galileo })
        await system.didLaunch(agent, detail: "entrou em órbita")
        #expect(system.undo?.agent == galileo)
        await system.undoLaunch()
        #expect(client.deleted == [galileo])
        #expect(system.undo == nil)
        #expect(!system.agents.contains { $0.id == galileo })
        system.stop()
    }

    @Test("Todo planeta tem editor, os predefinidos também: o ⌘K tem Editar para cada um (fase 9, etapa 5)")
    func editable() throws {
        let agents = DemoSystem.design.agents
        let commands = CommandCatalog.commands(CommandCatalog.Input(agents: agents))
        #expect(commands.filter { $0.id.hasSuffix(":editar") }.map(\.action) == agents.map { .configure($0.id) })
        #expect(commands.first { $0.id == "agente:kepler:editar" }?.detail == "Nome, função, instruções, entradas e saídas")
        #expect(commands.first { $0.id == "ir:planetas" }?.action == .go(.planetas))
    }
}
