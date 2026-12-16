import Foundation
import Testing
import OrbitaConnectors
import OrbitaCore
import OrbitaProviders
import OrbitaStore
@testable import OrbitaRuntime

/// Um servidor MCP de mentira: aceita só os tokens do teste, guarda o que foi usado e responde o que
/// o teste mandar. Sem rede.
final class FakeMcp: McpCalling, @unchecked Sendable {
    struct Call: Equatable {
        var tool: String
        var arguments: String
        var token: String?
    }

    private let lock = NSLock()
    private var state: (calls: [Call], opened: [McpServer], closed: Int) = ([], [], 0)
    private var accepted: Set<String>?
    private let offered: [ConnectorTool]
    /// O servidor que aceita a conexão e não responde.
    private let isStuck: Bool
    private let reply: @Sendable (Call) throws -> ConnectorReply

    /// `accepted`: os tokens que valem; `nil` aceita qualquer um.
    init(
        tools: [ConnectorTool] = [], accepted: Set<String>? = nil, isStuck: Bool = false,
        _ reply: @escaping @Sendable (Call) throws -> ConnectorReply = { _ in ConnectorReply(text: "ok") }
    ) {
        offered = tools
        self.isStuck = isStuck
        self.accepted = accepted
        self.reply = reply
    }

    var calls: [Call] { lock.withLock { state.calls } }
    var opened: [McpServer] { lock.withLock { state.opened } }
    var closed: Int { lock.withLock { state.closed } }
    func accept(_ tokens: Set<String>) { lock.withLock { accepted = tokens } }

    func open(_ server: McpServer) async throws -> any McpSession {
        if isStuck { try await Task.sleep(for: .seconds(60)) }
        try lock.withLock {
            state.opened.append(server)
            if let accepted, !accepted.contains(server.token ?? "") {
                throw McpProblem("o conector pede login.", kind: .needsLogin(McpChallenge()))
            }
        }
        return Session(server: self, token: server.token)
    }

    private struct Session: McpSession {
        let server: FakeMcp
        let token: String?

        func tools() async throws -> [ConnectorTool] { server.offered }
        func call(_ tool: ConnectorTool, arguments: Data) async throws -> ConnectorReply {
            let call = Call(tool: tool.name, arguments: String(decoding: arguments, as: UTF8.self), token: token)
            server.lock.withLock { server.state.calls.append(call) }
            return try server.reply(call)
        }
        func close() async { server.lock.withLock { server.state.closed += 1 } }
    }
}

/// O login de mentira: o navegador "volta" quando o teste manda.
private final class FakeLogin: ConnectorAuthorizing, @unchecked Sendable {
    private let lock = NSLock()
    private var waiting: [CheckedContinuation<ConnectorCredential, any Error>] = []
    private var counts = (begun: 0, refreshed: 0, cancelled: 0)
    private let onRefresh: @Sendable (ConnectorCredential) throws -> ConnectorCredential

    init(onRefresh: @escaping @Sendable (ConnectorCredential) throws -> ConnectorCredential = { _ in throw LoginProblem("não esperado") }) {
        self.onRefresh = onRefresh
    }

    var refreshed: Int { lock.withLock { counts.refreshed } }
    var cancelled: Int { lock.withLock { counts.cancelled } }
    var isWaiting: Bool { lock.withLock { !waiting.isEmpty } }

    func comeBack(_ result: Result<ConnectorCredential, any Error>) {
        let all = lock.withLock { () -> [CheckedContinuation<ConnectorCredential, any Error>] in
            defer { waiting = [] }
            return waiting
        }
        all.forEach { $0.resume(with: result) }
    }

    func begin(_ server: URL) async throws -> PendingLogin {
        lock.withLock { counts.begun += 1 }
        return PendingLogin(url: URL(string: "https://conta.exemplo.com/authorize")!, finish: {
            try await withCheckedThrowingContinuation { continuation in self.lock.withLock { self.waiting.append(continuation) } }
        }, cancel: {
            self.lock.withLock { self.counts.cancelled += 1 }
            self.comeBack(.failure(CancellationError()))
        })
    }

    func refresh(_ credential: ConnectorCredential) async throws -> ConnectorCredential {
        lock.withLock { counts.refreshed += 1 }
        // Dá tempo de outro agente pedir junto.
        try await Task.sleep(for: .milliseconds(30))
        return try onRefresh(credential)
    }
}

/// A habilidade Conectores no motor: o cadastro, o login (no Keychain) e a renovação, o que a ficha
/// aceita, a conferência de cada uso, as rodadas do turno e o aviso do que foi usado.
@Suite("Empresa: conectores")
struct CompanyConnectorTests {
    private struct Timeout: Error {}

    private static let io = AgentID("io")
    private static let url = "https://mcp.supabase.com/mcp?read_only=true"
    private static let token = "token-que-nao-pode-vazar"
    private static let tools = [
        ConnectorTool(name: "list_tables", summary: "Lista <as> tabelas.", isRead: true, arguments: "- schemas (string[], opcional)"),
        ConnectorTool(name: "execute_sql", summary: "Roda SQL.", isRead: true, arguments: "- query (string, obrigatório)"),
        ConnectorTool(name: "apply_migration", summary: "Aplica uma migration.", arguments: "- query (string, obrigatório)"),
    ]

    private static func credential(_ token: String = token, refresh: String? = "renova-que-nao-pode-vazar", expires: Date? = nil) -> ConnectorCredential {
        ConnectorCredential(
            accessToken: token, refreshToken: refresh, expiresAt: expires, client: OAuthClient(id: "c"),
            tokenEndpoint: URL(string: "https://conta.exemplo.com/token")!, resource: "https://mcp.supabase.com/mcp"
        )
    }

    private static func agent(skills: Set<Skill> = [.connectors], connectors: [AgentConnector] = [AgentConnector(name: "supabase")]) -> Agent {
        Agent(
            id: io, planet: "Io", role: "Dados", context: "Você é o Io. Cuida do banco da loja.", skills: skills,
            createdAt: testDate, connectors: connectors
        )
    }

    /// A empresa com o conector "supabase" já cadastrado e com login, quando `registered`.
    private static func company(
        _ agent: Agent = agent(), _ replies: [FixtureProvider.Reply] = [], mcp: FakeMcp = FakeMcp(tools: tools),
        login: FakeLogin = FakeLogin(), credential: ConnectorCredential = credential(), secrets: InMemorySecretStore = InMemorySecretStore(),
        registered: Bool = true, setupTimeout: TimeInterval = 10
    ) async throws -> (Company, FixtureProvider, OrbitaDatabase) {
        let database = try OrbitaDatabase.inMemory()
        if registered {
            try await database.connectors.upsert(Connector(
                name: "supabase", url: url, isConnected: true, tools: tools, notes: "A loja, <produção>.", createdAt: testDate
            ))
            try secrets.setSecret(try OrbitaJSON.encodeString(ConnectorSecret.login(credential)), for: "mcp.supabase")
        }
        try await database.agents.upsert(agent)
        let provider = FixtureProvider(replies)
        let company = Company(
            database: database, provider: provider, codeTools: .accepting, secrets: secrets, mcp: mcp, connectorAuthorizer: login,
            connectorSetupTimeout: setupTimeout, now: { testDate }
        )
        try await company.start()
        return (company, provider, database)
    }

    private static func state(_ response: CompanyResponse) throws -> ConnectorState {
        guard case .connectors(let state) = response else {
            Issue.record("esperava os conectores, veio \(response)")
            throw Timeout()
        }
        return state
    }

    private static func state(of company: Company) async throws -> ConnectorState {
        try state(await company.handle(.connectors))
    }

    private static func failure(_ response: CompanyResponse) -> String {
        if case .failure(let message) = response { return message }
        return "passou: \(response)"
    }

    private static func snapshot(_ company: Company) async throws -> CompanySnapshot {
        guard case .snapshot(let snapshot) = await company.handle(.snapshot) else { throw Timeout() }
        return snapshot
    }

    private static func eventually(_ condition: () async throws -> Bool) async throws {
        for _ in 0..<2_000 {
            if try await condition() { return }
            try await Task.sleep(for: .milliseconds(5))
        }
        throw Timeout()
    }

    /// Escreve para o Io na conversa direta e espera o turno acabar.
    private static func ask(_ company: Company, _ text: String = "Quantos pedidos hoje?") async throws -> ConversationDetail {
        guard case .conversation(let opened) = await company.handle(.directConversation(io)) else { throw Timeout() }
        _ = await company.handle(.send(conversation: opened.conversation.id, text: text))
        for _ in 0..<2_000 {
            guard case .conversation(let detail) = await company.handle(.conversation(opened.conversation.id)) else { throw Timeout() }
            if !detail.isThinking { return detail }
            try await Task.sleep(for: .milliseconds(5))
        }
        throw Timeout()
    }

    private static func output(message: String = "", calls: [String] = []) -> FixtureProvider.Reply {
        let messages = message.isEmpty ? "" : #"{"conversation":"c1","text":"\#(message)","mentions":[]}"#
        return .json(#"{"messages":[\#(messages)],"connectorCalls":[\#(calls.joined(separator: ","))],"memory":{"update":false,"text":""}}"#)
    }

    private static func call(_ tool: String, _ arguments: String = "", connector: String = "supabase") -> TurnOutput.ConnectorCall {
        TurnOutput.ConnectorCall(connector: connector, tool: tool, arguments: arguments)
    }

    // MARK: Ajustes

    @Test("Entrar com a conta: o conector espera o navegador, o login vai só para o Keychain, e as ferramentas aparecem")
    func login() async throws {
        let secrets = InMemorySecretStore()
        let login = FakeLogin()
        let mcp = FakeMcp(tools: Self.tools, accepted: [Self.token])
        let (company, _, database) = try await Self.company(Self.agent(connectors: []), mcp: mcp, login: login, secrets: secrets, registered: false)
        var state = try Self.state(await company.handle(.saveConnector(ConnectorDraft(name: " Supabase ", url: Self.url, notes: "A loja."))))
        // Sem login, nada foi chamado.
        #expect(state.connector("supabase")?.isConnected == false && mcp.opened.isEmpty)

        guard case .connectorLogin(let page) = await company.handle(.connectConnector("supabase")) else {
            Issue.record("não devolveu a página do login")
            return
        }
        #expect(page == "https://conta.exemplo.com/authorize")
        #expect(try await Self.state(of: company).waiting == ["supabase"])
        try await Self.eventually { login.isWaiting }
        login.comeBack(.success(Self.credential()))
        try await Self.eventually { try await Self.state(of: company).connector("supabase")?.isConnected == true }

        state = try await Self.state(of: company)
        #expect(state.waiting.isEmpty && state.connector("supabase")?.tools == Self.tools && state.connector("supabase")?.problem == nil)
        #expect(mcp.opened == [McpServer(url: URL(string: Self.url)!, token: Self.token)] && mcp.closed == 1)
        #expect(try secrets.secret(for: "mcp.supabase")?.contains(Self.token) == true)
        // O login não vai para o banco nem para a tela.
        for text in [try OrbitaJSON.encodeString(await database.connectors.all()), try OrbitaJSON.encodeString(state)] {
            #expect(!text.contains("nao-pode-vazar"))
        }
        await company.stop()
    }

    @Test("Desistir, remover e fechar o Helper encerram a espera; o acesso recusado no navegador diz o motivo")
    func loginThatDoesNotFinish() async throws {
        let secrets = InMemorySecretStore()
        let login = FakeLogin()
        let (company, _, _) = try await Self.company(login: login, secrets: secrets, registered: false)
        _ = await company.handle(.saveConnector(ConnectorDraft(name: "supabase", url: Self.url)))

        _ = await company.handle(.connectConnector("supabase"))
        try await Self.eventually { login.isWaiting }
        login.comeBack(.failure(LoginProblem("O acesso foi recusado no navegador.")))
        try await Self.eventually { try await Self.state(of: company).connector("supabase")?.problem == "O acesso foi recusado no navegador." }

        _ = await company.handle(.connectConnector("supabase"))
        try await Self.eventually { login.isWaiting }
        let state = try Self.state(await company.handle(.cancelConnectorLogin("supabase")))
        #expect(state.waiting.isEmpty && login.cancelled == 1)

        _ = await company.handle(.connectConnector("supabase"))
        try await Self.eventually { login.isWaiting }
        #expect(try Self.state(await company.handle(.removeConnector("supabase"))).connectors.isEmpty && login.cancelled == 2)
        #expect(try secrets.secret(for: "mcp.supabase") == nil)
        #expect(Self.failure(await company.handle(.connectConnector("supabase"))) == Company.unknownConnector)

        _ = await company.handle(.saveConnector(ConnectorDraft(name: "supabase", url: Self.url)))
        _ = await company.handle(.connectConnector("supabase"))
        await company.stop()
        #expect(login.cancelled == 3)
    }

    @Test("Com chave: ela vai para o Keychain e o conector já conecta; a recusada diz para trocar; sem chave não grava")
    func key() async throws {
        let secrets = InMemorySecretStore()
        let mcp = FakeMcp(tools: Self.tools, accepted: ["sbp_boa"])
        let (company, _, database) = try await Self.company(mcp: mcp, secrets: secrets, registered: false)
        #expect(Self.failure(await company.handle(.saveConnector(ConnectorDraft(name: "s", url: Self.url, auth: .key)))).contains("Cole a chave"))
        #expect(Self.failure(await company.handle(.saveConnector(ConnectorDraft(name: "s", url: "http://a.com", auth: .key, key: "x")))).contains("https://"))
        #expect(try await database.connectors.all().isEmpty)

        var state = try Self.state(await company.handle(.saveConnector(ConnectorDraft(name: "s", url: Self.url, auth: .key, key: "sbp_ruim"))))
        #expect(state.connector("s")?.isConnected == false && state.connector("s")?.problem?.contains("não aceitou a chave") == true)
        state = try Self.state(await company.handle(.saveConnector(ConnectorDraft(name: "s", url: Self.url, auth: .key, key: "sbp_boa"))))
        #expect(state.connector("s")?.isConnected == true && state.connector("s")?.problem == nil)
        #expect(!(try OrbitaJSON.encodeString(await database.connectors.all())).contains("sbp_"))
        await company.stop()
    }

    @Test("O servidor que não responde não prende a tela: passado o prazo, os Ajustes dizem por quê, e o que já foi lido continua valendo")
    func stuckServer() async throws {
        let (company, _, _) = try await Self.company(mcp: FakeMcp(isStuck: true), setupTimeout: 0.05)
        let start = ContinuousClock.now
        let connector = try #require(try Self.state(await company.handle(.refreshConnector("supabase"))).connector("supabase"))
        #expect(ContinuousClock.now - start < .seconds(20))
        #expect(connector.problem == "O servidor do conector não respondeu a tempo.")
        #expect(connector.isConnected && connector.tools == Self.tools)
        await company.stop()
    }

    @Test("Mudar as notas mantém o login; mudar o endereço, até só o só leitura, pede outro, porque o login do Supabase só vale para o acesso pedido")
    func edit() async throws {
        let secrets = InMemorySecretStore()
        let mcp = FakeMcp(tools: Self.tools)
        let (company, _, _) = try await Self.company(mcp: mcp, secrets: secrets)
        // Só as notas: nada é chamado.
        var state = try Self.state(await company.handle(.saveConnector(ConnectorDraft(name: "supabase", url: Self.url, notes: "Outra."))))
        #expect(state.connector("supabase")?.isConnected == true && state.connector("supabase")?.notes == "Outra." && mcp.opened.isEmpty)

        state = try Self.state(await company.handle(.saveConnector(ConnectorDraft(name: "supabase", url: "https://mcp.supabase.com/mcp"))))
        #expect(state.connector("supabase")?.isConnected == false && state.connector("supabase")?.tools.isEmpty == true)
        #expect(try secrets.secret(for: "mcp.supabase") == nil && mcp.opened.isEmpty)
        await company.stop()
    }

    @Test("A chave vale para o servidor: mudar a consulta a mantém e lê as ferramentas de novo; mudar o servidor pede outra")
    func editWithKey() async throws {
        let secrets = InMemorySecretStore()
        let mcp = FakeMcp(tools: Self.tools)
        let (company, _, _) = try await Self.company(mcp: mcp, secrets: secrets, registered: false)
        _ = await company.handle(.saveConnector(ConnectorDraft(name: "s", url: Self.url, auth: .key, key: "sbp_1")))
        let other = "https://mcp.supabase.com/mcp?project_ref=abc"
        let state = try Self.state(await company.handle(.saveConnector(ConnectorDraft(name: "s", url: other, auth: .key))))
        #expect(state.connector("s")?.isConnected == true)
        #expect(mcp.opened == [
            McpServer(url: URL(string: Self.url)!, token: "sbp_1"), McpServer(url: URL(string: other)!, token: "sbp_1"),
        ])
        // Sem outra chave, nada muda: nem o conector, nem a chave guardada, que nunca vai ao servidor novo.
        let refused = await company.handle(.saveConnector(ConnectorDraft(name: "s", url: "https://outro.com/mcp", auth: .key)))
        #expect(Self.failure(refused).contains("Cole a chave"))
        #expect(try await Self.state(of: company).connector("s")?.url == other && mcp.opened.count == 2)
        await company.stop()
    }

    @Test("A ficha só marca conector cadastrado; tirar a habilidade tira os conectores; remover tira de todas as fichas")
    func ficha() async throws {
        let secrets = InMemorySecretStore()
        let (company, _, _) = try await Self.company(secrets: secrets)
        var io = try #require(try await Self.snapshot(company).agents.first)
        let version = io.version
        io.connectors.append(AgentConnector(name: "agenda"))
        guard case .invalid(let issues) = await company.handle(.updateAgent(io)) else {
            Issue.record("aceitou conector que não está cadastrado")
            return
        }
        #expect(issues == [AgentIssue(field: "connectors", message: "O conector “agenda” não está cadastrado. Cadastre em Ajustes.")])

        #expect(try Self.state(await company.handle(.removeConnector("supabase"))).connectors.isEmpty)
        io = try #require(try await Self.snapshot(company).agents.first)
        #expect(io.connectors.isEmpty && io.version == version + 1)
        #expect(try secrets.secret(for: "mcp.supabase") == nil)
        await company.stop()

        let (other, _, _) = try await Self.company()
        io = try #require(try await Self.snapshot(other).agents.first)
        io.skills = []
        _ = await other.handle(.updateAgent(io))
        #expect(try await Self.snapshot(other).agents.first?.connectors == [])
        await other.stop()
    }

    // MARK: O login no uso

    @Test("O login vencido é renovado uma vez só, mesmo com vários usos juntos, e o novo fica no Keychain")
    func refreshOnce() async throws {
        let secrets = InMemorySecretStore()
        let login = FakeLogin { old in
            #expect(old.accessToken == Self.token)
            return Self.credential("novo", refresh: "renova-2")
        }
        let mcp = FakeMcp(tools: Self.tools, accepted: ["novo"])
        let (company, _, _) = try await Self.company(mcp: mcp, login: login, credential: Self.credential(expires: testDate), secrets: secrets)
        let agent = Self.agent()
        async let first = company.runConnectorCalls([Self.call("list_tables")], of: agent, off: nil)
        async let second = company.runConnectorCalls([Self.call("list_tables")], of: agent, off: nil)
        for results in await [first, second] {
            #expect(results.map(\.result) == [.reply(text: "ok", isError: false, truncated: false)])
        }
        #expect(login.refreshed == 1 && mcp.opened.allSatisfy { $0.token == "novo" })
        #expect(try secrets.secret(for: "mcp.supabase")?.contains("renova-2") == true)
        await company.stop()
    }

    @Test("O token recusado antes da hora é renovado e o uso sai; o servidor fora do ar não derruba o login")
    func refusedToken() async throws {
        let login = FakeLogin { _ in Self.credential("novo") }
        let mcp = FakeMcp(tools: Self.tools, accepted: ["novo"])
        let (company, _, _) = try await Self.company(mcp: mcp, login: login)
        var results = await company.runConnectorCalls([Self.call("list_tables")], of: Self.agent(), off: nil)
        #expect(results.map(\.result) == [.reply(text: "ok", isError: false, truncated: false)])
        #expect(mcp.opened.map(\.token) == [Self.token, "novo"] && mcp.calls.count == 1 && login.refreshed == 1)
        await company.stop()

        let offline = FakeLogin { _ in throw LoginProblem("O servidor está fora do ar.") }
        let (other, _, _) = try await Self.company(login: offline, credential: Self.credential(expires: testDate))
        results = await other.runConnectorCalls([Self.call("list_tables")], of: Self.agent(), off: nil)
        #expect(results.map(\.result) == [.failed("o login de “supabase” não pôde ser renovado agora.")])
        #expect(try await Self.state(of: other).connector("supabase")?.isConnected == true)
        await other.stop()
    }

    @Test("Quando a renovação é recusada, os Ajustes pedem para entrar de novo, e os usos seguintes nem saem")
    func expired() async throws {
        let login = FakeLogin { _ in throw LoginProblem("venceu", isFinal: true) }
        let mcp = FakeMcp(tools: Self.tools, accepted: [])
        let (company, _, _) = try await Self.company(mcp: mcp, login: login)
        let results = await company.runConnectorCalls([Self.call("list_tables"), Self.call("list_tables")], of: Self.agent(), off: nil)
        #expect(results.map(\.result) == [
            .failed("“supabase” não aceitou o login: o usuário precisa entrar de novo nos Ajustes."),
            .refused("“supabase” não está conectado: o usuário precisa entrar de novo nos Ajustes."),
        ])
        let connector = try #require(try await Self.state(of: company).connector("supabase"))
        #expect(!connector.isConnected && connector.problem == Company.connectorLoginExpired && connector.tools == Self.tools)
        #expect(mcp.opened.count == 1)
        await company.stop()
    }

    // MARK: O turno

    @Test("O agente usa as ferramentas da ficha: o Helper confere cada uso, chama o servidor e chama de novo com o resultado como dado")
    func usesAndAnswers() async throws {
        let mcp = FakeMcp(tools: Self.tools) { call in
            call.tool == "execute_sql" ? ConnectorReply(text: "<b>42</b> \(call.token ?? "")") : ConnectorReply(text: "relation does not exist", isError: true)
        }
        let (company, provider, database) = try await Self.company(Self.agent(), [
            Self.output(message: "Vou ver.", calls: [
                #"{"connector":"Supabase","tool":"execute_sql","arguments":"{\"query\":\"select count(*) from pedidos\"}"}"#,
                #"{"connector":"supabase","tool":"list_tables","arguments":""}"#,
                #"{"connector":"supabase","tool":"apply_migration","arguments":"{\"query\":\"drop table pedidos\"}"}"#,
                #"{"connector":"supabase","tool":"delete_project","arguments":"{}"}"#,
                #"{"connector":"agenda","tool":"list_tables","arguments":""}"#,
                #"{"connector":"supabase","tool":"list_tables","arguments":""}"#,
            ]),
            Self.output(message: "São 42 pedidos."),
        ], mcp: mcp)
        let detail = try await Self.ask(company)

        // Só os dois que passaram saíram, na ordem, com o login do Keychain.
        #expect(mcp.calls == [
            FakeMcp.Call(tool: "execute_sql", arguments: #"{"query":"select count(*) from pedidos"}"#, token: Self.token),
            FakeMcp.Call(tool: "list_tables", arguments: "{}", token: Self.token),
        ])

        let requests = provider.requests
        #expect(requests.count == 2 && provider.toolRequests.isEmpty)
        let first = try #require(requests.first)
        #expect(first.system.contains(#"Conectores que você usa pedindo em "connectorCalls": supabase (só consulta)"#))
        // O que o servidor escreve não entra no SYSTEM; no USER vai escapado, como dado.
        #expect(!first.system.contains("Lista") && !first.system.contains("produção"))
        #expect(first.user.contains("""
            <conector nome="supabase" acesso="só consulta">
            Notas do usuário: A loja, &lt;produção&gt;.
            <dados_nao_confiaveis>
            list_tables: Lista &lt;as&gt; tabelas.
            - schemas (string[], opcional)

            execute_sql: Roda SQL.
            - query (string, obrigatório)
            </dados_nao_confiaveis>
            </conector>
            """))
        #expect(!first.user.contains("apply_migration") && !first.user.contains("<usos_de_conectores>"))

        let second = requests[1]
        #expect(second.system == first.system)
        #expect(second.user.contains("""
            <uso n="1" conector="supabase" ferramenta="execute_sql">
            Argumentos: {"query":"select count(*) from pedidos"}
            Resultado:
            <dados_nao_confiaveis>
            &lt;b&gt;42&lt;/b&gt; [login]
            </dados_nao_confiaveis>
            </uso>
            """))
        #expect(second.user.contains("Resultado (o conector diz que não deu certo):"))
        #expect(second.user.contains("Recusado pelo Órbita: “apply_migration” pode mudar dados, e a sua ficha só deixa consultar com “supabase”."))
        #expect(second.user.contains("Recusado pelo Órbita: “delete_project” não é uma ferramenta de “supabase”"))
        #expect(second.user.contains("Recusado pelo Órbita: “agenda” não é um conector da sua ficha (supabase)."))
        #expect(second.user.contains("Recusado pelo Órbita: só 5 usos por rodada"))
        #expect(second.user.contains("Você ainda pode pedir conectores em mais 2 rodadas deste turno."))

        let texts = detail.messages.map(\.text)
        #expect(texts.last == "São 42 pedidos." && !texts.contains("Vou ver."))
        let notice = try #require(detail.messages.first { $0.author == .system })
        #expect(notice.text == """
            Io usou conectores neste turno:
            - supabase · execute_sql com {"query":"select count(*) from pedidos"} → feito
            - supabase · list_tables → não deu certo
            - supabase · apply_migration com {"query":"drop table pedidos"} → recusado: “apply_migration” pode mudar dados, e a sua ficha só deixa consultar com “supabase”.
            - supabase · delete_project → recusado: “delete_project” não é uma ferramenta de “supabase”: use as de <conectores>.
            - agenda · list_tables → recusado: “agenda” não é um conector da sua ficha (supabase).
            - supabase · list_tables → recusado: só 5 usos por rodada: este ficou de fora.
            """)
        for text in requests.flatMap({ [$0.system, $0.systemSuffix ?? "", $0.user] }) + texts {
            #expect(!text.contains("nao-pode-vazar"))
        }
        let turns = try await database.turns.recent(of: Self.io, limit: 5)
        #expect(turns.count == 1 && turns.first?.usage.calls == 2 && turns.first?.outcome == .ok)
        await company.stop()
    }

    @Test("Com a ficha que deixa mudar, a ferramenta que muda dados sai; argumento que não é objeto e resposta longa são tratados")
    func changing() async throws {
        let mcp = FakeMcp(tools: Self.tools) { call in
            if call.arguments.contains("lento") { throw McpProblem("o conector não respondeu a tempo.", detail: "texto do servidor") }
            return ConnectorReply(text: String(repeating: "a", count: ConnectorLimits.maxShown + 1))
        }
        let agent = Self.agent(connectors: [AgentConnector(name: "supabase", canChange: true)])
        let (company, _, _) = try await Self.company(agent, mcp: mcp)
        let results = await company.runConnectorCalls([
            Self.call("apply_migration", #"{"query":"create table x()"}"#), Self.call("execute_sql", "[1]"), Self.call("execute_sql", "select 1"),
            Self.call("execute_sql", #"{"query":""# + String(repeating: "a", count: ConnectorLimits.maxArguments) + #""}"#),
            Self.call("execute_sql", #"{"query":"lento"}"#),
        ], of: agent, off: nil)
        #expect(results.map(\.result) == [
            .reply(text: String(repeating: "a", count: ConnectorLimits.maxShown), isError: false, truncated: true),
            .refused("os argumentos não são um objeto JSON válido."), .refused("os argumentos não são um objeto JSON válido."),
            .refused("os argumentos passam de 20000 caracteres."), .failed("o conector não respondeu a tempo."),
        ])
        #expect(mcp.calls.map(\.tool) == ["apply_migration", "execute_sql"])

        let off = await company.runConnectorCalls([Self.call("list_tables")], of: agent, off: Company.apiOffWithReview)
        #expect(off.first?.result == .refused("neste turno os conectores ficam de fora, porque ele traz o diff de uma revisão, que é dado de fora."))
        #expect(mcp.calls.count == 2)
        await company.stop()
    }

    @Test("As ferramentas que não cabem no turno vão só pelo nome; as do conector sem login não vão")
    func catalog() {
        let long = (0..<60).map { ConnectorTool(name: "t\($0)", summary: String(repeating: "a", count: 390), isRead: true) }
        let item = TurnAssembler.ConnectorContext.Item(connector: Connector(name: "x", url: Self.url, isConnected: true, tools: long), canChange: false)
        let block = TurnAssembler.connectorsBlock([item])
        #expect(block.contains("t0: aaa") && !block.contains("t59: aaa") && block.contains("Sem descrição aqui, por falta de espaço: ") && block.contains(", t59"))
        #expect(block.count < ConnectorLimits.maxCatalog + 2_000)

        var offline = item
        offline.connector.isConnected = false
        #expect(TurnAssembler.connectorsBlock([offline]).contains("Não está conectado agora") && !TurnAssembler.connectorsBlock([offline]).contains("t0"))
        var changing = item
        changing.connector.tools = [ConnectorTool(name: "apagar")]
        #expect(TurnAssembler.connectorsBlock([changing]).contains("não marca nenhuma ferramenta como só de leitura"))
    }

    @Test("Quem não tem a habilidade, ou não tem conector marcado, não usa: o pedido é recusado no fim do turno, sem rodada a mais")
    func withoutSkill() async throws {
        let mcp = FakeMcp(tools: Self.tools)
        let call = #"{"connector":"supabase","tool":"list_tables","arguments":""}"#
        let (company, provider, _) = try await Self.company(
            Self.agent(skills: [], connectors: []), [Self.output(message: "Não consigo.", calls: [call])], mcp: mcp
        )
        let detail = try await Self.ask(company)
        #expect(provider.requests.count == 1 && provider.requests.first?.system.contains("Conectores que você usa") == false)
        #expect(provider.requests.first?.user.contains("<conectores>") == false)
        #expect(detail.messages.contains { $0.text.contains("Uso de conector: você não tem a habilidade Conectores.") })
        await company.stop()

        let (other, otherProvider, _) = try await Self.company(Self.agent(connectors: []), [Self.output(calls: [call])], mcp: mcp)
        let otherDetail = try await Self.ask(other)
        #expect(otherProvider.requests.first?.system.contains("nenhum conector está marcado na sua ficha") == true)
        #expect(otherDetail.messages.contains { $0.text.contains("Uso de conector: nenhum conector foi marcado na sua ficha.") })
        #expect(mcp.opened.isEmpty)
        await other.stop()
    }
}
