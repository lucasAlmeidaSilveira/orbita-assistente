import Foundation
import Testing
import OrbitaCore
import OrbitaDesign
@testable import Orbita

/// Esforço e consumo na tela Modelos. O consumo só é mostrado: não há limite.
@MainActor
@Suite("Modelos · esforço e consumo")
struct UsageScreenTests {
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

    @Test("A tela carrega o consumo de hoje, sem limite: o Lume primeiro, depois cada agente")
    func loadsUsage() async throws {
        let model = ProvidersModel(client: DemoRuntimeClient(sample: .design))
        #expect(model.usage == .empty)
        await model.load()
        #expect(model.usage.lines.map(\.account.rawValue) == ["lume", "proxima", "hypatia", "kepler", "galileo"])
        let lume = try #require(model.usage.line(for: .lume))
        #expect(UsagePresentation.summary(lume) == "18.600 tokens hoje · ≈ US$ 0,31 · 4 chamadas")
        let spent = try #require(model.usage.line(for: proxima))
        #expect(UsagePresentation.summary(spent) == "34.200 tokens hoje · ≈ US$ 0,09 · 41 chamadas")
    }

    @Test("Nenhum agente fica parado por consumo: todos os ligados estão em órbita ou pedem você")
    func nobodyStops() async throws {
        let (system, _) = await connected()
        #expect(system.statusLine == "LUME ONLINE · 3 EM ÓRBITA · 1 EM ECLIPSE")
        for agent in system.agents where agent.isEnabled {
            #expect([.orbiting, .waitingForYou].contains(system.status(of: agent.id)))
        }
    }

    @Test("Com a tela aberta, uma decisão nova faz o consumo ser lido de novo; numa rajada, uma vez só")
    func followsUpdates() async throws {
        let client = CountingClient(DemoRuntimeClient())
        let model = ProvidersModel(client: client, usageDelay: .milliseconds(30))
        await model.load()
        #expect(client.usageRequests == 1)

        let (stream, sink) = AsyncStream.makeStream(of: RuntimeUpdate.self)
        let following = Task { await model.follow(stream) }
        // Uma rajada de avisos, como quando os agentes gastam tokens: uma leitura só.
        for _ in 1...5 { sink.yield(.snapshot(.empty)) }

        await eventually { client.usageRequests == 2 }
        try await Task.sleep(for: .milliseconds(90))
        #expect(client.usageRequests == 2)
        sink.finish()
        await following.value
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
