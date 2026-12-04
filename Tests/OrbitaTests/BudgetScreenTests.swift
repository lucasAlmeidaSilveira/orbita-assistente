import Foundation
import Testing
import OrbitaCore
import OrbitaDesign
@testable import Orbita

/// Fase 6, etapa 2: esforço, limites e consumo na tela Modelos, e o agente parado pelo orçamento.
@MainActor
@Suite("Modelos · esforço, limites e consumo")
struct BudgetScreenTests {
    private func connected(_ sample: DemoSystem = .design) async -> (SystemModel, StagedClient) {
        let client = StagedClient(DemoRuntimeClient(sample: sample))
        let system = SystemModel(client: client, retryDelay: .milliseconds(20))
        system.start()
        await eventually { system.connection == .connected && !system.agents.isEmpty }
        return (system, client)
    }

    @Test("Escolher o esforço manda o mesmo manifesto só com o esforço trocado; o padrão volta com nil")
    func setsEffort() async throws {
        let (system, client) = await connected()
        let before = try #require(system.agents.first { $0.id == proxima })
        #expect(before.model.effort == nil)

        await system.setEffort(proxima, .high)
        var expected = before
        expected.model.effort = .high
        #expect(client.sentManifests.last == expected)
        #expect(system.agents.first { $0.id == proxima }?.effectiveEffort == .high)

        // O mesmo esforço de novo não manda nada.
        await system.setEffort(proxima, .high)
        #expect(client.sentManifests.count == 1)

        // A demonstração, como o Helper, já incrementou a versão: vale o manifesto da vez, só sem o esforço.
        var reset = try #require(system.agents.first { $0.id == proxima })
        await system.setEffort(proxima, nil)
        reset.model.effort = nil
        #expect(client.sentManifests.last == reset)
        #expect(system.agents.first { $0.id == proxima }?.effectiveEffort == before.defaultEffort)
    }

    @Test("Trocar o modelo mantém o esforço escolhido")
    func modelChangeKeepsEffort() async throws {
        let (system, client) = await connected()
        await system.setEffort(proxima, .medium)
        let current = try #require(system.agents.first { $0.id == proxima }).model
        let other = try #require(ModelCatalog.entries.map(\.model).first { !$0.isSameModel(as: current) })

        await system.setModel(proxima, other)
        let sent = try #require(client.sentManifests.last)
        #expect(sent.model.isSameModel(as: other))
        #expect(sent.model.effort == .medium)

        // O catálogo não traz esforço: escolher o modelo que já está não mexe em nada.
        await system.setModel(proxima, other)
        #expect(client.sentManifests.count == 2)
    }

    @Test("Os limites vão no manifesto; recusados, o aviso aparece e o limite fica o de antes")
    func setsBudget() async throws {
        let (system, client) = await connected()
        let before = try #require(system.agents.first { $0.id == proxima })
        let raised = Budget(maxTokensPerDay: 500_000, maxCallsPerMinute: 30)

        #expect(await system.setBudget(proxima, raised))
        var expected = before
        expected.budget = raised
        #expect(client.sentManifests.last == expected)
        #expect(system.agents.first { $0.id == proxima }?.budget == raised)

        // O mesmo limite de novo já está valendo: nada a mandar.
        #expect(await system.setBudget(proxima, raised))
        #expect(client.sentManifests.count == 1)

        client.refusesManifest = true
        #expect(await system.setBudget(proxima, Budget(maxTokensPerDay: 900_000, maxCallsPerMinute: 30)) == false)
        #expect(system.notice == "Manifesto recusado no teste.")
        #expect(system.agents.first { $0.id == proxima }?.budget == raised)
    }

    @Test("Quem gastou os tokens do dia aparece parado, com a hora da volta e o que ficou sem decisão")
    func exhaustedAgent() async throws {
        let (system, _) = await connected(.budgetExhausted)
        #expect(system.status(of: proxima) == .budgetExceeded)
        let pause = try #require(system.budgetPause(of: proxima))
        #expect(pause.missed == 37)
        #expect(pause.resumesAt == DemoSystem.midnight)
        #expect(system.budgetPause(of: kepler) == nil)
        // Ligado, mas sem decidir: não conta como "em órbita" no cabeçalho.
        #expect(system.statusLine == "LUME ONLINE · 2 EM ÓRBITA · 1 EM ECLIPSE · 1 SEM ORÇAMENTO")
        let manifest = try #require(system.agents.first { $0.id == proxima })
        #expect(manifest.stateLine(system.status(of: proxima)) == "✕ ESCUTA WHATSAPP · ORÇAMENTO ESGOTADO")
    }

    @Test("A tela carrega o consumo de hoje: o Lume primeiro, depois cada agente")
    func loadsUsage() async throws {
        let model = ProvidersModel(client: DemoRuntimeClient(sample: .budgetExhausted))
        #expect(model.usage == .empty)
        await model.load()
        #expect(model.usage.lines.map(\.account.rawValue) == ["lume", "proxima", "hypatia", "kepler", "galileo"])
        let lume = try #require(model.usage.line(for: .lume))
        #expect(lume.budget == .lume && !lume.isExhausted)
        #expect(UsagePresentation.summary(lume) == "18.600 de 300.000 tokens hoje · ≈ US$ 0,31 · 4 chamadas")
        let spent = try #require(model.usage.line(for: proxima))
        #expect(spent.isExhausted)
        #expect(UsagePresentation.summary(spent) == "200.400 de 200.000 tokens hoje · ≈ US$ 0,52 · 212 chamadas")
    }

    @Test("O orçamento do Lume é gravado pelo Helper; fora da faixa, volta o motivo e nada muda")
    func setsLumeBudget() async throws {
        let model = ProvidersModel(client: DemoRuntimeClient())
        await model.load()
        let budget = Budget(maxTokensPerDay: 50_000, maxCallsPerMinute: 5)
        #expect(await model.setLumeBudget(budget) == nil)
        #expect(model.usage.line(for: .lume)?.budget == budget)

        let refusal = await model.setLumeBudget(Budget(maxTokensPerDay: 0, maxCallsPerMinute: 5))
        #expect(refusal == "O limite de tokens por dia vai de 1.000 a 50.000.000.")
        #expect(model.usage.line(for: .lume)?.budget == budget)
    }

    @Test("Com a tela aberta, uma decisão nova faz o consumo ser lido de novo; numa rajada, uma vez só")
    func followsUpdates() async throws {
        let client = CountingClient(DemoRuntimeClient())
        let model = ProvidersModel(client: client, usageDelay: .milliseconds(30))
        await model.load()
        #expect(client.usageRequests == 1)

        let (stream, sink) = AsyncStream.makeStream(of: RuntimeUpdate.self)
        let following = Task { await model.follow(stream) }
        // Mudou pelas costas da tela, como quando um agente gasta tokens.
        _ = await client.base.send(.setLumeBudget(Budget(maxTokensPerDay: 70_000, maxCallsPerMinute: 10)))
        for _ in 1...5 { sink.yield(.snapshot(.empty)) }

        await eventually { model.usage.line(for: .lume)?.budget.maxTokensPerDay == 70_000 }
        #expect(client.usageRequests == 2)
        sink.finish()
        await following.value
    }

    @Test("--demo=orcamento abre a demonstração com o Proxima parado pelo orçamento")
    func launchOption() {
        let options = LaunchOptions(arguments: ["--demo=orcamento", "--screen=modelos"])
        #expect(options.demo && options.exhausted && options.route == .modelos)
        #expect(options.demoSample.usage[proxima]?.missed == 37)
        #expect(LaunchOptions(arguments: ["--demo"]).demoSample.usage[proxima]?.missed == 0)
        #expect(!LaunchOptions(arguments: ["--demo=cheio"]).exhausted)
    }
}

/// Conta os pedidos de consumo que a tela fez.
@MainActor
private final class CountingClient: RuntimeClient {
    let base: DemoRuntimeClient
    private(set) var usageRequests = 0

    init(_ base: DemoRuntimeClient) {
        self.base = base
    }

    func send(_ request: RuntimeRequest) async throws -> RuntimeResponse {
        if case .usage = request { usageRequests += 1 }
        return await base.send(request)
    }

    func subscribe() async throws -> AsyncStream<RuntimeUpdate> {
        await base.subscribe()
    }
}
