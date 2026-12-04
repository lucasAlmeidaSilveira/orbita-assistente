import Foundation
import Testing
import OrbitaCore
import OrbitaDesign
@testable import Orbita

private let cassini = AgentID("cassini")

@MainActor
@Suite("Fontes · o modelo da tela")
struct SourcesModelTests {
    private static let connected = PlanUsageState(isConnected: true, usage: PlanUsageModelTests.reading())

    @Test("Cada botão manda o pedido certo ao Helper, e nada mais")
    func requests() async throws {
        let harness = await PlanUsageModelTests.harness(Self.connected)
        let model = SourcesModel(system: harness.menu.system, plan: harness.plan)
        await model.refreshNow()
        var preferences = harness.plan.state.preferences
        preferences.refreshSeconds = 300
        preferences.ringMetric = .weekly
        preferences.showsPercent = false
        await model.setPreferences(preferences)
        #expect(harness.plan.state.preferences == preferences, "a tela muda quando o Helper responde")
        await model.disconnect()
        #expect(!harness.plan.state.isConnected)
        await model.connect()
        #expect(harness.plan.state.isConnected)
        #expect(harness.client.planRequests == ["status", "refresh 0", "preferences", "disconnect", "connect"])
        harness.stop()
    }

    @Test("O WhatsApp: o estado vem do Helper e acompanha os avisos; o botão é de quem escuta")
    func whatsapp() async throws {
        let harness = await PlanUsageModelTests.harness(Self.connected)
        let model = SourcesModel(system: harness.menu.system, plan: harness.plan)
        #expect(model.whatsapp == nil)
        await model.loadWhatsApp()
        #expect(model.whatsapp?.state == .connected)
        #expect(model.whatsappListener?.planet == "Proxima")

        let (updates, continuation) = AsyncStream<RuntimeUpdate>.makeStream()
        continuation.yield(.whatsapp(WhatsAppStatus(state: .waitingForQR, qrCode: "qr")))
        continuation.finish()
        await model.follow(updates)
        #expect(model.whatsapp?.state == .waitingForQR)
        harness.stop()
    }

    @Test("Quem recebe os limites: só a ligação que entrega agora (não pausada, com o agente em órbita)")
    func routes() async throws {
        let linked = try await Self.model(DemoSystem.design.withClaudeCodeWatch())
        #expect(linked.model.claudeCodeLinks == [SourcesPresentation.Link(planet: "Cassini", threshold: .above90)])
        #expect(linked.model.routes == "Cassini recebe a leitura que passar de 90%.")
        linked.model.system.stop()

        var paused = DemoSystem.design.withClaudeCodeWatch()
        paused.trajectories = paused.trajectories.map { trajectory in
            var trajectory = trajectory
            if trajectory.from == .source(.claudeCode) { trajectory.isPaused = true }
            return trajectory
        }
        let pausedModel = try await Self.model(paused)
        #expect(pausedModel.model.claudeCodeLinks.isEmpty)
        #expect(pausedModel.model.routes.hasPrefix("Nenhum agente recebe os limites."))
        pausedModel.model.system.stop()

        var eclipse = DemoSystem.design.withClaudeCodeWatch()
        eclipse.agents = eclipse.agents.map { agent in
            var agent = agent
            if agent.id == cassini { agent.isEnabled = false }
            return agent
        }
        let eclipseModel = try await Self.model(eclipse)
        #expect(eclipseModel.model.claudeCodeLinks.isEmpty)
        eclipseModel.model.system.stop()
    }

    @Test("Aberta, Fontes relê a leitura velha e faz a hora andar; o painel e Fontes dividem o mesmo relógio")
    func viewers() async {
        let harness = await PlanUsageModelTests.harness(PlanUsageState(isConnected: true, usage: PlanUsageModelTests.reading(age: 31)))
        harness.plan.sourcesDidOpen()
        await eventually { harness.client.planRequests.contains("refresh 30") }
        await eventually { harness.sleeper.pending.contains(.seconds(30)) }
        #expect(harness.plan.viewers == [.sources])

        // O painel abre e fecha com Fontes aberta: o relógio continua, um só.
        harness.plan.panelDidOpen()
        #expect(harness.plan.viewers == [.sources, .panel])
        harness.plan.panelDidClose()
        #expect(harness.sleeper.pending.filter { $0 == .seconds(30) }.count == 1)

        harness.plan.sourcesDidClose()
        await eventually { !harness.sleeper.pending.contains(.seconds(30)) }
        #expect(harness.plan.viewers.isEmpty)
        harness.stop()
    }

    private static func model(_ sample: DemoSystem) async throws -> (model: SourcesModel, client: StagedClient) {
        let client = StagedClient(DemoRuntimeClient(sample: sample))
        let system = SystemModel(client: client, retryDelay: .milliseconds(20))
        let plan = PlanUsageModel(system: system)
        system.start()
        await eventually { system.connection == .connected && !system.snapshot.trajectories.isEmpty }
        return (SourcesModel(system: system, plan: plan), client)
    }
}
