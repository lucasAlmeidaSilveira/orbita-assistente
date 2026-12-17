import Foundation
import Testing
import OrbitaConnectors
import OrbitaCore
import OrbitaProviders
import OrbitaStore
@testable import OrbitaRuntime

/// A equipe trabalhando: conversas com `@`, a trava, o expediente que acumula, as demandas com
/// Coordenar conferido em código, as propostas dos agentes e a espera pela volta do plano.
@Suite("Empresa: equipe")
struct CompanyTeamTests {
    private struct Timeout: Error {}

    /// Conta as chamadas de uma rota, que roda fora de qualquer actor.
    private final class Counter: @unchecked Sendable {
        private let lock = NSLock()
        private var value = 0
        func next() -> Int { lock.withLock { value += 1; return value } }
        var count: Int { lock.withLock { value } }
    }

    private static var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "America/Sao_Paulo")!
        return calendar
    }

    private static let ceres = AgentID(planet: "Ceres")
    private static let tita = AgentID(planet: "Titã")
    private static let io = AgentID(planet: "Io")

    private static func agent(_ planet: String, _ skills: Set<Skill> = []) -> Agent {
        Agent(
            id: AgentID(planet: planet), planet: planet, role: "Cargo de \(planet)", context: "Você é \(planet). Contexto de \(planet).",
            skills: skills, createdAt: testDate
        )
    }

    private static let team = [agent("Ceres", [.coordinate]), agent("Titã", [.prompts]), agent("Io")]

    private static func company(
        _ replies: [FixtureProvider.Reply] = [], agents: [Agent] = team, shift: Bool = true,
        route: (@Sendable (CompletionRequest) -> FixtureProvider.Reply?)? = nil,
        sleep: (@Sendable (Duration) async throws -> Void)? = nil,
        planUsage: (any PlanUsageFetching)? = nil, claudeCode: (any ClaudeCodeAccessing)? = nil,
        now: @escaping @Sendable () -> Date = { testDate }
    ) async throws -> (Company, FixtureProvider, OrbitaDatabase) {
        let database = try OrbitaDatabase.inMemory()
        for agent in agents { try await database.agents.upsert(agent) }
        let provider = FixtureProvider(replies, route: route)
        let company = Company(
            database: database, provider: provider, claudeCode: claudeCode, planUsage: planUsage, calendar: calendar, now: now,
            schedulerSleep: sleep
        )
        try await company.start()
        if shift { _ = await company.handle(.setShift(true)) }
        return (company, provider, database)
    }

    private static func conversation(_ response: CompanyResponse) throws -> ConversationDetail {
        guard case .conversation(let detail) = response else {
            Issue.record("esperava a conversa, veio \(response)")
            throw Timeout()
        }
        return detail
    }

    private static func snapshot(_ company: Company) async throws -> CompanySnapshot {
        guard case .snapshot(let snapshot) = await company.handle(.snapshot) else { throw Timeout() }
        return snapshot
    }

    /// Espera a empresa parar: ninguém num turno e o Lume calado. Quem acorda outro o faz antes de
    /// terminar o próprio turno, então "ninguém trabalhando" não tem volta.
    @discardableResult
    private static func quiet(_ company: Company) async throws -> CompanySnapshot {
        for _ in 0..<2_000 {
            let snapshot = try await snapshot(company)
            if !snapshot.lumeIsThinking, !snapshot.activity.values.contains(where: \.isBusy) {
                // Um pedido que muda a empresa espera o último turno terminar de gravar.
                _ = await company.handle(.setShift(snapshot.shiftIsOn))
                return try await Self.snapshot(company)
            }
            try await Task.sleep(for: .milliseconds(3))
        }
        throw Timeout()
    }

    private static func detail(_ company: Company, _ id: UUID) async throws -> ConversationDetail {
        try conversation(await company.handle(.conversation(id)))
    }

    private static func open(_ company: Company, _ topic: String, _ text: String) async throws -> ConversationDetail {
        try conversation(await company.handle(.openConversation(topic: topic, text: text)))
    }

    private static func demand(
        _ company: Company, _ title: String, priority: Demand.Priority = .normal, assignee: AgentID? = nil
    ) async throws -> ConversationDetail {
        try conversation(await company.handle(.createDemand(DemandDraft(title: title, priority: priority, assignee: assignee))))
    }

    private static func message(_ text: String, in ref: String, mentions: [String] = []) -> String {
        let names = mentions.map { "\"\($0)\"" }.joined(separator: ",")
        return #"{"conversation":"\#(ref)","text":"\#(text)","mentions":[\#(names)]}"#
    }

    private static func update(_ ref: String, priority: String = "", assignee: String = "", state: String = "", comment: String = "") -> String {
        #"{"demand":"\#(ref)","priority":"\#(priority)","assignee":"\#(assignee)","state":"\#(state)","comment":"\#(comment)"}"#
    }

    private static func proposal(_ kind: String, in ref: String, agent: String = "", context: String = "", text: String = "") -> String {
        #"{"kind":"\#(kind)","conversation":"\#(ref)","agent":"\#(agent)","planet":"","role":"","context":"\#(context)","skills":[],"model":"","text":"\#(text)"}"#
    }

    private static func output(
        messages: [String] = [], conversations: [String] = [], updates: [String] = [], demands: [String] = [], proposals: [String] = []
    ) -> FixtureProvider.Reply {
        func list(_ items: [String]) -> String { items.joined(separator: ",") }
        return .json(#"""
            {"messages":[\#(list(messages))],"newConversations":[\#(list(conversations))],"demandUpdates":[\#(list(updates))],
             "newDemands":[\#(list(demands))],"proposals":[\#(list(proposals))],"memory":{"update":false,"text":""}}
            """#)
    }

    /// De quem é o turno: o nome está em <voce>.
    private static func isTurn(of planet: String, _ request: CompletionRequest) -> Bool {
        request.system.contains("<voce>\nNome: \(planet)\n")
    }

    private static func texts(_ detail: ConversationDetail, by author: Author) -> [String] {
        detail.messages.filter { $0.author == author }.map(\.text)
    }

    // MARK: Conversas com @

    @Test("Quem é chamado com @ entra na conversa e acorda; mensagem sem @ não acorda ninguém, e ninguém acorda a si mesmo")
    func mentions() async throws {
        let (company, provider, database) = try await Self.company(route: { request in
            if Self.isTurn(of: "Titã", request) {
                // Chama o Io, e a si mesma: a menção a si não vale.
                return Self.output(messages: [Self.message("@Io, o prompt está no código?", in: "c1", mentions: ["io", "Titã"])])
            }
            if Self.isTurn(of: "Io", request) {
                return Self.output(messages: [Self.message("Está no prompt. Obrigado.", in: "c1")])
            }
            return nil
        })
        let opened = try await Self.open(company, "Prompt do Lume", "@titã, olha o prompt do Lume.")
        #expect(opened.conversation.kind == .team(topic: "Prompt do Lume"))
        #expect(opened.conversation.ref == "c1")
        try await Self.quiet(company)

        let detail = try await Self.detail(company, opened.conversation.id)
        #expect(detail.messages.filter { $0.author != .system }.map(\.text) == [
            "@titã, olha o prompt do Lume.", "@Io, o prompt está no código?", "Está no prompt. Obrigado.",
        ])
        #expect(detail.messages[0].mentions == [Self.tita])
        #expect(detail.messages[1].mentions == [Self.io])
        #expect(detail.conversation.participants == [Self.tita, Self.io])
        // Um turno da Titã e um do Io: a resposta sem @ não acordou ninguém, e a Ceres nunca rodou.
        #expect(provider.requests.count == 2)
        #expect(try await database.pendings.waiting().isEmpty)
        let turn = try #require(try await database.turns.recent(of: Self.tita, limit: 1).first)
        #expect(turn.rejections == ["Menção a “Titã”: não é um colega."])
        // O turno do Io trouxe a conversa de equipe com o tema e as falas de antes.
        let request = try #require(provider.requests.last)
        #expect(request.user.contains("- Você foi chamado com @ na conversa c1."))
        #expect(request.user.contains("<conversa ref=\"c1\" tipo=\"de equipe\" tema=\"Prompt do Lume\">"))
        #expect(request.user.contains("Titã: @Io, o prompt está no código?"))
    }

    @Test("Enquanto um agente responde ao chamado de um colega, o retrato diz quem chamou quem; o chamado do usuário não conta, e o sinal some com a resposta")
    func calls() async throws {
        let (company, _, _) = try await Self.company(route: { request in
            if Self.isTurn(of: "Titã", request) {
                return Self.output(messages: [Self.message("@Io, o prompt está no código?", in: "c1", mentions: ["io"])])
            }
            if Self.isTurn(of: "Io", request) {
                return Self.output(messages: [Self.message("Está no prompt.", in: "c1")])
            }
            return nil
        })
        // Os retratos que a janela recebe, na ordem.
        let updates = await company.updates()
        let watcher = Task { () -> [CompanySnapshot] in
            var seen: [CompanySnapshot] = []
            for await update in updates {
                if case .snapshot(let snapshot) = update { seen.append(snapshot) }
            }
            return seen
        }
        let opened = try await Self.open(company, "Prompt do Lume", "@Titã, olha o prompt do Lume.")
        let last = try await Self.quiet(company)
        #expect(last.calls.isEmpty)
        await company.stop()
        let seen = await watcher.value

        let call = AgentCall(from: Self.tita, to: Self.io, conversation: opened.conversation.id)
        // O Io trabalhou respondendo à Titã, e a janela soube enquanto ele trabalhava.
        #expect(seen.contains { $0.calls == [call] && $0.activity[Self.io] == .working })
        // A Titã foi chamada pelo usuário: trabalhou, mas isso não é sinal entre planetas.
        #expect(seen.contains { $0.activity[Self.tita] == .working })
        #expect(!seen.contains { snapshot in snapshot.calls.contains { $0.to == Self.tita } })
        // Depois da resposta do Io, ninguém chama ninguém.
        #expect(seen.last?.calls.isEmpty == true)
    }

    @Test("Quem espera a vez das ferramentas monta o turno só quando ela chega: vê o que o colega escreveu na espera e leva os dois chamados num turno só")
    func freshAfterWaiting() async throws {
        let database = try OrbitaDatabase.inMemory()
        for agent in [Self.agent("Titã", [.web]), Self.agent("Io", [.web])] { try await database.agents.upsert(agent) }
        let latch = Latch()
        let provider = FixtureProvider([], latch: latch)
        provider.enqueue(
            [Self.output(messages: [Self.message("@Io, a fonte é o cadastro do pedido.", in: "c1", mentions: ["io"])])], when: "Contexto de Titã"
        )
        provider.enqueue([Self.output(messages: [Self.message("Sigo pela fonte que a Titã achou.", in: "c1")])], when: "Contexto de Io")
        let company = Company(
            database: database, provider: provider, calendar: Self.calendar, toolTurns: ClaudeCodeSlots(capacity: 1), now: { testDate }
        )
        try await company.start()
        _ = await company.handle(.setShift(true))

        let opened = try await Self.open(company, "Fonte do endereço", "@Titã, de onde sai o endereço?")
        // A Titã está com a vez, parada no modelo.
        try await eventually { provider.toolRequests.count == 1 }
        _ = await company.handle(.send(conversation: opened.conversation.id, text: "@Io, confira depois dela."))
        // O Io espera a vez sem turno montado: o pedido dele ainda não existe, e a tela diz "na fila".
        try await eventually { try await Self.snapshot(company).activity[Self.io] == .queued }
        #expect(try await Self.snapshot(company).activity[Self.tita] == .working)
        #expect(provider.toolRequests.count == 1)

        await latch.open()
        try await Self.quiet(company)
        // Um turno de cada um. O do Io foi montado depois da fala da Titã: ele a leu, e o chamado
        // dela entrou no mesmo turno do chamado do usuário, em vez de virar outro.
        let requests = provider.toolRequests
        try #require(requests.count == 2)
        #expect(requests[0].system.contains("Contexto de Titã"))
        #expect(requests[1].system.contains("Contexto de Io"))
        #expect(requests[1].user.contains("Titã: @Io, a fonte é o cadastro do pedido."))
        let turns = try await database.turns.recent(of: Self.io, limit: 5)
        #expect(turns.count == 1)
        #expect(turns.first?.pendings.count == 2)
        let detail = try await Self.detail(company, opened.conversation.id)
        #expect(Self.texts(detail, by: .agent(Self.io)) == ["Sigo pela fonte que a Titã achou."])
    }

    @Test("Os agentes com ferramentas trabalham ao mesmo tempo: a fila só aparece quando as vagas acabam")
    func worksTogether() async throws {
        let planets = ["Titã", "Io", "Ceres", "Marte", "Europa"]
        let database = try OrbitaDatabase.inMemory()
        for planet in planets { try await database.agents.upsert(Self.agent(planet, [.web])) }
        let latch = Latch()
        let provider = FixtureProvider(planets.map { _ in Self.output() }, latch: latch)
        let company = Company(database: database, provider: provider, calendar: Self.calendar, now: { testDate })
        try await company.start()
        _ = await company.handle(.setShift(true))
        for planet in planets { _ = try await Self.demand(company, "Parte de \(planet)", assignee: AgentID(planet: planet)) }

        // Quatro no modelo ao mesmo tempo, sem nenhum ter terminado, e só o quinto espera vaga.
        #expect(ClaudeCodeProvider.toolConcurrency == 4)
        try await eventually { provider.toolRequests.count == 4 }
        try await eventually { try await Self.snapshot(company).activity.values.filter { $0 == .queued }.count == 1 }
        #expect(try await Self.snapshot(company).activity.values.filter { $0 == .working }.count == 4)

        await latch.open()
        try await Self.quiet(company)
        #expect(provider.toolRequests.count == 5)
        #expect(Set(provider.toolRequests.compactMap { request in planets.first { request.system.contains("Contexto de \($0)") } }) == Set(planets))
    }

    /// Três agentes com ferramentas, e a Titã com a vez, parada no modelo.
    private static func busyTeam() async throws -> (Company, FixtureProvider, Latch) {
        let database = try OrbitaDatabase.inMemory()
        for agent in [Self.agent("Titã", [.web]), Self.agent("Io", [.web]), Self.agent("Ceres", [.web])] { try await database.agents.upsert(agent) }
        let latch = Latch()
        let provider = FixtureProvider([Self.output(), Self.output(), Self.output(), Self.output()], latch: latch)
        let company = Company(
            database: database, provider: provider, calendar: Self.calendar, toolTurns: ClaudeCodeSlots(capacity: 1), now: { testDate }
        )
        try await company.start()
        _ = await company.handle(.setShift(true))
        _ = try await Self.open(company, "Fonte do endereço", "@Titã, de onde sai o endereço?")
        try await eventually { provider.toolRequests.count == 1 }
        return (company, provider, latch)
    }

    /// De quem foi cada execução com ferramentas, na ordem em que rodaram.
    private static func order(_ provider: FixtureProvider) -> [String] {
        provider.toolRequests.map { request in ["Titã", "Io", "Ceres"].first { request.system.contains("Contexto de \($0)") } ?? "?" }
    }

    @Test("A fala do usuário passa na frente de quem espera a vez por outro motivo, sem parar quem já roda")
    func userGoesFirst() async throws {
        let (company, provider, latch) = try await Self.busyTeam()
        // O Io entra na fila por uma demanda; a Ceres, depois dele, por uma fala do usuário.
        _ = try await Self.demand(company, "Rever o manual", assignee: Self.io)
        try await eventually { try await Self.snapshot(company).activity[Self.io] == .queued }
        let direct = try Self.conversation(await company.handle(.directConversation(Self.ceres)))
        _ = await company.handle(.send(conversation: direct.conversation.id, text: "Ceres, qual é o prazo?"))
        try await eventually { try await Self.snapshot(company).activity[Self.ceres] == .queued }
        // Ninguém foi interrompido: a Titã segue com a vez, e só ela tem pedido montado.
        #expect(try await Self.snapshot(company).activity[Self.tita] == .working)
        #expect(provider.toolRequests.count == 1)

        await latch.open()
        try await Self.quiet(company)
        #expect(Self.order(provider) == ["Titã", "Ceres", "Io"])
    }

    @Test("Quem já espera a vez vai para a frente quando o usuário fala com ele")
    func userPromotes() async throws {
        let (company, provider, latch) = try await Self.busyTeam()
        // Os dois entram na fila por demandas, o Io primeiro.
        _ = try await Self.demand(company, "Rever o manual", assignee: Self.io)
        try await eventually { try await Self.snapshot(company).activity[Self.io] == .queued }
        _ = try await Self.demand(company, "Conferir o prazo", assignee: Self.ceres)
        try await eventually { try await Self.snapshot(company).activity[Self.ceres] == .queued }
        #expect(company.toolTurns.waitingCount == 2)
        #expect(company.toolTurns.priorityCount == 0)

        let direct = try Self.conversation(await company.handle(.directConversation(Self.ceres)))
        _ = await company.handle(.send(conversation: direct.conversation.id, text: "Ceres, qual é o prazo?"))
        try await eventually { company.toolTurns.priorityCount == 1 }

        await latch.open()
        try await Self.quiet(company)
        // A Ceres leva a demanda e a fala num turno só, antes do Io.
        #expect(Self.order(provider) == ["Titã", "Ceres", "Io"])
    }

    @Test("Com o expediente desligado, o chamado fica guardado e não vira sinal")
    func callsWaitForShift() async throws {
        let (company, _, database) = try await Self.company(shift: false)
        let talk = try await database.conversations.create(Conversation(kind: .team(topic: "Tema"), participants: [Self.tita], createdAt: testDate))
        let message = ConversationMessage(conversationID: talk.id, author: .agent(Self.tita), text: "@Io, vê isso?", mentions: [Self.io], createdAt: testDate)
        try await database.conversations.append(message)
        try await database.pendings.insert(Pending(agent: Self.io, reason: .mention(conversation: talk.id, message: message.id), createdAt: testDate))
        let snapshot = try await Self.snapshot(company)
        #expect(snapshot.activity[Self.io] == .holding(1))
        #expect(snapshot.calls.isEmpty)
    }

    @Test("\"@Io\" não chama a Iolanda, e abrir conversa sem chamar ninguém é recusado")
    func mentionBoundaries() async throws {
        let (company, provider, _) = try await Self.company(agents: [Self.agent("Io"), Self.agent("Iolanda")], route: { _ in
            Self.output()
        })
        guard case .failure(let message) = await company.handle(.openConversation(topic: "Tema", text: "Alguém vê isto?")) else {
            Issue.record("abriu sem chamar ninguém")
            return
        }
        #expect(message == "Chame alguém com @nome para abrir a conversa.")
        let opened = try await Self.open(company, "Tema", "@Iolanda, veja isto.")
        try await Self.quiet(company)
        #expect(opened.messages.first?.mentions == [AgentID(planet: "Iolanda")])
        #expect(provider.requests.count == 1)
        #expect(Self.isTurn(of: "Iolanda", try #require(provider.requests.first)))
    }

    @Test("Sem @, a mensagem do usuário acorda de quem a conversa é: o responsável da demanda, ou quem abriu")
    func ownerOfConversation() async throws {
        let (company, provider, _) = try await Self.company(route: { request in
            if Self.isTurn(of: "Titã", request), request.user.contains("- Você foi chamado") {
                return Self.output(conversations: [#"{"topic":"Dúvida da Titã","with":["Io"],"text":"@Io, uma dúvida."}"#])
            }
            return Self.output()
        })
        // A Titã abre uma conversa com o Io: sem @, a fala do usuário nela vai para a Titã.
        _ = try await Self.open(company, "Começo", "@Titã, abra uma conversa com o Io.")
        var snapshot = try await Self.quiet(company)
        let talk = try #require(snapshot.teamConversations.first { $0.conversation.topic == "Dúvida da Titã" }).conversation
        #expect(talk.openedBy == .agent(Self.tita))
        #expect(talk.participants == [Self.tita, Self.io])
        let before = provider.requests.count
        _ = await company.handle(.send(conversation: talk.id, text: "Qual é a dúvida?"))
        try await Self.quiet(company)
        #expect(provider.requests.count == before + 1)
        let last = try #require(provider.requests.last)
        #expect(Self.isTurn(of: "Titã", last))
        #expect(last.user.contains("- O usuário escreveu na conversa \(talk.ref), que é com você."))

        // Na conversa de uma demanda, vai para o responsável.
        let demand = try await Self.demand(company, "Rever o manual", assignee: Self.io)
        try await Self.quiet(company)
        let count = provider.requests.count
        _ = await company.handle(.send(conversation: demand.conversation.id, text: "Como está?"))
        try await Self.quiet(company)
        #expect(provider.requests.count == count + 1)
        #expect(Self.isTurn(of: "Io", try #require(provider.requests.last)))

        // Sem dono, a conversa avisa que ninguém foi chamado.
        let orphan = try await Self.demand(company, "Sem dono")
        try await Self.quiet(company)
        let sent = try Self.conversation(await company.handle(.send(conversation: orphan.conversation.id, text: "Alguém?")))
        #expect(sent.messages.last?.text == Company.nobodyCalled)
        snapshot = try await Self.quiet(company)
        #expect(snapshot.demands.map(\.title) == ["Rever o manual", "Sem dono"])
    }

    // MARK: Trava

    @Test("A trava pausa a conversa em 20 mensagens seguidas da equipe, e a fala do usuário ou o Continuar destrava")
    func lock() async throws {
        let counter = Counter()
        let (company, provider, database) = try await Self.company(route: { request in
            // Titã e Io se chamam sem parar.
            let other = Self.isTurn(of: "Titã", request) ? "Io" : "Titã"
            return Self.output(messages: [Self.message("Vez \(counter.next()).", in: "c1", mentions: [other])])
        })
        let opened = try await Self.open(company, "Círculo", "@Titã, comece.")
        let id = opened.conversation.id
        var snapshot = try await Self.quiet(company)
        var detail = try await Self.detail(company, id)
        #expect(detail.conversation.state == .paused)
        #expect(detail.conversation.agentStreak == Conversation.streakLimit)
        #expect(provider.requests.count == Conversation.streakLimit)
        #expect(detail.messages.last?.text == Company.pausedNotice)
        #expect(detail.messages.last?.author == .system)
        // Quem foi chamado na vigésima fica com a pendência guardada, esperando o usuário.
        #expect(try await database.pendings.waiting().map(\.agent) == [Self.tita])
        #expect(snapshot.activity[Self.tita] == .holding(1))

        // Continuar: a contagem recomeça, e a conversa anda até pausar de novo.
        detail = try Self.conversation(await company.handle(.resumeConversation(id)))
        #expect(detail.conversation.state == .open)
        try await Self.quiet(company)
        detail = try await Self.detail(company, id)
        #expect(detail.conversation.state == .paused)
        #expect(provider.requests.count == Conversation.streakLimit * 2)

        // A fala do usuário também destrava. Pausada, a conversa recusa fala de agente.
        _ = await company.handle(.send(conversation: id, text: "@Io, sigam."))
        snapshot = try await Self.quiet(company)
        detail = try await Self.detail(company, id)
        #expect(detail.conversation.state == .paused)
        // A Titã (que esperava) e o Io (chamado agora) acordaram: a contagem pode passar de 20 em uma.
        #expect(provider.requests.count >= Conversation.streakLimit * 3)
        #expect(snapshot.conversations.first { $0.id == id }?.conversation.state == .paused)
    }

    @Test("Proposta e mudança de demanda são progresso: a contagem da trava recomeça")
    func lockProgress() async throws {
        let counter = Counter()
        let (company, provider, _) = try await Self.company(route: { request in
            let turn = counter.next()
            guard turn <= 29 else { return Self.output() }
            let other = Self.isTurn(of: "Ceres", request) ? "Io" : "Ceres"
            // Na décima fala, a Ceres muda a prioridade da demanda da conversa.
            let updates = turn == 10 ? [Self.update("d1", priority: "high")] : []
            return Self.output(messages: [Self.message("Vez \(turn).", in: "c1", mentions: [other])], updates: updates)
        })
        let demand = try await Self.demand(company, "Demanda da conversa", assignee: Self.io)
        try await Self.quiet(company)
        let detail = try await Self.detail(company, demand.conversation.id)
        // 29 falas e nenhuma pausa: a mudança na décima zerou a contagem, que parou em 19.
        #expect(detail.conversation.state == .open)
        #expect(detail.conversation.agentStreak == 19)
        #expect(detail.demand?.priority == .high)
        #expect(provider.requests.count == 30)
    }

    // MARK: Expediente

    @Test("Com o expediente desligado, só a conversa direta roda e o resto acumula; ao ligar, sai um turno por agente com tudo")
    func shift() async throws {
        let (company, provider, database) = try await Self.company(shift: false, route: { request in
            if request.user.contains("- O usuário escreveu para você na conversa direta") {
                let ref = request.user.contains("ref=\"c3\"") ? "c3" : "c1"
                return Self.output(messages: [Self.message("Respondo aqui.", in: ref)])
            }
            return Self.output(messages: [Self.message("Vi as duas.", in: "c1"), Self.message("Vi as duas.", in: "c2")])
        })
        // Duas conversas de equipe chamam a Titã: nada roda.
        let first = try await Self.open(company, "Primeira", "@Titã, primeira.")
        let second = try await Self.open(company, "Segunda", "@Titã, segunda.")
        var snapshot = try await Self.quiet(company)
        #expect(provider.requests.isEmpty)
        #expect(snapshot.activity[Self.tita] == .holding(2))
        #expect(snapshot.heldCount == 2)
        #expect(!first.isThinking)

        // A conversa direta responde, e o turno dela leva só ela.
        let direct = try Self.conversation(await company.handle(.directConversation(Self.tita)))
        _ = await company.handle(.send(conversation: direct.conversation.id, text: "Oi."))
        snapshot = try await Self.quiet(company)
        #expect(provider.requests.count == 1)
        let request = try #require(provider.requests.first)
        #expect(request.user.contains("Expediente: desligado."))
        #expect(!request.user.contains("tema=\"Primeira\""))
        #expect(try await Self.detail(company, direct.conversation.id).messages.last?.text == "Respondo aqui.")
        #expect(snapshot.activity[Self.tita] == .holding(2))
        #expect(try await database.pendings.waiting().count == 2)

        // Ao ligar: um turno só, com as duas conversas.
        _ = await company.handle(.setShift(true))
        snapshot = try await Self.quiet(company)
        #expect(provider.requests.count == 2)
        let accumulated = try #require(provider.requests.last)
        #expect(accumulated.user.contains("tema=\"Primeira\""))
        #expect(accumulated.user.contains("tema=\"Segunda\""))
        #expect(accumulated.user.contains("Expediente: ligado."))
        #expect(snapshot.activity[Self.tita] == .idle)
        #expect(try await Self.detail(company, first.conversation.id).messages.last?.text == "Vi as duas.")
        #expect(try await Self.detail(company, second.conversation.id).messages.last?.text == "Vi as duas.")
        #expect(try await database.pendings.waiting().isEmpty)
    }

    // MARK: Demandas

    @Test("Demanda nova sem responsável acorda quem tem Coordenar, que atribui; o responsável recebe e põe em andamento")
    func demandFlow() async throws {
        let (company, provider, database) = try await Self.company(route: { request in
            if Self.isTurn(of: "Ceres", request), request.user.contains("- Demanda nova sem responsável: d1") {
                return Self.output(updates: [Self.update("d1", priority: "high", assignee: "Io", comment: "Io, é com você.")])
            }
            if Self.isTurn(of: "Io", request), request.user.contains("- A demanda d1 agora é sua") {
                return Self.output(messages: [Self.message("Começo agora.", in: "c1")], updates: [Self.update("d1", state: "inProgress")])
            }
            return Self.output()
        })
        let created = try await Self.demand(company, "Corrigir o prompt do Lume")
        #expect(created.demand?.ref == "d1")
        #expect(created.demand?.state == .new)
        #expect(created.conversation.demandID == created.demand?.id)
        #expect(created.messages.map(\.text) == ["Demanda d1 aberta pelo usuário · prioridade normal · sem responsável."])
        let snapshot = try await Self.quiet(company)

        let demand = try #require(snapshot.demands.first)
        #expect(demand.priority == .high)
        #expect(demand.assignee == Self.io)
        #expect(demand.state == .inProgress)
        let detail = try await Self.detail(company, created.conversation.id)
        #expect(detail.messages.map(\.text) == [
            "Demanda d1 aberta pelo usuário · prioridade normal · sem responsável.",
            "Demanda d1 · prioridade normal → alta · responsável Io · estado nova → na fila · por Ceres.",
            "Io, é com você.",
            "Começo agora.",
            "Demanda d1 · estado na fila → em andamento · por Io.",
        ])
        // A Ceres (demanda nova) e o Io (atribuída). A mudança do Io na própria não acorda ninguém.
        #expect(provider.requests.count == 2)
        #expect(try await database.pendings.waiting().isEmpty)
        // Quem tem Coordenar vê o quadro inteiro; o responsável vê as suas, com a referência da conversa.
        #expect(provider.requests[0].user.contains("O quadro inteiro, na ordem de prioridade:\n- d1 · Normal · Nova · sem responsável · conversa c1 · “Corrigir o prompt do Lume”"))
        #expect(provider.requests[1].user.contains("As suas demandas, na ordem de prioridade:\n- d1 · Alta · Na fila · sua · conversa c1 · “Corrigir o prompt do Lume”"))
    }

    @Test("A demanda que nasce numa conversa de equipe fica nela, e quem vai trabalhar junto é chamado ali; a referência que não é deste turno cria a conversa dela")
    func demandAdoptsConversation() async throws {
        let (company, provider, database) = try await Self.company(route: { request in
            if Self.isTurn(of: "Ceres", request), request.user.contains("precisamos de um aviso de incidente") {
                return Self.output(demands: [
                    #"{"title":"Aviso de incidente","details":"Backend e frontend.","priority":"high","assignee":"Io","quote":"","conversation":"c1","with":["Titã","Io"]}"#,
                    #"{"title":"Revisar os textos","details":"","priority":"normal","assignee":"Io","quote":"","conversation":"c9","with":[]}"#,
                ])
            }
            return Self.output()
        })
        let opened = try await Self.open(company, "Incidentes", "@Ceres precisamos de um aviso de incidente.")
        let snapshot = try await Self.quiet(company)

        let incident = try #require(snapshot.demands.first { $0.title == "Aviso de incidente" })
        #expect(incident.conversationID == opened.conversation.id)
        let detail = try await Self.detail(company, opened.conversation.id)
        #expect(detail.conversation.demandID == incident.id)
        // A Titã é chamada na conversa da demanda, e não numa conversa à parte; o Io já é o responsável.
        let called = try #require(detail.messages.first { $0.text == "Ceres chamou Titã para a \(incident.ref)." })
        #expect(called.author == .system && called.mentions == [Self.tita])
        #expect(Set(detail.conversation.participants) == [Self.ceres, Self.tita, Self.io])
        // A referência que não é deste turno: a demanda sai com a conversa dela, e o agente sabe por quê.
        let other = try #require(snapshot.demands.first { $0.title == "Revisar os textos" })
        #expect(other.conversationID != opened.conversation.id)
        #expect(detail.messages.contains { $0.author == .system && $0.text.contains("“c9” não é uma conversa de equipe deste turno sem demanda. Ela foi criada com a conversa dela.") })
        #expect(snapshot.conversations.filter { $0.conversation.isTeam }.count == 2)

        // A Titã, chamada, vê a demanda do Io no turno dela, com a conversa.
        let titan = try #require(provider.requests.first { Self.isTurn(of: "Titã", $0) })
        #expect(titan.user.contains("As suas demandas e as em que você trabalha ou foi chamado, na ordem de prioridade:"))
        #expect(titan.user.contains("\(incident.ref) · Alta · Na fila · responsável Io · conversa c1 · “Aviso de incidente”"))
        #expect(try await database.pendings.waiting().isEmpty)
    }

    @Test("Coordenar é conferido em código: sem a habilidade, só o estado da própria demanda muda")
    func coordinateInCode() async throws {
        let (company, _, database) = try await Self.company(route: { request in
            guard Self.isTurn(of: "Io", request), request.user.contains("- Você foi chamado") else { return Self.output() }
            return Self.output(
                updates: [
                    // A demanda é dele, mas prioridade e responsável não são com ele.
                    Self.update("d1", priority: "urgent"),
                    Self.update("d1", assignee: "Titã"),
                    Self.update("d1", state: "discarded"),
                    // O estado da própria, sim.
                    Self.update("d1", state: "needsYou", comment: "Preciso de uma resposta."),
                    // Uma demanda que não veio no turno dele.
                    Self.update("d2", state: "done"),
                ],
                demands: [#"{"title":"Achado do Io","details":"Um detalhe.","priority":"low","assignee":"Titã"}"#]
            )
        })
        let own = try await Self.demand(company, "Demanda do Io", assignee: Self.io)
        _ = try await Self.demand(company, "Demanda da Titã", assignee: Self.tita)
        try await Self.quiet(company)
        _ = await company.handle(.send(conversation: own.conversation.id, text: "@Io, tente mudar tudo."))
        let snapshot = try await Self.quiet(company)

        let mine = try #require(snapshot.demands.first { $0.number == 1 })
        #expect(mine.priority == .normal)
        #expect(mine.assignee == Self.io)
        #expect(mine.state == .needsYou)
        #expect(snapshot.demands.first { $0.number == 2 }?.state == .queued)
        #expect(snapshot.needsUser(Self.io))
        // Criar é livre, atribuir não: a demanda nasceu sem responsável.
        let found = try #require(snapshot.demands.first { $0.number == 3 })
        #expect(found.title == "Achado do Io")
        #expect(found.origin == .agent(Self.io))
        #expect(found.assignee == nil)
        #expect(found.priority == .low)

        let turn = try #require(try await database.turns.recent(of: Self.io, limit: 1).first)
        let refusal = "Só quem tem a habilidade Coordenar muda prioridade, responsável e estado de demanda de outro; "
            + "o responsável muda o estado da própria (na fila, em andamento, pede você ou concluída)."
        #expect(turn.rejections == [
            "Demanda “Achado do Io”: atribuir pede a habilidade Coordenar. Ela foi criada sem responsável.",
            "Mudança em d1: \(refusal)", "Mudança em d1: \(refusal)", "Mudança em d1: \(refusal)",
            "Mudança em “d2”: essa demanda não veio neste turno.",
        ])
        // O que foi recusado aparece na conversa do turno.
        let detail = try await Self.detail(company, own.conversation.id)
        #expect(detail.messages.last?.text.hasPrefix("O Órbita recusou neste turno de Io:\n- Demanda “Achado do Io”") == true)
        #expect(Self.texts(detail, by: .agent(Self.io)) == ["Preciso de uma resposta."])
    }

    @Test("O usuário muda qualquer demanda na tela, e o responsável fica sabendo")
    func userChangesDemand() async throws {
        let (company, provider, database) = try await Self.company(route: { _ in Self.output() })
        let created = try await Self.demand(company, "Rever o manual", assignee: Self.io)
        let id = try #require(created.demand?.id)
        try await Self.quiet(company)
        #expect(provider.requests.count == 1)

        guard case .snapshot(var snapshot) = await company.handle(.updateDemand(id, DemandChange(priority: .urgent, assignee: .agent(Self.tita)))) else {
            Issue.record("a mudança não devolveu o estado")
            return
        }
        #expect(snapshot.demands.first?.assignee == Self.tita)
        #expect(snapshot.demands.first?.priority == .urgent)
        snapshot = try await Self.quiet(company)
        // A Titã (agora é dela) e o Io (deixou de ser dele) rodaram um turno cada.
        #expect(provider.requests.count == 3)
        #expect(provider.requests.contains { Self.isTurn(of: "Titã", $0) && $0.user.contains("- A demanda d1 agora é sua") })
        #expect(provider.requests.contains { Self.isTurn(of: "Io", $0) && $0.user.contains("- Mudaram a demanda d1") })

        // Concluir tira do quadro; uma demanda em andamento sem responsável não vale.
        guard case .failure(let problem) = await company.handle(.updateDemand(id, DemandChange(assignee: .none, state: .inProgress))) else {
            Issue.record("aceitou demanda em andamento sem responsável")
            return
        }
        #expect(problem == "Uma demanda em andamento precisa de responsável.")
        _ = await company.handle(.updateDemand(id, DemandChange(state: .done)))
        snapshot = try await Self.quiet(company)
        #expect(snapshot.demands.isEmpty)
        guard case .demands(let all) = await company.handle(.demands) else { return }
        #expect(all.map(\.state) == [.done])
        #expect(try await database.demands.get(number: 1)?.state == .done)
    }

    @Test("Quando o agente sai da equipe, as demandas dele voltam para o quadro e as propostas dele expiram")
    func deletedAgent() async throws {
        let (company, _, _) = try await Self.company(route: { request in
            guard Self.isTurn(of: "Io", request) else { return Self.output() }
            return Self.output(proposals: [Self.proposal("decision", in: "c1", text: "Posso seguir?")])
        })
        let created = try await Self.demand(company, "Demanda do Io", assignee: Self.io)
        var snapshot = try await Self.quiet(company)
        #expect(snapshot.proposals.count == 1)
        _ = await company.handle(.deleteAgent(Self.io))
        snapshot = try await Self.quiet(company)
        #expect(snapshot.proposals.isEmpty)
        #expect(snapshot.demands.first?.assignee == nil)
        #expect(snapshot.demands.first?.state == .new)
        let detail = try await Self.detail(company, created.conversation.id)
        #expect(detail.proposals.first?.state == .expired)
        #expect(detail.messages.contains { $0.text == "Demanda d1 · sem responsável · Io saiu da equipe." })
    }

    // MARK: Propostas da equipe

    @Test("A decisão vira cartão; o comentário vai para a conversa e acorda quem propôs")
    func decisionAndComment() async throws {
        let (company, provider, database) = try await Self.company(route: { request in
            if request.user.contains("- O usuário respondeu a sua proposta") { return Self.output(messages: [Self.message("Entendido.", in: "c1")]) }
            return Self.output(
                messages: [Self.message("Preciso de uma decisão:", in: "c1")],
                proposals: [Self.proposal("decision", in: "c1", text: "Posso apagar os rascunhos antigos?")]
            )
        })
        let opened = try await Self.open(company, "Rascunhos", "@Io, limpe os rascunhos.")
        let id = opened.conversation.id
        var snapshot = try await Self.quiet(company)
        var detail = try await Self.detail(company, id)
        let proposal = try #require(detail.proposals.first)
        #expect(proposal.kind == .decision("Posso apagar os rascunhos antigos?"))
        #expect(proposal.title == "Decisão")
        #expect(proposal.author == .agent(Self.io))
        #expect(snapshot.proposals.map(\.id) == [proposal.id])
        #expect(snapshot.needsUser(Self.io))
        #expect(provider.requests.count == 1)

        detail = try Self.conversation(await company.handle(.answerProposal(proposal.id, .comment("Só os de antes de novembro."))))
        #expect(detail.proposal(proposal.id)?.state == .commented)
        #expect(detail.proposal(proposal.id)?.note == "Só os de antes de novembro.")
        snapshot = try await Self.quiet(company)
        detail = try await Self.detail(company, id)
        #expect(Self.texts(detail, by: .user).last == "Só os de antes de novembro.")
        #expect(detail.messages.last?.text == "Entendido.")
        #expect(snapshot.proposals.isEmpty)
        #expect(provider.requests.count == 2)
        let answered = try #require(provider.requests.last)
        #expect(answered.user.contains("- O usuário respondeu a sua proposta “Decisão”: o usuário comentou em vez de aprovar: Só os de antes de novembro. (conversa c1)."))
        #expect(try await database.pendings.waiting().isEmpty)

        // Comentário vazio não fecha nada.
        guard case .failure = await company.handle(.answerProposal(UUID(), .comment(" "))) else {
            Issue.record("respondeu proposta que não existe")
            return
        }
    }

    @Test("Só quem tem Prompts lê as fichas dos colegas e propõe contexto novo; o Aprovar grava")
    func promptsSkill() async throws {
        let (company, provider, database) = try await Self.company(route: { request in
            guard request.user.contains("- Você foi chamado") else { return Self.output() }
            let ref = request.user.contains("ref=\"c2\"") ? "c2" : "c1"
            return Self.output(proposals: [Self.proposal("editContext", in: ref, agent: "Io", context: "Você é o Io. Contexto novo.")])
        })
        // O Io não tem Prompts: a proposta nasce como "não deu", e ele não recebe as fichas.
        var opened = try await Self.open(company, "Sem Prompts", "@Io, mude o seu contexto.")
        try await Self.quiet(company)
        var detail = try await Self.detail(company, opened.conversation.id)
        #expect(detail.proposals.first?.state == .failed)
        #expect(detail.proposals.first?.note == "Só quem tem a habilidade Prompts propõe mudar um contexto, trocar skills ou criar agente.")
        #expect(!provider.requests[0].user.contains("<fichas_da_equipe>"))
        #expect(!provider.requests[0].user.contains("Contexto de Ceres"))

        // A Titã tem: recebe o contexto e a memória dos colegas, e a proposta espera o usuário.
        opened = try await Self.open(company, "Com Prompts", "@Titã, melhore o contexto do Io.")
        var snapshot = try await Self.quiet(company)
        let request = try #require(provider.requests.last)
        #expect(request.user.contains("<fichas_da_equipe>\n<ficha agente=\"Ceres\">"))
        #expect(request.user.contains("Contexto:\nVocê é Io. Contexto de Io."))
        #expect(request.system.contains("ler o contexto e a memória dos colegas em <fichas_da_equipe>"))
        detail = try await Self.detail(company, opened.conversation.id)
        let proposal = try #require(detail.proposals.first)
        #expect(proposal.state == .pending)
        #expect(proposal.title == "Mudar o contexto de Io")
        #expect(proposal.kind == .editContext(Self.io, before: "Você é Io. Contexto de Io.", after: "Você é o Io. Contexto novo."))
        #expect(snapshot.agent(Self.io)?.context == "Você é Io. Contexto de Io.")

        detail = try Self.conversation(await company.handle(.answerProposal(proposal.id, .approve)))
        #expect(detail.proposal(proposal.id)?.state == .approved)
        snapshot = try await Self.quiet(company)
        #expect(snapshot.agent(Self.io)?.context == "Você é o Io. Contexto novo.")
        #expect(snapshot.agent(Self.io)?.version == 2)
        // A Titã ficou sabendo da resposta.
        #expect(provider.requests.last?.user.contains("- O usuário respondeu a sua proposta “Mudar o contexto de Io”: aprovada") == true)
        #expect(try await database.pendings.waiting().isEmpty)
    }

    // MARK: Lume

    @Test("O Lume põe a demanda no quadro na hora, lê uma demanda quando pede e muda quando o usuário manda")
    func lumeDemands() async throws {
        @Sendable func say(_ reply: String, read: String = "", actions: [String] = []) -> FixtureProvider.Reply {
            let kind = read.isEmpty ? "none" : "demand"
            return .json(#"{"reply":"\#(reply)","read":{"kind":"\#(kind)","agent":"","demand":"\#(read)"},"actions":[\#(actions.joined(separator: ","))]}"#)
        }
        @Sendable func action(_ kind: String, demand: String = "", title: String = "", agent: String = "", priority: String = "", state: String = "") -> String {
            #"{"kind":"\#(kind)","agent":"\#(agent)","planet":"","role":"","context":"","skills":[],"model":"","manual":"","demand":"\#(demand)","title":"\#(title)","details":"","priority":"\#(priority)","state":"\#(state)"}"#
        }
        let counter = Counter()
        let (company, provider, _) = try await Self.company(shift: false, route: { request in
            guard request.system.hasPrefix("Você é o Lume") else { return Self.output() }
            switch counter.next() {
            case 1: return say("Pus no quadro.", actions: [action("createDemand", title: "Trocar o ícone", agent: "Io", priority: "high")])
            case 2: return say("", read: "d1")
            case 3: return say("Está na fila, com o Io.")
            case 4: return say("Concluída.", actions: [action("updateDemand", demand: "d1", state: "done")])
            default: return say("Não achei.", actions: [action("updateDemand", demand: "d9", state: "done")])
            }
        })
        let lume = try Self.conversation(await company.handle(.lumeConversation)).conversation.id
        _ = await company.handle(.send(conversation: lume, text: "Peça ao Io para trocar o ícone, com prioridade alta."))
        var snapshot = try await Self.quiet(company)
        let demand = try #require(snapshot.demands.first)
        #expect(demand.title == "Trocar o ícone")
        #expect(demand.origin == .lume)
        #expect(demand.assignee == Self.io)
        #expect(demand.priority == .high)
        // Nenhum cartão: a demanda vale na hora, e o aviso leva a referência.
        var detail = try await Self.detail(company, lume)
        #expect(detail.proposals.isEmpty)
        #expect(detail.messages.map(\.text) == [
            "Peça ao Io para trocar o ícone, com prioridade alta.", "Pus no quadro.",
            "Demanda d1 criada: “Trocar o ícone” · prioridade alta · responsável Io.",
        ])
        // Com o expediente desligado, o Io só guarda.
        #expect(snapshot.activity[Self.io] == .holding(1))

        _ = await company.handle(.send(conversation: lume, text: "Como está a d1?"))
        try await Self.quiet(company)
        let second = try #require(provider.requests.last)
        #expect(second.user.contains("Demandas abertas (1), na ordem de prioridade:\n- d1 · Alta · Na fila · responsável Io · “Trocar o ícone”"))
        #expect(second.user.contains("<leituras>\n<demanda ref=\"d1\">"))
        #expect(second.user.contains("Órbita (aviso): Demanda d1 aberta pelo Lume · prioridade alta · responsável Io."))

        _ = await company.handle(.send(conversation: lume, text: "Pode concluir."))
        snapshot = try await Self.quiet(company)
        #expect(snapshot.demands.isEmpty)
        _ = await company.handle(.send(conversation: lume, text: "E a d9?"))
        try await Self.quiet(company)
        detail = try await Self.detail(company, lume)
        #expect(detail.messages.last?.text == "A demanda não foi gravada: não existe demanda “d9”.")
        #expect(detail.messages.last?.isError == true)
    }

    /// Uma resposta do Lume e um pedido dele a um agente, no formato plano da saída.
    private static func lume(_ reply: String, asking: [(agent: String, request: String)] = []) -> FixtureProvider.Reply {
        let actions = asking.map {
            #"{"kind":"askAgent","agent":"\#($0.agent)","planet":"","role":"","context":"","skills":[],"model":"","manual":"","routine":"","demand":"","title":"","details":"","priority":"","state":"","request":"\#($0.request)"}"#
        }
        return .json(#"{"reply":"\#(reply)","read":{"kind":"none","agent":"","demand":""},"actions":[\#(actions.joined(separator: ","))]}"#)
    }

    private static func isLume(_ request: CompletionRequest) -> Bool { request.system.hasPrefix("Você é o Lume") }

    @Test("O Lume pede a um agente com o expediente desligado: o turno é só do pedido, a resposta volta para a conversa com o Lume, e ele conclui")
    func lumeAsksAgent() async throws {
        let counter = Counter()
        let (company, provider, database) = try await Self.company(shift: false, route: { request in
            guard Self.isLume(request) else { return Self.output(messages: [Self.message("Achei três fontes.", in: "c3")]) }
            return counter.next() == 1
                ? Self.lume("Vou pedir ao Io.", asking: [("Io", "Pesquise o preço e responda em três linhas.")])
                : Self.lume("Fechado: são três fontes.")
        })
        // O Io já tinha uma menção guardada: ela continua guardada.
        _ = try await Self.open(company, "Depois", "@Io, para depois.")
        let lume = try Self.conversation(await company.handle(.lumeConversation)).conversation.id
        _ = await company.handle(.send(conversation: lume, text: "Quanto custa?"))
        let snapshot = try await Self.quiet(company)

        let detail = try await Self.detail(company, lume)
        #expect(detail.messages.map(\.text) == [
            "Quanto custa?", "Vou pedir ao Io.",
            "O Lume pediu a Io: “Pesquise o preço e responda em três linhas.” A resposta chega aqui.",
            "Achei três fontes.", "Fechado: são três fontes.",
        ])
        #expect(detail.messages.map(\.author) == [.user, .lume, .system, .agent(Self.io), .lume])
        #expect(!detail.isThinking && detail.working.isEmpty)
        // O pedido e a resposta ficam na conversa direta do Io.
        let direct = try Self.conversation(await company.handle(.directConversation(Self.io)))
        #expect(direct.messages.map(\.author) == [.lume, .agent(Self.io)])
        #expect(direct.messages.first?.text == "Pesquise o preço e responda em três linhas.")

        #expect(provider.requests.count == 3)
        let turn = try #require(provider.requests.first { Self.isTurn(of: "Io", $0) })
        #expect(turn.user.contains("Expediente: desligado."))
        #expect(turn.user.contains("- O Lume pediu algo a você, pelo usuário, na conversa direta c3"))
        #expect(turn.user.contains("Lume: Pesquise o preço e responda em três linhas."))
        #expect(!turn.user.contains("tema=\"Depois\""))
        let closing = try #require(provider.requests.last)
        #expect(Self.isLume(closing))
        #expect(closing.user.contains("Io: Achei três fontes."))
        #expect(closing.user.hasSuffix("Se ele escreveu depois da sua última fala, responda a isso também."))
        // A menção de antes não rodou.
        #expect(snapshot.activity[Self.io] == .holding(1))
        #expect(try await database.pendings.waiting().count == 1)
    }

    @Test("Com dois pedidos, o Lume só conclui depois dos dois; quem falha ou não existe vira aviso na conversa com ele")
    func lumeAsksTwo() async throws {
        let counter = Counter()
        let (company, provider, _) = try await Self.company(shift: false, route: { request in
            if Self.isLume(request) {
                return counter.next() == 1
                    ? Self.lume("Pedi aos dois.", asking: [("Io", "Pesquise."), ("Titã", "Revise."), ("Vênus", "Some.")])
                    : Self.lume("Só o Io respondeu.")
            }
            if Self.isTurn(of: "Titã", request) { return .failure(.network("caiu")) }
            return Self.output(messages: [Self.message("Pesquisei.", in: "c2")])
        })
        let lume = try Self.conversation(await company.handle(.lumeConversation)).conversation.id
        _ = await company.handle(.send(conversation: lume, text: "Preciso dos dois."))
        try await Self.quiet(company)

        // Uma conclusão só, com o que veio de cada um.
        #expect(counter.count == 2)
        let closing = try #require(provider.requests.last { Self.isLume($0) })
        #expect(closing.user.contains("Io: Pesquisei."))
        #expect(closing.user.contains("Órbita (aviso): Titã não atendeu o pedido do Lume:"))
        #expect(closing.user.contains("Órbita (aviso): O pedido à equipe não saiu: não existe agente chamado “Vênus”."))
        #expect(!closing.user.contains("ainda esperam resposta"))
        #expect(try await Self.detail(company, lume).messages.last?.text == "Só o Io respondeu.")
    }

    @Test("A trava do Lume: sem o usuário escrever, ele vai à equipe um número certo de vezes, e a fala do usuário recomeça a contagem")
    func lumeAskLimit() async throws {
        let lumeCalls = Counter(), ioTurns = Counter()
        let (company, _, _) = try await Self.company(shift: false, route: { request in
            if Self.isLume(request) {
                _ = lumeCalls.next()
                return Self.lume("De novo.", asking: [("Io", "Mais uma vez.")])
            }
            _ = ioTurns.next()
            return Self.output(messages: [Self.message("Feito.", in: "c2")])
        })
        let lume = try Self.conversation(await company.handle(.lumeConversation)).conversation.id
        _ = await company.handle(.send(conversation: lume, text: "Comece."))
        try await Self.quiet(company)
        #expect(ioTurns.count == Company.lumeAskRounds)
        #expect(lumeCalls.count == Company.lumeAskRounds + 1)
        let last = try #require(try await Self.detail(company, lume).messages.last)
        #expect(last.text == Company.lumeHeldBack && last.isError)

        _ = await company.handle(.send(conversation: lume, text: "Pode continuar."))
        try await Self.quiet(company)
        #expect(ioTurns.count == Company.lumeAskRounds * 2)
    }

    // MARK: Plano esgotado

    @Test("Com o plano esgotado, as pendências esperam a volta em vez de falhar, e a conversa direta avisa")
    func planReturns() async throws {
        let back = testDate.addingTimeInterval(3_600)
        let gate = Latch()
        let (company, provider, database) = try await Self.company([
            .exhausted(ProviderPause(error: .planExhausted(resetsAt: back), until: back)),
            Self.output(messages: [Self.message("Voltei.", in: "c1")]),
        ], sleep: { _ in await gate.wait() })
        let direct = try Self.conversation(await company.handle(.directConversation(Self.io)))
        _ = await company.handle(.send(conversation: direct.conversation.id, text: "Oi."))
        var snapshot = try await Self.quiet(company)
        // Nada foi consumido nem marcado como falha: o turno espera.
        #expect(snapshot.planPausedUntil == back)
        #expect(snapshot.activity[Self.io] == .idle)
        #expect(try await database.pendings.waiting().count == 1)
        var detail = try await Self.detail(company, direct.conversation.id)
        #expect(detail.messages.count == 2)
        #expect(detail.messages.last?.isError == true)
        #expect(detail.messages.last?.text.hasSuffix("Io responde quando o plano voltar.") == true)
        #expect(!detail.isThinking)

        // Outra mensagem na espera não repete o aviso nem chama o modelo.
        _ = await company.handle(.send(conversation: direct.conversation.id, text: "Ainda aí?"))
        try await Self.quiet(company)
        #expect(provider.requests.count == 1)
        #expect(try await Self.detail(company, direct.conversation.id).messages.count == 4)

        // O plano volta: um turno com as duas mensagens.
        provider.setPause(nil)
        await gate.open()
        for _ in 0..<1_000 where provider.requests.count < 2 { try await Task.sleep(for: .milliseconds(3)) }
        snapshot = try await Self.quiet(company)
        #expect(snapshot.planPausedUntil == nil)
        detail = try await Self.detail(company, direct.conversation.id)
        #expect(detail.messages.last?.text == "Voltei.")
        #expect(try await database.pendings.waiting().isEmpty)
        #expect(provider.requests.count == 2)
    }

    @Test("Ligar a reserva durante a espera do plano acorda a equipe, que segue pela reserva sem esperar a volta")
    func reserveEndsPlanWait() async throws {
        let back = testDate.addingTimeInterval(3_600)
        let access = FakeClaudeCodeAccess(.connectedMax)
        let (company, provider, database) = try await Self.company([
            .exhausted(ProviderPause(error: .planExhausted(resetsAt: back), until: back)),
            Self.output(messages: [Self.message("Voltei.", in: "c1")]),
        ], sleep: { _ in try await Task.sleep(for: .seconds(3_600)) }, claudeCode: access)
        try await eventually { access.reads == 1 }
        let direct = try Self.conversation(await company.handle(.directConversation(Self.io)))
        _ = await company.handle(.send(conversation: direct.conversation.id, text: "Oi."))
        var snapshot = try await Self.quiet(company)
        #expect(snapshot.planPausedUntil == back)
        #expect(try await database.pendings.waiting().count == 1)

        // Com a reserva, o provedor deixa de parar (o `ClaudeCodeProvider` sai pelo perfil do ant).
        provider.setPause(nil)
        _ = await company.handle(.setClaudeCodeReserve(profile: "default"))
        try await eventually { provider.requests.count == 2 }
        snapshot = try await Self.quiet(company)
        #expect(snapshot.planPausedUntil == nil)
        #expect(try await Self.detail(company, direct.conversation.id).messages.last?.text == "Voltei.")
        #expect(try await database.pendings.waiting().isEmpty)
        await company.stop()
    }

    @Test("Sem hora de volta, a espera é palpite: a leitura dos limites com um esgotado mantém a espera, e a seguinte, sem nenhum, acorda a equipe")
    func readingEndsGuessedPause() async throws {
        let clock = StepClock(testDate)
        let guess = testDate.addingTimeInterval(15 * 60)
        let source = FakePlanSource(clock: clock, script: [.success(FakePlanSource.reading(session: 100, at: testDate))])
        let (company, provider, database) = try await Self.company([
            .exhausted(ProviderPause(error: .planExhausted(resetsAt: nil), until: guess)),
            Self.output(messages: [Self.message("Voltei.", in: "c1")]),
        ], sleep: { try await clock.sleep($0) }, planUsage: source, now: { clock.now })
        let direct = try Self.conversation(await company.handle(.directConversation(Self.io)))
        _ = await company.handle(.send(conversation: direct.conversation.id, text: "Oi."))
        var snapshot = try await Self.quiet(company)
        #expect(snapshot.planPausedUntil == guess)
        #expect(try await database.pendings.waiting().count == 1)

        // A primeira leitura mostra a sessão esgotada: a espera continua.
        _ = await company.handle(.planUsageConnect)
        try await eventually { await source.count == 1 && clock.parkedDurations.contains(.seconds(120)) }
        snapshot = try await Self.quiet(company)
        #expect(snapshot.planPausedUntil == guess)
        #expect(provider.pause != nil)
        #expect(provider.requests.count == 1)

        // A seguinte, sem limite esgotado, acaba com o palpite: Io responde sem esperar os 15 minutos.
        clock.release(.seconds(120))
        try await eventually { provider.requests.count == 2 }
        snapshot = try await Self.quiet(company)
        #expect(snapshot.planPausedUntil == nil)
        #expect(try await Self.detail(company, direct.conversation.id).messages.last?.text == "Voltei.")
        #expect(try await database.pendings.waiting().isEmpty)
        #expect(clock.now < guess)
        await company.stop()
    }
}
