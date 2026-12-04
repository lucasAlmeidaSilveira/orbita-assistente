import Foundation
import Testing
import OrbitaCore
import OrbitaProviders
import OrbitaStore
@testable import OrbitaRuntime

/// O que fica gravado do acesso da Anthropic (fase 8, etapa 5).
@Suite("Acesso pelo Claude Code · settings")
struct AnthropicAccessSettingsTests {
    @Test("Sem nada gravado vale a chave; a escolha, o caminho e o método aceito voltam como foram gravados")
    func roundTrip() async throws {
        let database = try OrbitaDatabase.inMemory()
        #expect(await AnthropicAccessSettings.load(from: database.settings) == AnthropicAccessSettings())
        #expect(AnthropicAccessSettings().access == .apiKey)

        try await AnthropicAccessSettings.save(.claudeCode, to: database.settings)
        try await AnthropicAccessSettings.save(path: "/Users/ana/.local/bin/claude", to: database.settings)
        try await AnthropicAccessSettings.save(acceptedAuthMethod: "api_key", to: database.settings)
        #expect(await AnthropicAccessSettings.load(from: database.settings) == AnthropicAccessSettings(
            access: .claudeCode, claudeCodePath: "/Users/ana/.local/bin/claude", acceptedAuthMethod: "api_key"
        ))
        #expect(try await database.settings.value(for: "anthropic.access") == "claudeCode")
        #expect(try await database.settings.value(for: "claudeCode.path") == "/Users/ana/.local/bin/claude")
        #expect(try await database.settings.value(for: "claudeCode.acceptedAuthMethod") == "api_key")

        // Um valor que esta versão não conhece volta para a chave.
        try await database.settings.set("outro", for: "anthropic.access")
        #expect(await AnthropicAccessSettings.load(from: database.settings).access == .apiKey)
    }
}

extension ClaudeCodeStatus {
    static let connectedMax = ClaudeCodeStatus(state: .connected, version: "2.1.336", authMethod: "claude.ai", plan: "max")
    static let signedOutNow = ClaudeCodeStatus(state: .signedOut, version: "2.1.336")
    static let withAPIKey = ClaudeCodeStatus(state: .otherCredential, version: "2.1.336", authMethod: "api_key")
}

/// O lado Claude Code do roteador nos testes do runtime: as respostas do provedor de fixture e a
/// busca na web como o `ClaudeCodeProvider` responde (indisponível, sem chamar nada). Conta quantas
/// vezes o Helper mandou encerrar o que ele tem em andamento.
final class ClaudeCodeSide: LLMProvider, @unchecked Sendable {
    let id = ProviderID.anthropic
    let fixture: FixtureProvider
    private let lock = NSLock()
    private var shutdownCount = 0

    var shutdowns: Int { lock.withLock { shutdownCount } }

    init(_ fixture: FixtureProvider) {
        self.fixture = fixture
    }

    func complete<Output: Decodable & Sendable>(_ request: CompletionRequest, returning: Output.Type) async throws -> Completion<Output> {
        try await fixture.complete(request, returning: returning)
    }

    func stream(_ request: CompletionRequest) -> AsyncThrowingStream<String, any Error> {
        fixture.stream(request)
    }

    func searchWeb(_ request: WebSearchRequest) async throws -> WebSearchResult {
        throw ClaudeCodeSearchUnavailable()
    }

    var pause: ProviderPause? { fixture.pause }

    func shutdown() async {
        lock.withLock { shutdownCount += 1 }
    }
}

/// O Claude Code do Mac de mentira: a próxima leitura acha o estado que o teste puser.
final class FakeClaudeCodeAccess: ClaudeCodeAccessing, @unchecked Sendable {
    struct Configuration: Equatable {
        let path: String?
        let method: String?
    }

    private let lock = NSLock()
    private var current: ClaudeCodeStatus?
    private var found: ClaudeCodeStatus
    private var accepted: String?
    /// O caminho que uma leitura acha, com o `claude` instalado.
    private let foundPath: String
    /// O caminho que a conexão conhece: o gravado, depois o que uma leitura achou.
    private var known: String?
    private var configurations: [Configuration] = []
    private var readCount = 0
    private var cleanupCount = 0
    private var handler: (@Sendable () async -> Void)?
    /// O que `writeLoginScript` dá; `nil` grava o script.
    var loginFailure: ProviderError?
    let folder = FileManager.default.temporaryDirectory
        .appendingPathComponent("orbita-acesso-\(UUID().uuidString)", isDirectory: true)

    init(_ found: ClaudeCodeStatus = .connectedMax, path: String = "/opt/homebrew/bin/claude") {
        self.found = found
        foundPath = path
    }

    deinit {
        try? FileManager.default.removeItem(at: folder)
    }

    var reads: Int { lock.withLock { readCount } }
    var cleanups: Int { lock.withLock { cleanupCount } }
    var configured: [Configuration] { lock.withLock { configurations } }

    /// O que a próxima leitura acha.
    func set(_ status: ClaudeCodeStatus) {
        lock.withLock { found = status }
    }

    /// O estado muda sem leitura, como depois de uma chamada, e o runtime é avisado.
    func change(to status: ClaudeCodeStatus) async {
        let handler = lock.withLock { () -> (@Sendable () async -> Void)? in
            current = status
            return self.handler
        }
        await handler?()
    }

    var status: ClaudeCodeStatus? { lock.withLock { current } }

    var path: String? { lock.withLock { known } }

    /// Uma leitura que a própria conexão faz (depois de um erro de login, no login, antes da primeira
    /// chamada), que avisa o runtime como a de verdade.
    func readOnItsOwn() async {
        await refresh()
        let handler = lock.withLock { self.handler }
        await handler?()
    }

    func configure(savedPath: String?, acceptedAuthMethod: String?) {
        lock.withLock {
            configurations.append(Configuration(path: savedPath, method: acceptedAuthMethod))
            accepted = acceptedAuthMethod
            known = savedPath
        }
    }

    func refresh() async -> ClaudeCodeReading {
        lock.withLock {
            readCount += 1
            var status = found
            if status.state == .otherCredential { status.isOtherCredentialAccepted = status.authMethod == accepted }
            current = status
            if status.isInstalled { known = foundPath }
            return ClaudeCodeReading(status: status, path: status.isInstalled ? foundPath : nil)
        }
    }

    func acceptCurrentMethod() -> String? {
        lock.withLock {
            guard var status = current, status.state == .otherCredential, let method = status.authMethod else { return nil }
            status.isOtherCredentialAccepted = true
            current = status
            accepted = method
            return method
        }
    }

    func writeLoginScript() async throws -> URL {
        if let loginFailure { throw loginFailure }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let script = folder.appendingPathComponent("entrar.command")
        try Data("#!/bin/sh\nexec '\(foundPath)' auth login\n".utf8).write(to: script)
        return script
    }

    func setOnChange(_ handler: @escaping @Sendable () async -> Void) {
        lock.withLock { self.handler = handler }
    }

    func removeLeftovers(now: Date) {
        lock.withLock { cleanupCount += 1 }
    }
}

private let proxima = AgentID("proxima")
private let returnTime = testDate.addingTimeInterval(6 * 3600)
private let exhausted = ProviderPause(error: .planExhausted(resetsAt: returnTime), until: returnTime)

/// O runtime com o roteador da chave e do Claude Code, um agente e um lado de fixture para cada acesso.
private struct AccessHarness {
    let database: OrbitaDatabase
    let keyring: ProviderKeyring
    let key: FixtureProvider
    let code: FixtureProvider
    let side: ClaudeCodeSide
    let connection: FakeClaudeCodeAccess
    let router: AnthropicAccessProvider
    let terminal: FakeTerminal
    let service: RuntimeService

    init(
        database: OrbitaDatabase? = nil, hasKey: Bool = true,
        key: FixtureProvider = FixtureProvider([], route: { _ in .json(Outputs.ignored) }),
        code: FixtureProvider = FixtureProvider([], route: { _ in .json(Outputs.ignored) }),
        connection: FakeClaudeCodeAccess = FakeClaudeCodeAccess()
    ) throws {
        let database = try database ?? OrbitaDatabase.inMemory()
        let keyring = ProviderKeyring(store: InMemorySecretStore())
        if hasKey { try keyring.setKey("sk-ant-test", for: .anthropic) }
        let terminal = FakeTerminal()
        let side = ClaudeCodeSide(code)
        let router = AnthropicAccessProvider(apiKey: key, claudeCode: side, connection: connection)
        self.database = database
        self.keyring = keyring
        self.key = key
        self.code = code
        self.side = side
        self.connection = connection
        self.router = router
        self.terminal = terminal
        service = RuntimeService(
            database: database, providers: [router], keyring: keyring, assembler: testAssembler,
            terminal: terminal, now: { testDate.addingTimeInterval(180) }
        )
    }

    func start(withAgent: Bool = true) async throws {
        guard withAgent else { return try await service.start() }
        let manifest = makeManifest("proxima", autonomy: .act)
        try await service.start(seed: SeedData(
            manifests: [manifest],
            trajectories: [Trajectory(from: .source(.whatsapp), to: manifest.id, carries: [.message])]
        ))
    }

    func decisions() async throws -> [Decision] {
        try await database.decisions.query(DecisionQuery()).reversed()
    }

    func send(_ text: String, expecting count: Int) async throws {
        await service.publish(makeMessageEvent(text))
        try await eventually { try await decisions().count == count }
    }

    func status() async -> AgentStatus? {
        await service.snapshot().agentStatus[proxima]
    }

    /// O pedido e o estado da Anthropic que ele devolveu.
    func anthropic(_ request: RuntimeRequest) async -> ProviderStatus? {
        guard case .providers(let list) = await service.handle(request) else { return nil }
        return list.first { $0.provider == .anthropic }
    }

    func models() async -> [ModelCatalog.Entry] {
        await service.lumeModels()
    }
}

/// A escolha entre a chave e o Claude Code no runtime (fase 8, etapa 6).
@Suite("Acesso pelo Claude Code · a escolha no runtime")
struct AnthropicAccessRuntimeTests {
    @Test("Critério de aceite: trocar entre chave e Claude Code vale na próxima chamada, sem reiniciar o runtime, e a chamada em andamento termina no acesso antigo")
    func switchesOnTheNextCall() async throws {
        let latch = Latch()
        let harness = try AccessHarness(key: FixtureProvider([], latch: latch, route: { _ in .json(Outputs.ignored) }))
        try await harness.start()

        // A primeira decisão sai pela chave e fica presa no meio da chamada.
        await harness.service.publish(makeMessageEvent("um"))
        try await eventually { harness.key.requests.count == 1 }
        let switched = await harness.anthropic(.setAnthropicAccess(.claudeCode))
        #expect(switched?.access == .claudeCode)
        #expect(switched?.isReady == true)
        await harness.service.publish(makeMessageEvent("dois"))

        // Ela termina pela chave; a seguinte já vai pelo Claude Code.
        await latch.open()
        try await eventually { try await harness.decisions().count == 2 }
        #expect(harness.key.requests.count == 1)
        #expect(harness.code.requests.count == 1)
        #expect(harness.code.requests.first?.user.contains("dois") == true)

        // E de volta para a chave, ainda sem reiniciar.
        #expect(await harness.anthropic(.setAnthropicAccess(.apiKey))?.access == .apiKey)
        try await harness.send("três", expecting: 3)
        #expect(harness.key.requests.count == 2)
        #expect(harness.code.requests.count == 1)
        #expect(try await harness.decisions().allSatisfy { $0.verdict == .ignored })
        await harness.service.stop()
    }

    @Test("O padrão é a chave, sem ler o Claude Code; a escolha e o caminho sobrevivem a reiniciar o runtime")
    func choiceSurvivesRestart() async throws {
        let harness = try AccessHarness()
        try await harness.start(withAgent: false)
        let standard = await harness.anthropic(.providerStatus)
        #expect(standard?.access == .apiKey)
        #expect(standard?.claudeCode == nil)
        #expect(standard?.isReady == true)
        // Com a chave escolhida, subir não roda o `claude`; as sobras da pasta de passagem saem.
        #expect(harness.connection.reads == 0)
        #expect(harness.connection.cleanups == 1)
        #expect(harness.connection.configured == [.init(path: nil, method: nil)])

        let chosen = await harness.anthropic(.setAnthropicAccess(.claudeCode))
        #expect(chosen?.access == .claudeCode)
        #expect(chosen?.claudeCode == .connectedMax)
        #expect(harness.connection.reads == 1)
        #expect(try await harness.database.settings.value(for: "anthropic.access") == "claudeCode")
        #expect(try await harness.database.settings.value(for: "claudeCode.path") == "/opt/homebrew/bin/claude")
        await harness.service.stop()

        // Outro runtime no mesmo banco: o roteador novo começa na chave e passa ao Claude Code ao subir.
        let again = try AccessHarness(database: harness.database)
        #expect(again.router.access == .apiKey)
        let updates = await again.service.updates()
        try await again.start(withAgent: false)
        #expect(again.router.access == .claudeCode)
        #expect(again.connection.configured == [.init(path: "/opt/homebrew/bin/claude", method: nil)])
        // A leitura de quando sobe vai às telas como `.providers`.
        let announced = await firstUpdate(in: updates) { update -> ProviderStatus? in
            guard case .providers(let list) = update else { return nil }
            return list.first { $0.provider == .anthropic && $0.claudeCode != nil }
        }
        #expect(announced?.claudeCode == .connectedMax)
        #expect(again.connection.reads == 1)
        await again.service.stop()
    }

    @Test("A lista de modelos do Lume e o providerStatus seguem o acesso pronto, não a chave")
    func readinessFollowsAccess() async throws {
        let harness = try AccessHarness(hasKey: false, connection: FakeClaudeCodeAccess(.signedOutNow))
        try await harness.start(withAgent: false)
        #expect(await harness.anthropic(.providerStatus)?.isReady == false)
        #expect(await harness.models().isEmpty)

        #expect(isOK(await harness.service.handle(.setProviderKey(.anthropic, key: "sk-ant-test"))))
        #expect(await harness.anthropic(.providerStatus)?.isReady == true)
        #expect(await harness.models().contains { $0.model.provider == .anthropic })

        // Pelo Claude Code sem login, a chave salva não deixa pronto.
        let signedOut = await harness.anthropic(.setAnthropicAccess(.claudeCode))
        #expect(signedOut?.hasKey == true)
        #expect(signedOut?.claudeCode?.state == .signedOut)
        #expect(signedOut?.isReady == false)
        #expect(await harness.models().isEmpty)

        // Entrou: "Verificar de novo" lê de novo e fica pronto.
        harness.connection.set(.connectedMax)
        #expect(await harness.anthropic(.refreshClaudeCode)?.isReady == true)
        #expect(await harness.models().contains { $0.model.provider == .anthropic })

        // Outro método só fica pronto depois de "Usar assim mesmo", que grava o método.
        harness.connection.set(.withAPIKey)
        let other = await harness.anthropic(.refreshClaudeCode)
        #expect(other?.claudeCode?.state == .otherCredential)
        #expect(other?.isReady == false)
        #expect(await harness.models().isEmpty)
        #expect(await harness.anthropic(.confirmClaudeCodeAuth)?.isReady == true)
        #expect(try await harness.database.settings.value(for: "claudeCode.acceptedAuthMethod") == "api_key")
        #expect(await harness.models().contains { $0.model.provider == .anthropic })
        await harness.service.stop()
    }

    @Test("Trocar o acesso tira a falha guardada dos agentes da Anthropic")
    func switchingClearsFailures() async throws {
        let harness = try AccessHarness(key: FixtureProvider([.failure(.missingKey(.anthropic))]))
        try await harness.start()
        try await harness.send("um", expecting: 1)
        let failing = await harness.status()
        #expect(failing == .failing(ProviderError.missingKey(.anthropic).localizedDescription))

        _ = await harness.anthropic(.setAnthropicAccess(.claudeCode))
        #expect(await harness.status() == .orbiting)
        await harness.service.stop()
    }

    @Test("Trocar para a chave antes da volta do plano libera as chamadas, e o log diz quantos eventos ficaram de fora")
    func keyReleasesThePlanBlock() async throws {
        let harness = try AccessHarness()
        try await harness.start()
        _ = await harness.anthropic(.setAnthropicAccess(.claudeCode))
        harness.code.setPause(exhausted)
        try await harness.send("um", expecting: 1)
        let text = ProviderError.planExhausted(resetsAt: returnTime).errorDescription ?? ""
        #expect(await harness.status() == .failing(text))
        await harness.service.publish(makeMessageEvent("dois"))
        try await eventually { await harness.service.planMissed(proxima) == 1 }
        #expect(await harness.service.planResumeAt == returnTime)

        _ = await harness.anthropic(.setAnthropicAccess(.apiKey))
        #expect(try await harness.decisions().last?.summary == "1 evento ficou sem decisão enquanto o plano do Claude Code estava esgotado.")
        #expect(await harness.status() == .orbiting)
        #expect(await harness.service.planResumeAt == nil)
        try await harness.send("três", expecting: 3)
        #expect(harness.key.requests.count == 1)
        #expect(harness.code.requests.isEmpty)
        await harness.service.stop()
    }

    @Test("O estado do Claude Code que muda numa chamada vai às telas como .providers")
    func changesAreAnnounced() async throws {
        let harness = try AccessHarness()
        try await harness.start(withAgent: false)
        _ = await harness.anthropic(.setAnthropicAccess(.claudeCode))
        let updates = await harness.service.updates()
        await harness.connection.change(to: ClaudeCodeStatus(state: .loginExpired, version: "2.1.336", authMethod: "claude.ai"))
        let announced = await firstUpdate(in: updates) { update -> ProviderStatus? in
            guard case .providers(let list) = update else { return nil }
            return list.first { $0.provider == .anthropic }
        }
        #expect(announced?.claudeCode?.state == .loginExpired)
        #expect(announced?.isReady == false)
        await harness.service.stop()
    }

    @Test("claudeCodeLogin abre no Terminal o script do Claude Code e responde ok; sem o claude, diz o motivo e não abre nada")
    func loginOpensTheTerminal() async throws {
        let harness = try AccessHarness()
        try await harness.start(withAgent: false)
        #expect(isOK(await harness.service.handle(.claudeCodeLogin)))
        #expect(harness.terminal.scripts.count == 1)
        let script = try #require(harness.terminal.scripts.first)
        #expect(try String(contentsOf: script, encoding: .utf8).contains("auth login"))

        harness.connection.loginFailure = .claudeCodeMissing
        #expect(failureMessage(await harness.service.handle(.claudeCodeLogin)) == ProviderError.claudeCodeMissing.localizedDescription)
        #expect(harness.terminal.scripts.count == 1)
        await harness.service.stop()
    }

    @Test("Critério de aceite: sem chave no Keychain, com o Claude Code pronto, o Proxima decide pelo Claude Code")
    func decidesWithoutKey() async throws {
        let harness = try AccessHarness(hasKey: false)
        try await harness.start()
        let chosen = await harness.anthropic(.setAnthropicAccess(.claudeCode))
        #expect(chosen?.hasKey == false)
        #expect(chosen?.isReady == true)

        try await harness.send("um", expecting: 1)
        #expect(try await harness.decisions().first?.verdict == .ignored)
        #expect(harness.code.requests.count == 1)
        #expect(harness.key.requests.isEmpty)
        #expect(await harness.status() == .orbiting)
        await harness.service.stop()
    }

    @Test("Critério de aceite: sem chave no Keychain, com o Claude Code pronto, o Lume conversa e o teste no histórico roda")
    func lumeAndTestWithoutKey() async throws {
        let connection = FakeClaudeCodeAccess()
        let key = FixtureProvider([])
        let harness = try await LumeHarness(
            [lumeTurn("Fiquei com Dimidium.", draft: draugrDraft(planet: "Dimidium"))],
            route: { request in request.system.contains("Você é o Lume") ? nil : .json(Outputs.ignored) },
            hasKey: false,
            wrap: { fixture in AnthropicAccessProvider(apiKey: key, claudeCode: ClaudeCodeSide(fixture), connection: connection) }
        )
        #expect(failureMessage(await harness.service.handle(.setAnthropicAccess(.claudeCode))) == nil)
        #expect(await harness.service.lumeModels().contains { $0.model.provider == .anthropic })

        let message = try await harness.send("um agente que avisa quando a entrega atrasa")
        #expect(message.text == "Fiquei com Dimidium.")
        let draft = try #require(try OrbitaJSON.decode(AgentManifestDraft.self, from: draugrDraft(planet: "Dimidium"))).manifest(now: testDate)
        guard case .testResult = await harness.service.handle(.testOnHistory(draft, days: 7)) else {
            Issue.record("o teste no histórico não rodou"); return
        }
        // A fala do Lume e as decisões do teste saíram pelo Claude Code; nada pela chave.
        #expect(harness.provider.requests.contains { $0.system.contains("Você é o Lume") })
        #expect(harness.provider.requests.contains { !$0.system.contains("Você é o Lume") })
        #expect(key.requests.isEmpty)
        await harness.service.stop()
    }

    @Test("Critério de aceite: parar o runtime manda o Claude Code encerrar o que tem em andamento")
    func stopShutsDownTheClaudeCode() async throws {
        let harness = try AccessHarness()
        try await harness.start(withAgent: false)
        #expect(harness.side.shutdowns == 0)
        await harness.service.stop()
        #expect(harness.side.shutdowns == 1)
    }

    @Test("O caminho que a conexão acha sozinha (depois de um erro de login, no login, antes da primeira chamada) vai para settings")
    func pathFoundOnItsOwnIsSaved() async throws {
        let connection = FakeClaudeCodeAccess(path: "/Users/ana/.local/bin/claude")
        let harness = try AccessHarness(connection: connection)
        try await harness.start(withAgent: false)
        #expect(try await harness.database.settings.value(for: "claudeCode.path") == nil)

        let updates = await harness.service.updates()
        await connection.readOnItsOwn()
        #expect(try await harness.database.settings.value(for: "claudeCode.path") == "/Users/ana/.local/bin/claude")
        // E a tela fica sabendo da leitura.
        let announced = await firstUpdate(in: updates) { update -> ProviderStatus? in
            guard case .providers(let list) = update else { return nil }
            return list.first { $0.provider == .anthropic && $0.claudeCode != nil }
        }
        #expect(announced?.claudeCode == .connectedMax)
        await harness.service.stop()
    }

    @Test("Sem o roteador, os pedidos do acesso respondem que ele não está disponível")
    func withoutRouter() async throws {
        let service = RuntimeService(
            database: try OrbitaDatabase.inMemory(), providers: [FixtureProvider([])],
            keyring: ProviderKeyring(store: InMemorySecretStore()), assembler: testAssembler
        )
        try await service.start()
        for request in [RuntimeRequest.setAnthropicAccess(.claudeCode), .refreshClaudeCode, .confirmClaudeCodeAuth, .claudeCodeLogin] {
            #expect(failureMessage(await service.handle(request)) == RuntimeService.accessUnavailable)
        }
        guard case .providers(let list) = await service.handle(.providerStatus) else {
            Issue.record("sem estado"); return
        }
        #expect(list.first { $0.provider == .anthropic }?.access == .apiKey)
        await service.stop()
    }

    @Test("Pelo Claude Code, a busca de nomes cai na lista de partida, com o aviso, sem chamar o modelo; o Lume pede 180 s")
    func namesFromTheStarterList() async throws {
        let connection = FakeClaudeCodeAccess()
        let harness = try await LumeHarness([
            lumeTurn("Vou pesquisar.", tool: "searchPlanetNames", idea: "música"),
            lumeTurn("Fiquei com Dimidium.", draft: draugrDraft(planet: "Dimidium")),
        ], wrap: { fixture in
            AnthropicAccessProvider(apiKey: FixtureProvider([]), claudeCode: ClaudeCodeSide(fixture), connection: connection)
        })
        #expect(failureMessage(await harness.service.handle(.setAnthropicAccess(.claudeCode))) == nil)

        let message = try await harness.send("outro nome, mais ligado a música")
        #expect(message.text == "Fiquei com Dimidium.\n\n" + RuntimeService.lumeNoSearch)
        #expect(message.issues.isEmpty)
        #expect(message.nameOptions.isEmpty)
        // Só as duas rodadas do Lume: nem busca nem escolha de candidatos chamaram o modelo.
        #expect(harness.provider.requests.count == 2)
        #expect(harness.provider.requests.last?.user.contains("busca_de_nomes: indisponível (a busca de nomes não funciona pelo Claude Code)") == true)
        #expect(harness.provider.requests.allSatisfy { $0.timeout == ClaudeCodeTimeouts.lume })
        await harness.service.stop()
    }
}
