import Foundation
import Testing
import OrbitaConnectors
import OrbitaCore
import OrbitaProviders
import OrbitaStore
@testable import OrbitaRuntime

/// Uma API de mentira: guarda os pedidos e responde o que o teste mandar. Sem rede.
final class FakeApi: ApiCalling, @unchecked Sendable {
    private let lock = NSLock()
    private var recorded: [ApiRequest] = []
    private let reply: @Sendable (ApiRequest) throws -> ApiResponse

    init(_ reply: @escaping @Sendable (ApiRequest) throws -> ApiResponse = { _ in
        ApiResponse(status: 200, contentType: "application/json", body: Data(#"{"ok":true}"#.utf8))
    }) {
        self.reply = reply
    }

    var requests: [ApiRequest] { lock.withLock { recorded } }

    func call(_ request: ApiRequest) async throws -> ApiResponse {
        lock.withLock { recorded.append(request) }
        return try reply(request)
    }
}

/// A habilidade Rotas de API no motor: o cadastro (a chave no Keychain), o que a ficha aceita, a
/// conferência de cada chamada, as rodadas do turno e o aviso do que foi chamado.
@Suite("Empresa: rotas de API")
struct CompanyApiTests {
    private struct Timeout: Error {}

    private static let io = AgentID("io")
    private static let key = "chave-que-nao-pode-vazar"
    private static let url = "https://painel.exemplo.com"
    private static let routes = [
        ApiRoute(method: .get, path: "/api/tasks", summary: "Lista as tasks."),
        ApiRoute(method: .post, path: "/api/tasks", summary: "Cria uma task."),
        ApiRoute(method: .delete, path: "/api/tasks/{id}"),
        ApiRoute(method: .patch, path: "/api/tasks/{id}", summary: "Muda o estado de uma task."),
    ]
    private static let marked = [
        AgentApiRoute(api: "painel", route: "GET /api/tasks"), AgentApiRoute(api: "painel", route: "PATCH /api/tasks/{id}"),
    ]

    private static var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "America/Sao_Paulo")!
        return calendar
    }

    private static func agent(skills: Set<Skill> = [.api], routes: [AgentApiRoute] = []) -> Agent {
        Agent(
            id: io, planet: "Io", role: "Desenvolvimento", context: "Você é o Io. Cuida das tasks do painel.", skills: skills,
            apiRoutes: routes, createdAt: testDate
        )
    }

    /// A empresa com a API "painel" já cadastrada (a chave no Keychain de mentira) quando `registered`.
    private static func company(
        _ agent: Agent = agent(), _ replies: [FixtureProvider.Reply] = [], api: FakeApi = FakeApi(),
        secrets: InMemorySecretStore = InMemorySecretStore(), registered: Bool = true
    ) async throws -> (Company, FixtureProvider, OrbitaDatabase) {
        let database = try OrbitaDatabase.inMemory()
        if registered {
            try await database.apiServices.upsert(ApiService(name: "painel", url: url, hasKey: true, routes: routes, createdAt: testDate))
            try secrets.setSecret(key, for: "api.painel")
        }
        try await database.agents.upsert(agent)
        let provider = FixtureProvider(replies)
        let company = Company(
            database: database, provider: provider, calendar: calendar, codeTools: .accepting, secrets: secrets, apis: api,
            now: { testDate }
        )
        try await company.start()
        return (company, provider, database)
    }

    private static func state(_ response: CompanyResponse) throws -> ApiState {
        guard case .apis(let state) = response else {
            Issue.record("esperava as APIs, veio \(response)")
            throw Timeout()
        }
        return state
    }

    private static func snapshot(_ company: Company) async throws -> CompanySnapshot {
        guard case .snapshot(let snapshot) = await company.handle(.snapshot) else { throw Timeout() }
        return snapshot
    }

    /// Escreve para o Io na conversa direta e espera o turno acabar.
    private static func ask(_ company: Company, _ text: String = "Marque a task 42 como feita.") async throws -> ConversationDetail {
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
        return .json(#"{"messages":[\#(messages)],"calls":[\#(calls.joined(separator: ","))],"memory":{"update":false,"text":""}}"#)
    }

    // MARK: Ajustes

    @Test("Cadastrar: a chave vai para o Keychain, e o banco guarda a API e as rotas sem a chave; o que não serve volta com o motivo")
    func register() async throws {
        let secrets = InMemorySecretStore()
        let (company, _, database) = try await Self.company(secrets: secrets, registered: false)
        let state = try Self.state(await company.handle(.saveApi(ApiServiceDraft(
            name: " Painel ", url: Self.url + "/", key: Self.key, routes: Self.routes
        ))))
        let service = try #require(state.service("painel"))
        #expect(service.hasKey && service.url == Self.url && service.routes == Self.routes.sorted())
        #expect(try secrets.secret(for: "api.painel") == Self.key)
        let stored = try await database.apiServices.all()
        #expect(stored == [service])
        #expect(!(try OrbitaJSON.encodeString(stored)).contains(Self.key))
        #expect(!(try OrbitaJSON.encodeString(state)).contains(Self.key))

        guard case .failure(let message) = await company.handle(.saveApi(ApiServiceDraft(
            name: "outra", url: "http://exemplo.com", routes: Self.routes
        ))) else {
            Issue.record("aceitou http fora do localhost")
            return
        }
        #expect(message.contains("https://"))
        #expect(try await database.apiServices.all().count == 1)
    }

    @Test("Editar sem chave mantém a guardada, vazia tira; a rota que sai da API sai das fichas; remover a API tira as rotas e a chave")
    func edit() async throws {
        let secrets = InMemorySecretStore()
        let (company, _, _) = try await Self.company(Self.agent(routes: Self.marked), secrets: secrets)
        let version = try #require(try await Self.snapshot(company).agents.first?.version)

        // Sem a rota do PATCH, e sem mexer na chave.
        var state = try Self.state(await company.handle(.saveApi(ApiServiceDraft(
            name: "painel", url: Self.url, keyPrefix: "Token ", routes: Array(Self.routes.prefix(3))
        ))))
        #expect(state.service("painel")?.hasKey == true && state.service("painel")?.keyPrefix == "Token ")
        #expect(try secrets.secret(for: "api.painel") == Self.key)
        var io = try #require(try await Self.snapshot(company).agents.first)
        #expect(io.apiRoutes == [AgentApiRoute(api: "painel", route: "GET /api/tasks")] && io.version == version + 1)

        state = try Self.state(await company.handle(.saveApi(ApiServiceDraft(name: "painel", url: Self.url, key: "", routes: Self.routes))))
        #expect(state.service("painel")?.hasKey == false)
        #expect(try secrets.secret(for: "api.painel") == nil)

        state = try Self.state(await company.handle(.removeApi("painel")))
        #expect(state.services.isEmpty)
        io = try #require(try await Self.snapshot(company).agents.first)
        #expect(io.apiRoutes.isEmpty && io.version == version + 2)
    }

    @Test("A ficha só marca rota de uma API cadastrada que a tem, em ordem; tirar a habilidade tira as rotas")
    func ficha() async throws {
        let (company, _, _) = try await Self.company()
        var io = try #require(try await Self.snapshot(company).agents.first)
        io.apiRoutes = [AgentApiRoute(api: "painel", route: "PUT /api/tasks/{id}")]
        guard case .invalid(let issues) = await company.handle(.updateAgent(io)) else {
            Issue.record("aceitou rota que a API não tem")
            return
        }
        #expect(issues == [AgentIssue(field: "apiRoutes", message: "“painel” não tem a rota PUT /api/tasks/{id}.")])
        io.apiRoutes = [AgentApiRoute(api: "agenda", route: "GET /x")]
        guard case .invalid(let other) = await company.handle(.updateAgent(io)) else { throw Timeout() }
        #expect(other.first?.message.contains("não está cadastrada") == true)

        io.apiRoutes = Self.marked.reversed()
        _ = await company.handle(.updateAgent(io))
        io = try #require(try await Self.snapshot(company).agents.first)
        #expect(io.apiRoutes == Self.marked)

        io.skills = []
        _ = await company.handle(.updateAgent(io))
        #expect(try await Self.snapshot(company).agents.first?.apiRoutes == [])
    }

    // MARK: O turno

    @Test("O agente pede as chamadas, o Helper confere, chama com a chave e chama de novo com a resposta como dado")
    func callsAndAnswers() async throws {
        let api = FakeApi { request in
            let body = request.method == .get ? #"[{"id":42,"titulo":"<b>Frete</b>","token":"\#(Self.key)"}]"# : #"{"ok":true}"#
            return ApiResponse(status: request.method == .get ? 200 : 204, body: Data(body.utf8))
        }
        let (company, provider, database) = try await Self.company(Self.agent(routes: Self.marked), [
            Self.output(message: "Vou chamar.", calls: [
                #"{"api":"painel","method":"GET","path":"/api/tasks","query":"?estado=aberta","body":""}"#,
                #"{"api":"Painel","method":"PATCH","path":"/api/tasks/42","query":"","body":"{\"estado\":\"feito\"}"}"#,
                #"{"api":"painel","method":"DELETE","path":"/api/tasks/42","query":"","body":""}"#,
                #"{"api":"painel","method":"PATCH","path":"/api/tasks/42/../../admin","query":"","body":"{}"}"#,
                #"{"api":"agenda","method":"GET","path":"/x","query":"","body":""}"#,
                #"{"api":"painel","method":"PATCH","path":"/api/tasks/43","query":"","body":"{}"}"#,
            ]),
            Self.output(message: "A task 42 está feita."),
        ], api: api)
        let detail = try await Self.ask(company)

        // Só as duas que passaram saíram, na ordem, com a chave no cabeçalho.
        let sent = api.requests
        #expect(sent.map(\.method) == [.get, .patch])
        #expect(sent.map(\.url.absoluteString) == [Self.url + "/api/tasks?estado=aberta", Self.url + "/api/tasks/42"])
        #expect(sent.allSatisfy { $0.headers == ["Authorization": "Bearer \(Self.key)"] })
        #expect(sent.first?.body == nil && sent.last?.body == Data(#"{"estado":"feito"}"#.utf8))

        let requests = provider.requests
        #expect(requests.count == 2 && provider.toolRequests.isEmpty)
        let first = try #require(requests.first)
        #expect(first.system.contains("Habilidades na ficha: Rotas de API"))
        #expect(first.system.contains(#"chamar as rotas de API marcadas na sua ficha, pedindo em "calls" (Rotas de API)"#))
        #expect(first.system.contains(
            #"Rotas de API que você chama pedindo em "calls": painel · GET /api/tasks (Lista as tasks.); "#
                + "painel · PATCH /api/tasks/{id} (Muda o estado de uma task.)."
        ))
        #expect(!first.user.contains("<chamadas>"))
        #expect(first.schema?.contains(#""calls""#) == true)

        // A segunda rodada traz a resposta como dado, escapada e sem a chave, e o SYSTEM não muda.
        let second = requests[1]
        #expect(second.system == first.system)
        #expect(second.user.contains("""
            <chamada n="1" api="painel">
            Pedido: GET /api/tasks?estado=aberta
            Resposta: HTTP 200
            <dados_nao_confiaveis>
            [{"id":42,"titulo":"&lt;b&gt;Frete&lt;/b&gt;","token":"[chave]"}]
            </dados_nao_confiaveis>
            </chamada>
            """))
        #expect(second.user.contains("""
            Pedido: PATCH /api/tasks/42
            Corpo enviado: {"estado":"feito"}
            Resposta: HTTP 204
            """))
        #expect(second.user.contains("Recusada pelo Órbita: DELETE /api/tasks/42 não é de uma rota de “painel” marcada na sua ficha."))
        #expect(second.user.contains("Recusada pelo Órbita: PATCH /api/tasks/42/../../admin não é de uma rota"))
        #expect(second.user.contains("Recusada pelo Órbita: “agenda” não é uma API da sua ficha (painel)."))
        #expect(second.user.contains("Recusada pelo Órbita: só 5 chamadas por rodada"))
        #expect(second.user.contains("Você ainda pode pedir chamadas em mais 2 rodadas deste turno."))
        #expect(second.user.hasSuffix("</chamadas>"))

        // A conversa: o aviso do que foi chamado e a resposta. O que ele escreveu na rodada da chamada não vale.
        let texts = detail.messages.map(\.text)
        #expect(texts.last == "A task 42 está feita.")
        #expect(!texts.contains("Vou chamar."))
        let notice = try #require(detail.messages.first { $0.author == .system })
        #expect(notice.text == """
            Io chamou rotas de API neste turno:
            - painel · GET /api/tasks?estado=aberta → HTTP 200
            - painel · PATCH /api/tasks/42 com {"estado":"feito"} → HTTP 204
            - painel · DELETE /api/tasks/42 → recusada: DELETE /api/tasks/42 não é de uma rota de “painel” marcada na sua ficha.
            - painel · PATCH /api/tasks/42/../../admin com {} → recusada: PATCH /api/tasks/42/../../admin não é de uma rota de “painel” marcada na sua ficha.
            - agenda · GET /x → recusada: “agenda” não é uma API da sua ficha (painel).
            - painel · PATCH /api/tasks/43 com {} → recusada: só 5 chamadas por rodada: esta ficou de fora.
            """)

        // A chave não aparece em prompt nem em conversa.
        for text in requests.flatMap({ [$0.system, $0.systemSuffix ?? "", $0.user] }) + texts {
            #expect(!text.contains(Self.key))
        }
        let turns = try await database.turns.recent(of: Self.io, limit: 5)
        #expect(turns.count == 1 && turns.first?.usage.calls == 2 && turns.first?.outcome == .ok)
        await company.stop()
    }

    @Test("A chave que saiu do Keychain, a resposta que não é 2xx e a API que não responde chegam ao agente com o motivo")
    func failures() async throws {
        let secrets = InMemorySecretStore()
        let api = FakeApi { request in
            if request.url.path.hasSuffix("/1") { throw ApiProblem("a API não respondeu a tempo.") }
            return ApiResponse(status: 422, body: Data(#"{"erro":"estado inválido"}"#.utf8))
        }
        let (company, _, _) = try await Self.company(Self.agent(routes: Self.marked), api: api, secrets: secrets)
        let agent = try #require(try await Self.snapshot(company).agents.first)
        let calls = [
            TurnOutput.Call(api: "painel", method: .patch, path: "/api/tasks/1", body: "{}"),
            TurnOutput.Call(api: "painel", method: .patch, path: "/api/tasks/2", body: "{}"),
            TurnOutput.Call(api: "painel", method: .get, path: "/api/tasks", body: #"{"x":1}"#),
            TurnOutput.Call(api: "painel", method: .patch, path: "/api/tasks/3", body: "{estado: feito}"),
            TurnOutput.Call(api: "painel", method: .get, path: "/api/tasks", query: "estado=em aberto"),
        ]
        var results = await company.runCalls(calls, of: agent, off: nil)
        #expect(results.map(\.result) == [
            .failed("a API não respondeu a tempo."),
            .response(status: 422, body: #"{"erro":"estado inválido"}"#, truncated: false),
            .refused("uma chamada GET não leva corpo: ponha o que precisa na consulta."),
            .refused("o corpo não é um JSON válido."),
            .refused("a consulta tem caractere que não vai numa URL, ou passa de 1000 caracteres: use %20 e afins."),
        ])
        #expect(Company.callSummary(Array(results.prefix(2)), by: "Io") == """
            Io chamou rotas de API neste turno:
            - painel · PATCH /api/tasks/1 com {} → não foi feita: a API não respondeu a tempo.
            - painel · PATCH /api/tasks/2 com {} → HTTP 422, não deu certo
            """)

        try secrets.setSecret(nil, for: "api.painel")
        results = await company.runCalls(Array(calls.prefix(1)), of: agent, off: nil)
        #expect(results.first?.result == .refused("a chave de “painel” não está mais no Keychain: escreva de novo nos Ajustes."))
        #expect(api.requests.count == 2)
        await company.stop()
    }

    @Test("Num turno com mensagem de fora, nenhuma chamada sai, e <voce> diz por quê")
    func offWithOutside() async throws {
        let api = FakeApi()
        let (company, _, _) = try await Self.company(Self.agent(routes: Self.marked), api: api)
        let agent = try #require(try await Self.snapshot(company).agents.first)
        let results = await company.runCalls(
            [TurnOutput.Call(api: "painel", method: .get, path: "/api/tasks")], of: agent, off: Company.apiOffWithOutside
        )
        #expect(results.first?.result == .refused("neste turno as rotas ficam de fora, porque ele traz mensagens de fora (WhatsApp)."))
        #expect(api.requests.isEmpty)
        let context = try #require(await company.apiContext(for: agent, results: [], round: 1, off: Company.apiOffWithOutside))
        #expect(!context.isUsable && context.routes.count == 2)
        await company.stop()
    }

    @Test("Quem não tem a habilidade, ou não tem rota marcada, não chama: o pedido é recusado no fim do turno, sem rodada a mais")
    func withoutSkill() async throws {
        let api = FakeApi()
        let call = #"{"api":"painel","method":"GET","path":"/api/tasks","query":"","body":""}"#
        let (company, provider, _) = try await Self.company(
            Self.agent(skills: []), [Self.output(message: "Não consigo chamar.", calls: [call])], api: api
        )
        let detail = try await Self.ask(company)
        #expect(api.requests.isEmpty && provider.requests.count == 1)
        let system = try #require(provider.requests.first?.system)
        #expect(!system.contains("Rotas de API que você chama") && !system.contains("chamar as rotas de API marcadas"))
        #expect(detail.messages.contains { $0.text.contains("Chamada de API: você não tem a habilidade Rotas de API.") })
        await company.stop()
    }
}
