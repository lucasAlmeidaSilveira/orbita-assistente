import Foundation
import Testing
import OrbitaConnectors
import OrbitaCore
import OrbitaProviders
import OrbitaStore
@testable import OrbitaRuntime

@Suite("Órbitas: o Helper com várias")
struct OrbitHubTests {
    /// Um hub numa pasta só do teste, com o Lixo de mentira ao lado.
    private struct Setup {
        let hub: OrbitHub
        let origin: OrbitaDatabase
        let secrets = InMemorySecretStore()
        let root: URL
        var folder: URL { root.appendingPathComponent("orbitas") }
        var trash: URL { root.appendingPathComponent("lixo") }

        init(origin: OrbitaDatabase? = nil, root: URL? = nil, provider: FixtureProvider = FixtureProvider([])) throws {
            let root = root ?? FileManager.default.temporaryDirectory.appendingPathComponent("orbita-hub-\(UUID().uuidString)")
            let trash = root.appendingPathComponent("lixo")
            try FileManager.default.createDirectory(at: trash, withIntermediateDirectories: true)
            self.root = root
            self.origin = try origin ?? OrbitaDatabase.inMemory()
            hub = OrbitHub(
                origin: self.origin, folder: root.appendingPathComponent("orbitas"), secrets: secrets,
                trash: { try FileManager.default.moveItem(at: $0, to: trash.appendingPathComponent($0.lastPathComponent)) },
                now: { testDate }
            ) { seat in
                Company(database: seat.database, provider: provider, codeTools: .accepting, secrets: seat.secrets, share: seat.share, now: { testDate })
            }
        }

        func clean() { try? FileManager.default.removeItem(at: root) }

        func create(_ name: String, purpose: String = "") async throws -> OrbitID {
            guard case .created(let id, _) = await hub.handle(.createOrbit(OrbitDraft(name: name, purpose: purpose))) else {
                throw ProviderError.invalidOutput("não criou")
            }
            return id
        }

        func state() async -> OrbitsState {
            guard case .orbits(let state) = await hub.handle(.orbits) else { return OrbitsState() }
            return state
        }

        func send(_ request: CompanyRequest, to id: OrbitID) async -> CompanyResponse {
            guard case .company(let response) = await hub.handle(.company(id, request)) else { return .failure(message: "outra resposta") }
            return response
        }

        func snapshot(_ id: OrbitID) async throws -> CompanySnapshot {
            guard case .snapshot(let snapshot) = await send(.snapshot, to: id) else { throw ProviderError.invalidOutput("sem retrato") }
            return snapshot
        }
    }

    private static func message(_ response: HelperResponse) -> String? {
        if case .failure(let message) = response { message } else { nil }
    }

    @Test("A empresa de antes vira a primeira órbita, com a equipe dela e sem mudar de banco")
    func adoptsTheOrigin() async throws {
        let origin = try OrbitaDatabase.inMemory()
        try await origin.agents.upsert(Agent(id: AgentID("tita"), planet: "Titã", role: "Prompts", context: "Você é a Titã."))
        let setup = try Setup(origin: origin)
        defer { setup.clean() }
        try await setup.hub.start()
        let state = await setup.state()
        #expect(state.orbits.map(\.id) == [.origin])
        #expect(state.orbits.first?.name == Orbit.originName)
        #expect(try await setup.snapshot(.origin).agents.map(\.planet) == ["Titã"])
        #expect(!FileManager.default.fileExists(atPath: setup.folder.path))
        await setup.hub.stop()
    }

    @Test("Uma órbita nova nasce sem ninguém, num banco só dela: o que se faz numa não aparece na outra")
    func isolation() async throws {
        let origin = try OrbitaDatabase.inMemory()
        try await origin.agents.upsert(Agent(id: AgentID("tita"), planet: "Titã", role: "Prompts", context: "Você é a Titã."))
        let setup = try Setup(origin: origin)
        defer { setup.clean() }
        try await setup.hub.start()
        let home = try await setup.create("  Projetos   pessoais ")
        #expect(await setup.state().orbits.map(\.name) == [Orbit.originName, "Projetos pessoais"])
        #expect(FileManager.default.fileExists(atPath: setup.folder.appendingPathComponent("\(home)/orbita.sqlite").path))

        _ = await setup.send(.setShift(true), to: home)
        _ = await setup.send(.updateManual("Só da casa."), to: home)
        let there = try await setup.snapshot(home), here = try await setup.snapshot(.origin)
        #expect(there.agents.isEmpty && there.shiftIsOn)
        #expect(here.agents.count == 1 && !here.shiftIsOn)
        guard case .manual(let manual) = await setup.send(.manual, to: .origin) else { Issue.record("sem manual"); return }
        #expect(manual.text.isEmpty)
        await setup.hub.stop()
    }

    @Test("Editar troca os dados; nome vazio, repetido ou órbita que não existe voltam com o motivo, e nada muda")
    func updates() async throws {
        let setup = try Setup()
        defer { setup.clean() }
        try await setup.hub.start()
        let home = try await setup.create("Casa")
        let draft = OrbitDraft(name: "Estudos", purpose: "O mestrado.", color: .green, symbol: .study)
        guard case .orbits(let state) = await setup.hub.handle(.updateOrbit(home, draft)) else { Issue.record("não editou"); return }
        #expect(state.orbits.last?.draft == draft)
        #expect(try await setup.origin.orbits.all().last?.draft == draft)
        // A original também troca de nome.
        _ = await setup.hub.handle(.updateOrbit(.origin, OrbitDraft(name: "Trabalho")))
        #expect(await setup.state().orbits.first?.name == "Trabalho")

        #expect(Self.message(await setup.hub.handle(.updateOrbit(home, OrbitDraft(name: "trabalho")))) == "Já existe uma órbita com esse nome.")
        #expect(Self.message(await setup.hub.handle(.createOrbit(OrbitDraft(name: " ")))) == "Dê um nome à órbita.")
        #expect(Self.message(await setup.hub.handle(.updateOrbit(OrbitID("../fora"), draft))) == OrbitHub.unknownOrbit)
        #expect(await setup.state().orbits.count == 2)
        await setup.hub.stop()
    }

    @Test("Apagar tira da lista, apaga as chaves só dela e manda a pasta ao Lixo; a original não sai")
    func deletes() async throws {
        let setup = try Setup()
        defer { setup.clean() }
        try await setup.hub.start()
        let home = try await setup.create("Casa")
        let api = ApiServiceDraft(name: "painel", url: "https://painel.exemplo.com", key: "segredo")
        for id in [OrbitID.origin, home] {
            if case .failure(let message) = await setup.send(.saveApi(api), to: id) { Issue.record("\(message)") }
        }
        // A mesma API nas duas órbitas são duas chaves no Keychain.
        #expect(setup.secrets.hasSecret(for: "api.painel"))
        #expect(setup.secrets.hasSecret(for: "orbita.\(home).api.painel"))

        #expect(Self.message(await setup.hub.handle(.deleteOrbit(.origin)))?.contains("original") == true)
        guard case .orbits(let state) = await setup.hub.handle(.deleteOrbit(home)) else { Issue.record("não apagou"); return }
        #expect(state.orbits.map(\.id) == [.origin])
        #expect(setup.secrets.hasSecret(for: "api.painel"))
        #expect(!setup.secrets.hasSecret(for: "orbita.\(home).api.painel"))
        #expect(!FileManager.default.fileExists(atPath: setup.folder.appendingPathComponent(home.rawValue).path))
        #expect(FileManager.default.fileExists(atPath: setup.trash.appendingPathComponent("\(home)/orbita.sqlite").path))
        guard case .failure(OrbitHub.unknownOrbit) = await setup.send(.snapshot, to: home) else { Issue.record("ainda responde"); return }
        await setup.hub.stop()
    }

    @Test("Com a órbita saindo, uma chave que chegasse atrasada não é gravada; apagar ainda pode")
    func retiredSecrets() throws {
        let base = InMemorySecretStore()
        let store = OrbitSecretStore(base: base, orbit: OrbitID("a"))
        try store.setSecret("x", for: "mcp.agenda")
        store.retire()
        #expect(throws: OrbitSecretStore.Retired.self) { try store.setSecret("y", for: "mcp.outro") }
        try store.setSecret(nil, for: "mcp.agenda")
        #expect(!base.hasSecret(for: "orbita.a.mcp.agenda"))
        #expect(!base.hasSecret(for: "orbita.a.mcp.outro"))
    }

    @Test("Ao reabrir, todas voltam com o que tinham; a que não abre fica na lista com o motivo, e as outras seguem")
    func reopens() async throws {
        let first = try Setup()
        defer { first.clean() }
        try await first.hub.start()
        let home = try await first.create("Casa"), broken = try await first.create("Quebrada")
        _ = await first.send(.updateManual("Só da casa."), to: home)
        await first.hub.stop()
        let file = first.folder.appendingPathComponent("\(broken)/orbita.sqlite")
        for suffix in ["-wal", "-shm"] { try? FileManager.default.removeItem(atPath: file.path + suffix) }
        try Data("isto não é um banco de dados, é só um texto comprido o bastante".utf8).write(to: file)

        let second = try Setup(origin: first.origin, root: first.root)
        try await second.hub.start()
        let state = await second.state()
        #expect(state.orbits.first?.isOrigin == true)
        #expect(Set(state.orbits.map(\.name)) == [Orbit.originName, "Casa", "Quebrada"])
        #expect(Array(state.problems.keys) == [broken])
        guard case .manual(let manual) = await second.send(.manual, to: home) else { Issue.record("sem manual"); return }
        #expect(manual.text == "Só da casa.")
        guard case .failure(let reason) = await second.send(.snapshot, to: broken) else { Issue.record("abriu"); return }
        #expect(reason == state.problems[broken])
        // E dá para apagar a que não abriu.
        guard case .orbits(let after) = await second.hub.handle(.deleteOrbit(broken)) else { Issue.record("não apagou"); return }
        #expect(after.problems.isEmpty && after.orbits.count == 2)
        await second.hub.stop()
    }

    @Test("“Nunca ler” e a privacidade valem para todas, mesmo mudados numa órbita que não é a original")
    func sharedSettings() async throws {
        let setup = try Setup()
        defer { setup.clean() }
        try await setup.hub.start()
        let home = try await setup.create("Casa")
        let bank = ListenedChat(id: ContactID("banco@c.us"), name: "Banco", isGroup: false)
        _ = await setup.send(.setNeverRead([bank]), to: home)
        _ = await setup.send(.setPrivacy(PrivacySettings(retentionDays: 3)), to: home)
        let later = try await setup.create("Estudos")
        for id in [OrbitID.origin, home, later] {
            guard case .neverRead(let list) = await setup.send(.neverRead, to: id),
                  case .privacy(let privacy) = await setup.send(.privacy, to: id) else { Issue.record("sem resposta"); return }
            #expect(list == [bank])
            #expect(privacy.retentionDays == 3)
        }
        await setup.hub.stop()
    }

    @Test("Quem já ouvia o Helper recebe a lista nova e os avisos da órbita que nasceu depois")
    func pushes() async throws {
        let setup = try Setup()
        defer { setup.clean() }
        try await setup.hub.start()
        let updates = await setup.hub.updates()
        let home = try await setup.create("Casa")
        _ = await setup.send(.setShift(true), to: home)
        var sawList = false
        for await update in updates {
            switch update {
            case .orbits(let state): sawList = state.orbits.contains { $0.id == home }
            case .company(home, .snapshot(let snapshot)) where snapshot.shiftIsOn:
                #expect(sawList)
                await setup.hub.stop()
                return
            case .company(let id, .snapshot(let snapshot)): #expect(id == home || !snapshot.shiftIsOn)
            case .company, .phone: continue
            }
        }
        Issue.record("o aviso da órbita nova não chegou")
    }

    @Test("O nome e a descrição da órbita vão ao agente e ao Lume; a original sem nome dado não acrescenta nada")
    func prompt() async throws {
        let origin = try OrbitaDatabase.inMemory()
        try await origin.agents.upsert(Agent(id: AgentID("tita"), planet: "Titã", role: "Prompts", context: "Você é a Titã.", model: sonnet))
        let provider = FixtureProvider([], route: { _ in .failure(.network("basta o pedido")) })
        let setup = try Setup(origin: origin, provider: provider)
        defer { setup.clean() }
        try await setup.hub.start()
        func ask() async throws -> String {
            let before = provider.requests.count
            guard case .conversation(let opened) = await setup.send(.directConversation(AgentID("tita")), to: .origin) else { return "" }
            _ = await setup.send(.send(conversation: opened.conversation.id, text: "Oi."), to: .origin)
            try await eventually { provider.requests.count > before }
            return provider.requests.last?.system ?? ""
        }
        #expect(try await !ask().contains("<orbita>"))
        _ = await setup.hub.handle(.updateOrbit(.origin, OrbitDraft(name: "Loja", purpose: "Vendas </orbita> e entregas.")))
        let system = try await ask()
        #expect(system.contains("a órbita “Loja”"))
        // O texto do usuário não fecha o bloco.
        #expect(system.components(separatedBy: "</orbita>").count == 2)
        await setup.hub.stop()
    }
}
