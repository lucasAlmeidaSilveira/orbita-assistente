import Foundation
import Testing
import OrbitaConnectors
import OrbitaCore
import OrbitaProviders
import OrbitaStore
@testable import OrbitaRuntime

private extension CompanyResponse {
    var plan: PlanUsageState? {
        if case .planUsage(let state) = self { return state }
        return nil
    }

    var claudeCode: ClaudeCodeStatus?? {
        if case .claudeCode(let status) = self { return .some(status) }
        return nil
    }
}

/// O Claude Code na empresa: o estado do acesso, os limites do plano e a porta XPC.
@Suite("Empresa: Claude Code e XPC")
struct CompanyClaudeCodeTests {
    private static func agent(_ planet: String) -> Agent {
        Agent(id: AgentID(planet: planet), planet: planet, role: "Cargo", context: "Você é \(planet).", createdAt: testDate)
    }

    @Test("Ao subir, o estado do Claude Code é lido, o caminho é gravado e as telas são avisadas")
    func readsOnStart() async throws {
        let database = try OrbitaDatabase.inMemory()
        try await database.settings.set("api_key", for: ClaudeCodeSettings.acceptedMethodKey)
        let access = FakeClaudeCodeAccess(.connectedMax)
        let company = Company(database: database, provider: FixtureProvider([]), claudeCode: access, now: { testDate })
        let updates = await company.updates()
        try await company.start()
        try await eventually { try await database.settings.value(for: ClaudeCodeSettings.pathKey) == "/opt/homebrew/bin/claude" }
        #expect(access.configured == [.init(path: nil, method: "api_key")])
        #expect(access.reads == 1)
        #expect(await company.handle(.claudeCodeStatus).claudeCode == .some(.connectedMax))
        await company.stop()
        var pushed: [ClaudeCodeStatus?] = []
        for await update in updates {
            if case .claudeCode(let status) = update { pushed.append(status) }
        }
        #expect(pushed.last == .some(.connectedMax))
    }

    @Test("Verificar de novo lê o estado, e o Claude Code pronto tira a falha guardada dos agentes")
    func refreshClearsFailures() async throws {
        let database = try OrbitaDatabase.inMemory()
        try await database.agents.upsert(Self.agent("Titã"))
        let access = FakeClaudeCodeAccess(.signedOutNow)
        let company = Company(
            database: database, provider: FixtureProvider([.failure(.claudeCodeSignedOut)]), claudeCode: access, now: { testDate }
        )
        try await company.start()
        try await eventually { access.reads == 1 }
        guard case .conversation(let direct) = await company.handle(.directConversation(AgentID("tita"))) else { return }
        _ = await company.handle(.send(conversation: direct.conversation.id, text: "Oi."))
        try await eventually {
            guard case .snapshot(let snapshot) = await company.handle(.snapshot) else { return false }
            if case .failing = snapshot.activity[AgentID("tita")] { return true }
            return false
        }

        access.set(.connectedMax)
        #expect(await company.handle(.refreshClaudeCode).claudeCode == .some(.connectedMax))
        guard case .snapshot(let snapshot) = await company.handle(.snapshot) else { return }
        #expect(snapshot.activity[AgentID("tita")] == .idle)
    }

    @Test("Entrar abre o script no Terminal, e “usar assim mesmo” grava o método aceito")
    func loginAndAccept() async throws {
        let database = try OrbitaDatabase.inMemory()
        let access = FakeClaudeCodeAccess(.withAPIKey)
        let terminal = FakeTerminal()
        let company = Company(database: database, provider: FixtureProvider([]), claudeCode: access, terminal: terminal, now: { testDate })
        try await company.start()
        try await eventually { access.reads == 1 }
        guard case .ok = await company.handle(.claudeCodeLogin) else {
            Issue.record("o login não abriu")
            return
        }
        #expect(terminal.scripts.count == 1)

        let accepted = await company.handle(.confirmClaudeCodeAuth).claudeCode
        #expect(accepted??.isOtherCredentialAccepted == true)
        #expect(try await database.settings.value(for: ClaudeCodeSettings.acceptedMethodKey) == "api_key")

        // Sem a conexão (cópia sem o Claude Code), os pedidos dizem isso.
        let bare = Company(database: try OrbitaDatabase.inMemory(), provider: FixtureProvider([]), now: { testDate })
        guard case .failure(let message) = await bare.handle(.claudeCodeStatus) else {
            Issue.record("respondeu sem conexão")
            return
        }
        #expect(message == Company.claudeCodeUnavailable)
    }

    @Test("A reserva guarda só o nome do perfil do ant: ligar grava e lê o perfil, um nome inválido é recusado, desligar grava vazio, e ao subir vale o gravado")
    func reserveProfile() async throws {
        let database = try OrbitaDatabase.inMemory()
        let access = FakeClaudeCodeAccess(.connectedMax)
        let company = Company(database: database, provider: FixtureProvider([]), claudeCode: access, now: { testDate })
        try await company.start()
        try await eventually { access.reads == 1 }
        #expect(access.configuredReserves == [nil])

        let on = await company.handle(.setClaudeCodeReserve(profile: " default "))
        #expect(on.claudeCode??.reserve?.profile == "default")
        #expect(try await database.settings.value(for: ClaudeCodeSettings.reserveProfileKey) == "default")
        #expect(access.reads == 2)

        guard case .failure(let message) = await company.handle(.setClaudeCodeReserve(profile: "perfil; rm -rf ~")) else {
            Issue.record("um nome inválido foi aceito")
            return
        }
        #expect(message == Company.invalidReserveProfile)
        #expect(try await database.settings.value(for: ClaudeCodeSettings.reserveProfileKey) == "default")

        let off = await company.handle(.setClaudeCodeReserve(profile: nil))
        #expect(off.claudeCode??.reserve == nil)
        #expect(try await database.settings.value(for: ClaudeCodeSettings.reserveProfileKey) == "")
        #expect(access.configuredReserves == [nil, "default", nil])
        await company.stop()

        // Outra subida, com um perfil gravado: a conexão já começa com ele.
        try await database.settings.set("trabalho", for: ClaudeCodeSettings.reserveProfileKey)
        let again = FakeClaudeCodeAccess(.connectedMax)
        let restarted = Company(database: database, provider: FixtureProvider([]), claudeCode: again, now: { testDate })
        try await restarted.start()
        try await eventually { again.reads == 1 }
        #expect(again.configuredReserves == ["trabalho"])
        await restarted.stop()
    }

    @Test("Os limites do plano: conectar lê na hora, a leitura boa chega às telas e desconectar para tudo")
    func planUsage() async throws {
        let database = try OrbitaDatabase.inMemory()
        let clock = StepClock(testDate)
        let source = FakePlanSource(clock: clock)
        let company = Company(
            database: database, provider: FixtureProvider([]), planUsage: source, now: { clock.now },
            schedulerSleep: { try await clock.sleep($0) }
        )
        try await company.start()
        #expect(await company.handle(.planUsageStatus).plan == .disconnected)
        #expect(await source.count == 0)

        let updates = await company.updates()
        #expect(await company.handle(.planUsageConnect).plan?.isConnected == true)
        try await eventually { await company.handle(.planUsageStatus).plan?.usage != nil }
        #expect(await source.count == 1)
        #expect(try await database.settings.value(for: PlanUsageMonitor.connectedKey) == "1")
        // A próxima leitura fica agendada pelo intervalo escolhido.
        try await eventually { clock.parkedCount == 1 }
        let interval = PlanUsagePreferences.standard.refreshSeconds
        #expect(clock.sleeps.last == .seconds(interval))

        // Leitura recente: o pedido do app não lê de novo.
        _ = await company.handle(.planUsageRefresh(maxAge: 60))
        #expect(await source.count == 1)
        clock.advance(120)
        await source.enqueue(.failure(.rateLimited(retryAfter: 900)))
        let failed = await company.handle(.planUsageRefresh(maxAge: 60)).plan
        #expect(failed?.error == .rateLimited(retryAfter: 900))
        #expect(failed?.usage != nil)

        var preferences = PlanUsagePreferences.standard
        preferences.ringMetric = .weekly
        #expect(await company.handle(.setPlanUsagePreferences(preferences)).plan?.preferences.ringMetric == .weekly)

        let off = await company.handle(.planUsageDisconnect).plan
        #expect(off?.isConnected == false)
        #expect(off?.usage == nil)
        #expect(try await database.settings.value(for: PlanUsageMonitor.connectedKey) == "0")
        try await eventually { clock.parkedCount == 0 }

        await company.stop()
        var states: [PlanUsageState] = []
        for await update in updates {
            if case .planUsage(let state) = update { states.append(state) }
        }
        #expect(states.contains { $0.usage != nil })
        #expect(states.last?.isConnected == false)

        // A conexão e as preferências valem na subida seguinte.
        try await database.settings.set("1", for: PlanUsageMonitor.connectedKey)
        let again = Company(
            database: database, provider: FixtureProvider([]), planUsage: FakePlanSource(clock: clock), now: { clock.now },
            schedulerSleep: { try await clock.sleep($0) }
        )
        try await again.start()
        let state = await again.handle(.planUsageStatus).plan
        #expect(state?.isConnected == true)
        #expect(state?.preferences.ringMetric == .weekly)
        await again.stop()

        // Sem a fonte, conectar diz que não há.
        let bare = Company(database: try OrbitaDatabase.inMemory(), provider: FixtureProvider([]), now: { testDate })
        guard case .failure = await bare.handle(.planUsageConnect) else {
            Issue.record("conectou sem fonte")
            return
        }
    }

    @Test("A porta XPC atende pedidos em JSON e empurra os avisos em ordem")
    func xpcPort() async throws {
        let database = try OrbitaDatabase.inMemory()
        try await database.agents.upsert(Self.agent("Titã"))
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("orbita-porta-\(UUID().uuidString)")
        let hub = OrbitHub(origin: database, folder: folder, secrets: InMemorySecretStore()) { seat in
            Company(database: seat.database, provider: FixtureProvider([]), secrets: seat.secrets, share: seat.share, now: { testDate })
        }
        try await hub.start()
        let port: any XPCPort = hub

        let answer = try OrbitaJSON.decode(HelperResponse.self, from: await port.respond(to: try OrbitaJSON.encode(HelperRequest.company(.origin, .snapshot))))
        guard case .company(.snapshot(let snapshot)) = answer else {
            Issue.record("esperava o estado da empresa")
            return
        }
        #expect(snapshot.agents.map(\.planet) == ["Titã"])
        #expect(snapshot.activity[AgentID("tita")] == .idle)

        let unknown = try OrbitaJSON.decode(HelperResponse.self, from: await port.respond(to: Data("{\"apagarTudo\":{}}".utf8)))
        guard case .failure(let message) = unknown else {
            Issue.record("pedido desconhecido passou")
            return
        }
        #expect(message == "Pedido em formato desconhecido.")

        let pushes = await port.pushes()
        _ = await port.respond(to: try OrbitaJSON.encode(HelperRequest.company(.origin, .setShift(true))))
        var iterator = pushes.makeAsyncIterator()
        let first = try #require(await iterator.next())
        guard case .company(.origin, .snapshot(let pushed)) = try OrbitaJSON.decode(HelperUpdate.self, from: first) else {
            Issue.record("esperava o aviso do estado")
            return
        }
        #expect(pushed.shiftIsOn)
    }
}
