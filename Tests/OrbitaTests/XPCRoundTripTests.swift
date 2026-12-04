import Foundation
import Testing
import OrbitaCore
import OrbitaDesign
import OrbitaProviders
import OrbitaRuntime
import OrbitaStore
@testable import Orbita

private let resources = URL(fileURLWithPath: #filePath)
    .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    .appendingPathComponent("Resources")

/// O runtime de verdade atrás de um listener XPC anônimo, com os planetas de exemplo.
private struct Helper {
    let database: OrbitaDatabase
    let secrets = InMemorySecretStore()
    let runtime: RuntimeService
    let server: RuntimeXPCServer

    init() async throws {
        database = try OrbitaDatabase.inMemory()
        runtime = RuntimeService(database: database, providers: [], keyring: ProviderKeyring(store: secrets))
        try await runtime.start(seed: try SeedData.load(from: resources))
        server = RuntimeXPCServer(runtime: runtime, listener: .anonymous())
        server.resume()
    }

    func client() -> XPCRuntimeClient {
        XPCRuntimeClient(target: .endpoint(server.endpoint))
    }

    func shutDown() async {
        server.invalidate()
        await runtime.stop()
    }
}

@MainActor
@Suite("App ↔ Helper por XPC")
struct XPCRoundTripTests {
    @Test("Pausar pelo modelo da tela vira ○ ECLIPSE depois da ida e volta pelo Helper")
    func pauseBecomesEclipse() async throws {
        let helper = try await Helper()
        let model = SystemModel(client: helper.client(), retryDelay: .milliseconds(20))
        model.start()
        await eventually { model.connection == .connected }

        #expect(Set(model.agents.map(\.id.rawValue)) == ["proxima", "kepler", "galileo", "hypatia"])
        #expect(model.selection != nil)
        #expect(model.status(of: proxima) == .orbiting)
        #expect(model.statusLine == "LUME ONLINE · 3 EM ÓRBITA · 1 EM ECLIPSE")

        await model.setEnabled(proxima, false)
        await eventually { model.status(of: proxima) == .eclipse }

        let manifest = try #require(model.agents.first { $0.id == proxima })
        #expect(manifest.isEnabled == false)
        #expect(manifest.stateLine(model.status(of: proxima)) == "○ ESCUTA WHATSAPP · ECLIPSE")
        #expect(model.statusLine == "LUME ONLINE · 2 EM ÓRBITA · 2 EM ECLIPSE")
        #expect(model.notice == nil)
        // O estado saiu do banco do Helper, não de um palpite da interface.
        #expect(try await helper.database.manifests.get(proxima)?.isEnabled == false)

        await model.setEnabled(proxima, true)
        await eventually { model.status(of: proxima) == .orbiting }
        model.stop()
        await helper.shutDown()
    }

    @Test("Mudança feita por outra conexão chega por aviso")
    func pushesReachTheModel() async throws {
        let helper = try await Helper()
        let model = SystemModel(client: helper.client(), retryDelay: .milliseconds(20))
        model.start()
        await eventually { model.connection == .connected }

        let other = helper.client()
        guard case .ok = try await other.send(.setEnabled(kepler, false)) else {
            Issue.record("o Helper recusou")
            return
        }
        await eventually { model.status(of: kepler) == .eclipse }
        model.stop()
        await helper.shutDown()
    }

    @Test("Manifesto inválido volta com o motivo e a tela não muda")
    func invalidManifestIsReported() async throws {
        let helper = try await Helper()
        let client = helper.client()
        guard case .snapshot(let snapshot) = try await client.send(.snapshot) else {
            Issue.record("sem snapshot")
            return
        }
        var manifest = try #require(snapshot.agents.first { $0.id == proxima })
        manifest.outputs = [.task, .alert]
        guard case .invalid(let issues) = try await client.send(.upsertManifest(manifest)) else {
            Issue.record("deveria ser inválido")
            return
        }
        #expect(issues.map(\.field) == ["outputs"])
        await helper.shutDown()
    }

    @Test("Autonomia trocada no inspetor é gravada pelo Helper")
    func autonomy() async throws {
        let helper = try await Helper()
        let model = SystemModel(client: helper.client(), retryDelay: .milliseconds(20))
        model.start()
        await eventually { model.connection == .connected }

        await model.setAutonomy(proxima, .act)
        await eventually { model.agents.first { $0.id == proxima }?.autonomy == .act }
        let stored = try #require(try await helper.database.manifests.get(proxima))
        #expect(stored.autonomy == .act)
        #expect(stored.version == 2)
        model.stop()
        await helper.shutDown()
    }

    @Test("A chave vai para o cofre do Helper e a tela só fica sabendo que existe")
    func providerKey() async throws {
        let helper = try await Helper()
        // Sem adaptador registrado o runtime recusa a chave: o erro aparece na tela.
        let providers = ProvidersModel(client: helper.client())
        await providers.load()
        #expect(providers.providers.map(\.provider) == ProviderID.allCases)
        providers.draftKey = "sk-ant-teste"
        await providers.saveKey(for: .anthropic)
        #expect(providers.failed)
        #expect(providers.draftKey == "sk-ant-teste")
        #expect(try helper.secrets.secret(for: "provider.anthropic") == nil)
        await helper.shutDown()
    }

    @Test("Consumo, limites e esforço passam pelo Helper: gravados no banco dele e de volta na tela")
    func usageAndBudgets() async throws {
        let helper = try await Helper()
        let model = SystemModel(client: helper.client(), retryDelay: .milliseconds(20))
        model.start()
        await eventually { model.connection == .connected }
        let providers = ProvidersModel(client: helper.client())
        await providers.load()

        // Ninguém gastou nada ainda: o Lume primeiro, depois os quatro planetas, todos com o limite deles.
        #expect(providers.usage.lines.count == 5)
        #expect(providers.usage.lines.first?.account == .lume)
        #expect(providers.usage.lines.allSatisfy { $0.tokens == 0 && $0.calls == 0 && !$0.isExhausted })
        #expect(providers.usage.line(for: .lume)?.budget == .lume)
        #expect(providers.usage.resetsAt > Date())
        #expect(model.snapshot.budgetPauses.isEmpty)

        // O orçamento do Lume fica no banco do Helper.
        let lume = Budget(maxTokensPerDay: 80_000, maxCallsPerMinute: 4)
        #expect(await providers.setLumeBudget(lume) == nil)
        #expect(providers.usage.line(for: .lume)?.budget == lume)
        #expect(await providers.setLumeBudget(Budget(maxTokensPerDay: 10, maxCallsPerMinute: 4)) == "O limite de tokens por dia vai de 1.000 a 50.000.000.")

        // Limite e esforço do agente vão no manifesto.
        let raised = Budget(maxTokensPerDay: 500_000, maxCallsPerMinute: 30)
        #expect(await model.setBudget(proxima, raised))
        await model.setEffort(proxima, .high)
        let stored = try #require(try await helper.database.manifests.get(proxima))
        #expect(stored.budget == raised)
        #expect(stored.model.effort == .high)
        await providers.loadUsage()
        #expect(providers.usage.line(for: proxima)?.budget == raised)

        // Limite fora da faixa: o Helper recusa e diz por quê.
        #expect(await model.setBudget(proxima, Budget(maxTokensPerDay: 500_000, maxCallsPerMinute: 0)) == false)
        #expect(model.notice == "O limite de chamadas por minuto vai de 1 a 600.")
        #expect(try await helper.database.manifests.get(proxima)?.budget == raised)
        model.stop()
        await helper.shutDown()
    }

    @Test("Queda da conexão: o modelo avisa e volta sozinho")
    func reconnects() async throws {
        let helper = try await Helper()
        let client = helper.client()
        let model = SystemModel(client: client, retryDelay: .milliseconds(20))
        model.start()
        await eventually { model.connection == .connected }

        client.disconnect()
        await eventually { model.connection != .connected }
        await eventually { model.connection == .connected }

        // Depois de reconectar, os avisos voltam a chegar.
        guard case .ok = try await helper.client().send(.setEnabled(kepler, false)) else {
            Issue.record("o Helper recusou")
            return
        }
        await eventually { model.status(of: kepler) == .eclipse }
        model.stop()
        await helper.shutDown()
    }

    @Test("Sem Helper do outro lado o pedido falha em vez de travar")
    func unreachable() async throws {
        let listener = NSXPCListener.anonymous()
        let client = XPCRuntimeClient(target: .endpoint(listener.endpoint), timeout: .milliseconds(300))
        listener.invalidate()
        await #expect(throws: RuntimeClientError.unavailable) {
            _ = try await client.send(.snapshot)
        }
        await #expect(throws: RuntimeClientError.unavailable) {
            _ = try await client.subscribe()
        }
    }

    @Test("Atualizar os limites espera a leitura inteira (login e rede); conectar e o resto respondem na hora")
    func planRefreshPatience() throws {
        for maxAge in [0.0, 30] {
            let patience = try #require(XPCRuntimeClient.patience(for: .planUsageRefresh(maxAge: maxAge)))
            #expect(patience > .seconds(PlanUsageTimeouts.read), "o prazo do pedido passa da leitura mais lenta")
        }
        #expect(XPCRuntimeClient.patience(for: .planUsageConnect) == nil)
        #expect(XPCRuntimeClient.patience(for: .planUsageStatus) == nil)
        #expect(XPCRuntimeClient.patience(for: .planUsageDisconnect) == nil)
    }

    @Test("Os pedidos que leem o Claude Code esperam a leitura mais lenta; voltar à chave e aceitar o método respondem na hora")
    func claudeCodePatience() throws {
        for request in [RuntimeRequest.refreshClaudeCode, .setAnthropicAccess(.claudeCode), .claudeCodeLogin] {
            let patience = try #require(XPCRuntimeClient.patience(for: request))
            #expect(patience > .seconds(ClaudeCodeTimeouts.read), "o prazo do pedido passa da leitura mais lenta")
        }
        #expect(XPCRuntimeClient.patience(for: .setAnthropicAccess(.apiKey)) == nil)
        #expect(XPCRuntimeClient.patience(for: .confirmClaudeCodeAuth) == nil)
    }

    @Test("As instruções originais e as ligações que acompanham o manifesto passam pelo XPC (fase 9)")
    func planetEditingRoundTrip() async throws {
        let helper = try await Helper()
        let client = helper.client()
        guard case .snapshot(let snapshot) = try await client.send(.snapshot) else { Issue.record("sem snapshot"); return }
        var kepler = try #require(snapshot.agents.first { $0.id == AgentID("kepler") })
        kepler.planet = "Vesta"
        guard case .instructions(let original) = try await client.send(.originalInstructions(kepler)) else {
            Issue.record("esperava as instruções")
            return
        }
        #expect(original.hasPrefix("Você é o Vesta. Você recebe tarefas propostas por outros agentes e as organiza."))

        kepler.instructions = "Você é o Vesta. Só observe as tarefas."
        kepler.outputs = []
        kepler.permissions = [.readMessages]
        guard case .ok = try await client.send(.upsertManifest(kepler)) else {
            Issue.record("o Helper recusou o manifesto")
            return
        }
        guard case .snapshot(let after) = try await client.send(.snapshot) else { Issue.record("sem snapshot"); return }
        let stored = try #require(after.agents.first { $0.id == kepler.id })
        #expect(stored.planet == "Vesta")
        #expect(stored.instructions == "Você é o Vesta. Só observe as tarefas.")
        #expect(!after.trajectories.contains { $0.from == .agent(kepler.id) })
        await helper.shutDown()
    }
}
