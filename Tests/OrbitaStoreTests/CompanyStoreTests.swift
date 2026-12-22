import Foundation
import Testing
import OrbitaCore
@testable import OrbitaStore

/// As tabelas da empresa: agentes, conversas e mensagens, propostas, pendências e turnos.
@Suite("Empresa: banco")
struct CompanyStoreTests {
    private static let date = Date(timeIntervalSince1970: 1_796_212_800)

    private static func agent(_ planet: String, at offset: TimeInterval = 0) -> Agent {
        Agent(id: AgentID(planet: planet), planet: planet, role: "Cargo", context: "Contexto.", createdAt: date.addingTimeInterval(offset))
    }

    @Test("Agentes voltam na ordem de criação, e gravar de novo troca a ficha")
    func agents() async throws {
        let database = try OrbitaDatabase.inMemory()
        try await database.agents.upsert(Self.agent("Titã", at: 10))
        try await database.agents.upsert(Self.agent("Ceres"))
        var tita = Self.agent("Titã", at: 10)
        tita.context = "Outro."
        tita.version = 2
        try await database.agents.upsert(tita)
        let all = try await database.agents.all()
        #expect(all.map(\.planet) == ["Ceres", "Titã"])
        #expect(all.last == tita)
    }

    @Test("A conversa do Lume é uma só, a direta é uma por agente, e os números seguem")
    func conversations() async throws {
        let database = try OrbitaDatabase.inMemory()
        let lume = try await database.conversations.open(.lume, now: Self.date)
        let again = try await database.conversations.open(.lume, now: Self.date.addingTimeInterval(60))
        #expect(again == lume)
        let tita = try await database.conversations.open(.direct(AgentID("tita")), now: Self.date)
        let io = try await database.conversations.open(.direct(AgentID("io")), now: Self.date)
        let numbers: [Int] = [lume.number, tita.number, io.number]
        #expect(numbers == [1, 2, 3])
        #expect(try await database.conversations.open(.direct(AgentID("tita")), now: Self.date) == tita)
        #expect(try await database.conversations.get(io.id) == io)
        #expect(try await database.conversations.get(UUID()) == nil)
    }

    @Test("A direta de antes vira a Geral; um agente tem uma Geral só e quantas conversas de assunto quiser")
    func directTopics() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("orbita-conversas-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = folder.appendingPathComponent("orbita.sqlite")
        let before: Conversation
        do {
            // Como estava antes das conversas de assunto: uma direta por agente.
            let old = try OrbitaDatabase(url: url, upTo: "empresa-6")
            let conversation = Conversation(number: 1, kind: .direct(AgentID("tita")), createdAt: Self.date)
            // O JSON de antes não tinha o título nem a marca de Geral.
            var fields = try #require(
                JSONSerialization.jsonObject(with: Data(OrbitaJSON.encodeString(conversation).utf8)) as? [String: Any]
            )
            fields["isGeneral"] = nil
            fields["title"] = nil
            let json = String(decoding: try JSONSerialization.data(withJSONObject: fields), as: UTF8.self)
            try await old.queue.write { db in
                try db.execute(
                    sql: "INSERT INTO conversations (id, number, kind, agent, state, updatedAt, json) VALUES (?, 1, 'direct', 'tita', 'open', ?, ?)",
                    arguments: [conversation.id.uuidString, Self.date.timeIntervalSince1970, json]
                )
            }
            before = conversation
        }
        let database = try OrbitaDatabase(url: url)
        let general = try await database.conversations.open(.direct(AgentID("tita")), now: Self.date)
        #expect(general.id == before.id)
        #expect(general.isGeneral)
        #expect(general.title == nil)

        // As de assunto não esbarram na Geral nem umas nas outras.
        let topic = try await database.conversations.create(Conversation(kind: .direct(AgentID("tita")), createdAt: Self.date, isGeneral: false))
        let other = try await database.conversations.create(Conversation(kind: .direct(AgentID("tita")), createdAt: Self.date, isGeneral: false))
        let numbers: [Int] = [topic.number, other.number]
        #expect(numbers == [2, 3])
        #expect(try await database.conversations.get(topic.id)?.isGeneral == false)
        #expect(try await database.conversations.open(.direct(AgentID("tita")), now: Self.date) == general)
        // Uma segunda Geral do mesmo agente o banco recusa.
        await #expect(throws: (any Error).self) {
            _ = try await database.conversations.create(Conversation(kind: .direct(AgentID("tita")), createdAt: Self.date))
        }

        // O título fica no JSON, e tirar volta a `nil`.
        let titled = try await database.conversations.setTitle("Férias de janeiro", of: topic.id)
        #expect(titled?.title == "Férias de janeiro")
        #expect(try await database.conversations.get(topic.id)?.title == "Férias de janeiro")
        #expect(try await database.conversations.all().first { $0.id == topic.id }?.title == "Férias de janeiro")
        try await database.conversations.setTitle(nil, of: topic.id)
        #expect(try await database.conversations.get(topic.id)?.title == nil)
        #expect(try await database.conversations.setTitle("Outro", of: UUID()) == nil)
    }

    @Test("Tirar uma conversa leva as mensagens, as propostas e o que esperava por ela; limpar deixa a conversa, o WhatsApp e a rotina")
    func removeConversation() async throws {
        let database = try OrbitaDatabase.inMemory()
        let tita = AgentID("tita")
        let general = try await database.conversations.open(.direct(tita), now: Self.date)
        let topic = try await database.conversations.create(Conversation(kind: .direct(tita), createdAt: Self.date, isGeneral: false))
        for conversation in [general, topic] {
            let message = ConversationMessage(conversationID: conversation.id, author: .user, text: "Oi.", createdAt: Self.date)
            try await database.conversations.append(message)
            try await database.proposals.insert(Proposal(
                conversationID: conversation.id, author: .agent(tita), kind: .decision("Sigo?"), title: "Sigo?", detail: "", createdAt: Self.date
            ))
            try await database.pendings.insert(Pending(
                agent: tita, reason: .directMessage(conversation: conversation.id, message: message.id), createdAt: Self.date
            ))
        }
        let routine = Pending(agent: tita, reason: .routine(conversation: general.id, at: Self.date), createdAt: Self.date)
        try await database.pendings.insert(routine)

        let removed = try await database.conversations.remove(topic.id, keeping: false)
        #expect(removed.count == 1)
        #expect(try await database.conversations.get(topic.id) == nil)
        #expect(try await database.conversations.messages(of: topic.id, limit: 10).isEmpty)
        #expect(try await database.proposals.all(of: topic.id).isEmpty)

        // A Geral fica, vazia; a rotina, que não cita nada dela, continua esperando.
        let cleared = try await database.conversations.remove(general.id, keeping: true)
        #expect(cleared.map(\.isLumeRequest) == [false])
        #expect(try await database.conversations.get(general.id) != nil)
        #expect(try await database.conversations.messages(of: general.id, limit: 10).isEmpty)
        #expect(try await database.proposals.all(of: general.id).isEmpty)
        #expect(try await database.pendings.waiting().map(\.id) == [routine.id])
    }

    @Test("Mensagens ficam na ordem em que entram, e a conversa sobe na lista")
    func messages() async throws {
        let database = try OrbitaDatabase.inMemory()
        let lume = try await database.conversations.open(.lume, now: Self.date)
        let tita = try await database.conversations.open(.direct(AgentID("tita")), now: Self.date)
        // As três com a mesma hora: a ordem é a de inserção.
        for text in ["um", "dois", "três"] {
            try await database.conversations.append(ConversationMessage(conversationID: tita.id, author: .user, text: text, createdAt: Self.date))
        }
        let later = Self.date.addingTimeInterval(30)
        try await database.conversations.append(
            ConversationMessage(conversationID: lume.id, author: .lume, text: "Oi.", mentions: [AgentID("tita")], createdAt: later)
        )
        #expect(try await database.conversations.messages(of: tita.id, limit: 10).map(\.text) == ["um", "dois", "três"])
        #expect(try await database.conversations.messages(of: tita.id, limit: 2).map(\.text) == ["dois", "três"])
        let all = try await database.conversations.all()
        #expect(all.map(\.id) == [lume.id, tita.id])
        #expect(all.first?.updatedAt == later)
        let last = try await database.conversations.lastMessages()
        #expect(last[tita.id]?.text == "três")
        #expect(last[lume.id]?.mentions == [AgentID("tita")])

        try await database.conversations.setState(.paused, of: tita.id)
        #expect(try await database.conversations.get(tita.id)?.state == .paused)

        try await database.conversations.clear(lume.id)
        #expect(try await database.conversations.messages(of: lume.id, limit: 10).isEmpty)
        #expect(try await database.conversations.get(lume.id) != nil)
    }

    @Test("O autor de cada mensagem sai pelo id dela; a que não existe fica de fora")
    func authors() async throws {
        let database = try OrbitaDatabase.inMemory()
        let talk = try await database.conversations.create(Conversation(kind: .team(topic: "Tema"), createdAt: Self.date))
        let fromUser = ConversationMessage(conversationID: talk.id, author: .user, text: "@Titã, olha isso.", createdAt: Self.date)
        let fromAgent = ConversationMessage(conversationID: talk.id, author: .agent(AgentID("tita")), text: "@Io, e você?", createdAt: Self.date)
        try await database.conversations.append(fromUser)
        try await database.conversations.append(fromAgent)
        let gone = UUID()
        #expect(try await database.conversations.authors(of: [fromAgent.id, gone, fromUser.id]) == [
            fromUser.id: .user, fromAgent.id: .agent(AgentID("tita")),
        ])
        #expect(try await database.conversations.authors(of: []).isEmpty)
    }

    @Test("Nada altera uma mensagem nem um turno gravados")
    func appendOnly() async throws {
        let database = try OrbitaDatabase.inMemory()
        let lume = try await database.conversations.open(.lume, now: Self.date)
        try await database.conversations.append(ConversationMessage(conversationID: lume.id, author: .user, text: "Oi.", createdAt: Self.date))
        try await database.turns.insert(AgentTurn(agent: AgentID("tita"), pendings: [], model: "m", startedAt: Self.date, endedAt: Self.date, outcome: .ok))
        await #expect(throws: (any Error).self) {
            try await database.queue.write { try $0.execute(sql: "UPDATE conversation_messages SET json = '{}'") }
        }
        await #expect(throws: (any Error).self) {
            try await database.queue.write { try $0.execute(sql: "UPDATE turns SET json = '{}'") }
        }
    }

    @Test("Uma proposta só é respondida uma vez")
    func proposals() async throws {
        let database = try OrbitaDatabase.inMemory()
        let lume = try await database.conversations.open(.lume, now: Self.date)
        let first = Proposal(
            conversationID: lume.id, author: .lume, kind: .editManual("Somos três."),
            title: "Editar o manual", detail: "Troca o texto.", createdAt: Self.date
        )
        let second = Proposal(
            conversationID: lume.id, author: .lume,
            kind: .createAgent(AgentDraft(planet: "Io", role: "Dev", context: "Desenvolve.")),
            title: "Criar Io", detail: "Dev.", createdAt: Self.date.addingTimeInterval(1)
        )
        try await database.proposals.insert(first)
        try await database.proposals.insert(second)
        #expect(try await database.proposals.pending().map(\.id) == [first.id, second.id])

        let answered = Self.date.addingTimeInterval(90)
        let closed = try await database.proposals.resolve(first.id, as: .failed, note: "Não deu.", at: answered)
        #expect(closed?.state == .failed)
        #expect(closed?.note == "Não deu.")
        #expect(closed?.resolvedAt == answered)
        #expect(try await database.proposals.resolve(first.id, as: .approved, at: answered) == nil)
        #expect(try await database.proposals.get(first.id)?.state == .failed)
        #expect(try await database.proposals.get(first.id)?.isAutomatic == false)
        #expect(try await database.proposals.pending().map(\.id) == [second.id])
        #expect(try await database.proposals.all(of: lume.id).map(\.state) == [.failed, .pending])
    }

    @Test("Pendências esperam até um turno consumi-las, e o turno fica registrado")
    func pendingsAndTurns() async throws {
        let database = try OrbitaDatabase.inMemory()
        let tita = AgentID("tita")
        let conversation = UUID()
        let first = Pending(agent: tita, reason: .directMessage(conversation: conversation, message: UUID()), createdAt: Self.date)
        let second = Pending(agent: tita, reason: .directMessage(conversation: conversation, message: UUID()), createdAt: Self.date.addingTimeInterval(5))
        let other = Pending(agent: AgentID("io"), reason: .directMessage(conversation: UUID(), message: UUID()), createdAt: Self.date)
        for pending in [second, first, other] { try await database.pendings.insert(pending) }
        #expect(try await database.pendings.waiting(for: tita).map(\.id) == [first.id, second.id])
        #expect(try await database.pendings.waiting().count == 3)

        let turn = AgentTurn(
            agent: tita, pendings: [first.id], model: "claude-sonnet-5-5", startedAt: Self.date, endedAt: Self.date.addingTimeInterval(8),
            outcome: .failed("Sem resposta."), rejections: ["c9 não existe"], usage: UsageTotals(calls: 1, inputTokens: 10, outputTokens: 2)
        )
        try await database.pendings.consume([first.id], by: turn.id)
        try await database.turns.insert(turn)
        #expect(try await database.pendings.waiting(for: tita).map(\.id) == [second.id])
        #expect(try await database.turns.recent(of: tita, limit: 5) == [turn])

        // A consumida sai na limpeza; a que espera fica, mesmo antiga.
        try await database.pendings.prune(before: Self.date.addingTimeInterval(3600))
        #expect(try await database.pendings.waiting().count == 2)
        try await database.turns.prune(before: Self.date.addingTimeInterval(3600))
        #expect(try await database.turns.recent(of: tita, limit: 5).isEmpty)
    }

    @Test("Apagar um agente leva a conversa direta, as propostas dela e as pendências")
    func deleteAgent() async throws {
        let database = try OrbitaDatabase.inMemory()
        let tita = Self.agent("Titã")
        try await database.agents.upsert(tita)
        try await database.agents.upsert(Self.agent("Io", at: 1))
        let direct = try await database.conversations.open(.direct(tita.id), now: Self.date)
        let kept = try await database.conversations.open(.direct(AgentID("io")), now: Self.date)
        try await database.conversations.append(ConversationMessage(conversationID: direct.id, author: .user, text: "Oi.", createdAt: Self.date))
        try await database.proposals.insert(Proposal(
            conversationID: direct.id, author: .agent(tita.id), kind: .editManual("x"), title: "t", detail: "d", createdAt: Self.date
        ))
        try await database.pendings.insert(Pending(agent: tita.id, reason: .directMessage(conversation: direct.id, message: UUID()), createdAt: Self.date))

        #expect(try await database.agents.delete(tita.id))
        #expect(try await database.agents.all().map(\.planet) == ["Io"])
        #expect(try await database.conversations.get(direct.id) == nil)
        #expect(try await database.conversations.messages(of: direct.id, limit: 10).isEmpty)
        #expect(try await database.proposals.pending().isEmpty)
        #expect(try await database.pendings.waiting().isEmpty)
        #expect(try await database.conversations.get(kept.id) != nil)
        #expect(try await database.agents.delete(tita.id) == false)
    }

    @Test("A demanda nasce com a conversa dela e o número seguinte; o quadro traz só as abertas, por prioridade")
    func demands() async throws {
        let database = try OrbitaDatabase.inMemory()
        _ = try await database.conversations.open(.lume, now: Self.date)
        func create(_ title: String, _ priority: Demand.Priority, at offset: TimeInterval) async throws -> (Demand, Conversation) {
            let id = UUID()
            let conversation = Conversation(kind: .team(topic: title), demandID: id, createdAt: Self.date.addingTimeInterval(offset))
            return try await database.demands.create(
                Demand(id: id, title: title, origin: .user, priority: priority, conversationID: conversation.id, createdAt: conversation.createdAt),
                conversation: conversation
            )
        }
        let (low, lowTalk) = try await create("Baixa", .low, at: 0)
        let (urgent, _) = try await create("Urgente", .urgent, at: 10)
        var (done, _) = try await create("Feita", .high, at: 20)
        let numbers: [Int] = [low.number, urgent.number, done.number]
        #expect(numbers == [1, 2, 3])
        // A conversa segue a numeração das conversas, não a das demandas.
        #expect(lowTalk.number == 2)
        #expect(try await database.conversations.get(lowTalk.id)?.demandID == low.id)
        #expect(try await database.demands.get(number: 2) == urgent)

        #expect(done.apply(DemandChange(assignee: .agent(AgentID("io")), state: .done), at: Self.date.addingTimeInterval(30)) == nil)
        try await database.demands.update(done)
        #expect(try await database.demands.get(done.id) == done)
        #expect(try await database.demands.open().map(\.title) == ["Urgente", "Baixa"])
        #expect(try await database.demands.recent(limit: 10).map(\.number) == [3, 2, 1])
        #expect(try await database.demands.recent(limit: 1).map(\.number) == [3])
        // A barra lateral numera as conversas também das concluídas.
        #expect(try await database.demands.numbers() == [low.id: 1, urgent.id: 2, done.id: 3])
    }

    @Test("As demandas que nasceram de uma conversa do WhatsApp: as abertas e as concluídas, da mais nova para a mais antiga, sem as descartadas; a citação antiga lê como de outra pessoa")
    func demandsQuotingChats() async throws {
        let database = try OrbitaDatabase.inMemory()
        func quote(_ chat: ContactID, fromUser: Bool = false) -> DemandQuote {
            DemandQuote(
                messageID: UUID().uuidString, chat: chat, chatName: "Grupo", isGroup: true, senderName: fromUser ? "Você" : "João",
                text: "Pedido", sentAt: Self.date, fromUser: fromUser
            )
        }
        func create(_ title: String, quote: DemandQuote?, state: Demand.State? = nil) async throws -> Demand {
            let id = UUID()
            let conversation = Conversation(kind: .team(topic: title), demandID: id, createdAt: Self.date)
            return try await database.demands.create(
                Demand(
                    id: id, title: title, origin: .user, assignee: state == nil ? nil : AgentID("io"), state: state,
                    conversationID: conversation.id, quote: quote, createdAt: Self.date
                ),
                conversation: conversation
            ).0
        }
        _ = try await create("Aberta", quote: quote("grupo@g.us", fromUser: true))
        _ = try await create("Sem citação", quote: nil)
        _ = try await create("Feita", quote: quote("grupo@g.us"), state: .done)
        _ = try await create("Descartada", quote: quote("grupo@g.us"), state: .discarded)
        _ = try await create("De outra conversa", quote: quote("outro@g.us"))
        #expect(try await database.demands.quoting(chats: ["grupo@g.us"]).map(\.title) == ["Feita", "Aberta"])
        #expect(try await database.demands.quoting(chats: ["grupo@g.us", "outro@g.us"]).map(\.title) == ["De outra conversa", "Feita", "Aberta"])
        #expect(try await database.demands.quoting(chats: []).isEmpty)
        #expect(try await database.demands.quoting(chats: ["grupo@g.us"]).last?.quote?.fromUser == true)

        // A citação gravada antes de `fromUser` existir continua lendo, como de outra pessoa.
        let old = #"{"messageID":"A1","chat":"grupo@g.us","chatName":"Grupo","isGroup":true,"senderName":"João","text":"Oi","sentAt":"2026-12-02T12:00:00Z"}"#
        let decoded = try OrbitaJSON.decode(DemandQuote.self, from: old)
        #expect(!decoded.fromUser && decoded.senderName == "João")
    }

    @Test("A conversa de equipe guarda os participantes, a contagem da trava e a pausa")
    func teamConversations() async throws {
        let database = try OrbitaDatabase.inMemory()
        let first = try await database.conversations.create(Conversation(kind: .team(topic: "Uma"), createdAt: Self.date))
        let second = try await database.conversations.create(Conversation(kind: .team(topic: "Outra"), createdAt: Self.date))
        // De equipe há muitas: o índice de "uma só" é do Lume e das diretas.
        let numbers: [Int] = [first.number, second.number]
        #expect(numbers == [1, 2])
        try await database.conversations.append(ConversationMessage(
            conversationID: first.id, author: .user, text: "Oi.", createdAt: Self.date.addingTimeInterval(90)
        ))
        var edited = first
        edited.participants = [AgentID("tita")]
        edited.agentStreak = 20
        edited.state = .paused
        try await database.conversations.update(edited)
        let back = try #require(try await database.conversations.get(first.id))
        #expect(back.participants == [AgentID("tita")])
        #expect(back.agentStreak == 20)
        #expect(back.state == .paused)
        // A hora da última mensagem continua valendo pela coluna.
        #expect(back.updatedAt == Self.date.addingTimeInterval(90))
        #expect(try await database.conversations.paused() == [first.id])

        let pending = Proposal(conversationID: first.id, author: .agent(AgentID("tita")), kind: .decision("Posso?"), title: "Decisão", detail: "Posso?", createdAt: Self.date)
        let old = Proposal(conversationID: second.id, author: .lume, kind: .editManual("Texto."), title: "Mudar o manual", detail: "", createdAt: Self.date.addingTimeInterval(-60))
        try await database.proposals.insert(old)
        try await database.proposals.insert(pending)
        try await database.proposals.resolve(pending.id, as: .commented, note: "Só os antigos.", at: Self.date.addingTimeInterval(5))
        let recent = try await database.proposals.recent(limit: 5)
        #expect(recent.map(\.title) == ["Decisão", "Mudar o manual"])
        #expect(recent.first?.state == .commented)
        #expect(recent.first?.note == "Só os antigos.")
    }

    @Test("A liberação de código fica ativa até terminar, uma por repositório da demanda, e a que terminou continua no registro")
    func codeGrants() async throws {
        let database = try OrbitaDatabase.inMemory()
        let demand = UUID()
        let grant = CodeGrant(
            demandID: demand, agentID: AgentID("io"), repository: "orbita", repositoryPath: "/Users/x/orbita",
            folder: "/Users/x/orbita-io-d1", branch: "orbita/io/d1", baseBranch: "main", sites: ["registry.npmjs.org"],
            createdAt: Self.date
        )
        let site = CodeGrant(
            demandID: demand, agentID: AgentID("tita"), repository: "site", repositoryPath: "/Users/x/site",
            folder: "/Users/x/site-tita-d1", branch: "orbita/tita/d1", baseBranch: "main", createdAt: Self.date.addingTimeInterval(1)
        )
        try await database.grants.insert(grant)
        try await database.grants.insert(site)
        #expect(try await database.grants.active() == [grant, site])
        #expect(try await database.grants.active(of: demand) == [grant, site])
        #expect(try await database.grants.active(of: UUID()).isEmpty)

        let end = Self.date.addingTimeInterval(60)
        try await database.grants.end(grant.id, at: end)
        // Encerrar de novo não troca a hora.
        try await database.grants.end(grant.id, at: end.addingTimeInterval(60))
        #expect(try await database.grants.active() == [site])
        #expect(try await database.grants.active(of: demand) == [site])
        let all = try await database.grants.all(of: demand)
        #expect(all.map(\.endedAt) == [end, nil])
        #expect(all.first?.isActive == false)
    }

    @Test("A demanda nova adota uma conversa de equipe sem demanda, na mesma transação, e recusa a que já tem demanda")
    func demandAdoptsConversation() async throws {
        let database = try OrbitaDatabase.inMemory()
        let talk = try await database.conversations.create(Conversation(
            kind: .team(topic: "Bug da via de vidro"), participants: [AgentID("saturno"), AgentID("marte")],
            openedBy: .agent(AgentID("saturno")), createdAt: Self.date
        ))
        var adopted = talk
        adopted.participants = [AgentID("saturno"), AgentID("marte"), AgentID("netuno")]
        let demandID = UUID()
        let (demand, conversation) = try await database.demands.create(
            Demand(id: demandID, title: "Via de vidro na OP", origin: .agent(AgentID("saturno")), conversationID: talk.id, createdAt: Self.date),
            adopting: adopted
        )
        #expect(demand.number == 1)
        #expect(conversation.id == talk.id)
        #expect(conversation.number == talk.number)
        let stored = try await database.conversations.get(talk.id)
        #expect(stored?.demandID == demandID)
        #expect(stored?.participants.map(\.rawValue) == ["saturno", "marte", "netuno"])
        #expect(try await database.demands.get(demandID)?.conversationID == talk.id)

        await #expect(throws: DemandStoreError.conversationTaken) {
            _ = try await database.demands.create(
                Demand(title: "Outra", origin: .user, conversationID: talk.id, createdAt: Self.date), adopting: adopted
            )
        }
        #expect(try await database.demands.open().count == 1)
    }

    @Test("As mensagens do WhatsApp: a repetida não entra, as novas (a minha também) esperam até assentar, e a retenção, o teto e “Nunca ler” apagam")
    func chatMessages() async throws {
        let database = try OrbitaDatabase.inMemory()
        func message(_ id: String, _ text: String, chat: ContactID = "grupo@g.us", at offset: TimeInterval) -> IncomingMessage {
            IncomingMessage(
                id: id, chat: chat, chatName: "Grupo", isGroup: true, sender: "joao@s.whatsapp.net", senderName: "João", text: text,
                sentAt: Self.date.addingTimeInterval(offset)
            )
        }
        #expect(try await database.chatMessages.insert(message("m1", "Um", at: 0), isMine: false, arrivedAt: Self.date))
        #expect(try await database.chatMessages.insert(message("m1", "Um de novo", at: 0), isMine: false, arrivedAt: Self.date) == false)
        try await database.chatMessages.insert(message("m2", "Minha", at: 10), isMine: true, arrivedAt: Self.date.addingTimeInterval(10))
        try await database.chatMessages.insert(message("m3", String(repeating: "x", count: 9_000), at: 20), isMine: false, arrivedAt: Self.date.addingTimeInterval(20))
        try await database.chatMessages.insert(message("o1", "Outra conversa", chat: "outro@g.us", at: 5), isMine: false, arrivedAt: Self.date.addingTimeInterval(30))

        #expect(try await database.chatMessages.unsettled().map(\.message.id) == ["m1", "m2", "m3", "o1"])
        #expect(try await database.chatMessages.unsettled(in: "grupo@g.us").map(\.message.id) == ["m1", "m2", "m3"])
        #expect(try await database.chatMessages.unsettled(in: "grupo@g.us").map(\.isMine) == [false, true, false])
        // O texto longo é cortado ao guardar.
        let long = try #require(try await database.chatMessages.messages(["m3"]).first)
        #expect(long.message.text.count == ChatMessageStore.maxText + 1 && long.message.text.hasSuffix("…"))
        #expect(long.arrivedAt == Self.date.addingTimeInterval(20) && !long.isMine)

        // As anteriores a uma mensagem, sem as que o turno já leva.
        let earlier = try await database.chatMessages.earlier(in: "grupo@g.us", before: Self.date.addingTimeInterval(20), excluding: ["m3"], limit: 5)
        #expect(earlier.map(\.message.id) == ["m1", "m2"])
        #expect(earlier.map(\.isMine) == [false, true])
        #expect(try await database.chatMessages.earlier(in: "grupo@g.us", before: Self.date.addingTimeInterval(20), excluding: ["m3"], limit: 1).map(\.message.id) == ["m2"])

        try await database.chatMessages.settle(["m1", "m2", "m3"], at: Self.date.addingTimeInterval(200))
        #expect(try await database.chatMessages.unsettled().map(\.message.id) == ["o1"])
        #expect(try await database.chatMessages.messages(["m3", "m1", "nada"]).map(\.message.id) == ["m1", "m3"])

        #expect(try await database.chatMessages.purge(chats: ["outro@g.us"]) == 1)
        #expect(try await database.chatMessages.purge(olderThan: Self.date.addingTimeInterval(5)) == 1)
        #expect(try await database.chatMessages.enforceCap(1) == 1)
        #expect(try await database.chatMessages.messages(["m1", "m2", "m3"]).map(\.message.id) == ["m3"])
        #expect(try await database.chatMessages.purgeAll() == 1)
        #expect(try await database.chatMessages.count() == 0)
    }
}
