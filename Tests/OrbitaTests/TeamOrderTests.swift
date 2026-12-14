import Foundation
import Testing
import OrbitaCore
@testable import Orbita

@MainActor
@Suite("Empresa: a ordem da equipe na barra lateral")
struct TeamOrderTests {
    private static let ceres = AgentID("ceres"), tita = AgentID("tita"), io = AgentID("io"), europa = AgentID("europa")
    private static let team = [ceres, tita, io, europa]

    /// Preferências só deste teste, apagadas no fim.
    private static func scratch(_ body: (UserDefaults) async throws -> Void) async rethrows {
        let name = "orbita-teste-ordem-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: name)!
        defer { defaults.removePersistentDomain(forName: name) }
        try await body(defaults)
    }

    @Test("Sem arrumação vale a ordem de criação; arrumada, quem chegou depois vai para o fim e quem saiu não atrapalha")
    func sorted() {
        #expect(TeamOrder().sorted(Self.team) { $0 } == Self.team)
        #expect(!TeamOrder().isCustom)

        let order = TeamOrder(ids: [Self.europa, AgentID("saiu"), Self.ceres])
        #expect(order.isCustom)
        #expect(order.sorted(Self.team) { $0 } == [Self.europa, Self.ceres, Self.tita, Self.io])
        // Uma lista qualquer por agente entra na mesma ordem.
        #expect(order.sorted([("io", 1), ("ceres", 2), ("europa", 3)]) { AgentID($0.0) }.map(\.1) == [3, 2, 1])
    }

    @Test("Mover guarda a lista inteira como ficou; a posição fora da lista para na ponta, e sem sair do lugar nada muda")
    func move() {
        var order = TeamOrder()
        order.move(Self.europa, to: 0, in: Self.team)
        #expect(order.ids == [Self.europa, Self.ceres, Self.tita, Self.io])
        order.move(Self.europa, to: 2, in: order.ids)
        #expect(order.ids == [Self.ceres, Self.tita, Self.europa, Self.io])
        order.move(Self.ceres, to: 99, in: order.ids)
        #expect(order.ids == [Self.tita, Self.europa, Self.io, Self.ceres])
        order.move(Self.io, to: -3, in: order.ids)
        #expect(order.ids == [Self.io, Self.tita, Self.europa, Self.ceres])

        var untouched = TeamOrder()
        untouched.move(Self.tita, to: 1, in: Self.team)
        untouched.move(AgentID("saiu"), to: 0, in: Self.team)
        #expect(!untouched.isCustom)
    }

    @Test("No arrasto, a linha cai a tantas linhas quantas o mouse andou, sem sair da lista, e as do caminho abrem o espaço")
    func drag() {
        // Cada linha ocupa 50 pontos; a lista tem 4.
        #expect(TeamOrder.landing(from: 3, translation: -150, stride: 50, count: 4) == 0)
        #expect(TeamOrder.landing(from: 3, translation: -400, stride: 50, count: 4) == 0)
        #expect(TeamOrder.landing(from: 0, translation: 100, stride: 50, count: 4) == 2)
        #expect(TeamOrder.landing(from: 0, translation: 24, stride: 50, count: 4) == 0)
        #expect(TeamOrder.landing(from: 0, translation: 26, stride: 50, count: 4) == 1)
        #expect(TeamOrder.landing(from: 1, translation: 900, stride: 50, count: 4) == 3)
        // Antes de a linha ser medida, nada sai do lugar.
        #expect(TeamOrder.landing(from: 1, translation: 80, stride: 0, count: 4) == 1)

        // A primeira desce duas: ela segue o mouse, e as duas seguintes sobem uma linha.
        func shifts(source: Int, target: Int, translation: CGFloat) -> [CGFloat] {
            (0..<4).map { TeamOrder.shift(of: $0, source: source, target: target, translation: translation, stride: 50, count: 4) }
        }
        #expect(shifts(source: 0, target: 2, translation: 100) == [100, -50, -50, 0])
        // A última sobe até o alto e não passa dele.
        #expect(shifts(source: 3, target: 0, translation: -400) == [50, 50, 50, -150])
        #expect(shifts(source: 1, target: 1, translation: 10) == [0, 10, 0, 0])
    }

    @Test("A ordem vai para as preferências do app e volta; a de criação apaga a chave")
    func persistence() async {
        await Self.scratch { defaults in
            #expect(TeamOrder.load(from: defaults) == TeamOrder())
            TeamOrder(ids: [Self.io, Self.ceres]).save(to: defaults)
            #expect(defaults.stringArray(forKey: TeamOrder.defaultsKey) == ["io", "ceres"])
            #expect(TeamOrder.load(from: defaults).ids == [Self.io, Self.ceres])
            TeamOrder().save(to: defaults)
            #expect(defaults.object(forKey: TeamOrder.defaultsKey) == nil)
        }
    }

    @Test("Mover um agente muda a equipe na tela e fica guardado; o retrato do Helper continua na ordem de criação")
    func model() async {
        await Self.scratch { defaults in
            let model = CompanyModel(client: DemoCompanyClient(replyDelay: .milliseconds(5)), retryDelay: .milliseconds(20), orderDefaults: defaults)
            model.start()
            await eventually { model.isConnected && model.agents.count == 4 }
            let created = model.snapshot.agents.map(\.id)
            #expect(model.agents.map(\.id) == created && !model.teamOrder.isCustom)

            model.moveAgent(Self.europa, to: 0)
            #expect(model.agents.map(\.id) == [Self.europa] + created.filter { $0 != Self.europa })
            // Só a tela muda: as Órbitas e os prompts seguem a ordem de criação.
            #expect(model.snapshot.agents.map(\.id) == created)
            #expect(model.inTeamOrder(created) { $0 }.first == Self.europa)

            // Outra janela, com as mesmas preferências, abre na ordem arrumada.
            let reopened = CompanyModel(client: DemoCompanyClient(replyDelay: .milliseconds(5)), retryDelay: .milliseconds(20), orderDefaults: defaults)
            reopened.start()
            await eventually { reopened.isConnected && reopened.agents.count == 4 }
            #expect(reopened.agents.first?.id == Self.europa)
            reopened.stop()

            model.resetTeamOrder()
            #expect(model.agents.map(\.id) == created)
            #expect(defaults.object(forKey: TeamOrder.defaultsKey) == nil)
            model.stop()
        }
    }

    @Test("Sem onde guardar (demonstração), a ordem vale só enquanto a janela vive")
    func inMemory() async {
        let model = CompanyModel(client: DemoCompanyClient(replyDelay: .milliseconds(5)), retryDelay: .milliseconds(20))
        model.start()
        await eventually { model.isConnected && model.agents.count == 4 }
        model.moveAgent(Self.io, to: 0)
        #expect(model.agents.first?.id == Self.io)
        #expect(UserDefaults.standard.object(forKey: TeamOrder.defaultsKey) == nil)
        model.stop()
    }
}
