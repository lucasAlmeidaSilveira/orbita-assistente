import Foundation
import Testing
import OrbitaCore
@testable import Orbita

@MainActor
@Suite("MenuBarModel · o painel da barra de menus")
struct MenuBarModelTests {
    /// A fonte Claude Code fica desligada, a não ser que o teste peça: o anel não entra no rótulo falado.
    private func connected(_ sample: DemoSystem = .design, plan: PlanUsageState = .disconnected) async -> (menu: MenuBarModel, client: StagedClient) {
        var sample = sample
        sample.plan = plan
        let client = StagedClient(DemoRuntimeClient(sample: sample))
        let system = SystemModel(client: client, retryDelay: .milliseconds(20))
        system.start()
        await eventually { system.connection == .connected }
        return (MenuBarModel(system: system), client)
    }

    /// A carga do design com `count` pedidos do Kepler.
    private func sample(approvals count: Int) -> DemoSystem {
        var sample = DemoSystem.design
        let first = sample.approvals[0]
        sample.approvals = (0..<count).map { index in
            ApprovalRequest(
                agent: first.agent, decision: first.decision, title: "Pedido \(index + 1)", proposed: [],
                createdAt: first.createdAt.addingTimeInterval(Double(index))
            )
        }
        return sample
    }

    @Test("Seções: Lume, Claude Code, agentes e “Aguardando você”; sem pedido a fila some; sem agente sobram o Lume e o Claude Code")
    func sections() async {
        let (menu, _) = await connected()
        #expect(menu.sections == [.lume, .claudeCode, .agents, .approvals])
        #expect(menu.lume == .online)
        #expect(menu.lumeDetail == "3 em órbita · 1 em eclipse")
        menu.system.stop()

        let (quiet, _) = await connected(sample(approvals: 0))
        #expect(quiet.sections == [.lume, .claudeCode, .agents])
        quiet.system.stop()

        var nobody = DemoSystem.design
        nobody.agents = []
        nobody.trajectories = []
        nobody.approvals = []
        let (empty, _) = await connected(nobody)
        #expect(empty.sections == [.lume, .claudeCode])
        #expect(empty.lumeDetail == "0 em órbita")
        empty.system.stop()
    }

    @Test("Sem Helper: só a seção do Lume, com o motivo, e nenhum número no ícone")
    func offline() async {
        let system = SystemModel(client: DeadRuntimeClient(), retryDelay: .seconds(60))
        let menu = MenuBarModel(system: system)
        #expect(menu.lume == .connecting)
        #expect(menu.sections == [.lume])
        #expect(menu.lumeDetail == "Conectando ao Helper…")
        #expect(menu.spokenStatus == "Órbita, conectando")

        system.start()
        await eventually { menu.lume != .connecting }
        guard case .offline(let reason) = menu.lume else {
            Issue.record("esperava o Helper fora do ar")
            return
        }
        #expect(menu.lumeDetail == reason)
        #expect(!reason.isEmpty)
        #expect(menu.sections == [.lume])
        #expect(menu.badge == nil)
        #expect(menu.agents.isEmpty)
        #expect(menu.spokenStatus == "Órbita, Helper fora do ar")
        system.stop()
    }

    @Test("Contagem: o ícone leva o total; o painel mostra 3 pedidos e diz quantos ficaram atrás de “Ver todos”")
    func count() async {
        let (one, _) = await connected()
        #expect(one.badge == "◐ 1")
        #expect(one.pendingCount == 1)
        #expect(one.approvals.map(\.title) == ["Mover 2 tarefas para “Loja”"])
        #expect(one.hiddenApprovals == 0)
        #expect(one.spokenStatus == "Órbita, 1 pedido aguardando você")
        #expect(one.planet(of: one.approvals[0]) == "Kepler")
        one.system.stop()

        let (five, _) = await connected(sample(approvals: 5))
        #expect(five.badge == "◐ 5")
        #expect(five.approvals.map(\.title) == ["Pedido 1", "Pedido 2", "Pedido 3"])
        #expect(five.hiddenApprovals == 2)
        #expect(five.spokenStatus == "Órbita, 5 pedidos aguardando você")
        five.system.stop()

        let (none, _) = await connected(sample(approvals: 0))
        #expect(none.badge == nil)
        #expect(none.approvals.isEmpty)
        #expect(none.spokenStatus == "Órbita, 3 em órbita · 1 em eclipse")
        none.system.stop()
    }

    @Test("Aprovar pelo menu manda o mesmo pedido do botão do app e tira o pedido da fila")
    func approveFromTheMenu() async throws {
        let (menu, client) = await connected(sample(approvals: 2))
        let first = try #require(menu.approvals.first)
        #expect(menu.system.status(of: kepler) == .waitingForYou)

        await menu.resolve(first, approve: true)
        #expect(client.resolved.map(\.id) == [first.id])
        #expect(client.resolved.map(\.approve) == [true])
        await eventually { menu.pendingCount == 1 }
        #expect(menu.badge == "◐ 1")
        #expect(menu.approvals.map(\.title) == ["Pedido 2"])

        // Recusar é o mesmo pedido, com `approve: false`.
        let second = try #require(menu.approvals.first)
        await menu.resolve(second, approve: false)
        #expect(client.resolved.map(\.approve) == [true, false])
        await eventually { menu.pendingCount == 0 }
        #expect(menu.sections == [.lume, .claudeCode, .agents])
        #expect(menu.badge == nil)
        #expect(menu.system.status(of: kepler) == .orbiting)

        // O que o Helper recusa aparece como aviso, no painel e na janela.
        await menu.resolve(second, approve: true)
        #expect(menu.system.notice == "Esse pedido não existe ou já foi resolvido.")
        menu.system.stop()
    }

    @Test("Agentes: quem pede você e quem parou vêm antes; eclipse por último; além de 10, só a contagem")
    func agents() async {
        let (menu, _) = await connected()
        #expect(menu.agents.map(\.manifest.planet) == ["Kepler", "Proxima", "Galileo", "Hypatia"])
        #expect(menu.agents.map(\.status) == [.waitingForYou, .orbiting, .orbiting, .eclipse])
        #expect(menu.hiddenAgents == 0)
        menu.system.stop()

        let (stopped, _) = await connected(.budgetExhausted)
        #expect(stopped.agents.first { $0.status == .budgetExceeded }?.manifest.planet == "Proxima")
        #expect(stopped.agents.map(\.manifest.planet).prefix(2) == ["Kepler", "Proxima"])
        #expect(stopped.lumeDetail == "2 em órbita · 1 em eclipse · 1 sem orçamento")
        stopped.system.stop()

        let (crowded, _) = await connected(.crowded)
        #expect(crowded.agents.count == MenuBarModel.agentLimit)
        #expect(crowded.hiddenAgents == crowded.system.agents.count - MenuBarModel.agentLimit)
        #expect(crowded.hiddenAgents > 0)
        // O eclipse fica por último: é o que cai fora da lista quando ela enche.
        #expect(!crowded.agents.contains { $0.status == .eclipse })
        crowded.system.stop()
    }

    @Test("Clicar num agente do painel seleciona o planeta para a janela abrir nele")
    func select() async {
        let (menu, _) = await connected()
        #expect(menu.system.selection == proxima)
        menu.select(kepler)
        #expect(menu.system.selection == kepler)
        menu.system.stop()
    }
}

@MainActor
@Suite("AppRouter · pedidos de navegação de fora da janela")
struct AppRouterTests {
    @Test("O pedido fica pendente até a janela pegar; pegar limpa; o mais novo vale")
    func pending() {
        let router = AppRouter()
        #expect(router.pending == nil)
        #expect(router.take() == nil)
        #expect(!router.isWindowVisible)

        router.request(.route(.tarefas))
        router.request(.route(.aguardando))
        #expect(router.pending == .route(.aguardando))
        #expect(router.take() == .route(.aguardando))
        #expect(router.pending == nil)
        #expect(router.take() == nil)
    }

    @Test("A navegação tem as seis telas, Fontes (fase 7) e Planetas (fase 9) inclusive")
    func routes() {
        #expect(Route.allCases == [.sistema, .planetas, .tarefas, .aguardando, .fontes, .modelos])
        #expect(Route.fontes.title == "Fontes")
        #expect(LaunchOptions(arguments: ["--screen=fontes"]).route == .fontes)
    }
}
