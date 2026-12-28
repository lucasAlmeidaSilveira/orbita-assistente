import Foundation
import Testing
import OrbitaConnectors
import OrbitaCore
import OrbitaProviders
import OrbitaStore
@testable import OrbitaRuntime

/// O bot de mentira: guarda o que o Órbita mandou e entrega o que o teste diz que o celular fez.
final class FakeTelegram: TelegramCalling, @unchecked Sendable {
    struct Sent: Equatable {
        let id: Int
        let chat: Int64
        let text: String
        let buttons: [[TelegramButton]]
        let replyTo: Int?
    }

    struct Edit: Equatable {
        let message: Int
        let text: String?
        let buttons: [[TelegramButton]]
    }

    struct Answer: Equatable {
        let callback: String
        let text: String?
    }

    private let lock = NSLock()
    private var queue: [TelegramUpdate] = []
    private var nextUpdate = 1
    private var nextMessage = 100
    private var sentMessages: [Sent] = []
    private var editedMessages: [Edit] = []
    private var answeredTaps: [Answer] = []
    private var seenTokens: [String] = []
    private var pollFailure: TelegramProblem?
    private var nameFailure: TelegramProblem?

    var sent: [Sent] { lock.withLock { sentMessages } }
    /// O que o celular mandou e o Órbita ainda não buscou.
    var waiting: Int { lock.withLock { queue.count } }
    var edits: [Edit] { lock.withLock { editedMessages } }
    var answers: [Answer] { lock.withLock { answeredTaps } }
    /// Os tokens com que o Órbita chamou, na ordem.
    var tokens: [String] { lock.withLock { seenTokens } }

    /// O que `getUpdates` passa a dar; `nil` volta a entregar.
    func failPolling(_ problem: TelegramProblem?) { lock.withLock { pollFailure = problem } }
    /// O que `getMe` passa a dar.
    func failName(_ problem: TelegramProblem?) { lock.withLock { nameFailure = problem } }

    /// O celular escreve. Devolve o número da mensagem.
    @discardableResult
    func say(_ text: String?, from chat: Int64 = 42, replyTo: Int? = nil, isPrivate: Bool = true, sender: Int64? = nil) -> Int {
        lock.withLock {
            nextMessage += 1
            queue.append(TelegramUpdate(
                id: nextUpdate, chat: chat, sender: sender ?? chat, isPrivate: isPrivate,
                kind: .message(id: nextMessage, text: text, replyTo: replyTo)
            ))
            nextUpdate += 1
            return nextMessage
        }
    }

    /// O celular toca num botão. Devolve o número do toque.
    @discardableResult
    func tap(_ data: String, on message: Int, from chat: Int64 = 42) -> String {
        lock.withLock {
            let callback = "toque-\(nextUpdate)"
            queue.append(TelegramUpdate(id: nextUpdate, chat: chat, sender: chat, kind: .tap(callback: callback, message: message, data: data)))
            nextUpdate += 1
            return callback
        }
    }

    func botName(_ token: TelegramToken) async throws -> String {
        try lock.withLock {
            seenTokens.append(token.keychainValue)
            if let nameFailure { throw nameFailure }
            return "orbita_bot"
        }
    }

    func updates(_ token: TelegramToken, from offset: Int, waiting seconds: Int) async throws -> [TelegramUpdate] {
        while true {
            let batch: [TelegramUpdate] = try lock.withLock {
                if let pollFailure { throw pollFailure }
                let batch = queue.filter { $0.id >= offset }
                queue.removeAll()
                return batch
            }
            // Sem espera, como o Telegram: volta na hora, com o que houver.
            if !batch.isEmpty || seconds == 0 { return batch }
            try await Task.sleep(for: .milliseconds(2))
        }
    }

    func send(_ token: TelegramToken, to chat: Int64, text: String, buttons: [[TelegramButton]], replyTo: Int?) async throws -> Int {
        lock.withLock {
            nextMessage += 1
            sentMessages.append(Sent(id: nextMessage, chat: chat, text: text, buttons: buttons, replyTo: replyTo))
            return nextMessage
        }
    }

    func edit(_ token: TelegramToken, chat: Int64, message: Int, text: String?, buttons: [[TelegramButton]]) async throws {
        lock.withLock { editedMessages.append(Edit(message: message, text: text, buttons: buttons)) }
    }

    func answer(_ token: TelegramToken, callback: String, text: String?) async throws {
        lock.withLock { answeredTaps.append(Answer(callback: callback, text: text)) }
    }
}

/// O celular pelo Telegram, de ponta a ponta no Helper: o `OrbitHub` com a empresa de verdade, o
/// provedor de mentira e o bot de mentira. Nada aqui chama a rede.
@Suite("Celular: aprovar e responder pelo Telegram")
struct PhoneDeskTests {
    private struct Timeout: Error {}

    static let token = "123456789:" + String(repeating: "Ab3_", count: 9)
    private static let io = AgentID(planet: "Io")
    private static let code = "418207"

    /// As respostas do modelo, na ordem; acabando, "Certo.".
    private final class Script: @unchecked Sendable {
        private let lock = NSLock()
        private var replies: [FixtureProvider.Reply]
        init(_ replies: [FixtureProvider.Reply]) { self.replies = replies }
        func next() -> FixtureProvider.Reply {
            lock.withLock { replies.isEmpty ? PhoneDeskTests.output("Certo.") : replies.removeFirst() }
        }
    }

    private final class Box<Value: Sendable>: @unchecked Sendable {
        private let lock = NSLock()
        private var stored: [Value] = []
        func add(_ value: Value) { lock.withLock { stored.append(value) } }
        var first: Value? { lock.withLock { stored.first } }
        var last: Value? { lock.withLock { stored.last } }
    }

    private final class Clock: @unchecked Sendable {
        private let lock = NSLock()
        private var offset: TimeInterval = 0
        var now: Date { lock.withLock { testDate.addingTimeInterval(offset) } }
        func advance(_ seconds: TimeInterval) { lock.withLock { offset += seconds } }
    }

    private struct Setup {
        let hub: OrbitHub
        let origin: OrbitaDatabase
        let secrets: InMemorySecretStore
        let telegram: FakeTelegram
        let provider: FixtureProvider
        let clock = Clock()
        let root: URL
        private let companies = Box<Company>()
        private let desks = Box<PhoneDesk>()

        var company: Company { companies.first! }
        var desk: PhoneDesk { desks.last! }

        init(
            replies: [FixtureProvider.Reply] = [], origin: OrbitaDatabase? = nil, secrets: InMemorySecretStore = InMemorySecretStore(),
            telegram: FakeTelegram = FakeTelegram()
        ) async throws {
            let root = FileManager.default.temporaryDirectory.appendingPathComponent("orbita-celular-\(UUID().uuidString)")
            let trash = root.appendingPathComponent("lixo")
            try FileManager.default.createDirectory(at: trash, withIntermediateDirectories: true)
            self.root = root
            self.secrets = secrets
            self.telegram = telegram
            if let origin {
                self.origin = origin
            } else {
                self.origin = try OrbitaDatabase.inMemory()
                try await self.origin.agents.upsert(Agent(
                    id: PhoneDeskTests.io, planet: "Io", role: "Desenvolvimento", context: "Você é a Io.", createdAt: testDate
                ))
            }
            let script = Script(replies)
            let provider = FixtureProvider([], route: { _ in script.next() })
            self.provider = provider
            let companies = companies, desks = desks, clock = clock
            hub = OrbitHub(
                origin: self.origin, folder: root.appendingPathComponent("orbitas"), secrets: secrets, telegram: telegram,
                phoneDesk: { telegram, settings, secrets, wiring in
                    let desk = PhoneDesk(
                        telegram: telegram, settings: settings, secrets: secrets, wiring: wiring, now: { clock.now },
                        sleep: { _ in try await Task.sleep(for: .milliseconds(2)) }, makeCode: { PhoneDeskTests.code }, pollSeconds: 1
                    )
                    desks.add(desk)
                    return desk
                },
                trash: { try FileManager.default.moveItem(at: $0, to: trash.appendingPathComponent($0.lastPathComponent)) },
                now: { testDate }
            ) { seat in
                let company = Company(
                    database: seat.database, provider: provider, codeTools: .accepting, secrets: seat.secrets, share: seat.share, now: { testDate }
                )
                companies.add(company)
                return company
            }
            try await hub.start()
        }

        func finish() async {
            await hub.stop()
            try? FileManager.default.removeItem(at: root)
        }

        func phone(_ request: PhoneRequest) async -> HelperResponse { await hub.handle(.phone(request)) }

        func state() async -> PhoneState {
            guard case .phone(let state) = await phone(.status) else { return PhoneState(problem: "sem estado") }
            return state
        }

        func send(_ request: CompanyRequest, to orbit: OrbitID = .origin) async -> CompanyResponse {
            guard case .company(let response) = await hub.handle(.company(orbit, request)) else { return .failure(message: "outra resposta") }
            return response
        }

        func conversation(_ request: CompanyRequest, in orbit: OrbitID = .origin) async throws -> ConversationDetail {
            guard case .conversation(let detail) = await send(request, to: orbit) else { throw Timeout() }
            return detail
        }

        @discardableResult
        func quiet(_ orbit: OrbitID = .origin) async throws -> CompanySnapshot {
            for _ in 0..<2_000 {
                guard case .snapshot(let snapshot) = await send(.snapshot, to: orbit) else { throw Timeout() }
                if !snapshot.lumeIsThinking, !snapshot.activity.values.contains(where: \.isBusy) { return snapshot }
                try await Task.sleep(for: .milliseconds(3))
            }
            throw Timeout()
        }

        /// Cola o token, gera o código e o manda do celular. Volta com o canal ouvindo as órbitas.
        func pair(chat: Int64 = 42) async throws {
            guard case .phone = await phone(.connect(token: PhoneDeskTests.token)), case .phone = await phone(.pair) else { throw Timeout() }
            telegram.say("418 207", from: chat)
            try await eventually { await state().stage == .on }
            try await eventually { telegram.sent.contains { $0.text == PhoneCards.paired } }
            try await listening()
        }

        /// O canal assina os avisos numa tarefa: o teste espera ela estar ouvindo antes de mexer na empresa.
        func listening() async throws {
            let desk = desk
            try await eventually { await desk.boards[.origin] != nil }
        }

        /// O agente escreve na conversa direta dele, e a resposta é a próxima do roteiro.
        func ask(_ text: String = "Siga.") async throws -> ConversationDetail {
            let direct = try await conversation(.directConversation(PhoneDeskTests.io)).conversation
            _ = await send(.send(conversation: direct.id, text: text))
            try await quiet()
            return try await conversation(.conversation(direct.id))
        }

        /// A mensagem do Órbita cujo texto começa assim.
        func card(_ prefix: String) async throws -> FakeTelegram.Sent {
            try await eventually { telegram.sent.contains { $0.text.hasPrefix(prefix) } }
            return try #require(telegram.sent.last { $0.text.hasPrefix(prefix) })
        }

        /// Espera o canal tratar tudo o que o celular mandou até aqui: a ajuda é a última a sair.
        func drained() async throws {
            let before = telegram.sent.filter { $0.text == PhoneCards.help }.count
            telegram.say("/ajuda")
            try await eventually { telegram.sent.filter { $0.text == PhoneCards.help }.count == before + 1 }
        }

        func proposal(_ id: UUID) async throws -> Proposal {
            try #require(try await origin.proposals.get(id))
        }
    }

    static func output(_ text: String, _ proposals: String...) -> FixtureProvider.Reply {
        .json(#"""
            {"messages":[{"conversation":"c1","text":"\#(text)","mentions":[]}],"newConversations":[],"demandUpdates":[],
             "newDemands":[],"proposals":[\#(proposals.joined(separator: ","))],"memory":{"update":false,"text":""}}
            """#)
    }

    private static func decision(_ question: String, recommendation: String = "") -> String {
        #"""
        {"kind":"decision","conversation":"c1","agent":"","planet":"","role":"","context":"","skills":[],
         "model":"","text":"\#(question)","recommendation":"\#(recommendation)"}
        """#
    }

    /// A resposta do Lume, sem ir à equipe.
    private static func lume(_ reply: String) -> FixtureProvider.Reply {
        .json(#"{"reply":"\#(reply)","read":{"kind":"none","agent":"","demand":""},"actions":[]}"#)
    }

    private static func state(_ response: HelperResponse) -> PhoneState? {
        if case .phone(let state) = response { state } else { nil }
    }

    // MARK: Ajustes

    @Test("Conectar confere o token com o Telegram e o guarda só no Keychain; desconectar apaga tudo")
    func connect() async throws {
        let setup = try await Setup()
        #expect(await setup.state() == PhoneState())

        guard case .failure(let shape) = await setup.phone(.connect(token: "não é token")) else { Issue.record("aceitou"); return }
        #expect(shape.contains("@BotFather"))
        #expect(setup.telegram.tokens.isEmpty)

        setup.telegram.failName(.unauthorized)
        guard case .failure(let refused) = await setup.phone(.connect(token: Self.token)) else { Issue.record("aceitou"); return }
        #expect(refused == TelegramProblem.unauthorized.errorDescription)
        #expect(!setup.secrets.hasSecret(for: PhoneDesk.keychainAccount))
        #expect(await setup.state().stage == .off)
        guard case .failure(let early) = await setup.phone(.pair) else { Issue.record("pareou sem bot"); return }
        #expect(early == PhoneDesk.noToken)

        setup.telegram.failName(nil)
        #expect(Self.state(await setup.phone(.connect(token: "  \(Self.token)\n"))) == PhoneState(stage: .unpaired, bot: "@orbita_bot"))
        #expect(try setup.secrets.secret(for: PhoneDesk.keychainAccount) == Self.token)
        // No banco fica o nome do bot, e nunca o token.
        let saved = try #require(try await setup.origin.settings.value(for: PhoneDesk.settingsKey))
        #expect(saved.contains("@orbita_bot"))
        #expect(!saved.contains(Self.token) && !saved.contains("Ab3_"))

        #expect(Self.state(await setup.phone(.disconnect)) == PhoneState())
        #expect(!setup.secrets.hasSecret(for: PhoneDesk.keychainAccount))
        await setup.finish()
    }

    @Test("Parear: só o código certo, numa conversa particular, dentro do prazo; cinco errados encerram, e ninguém de fora recebe resposta")
    func pairing() async throws {
        let setup = try await Setup()
        let updates = await setup.hub.updates()
        _ = await setup.phone(.connect(token: Self.token))
        guard case .phone(let waiting) = await setup.phone(.pair) else { Issue.record("sem código"); return }
        #expect(waiting.stage == .pairing(code: Self.code, until: testDate.addingTimeInterval(PhoneLimits.pairingWindow)))

        // O código certo num grupo, ou vindo de outra pessoa dentro de uma conversa, não pareia.
        setup.telegram.say(Self.code, from: -7, isPrivate: false)
        setup.telegram.say(Self.code, from: 42, sender: 43)
        for wrong in ["000000", "418 2070", "oi", "41820", "111111"] { setup.telegram.say(wrong, from: 99) }
        try await eventually { await setup.state().problem != nil }
        let ended = await setup.state()
        #expect(ended.stage == .unpaired)
        #expect(ended.problem?.contains("5 códigos errados") == true)
        // Depois de encerrado, nem o código certo vale.
        setup.telegram.say(Self.code, from: 99)
        #expect(setup.telegram.sent.isEmpty)

        // Código vencido: o estado já não o mostra, e ele não pareia.
        _ = await setup.phone(.pair)
        #expect(await setup.state().problem == nil)
        setup.clock.advance(PhoneLimits.pairingWindow + 1)
        #expect(await setup.state().stage == .unpaired)
        setup.telegram.say(Self.code, from: 99)
        try await eventually { setup.telegram.waiting == 0 }

        _ = await setup.phone(.pair)
        setup.telegram.say(" 418 207 ")
        try await eventually { await setup.state().stage == .on }
        try await eventually { !setup.telegram.sent.isEmpty }
        #expect(setup.telegram.sent.map(\.chat) == [42])
        #expect(setup.telegram.sent.first?.text == PhoneCards.paired)

        // Os Ajustes ficam sabendo de cada mudança.
        var stages: [PhoneState.Stage] = []
        for await update in updates {
            guard case .phone(let state) = update else { continue }
            stages.append(state.stage)
            if state.stage == .on { break }
        }
        #expect(stages.contains(.unpaired) && stages.last == .on)
        await setup.finish()
    }

    // MARK: Propostas

    @Test("A proposta chega com Aprovar e Recusar; o toque do celular pareado aprova pelo mesmo pedido da tela, e o de outro chat não vale")
    func approve() async throws {
        let setup = try await Setup(replies: [Self.output("Uma dúvida.", Self.decision("Sigo com o plano?")), Self.output("Segui com o plano.")])
        try await setup.pair()
        let detail = try await setup.ask()
        let proposal = try #require(detail.proposals.first)
        #expect(!proposal.fromOutside)

        let card = try await setup.card("◐ PROPOSTA")
        #expect(card.text == "◐ PROPOSTA · Decisão\nDe Io\n\nSigo com o plano?")
        #expect(card.buttons == PhoneCards.proposalButtons)
        #expect(card.chat == 42)

        // Quem achou o bot toca e escreve: nada acontece, e ele não recebe resposta.
        let stray = setup.telegram.tap(PhoneCards.approve, on: card.id, from: 99)
        setup.telegram.say("Aprovado!", from: 99, replyTo: card.id)
        try await setup.drained()
        #expect(try await setup.proposal(proposal.id).state == .pending)
        #expect(!setup.telegram.answers.contains { $0.callback == stray })
        #expect(setup.telegram.sent.allSatisfy { $0.chat == 42 })

        let tap = setup.telegram.tap(PhoneCards.approve, on: card.id)
        try await eventually { try await setup.proposal(proposal.id).state == .approved }
        try await eventually { setup.telegram.answers.contains { $0.callback == tap } }
        #expect(setup.telegram.answers.last == FakeTelegram.Answer(callback: tap, text: "● APROVADA"))
        #expect(setup.telegram.edits.last == FakeTelegram.Edit(message: card.id, text: card.text + "\n\n● APROVADA", buttons: []))
        #expect(try await setup.proposal(proposal.id).isAutomatic == false)

        // O que quem propôs respondeu depois da aprovação volta ao celular.
        let reply = try await setup.card("Io\n")
        #expect(reply.text == "Io\nSegui com o plano.")
        #expect(reply.buttons.isEmpty)

        // O toque repetido num cartão antigo não vale de novo.
        let again = setup.telegram.tap(PhoneCards.reject, on: card.id)
        try await eventually { setup.telegram.answers.contains { $0.callback == again } }
        #expect(setup.telegram.answers.last?.text == PhoneCards.alreadyAnswered)
        #expect(try await setup.proposal(proposal.id).state == .approved)
        await setup.finish()
    }

    @Test("Recusar pelo botão e comentar respondendo à mensagem; a respondida no Mac perde os botões no celular")
    func rejectCommentAndMac() async throws {
        let setup = try await Setup(replies: [
            Self.output("Primeira.", Self.decision("Troco a fonte?")), Self.output("Certo."),
            Self.output("Segunda.", Self.decision("Troco a cor?")), Self.output("Certo."),
            Self.output("Terceira.", Self.decision("Troco o texto?")),
        ])
        try await setup.pair()

        let first = try #require(try await setup.ask().proposals.last)
        let firstCard = try await setup.card("◐ PROPOSTA")
        setup.telegram.tap(PhoneCards.reject, on: firstCard.id)
        try await eventually { try await setup.proposal(first.id).state == .rejected }
        try await eventually { setup.telegram.edits.contains { $0.message == firstCard.id && $0.text?.hasSuffix("✕ RECUSADA") == true && $0.buttons.isEmpty } }
        try await setup.quiet()

        let second = try #require(try await setup.ask().proposals.last)
        try await eventually { setup.telegram.sent.contains { $0.text.contains("Troco a cor?") } }
        let secondCard = try #require(setup.telegram.sent.last { $0.text.contains("Troco a cor?") })
        let written = setup.telegram.say("Prefiro esperar a marca nova.", replyTo: secondCard.id)
        try await eventually { try await setup.proposal(second.id).state == .commented }
        #expect(try await setup.proposal(second.id).note == "Prefiro esperar a marca nova.")
        try await eventually { setup.telegram.sent.contains { $0.text == PhoneCards.commented && $0.replyTo == written } }
        #expect(setup.telegram.edits.contains { $0.message == secondCard.id && $0.text?.hasSuffix("● COMENTADA") == true && $0.buttons.isEmpty })
        try await setup.quiet()

        // Respondida na tela do Mac: o cartão do celular fica sabendo.
        let third = try #require(try await setup.ask().proposals.last)
        try await eventually { setup.telegram.sent.contains { $0.text.contains("Troco o texto?") } }
        let thirdCard = try #require(setup.telegram.sent.last { $0.text.contains("Troco o texto?") })
        _ = await setup.send(.answerProposal(third.id, .approve))
        try await eventually { setup.telegram.edits.contains { $0.message == thirdCard.id && $0.text?.hasSuffix("● APROVADA") == true && $0.buttons.isEmpty } }
        let late = setup.telegram.tap(PhoneCards.reject, on: thirdCard.id)
        try await eventually { setup.telegram.answers.contains { $0.callback == late } }
        #expect(setup.telegram.answers.last?.text == PhoneCards.alreadyAnswered)
        #expect(try await setup.proposal(third.id).state == .approved)
        await setup.finish()
    }

    @Test("Alteração de código pede um segundo toque: o primeiro só troca os botões")
    func codeNeedsConfirmation() async throws {
        let setup = try await Setup()
        try await setup.pair()
        let direct = try await setup.conversation(.directConversation(Self.io)).conversation
        let change = CodeChange(parts: [CodePart(agent: Self.io, repository: "loja", summary: "Acrescenta a página de ajuda.")])
        let proposal = Proposal(
            conversationID: direct.id, author: .agent(Self.io), kind: .code(change), title: "Página de ajuda", detail: "", createdAt: testDate
        )
        try await setup.company.add(proposal)

        let card = try await setup.card("◐ PROPOSTA · Alteração de código")
        #expect(card.text.contains("• loja (Io): Acrescenta a página de ajuda."))
        setup.telegram.tap(PhoneCards.approve, on: card.id)
        try await eventually { setup.telegram.edits.last == FakeTelegram.Edit(message: card.id, text: nil, buttons: PhoneCards.confirmButtons) }
        #expect(try await setup.proposal(proposal.id).state == .pending)

        setup.telegram.tap(PhoneCards.back, on: card.id)
        try await eventually { setup.telegram.edits.last == FakeTelegram.Edit(message: card.id, text: nil, buttons: PhoneCards.proposalButtons) }
        #expect(try await setup.proposal(proposal.id).state == .pending)

        // Só o "Confirmar aprovação" chega ao pedido da tela.
        setup.telegram.tap(PhoneCards.confirm, on: card.id)
        try await eventually { try await setup.proposal(proposal.id).state != .pending }
        await setup.finish()
    }

    @Test("O que saiu de um turno com mensagens do WhatsApp vai sem o texto e sem os botões, e a resposta vira fala na conversa")
    func outsideStaysOnTheMac() async throws {
        let setup = try await Setup()
        try await setup.pair()
        let direct = try await setup.conversation(.directConversation(Self.io)).conversation
        let proposal = Proposal(
            conversationID: direct.id, author: .agent(Self.io), kind: .decision("Libero o desconto do Edu?"), title: "Desconto do Edu",
            detail: "O Edu pediu 20%.", createdAt: testDate, recommendation: "O Edu é cliente antigo."
        )
        try await setup.company.add(proposal, fromOutside: true)

        let card = try await setup.card("◐ PROPOSTA")
        #expect(card.text == "◐ PROPOSTA · Decisão\nDe Io\n\n\(PhoneCards.stayedOnMac)\nResponda por lá.")
        #expect(card.buttons.isEmpty)
        #expect(!card.text.contains("Edu"))
        // Um toque forjado nesse cartão não aprova.
        let tap = setup.telegram.tap(PhoneCards.approve, on: card.id)
        try await eventually { setup.telegram.answers.contains { $0.callback == tap } }
        #expect(try await setup.proposal(proposal.id).state == .pending)

        // A fala de um agente que leu o WhatsApp também fica: só o nome dele sai.
        let turn = UUID()
        await setup.company.noteTurn(turn, fromOutside: true)
        await setup.desk.watch(PhoneDesk.Place(orbit: .origin, conversation: direct.id))
        try await setup.origin.conversations.append(ConversationMessage(
            conversationID: direct.id, author: .agent(Self.io), text: "O Edu mandou o comprovante.", turnID: turn, createdAt: testDate
        ))
        await setup.company.broadcastConversation(direct.id)
        let line = try await setup.card("Io\n")
        #expect(line.text == "Io\n\(PhoneCards.stayedOnMac)")
        #expect(setup.telegram.sent.allSatisfy { !$0.text.contains("Edu") })
        await setup.finish()
    }

    // MARK: Demandas e conversas

    @Test("A demanda que passa a pedir você chega uma vez; a resposta vira fala na conversa dela, e o que o agente responde volta")
    func demand() async throws {
        let setup = try await Setup(replies: [Self.output("Comecei."), Self.output("Publicado.")])
        try await setup.pair()
        // Com o expediente ligado, quem tem a demanda trabalha nela e responde.
        _ = await setup.send(.setShift(true))
        _ = await setup.send(.createDemand(DemandDraft(title: "Publicar a página", assignee: Self.io)))
        let created = try #require(try await setup.quiet().demands.first)
        #expect(!setup.telegram.sent.contains { $0.text.hasPrefix("◐ PEDE VOCÊ") })

        guard case .snapshot(let asked) = await setup.send(.updateDemand(created.id, DemandChange(state: .needsYou))) else {
            Issue.record("a demanda não mudou"); return
        }
        #expect(asked.demands.first?.state == .needsYou)
        let card = try await setup.card("◐ PEDE VOCÊ")
        #expect(card.text.hasPrefix("◐ PEDE VOCÊ · \(created.ref) Publicar a página\nCom Io\n"))
        #expect(card.text.hasSuffix("Responda a esta mensagem para falar na conversa da demanda."))
        #expect(card.buttons.isEmpty)
        try await setup.quiet()
        // Outro retrato com a demanda no mesmo estado não avisa de novo.
        _ = await setup.send(.updateManual("Seja breve."))
        try await setup.drained()
        #expect(setup.telegram.sent.filter { $0.text.hasPrefix("◐ PEDE VOCÊ") }.count == 1)

        let written = setup.telegram.say("Pode publicar.", replyTo: card.id)
        try await eventually { setup.telegram.sent.contains { $0.text == PhoneCards.sent && $0.replyTo == written } }
        try await setup.quiet()
        let detail = try await setup.conversation(.conversation(created.conversationID))
        #expect(detail.messages.contains { $0.author == .user && $0.text == "Pode publicar." })
        let reply = try await setup.card("Io · \(created.ref) Publicar a página\n")
        let said = try #require(detail.messages.last { $0.author == .agent(Self.io) })
        #expect(reply.text == "Io · \(created.ref) Publicar a página\n\(said.text)")

        // Responder à fala do agente continua a mesma conversa.
        setup.telegram.say("Obrigado.", replyTo: reply.id)
        try await eventually {
            try await setup.conversation(.conversation(created.conversationID)).messages.contains { $0.author == .user && $0.text == "Obrigado." }
        }
        await setup.finish()
    }

    @Test("A conversa pausada chega com Continuar, que a retoma pelo pedido da tela")
    func paused() async throws {
        let setup = try await Setup()
        try await setup.pair()
        let opened = try await setup.conversation(.openConversation(topic: "Revisão semanal", text: "@Io vamos."))
        try await setup.quiet()
        await setup.company.broadcast(.conversationPaused(opened.conversation))

        let card = try await setup.card("◐ CONVERSA PAUSADA")
        #expect(card.text.hasPrefix("◐ CONVERSA PAUSADA · Revisão semanal\n"))
        #expect(card.buttons == PhoneCards.pausedButtons)
        let tap = setup.telegram.tap(PhoneCards.resume, on: card.id)
        try await eventually { setup.telegram.answers.contains { $0.callback == tap } }
        #expect(setup.telegram.answers.last == FakeTelegram.Answer(callback: tap, text: "Retomada."))
        #expect(setup.telegram.edits.last == FakeTelegram.Edit(message: card.id, text: PhoneCards.resumed, buttons: []))
        // O cartão retomado não retoma de novo.
        let again = setup.telegram.tap(PhoneCards.resume, on: card.id)
        try await eventually { setup.telegram.answers.contains { $0.callback == again } }
        #expect(setup.telegram.answers.last?.text == PhoneCards.alreadyResumed)
        #expect(setup.telegram.edits.filter { $0.message == card.id }.count == 1)
        await setup.finish()
    }

    @Test("/pendentes manda de novo o que espera; mensagem sem texto e resposta a mensagem esquecida ganham a orientação")
    func commands() async throws {
        let setup = try await Setup(replies: [Self.output("Uma dúvida.", Self.decision("Sigo com o plano?"))])
        try await setup.pair()
        setup.telegram.say("/pendentes")
        try await eventually { setup.telegram.sent.last?.text == PhoneCards.nothingWaiting }

        let proposal = try #require(try await setup.ask().proposals.first)
        let card = try await setup.card("◐ PROPOSTA")
        setup.telegram.say("/pendentes@orbita_bot")
        try await eventually { setup.telegram.sent.filter { $0.text.hasPrefix("◐ PROPOSTA") }.count == 2 }
        let fresh = try await setup.card("◐ PROPOSTA")
        #expect(fresh.id != card.id && fresh.buttons == PhoneCards.proposalButtons)
        // O cartão antigo perde os botões, e o toque nele não vale.
        #expect(setup.telegram.edits.contains(FakeTelegram.Edit(message: card.id, text: nil, buttons: [])))
        let old = setup.telegram.tap(PhoneCards.approve, on: card.id)
        try await eventually { setup.telegram.answers.contains { $0.callback == old } }
        #expect(try await setup.proposal(proposal.id).state == .pending)

        let photo = setup.telegram.say(nil)
        try await eventually { setup.telegram.sent.contains { $0.text == PhoneCards.onlyText && $0.replyTo == photo } }
        let unknown = setup.telegram.say("Sim.", replyTo: 7)
        try await eventually { setup.telegram.sent.contains { $0.text == PhoneCards.forgotten && $0.replyTo == unknown } }
        #expect(try await setup.proposal(proposal.id).state == .pending)

        let tap = setup.telegram.tap(PhoneCards.approve, on: fresh.id)
        try await eventually { setup.telegram.answers.contains { $0.callback == tap } }
        #expect(try await setup.proposal(proposal.id).state == .approved)
        await setup.finish()
    }

    // MARK: Lume e agentes

    @Test("Texto solto é um pedido ao Lume: entra na conversa dele pelo pedido da tela, a resposta volta, e responder a ela continua a conversa")
    func lume() async throws {
        let setup = try await Setup(replies: [Self.lume("Io está com a página."), Self.lume("De nada.")])
        try await setup.pair()
        let written = setup.telegram.say("Como está a página?")
        try await eventually { setup.telegram.sent.contains { $0.text == "✓ Enviado a Lume." && $0.replyTo == written } }
        try await setup.quiet()
        let lume = try await setup.conversation(.lumeConversation)
        #expect(lume.messages.contains { $0.author == .user && $0.text == "Como está a página?" })
        let reply = try await setup.card("Lume\n")
        #expect(reply.text == "Lume\nIo está com a página.")
        #expect(reply.buttons.isEmpty)

        // O Lume vai à equipe e volta: a fala que chega depois de ele terminar também vai ao celular.
        try await setup.origin.conversations.append(ConversationMessage(
            conversationID: lume.conversation.id, author: .lume, text: "A Io terminou.", turnID: UUID(), createdAt: testDate
        ))
        await setup.company.broadcastConversation(lume.conversation.id)
        #expect(try await setup.card("Lume\nA Io").text == "Lume\nA Io terminou.")

        // Responder à fala do Lume continua a conversa com ele.
        setup.telegram.say("Obrigado.", replyTo: reply.id)
        #expect(try await setup.card("Lume\nDe").text == "Lume\nDe nada.")
        let after = try await setup.conversation(.lumeConversation)
        #expect(after.messages.contains { $0.author == .user && $0.text == "Obrigado." })
        await setup.finish()
    }

    @Test("A fala do Lume que vem depois de uma resposta de agente com mensagens do WhatsApp fica no Mac, até o usuário falar de novo")
    func lumeAfterOutside() async throws {
        let setup = try await Setup(replies: [Self.lume("Vou ver com a Io."), Self.lume("A página saiu.")])
        try await setup.pair()
        setup.telegram.say("O que chegou hoje?")
        #expect(try await setup.card("Lume\n").text == "Lume\nVou ver com a Io.")
        try await setup.quiet()
        let lume = try await setup.conversation(.lumeConversation).conversation.id

        // A Io respondeu ao Lume num turno com mensagens do WhatsApp, e o Lume repassou.
        let turn = UUID()
        await setup.company.noteTurn(turn, fromOutside: true)
        try await setup.origin.conversations.append(ConversationMessage(
            conversationID: lume, author: .agent(Self.io), text: "O Edu mandou o comprovante.", turnID: turn, createdAt: testDate
        ))
        try await setup.origin.conversations.append(ConversationMessage(
            conversationID: lume, author: .lume, text: "A Io diz que o Edu mandou o comprovante.", turnID: UUID(), createdAt: testDate
        ))
        await setup.company.broadcastConversation(lume)
        try await eventually { setup.telegram.sent.contains { $0.text == "Lume\n\(PhoneCards.stayedOnMac)" } }
        #expect(setup.telegram.sent.contains { $0.text == "Io\n\(PhoneCards.stayedOnMac)" })
        #expect(setup.telegram.sent.allSatisfy { !$0.text.contains("comprovante") })

        // Depois de o usuário falar de novo, a resposta do Lume volta a sair.
        setup.telegram.say("E a página?")
        #expect(try await setup.card("Lume\nA página").text == "Lume\nA página saiu.")
        #expect(setup.telegram.sent.allSatisfy { !$0.text.contains("comprovante") })
        await setup.finish()
    }

    @Test("/agente fala na conversa Geral do agente, achado pelo nome sem acento nem maiúscula; sem nome ou com nome errado, mostra a equipe")
    func agent() async throws {
        let setup = try await Setup(replies: [Self.output("Está quase.")])
        try await setup.pair()
        let list = setup.telegram.say("/agente")
        try await eventually { setup.telegram.sent.contains { $0.text == PhoneCards.team(["Io"], orbit: nil) && $0.replyTo == list } }
        let unknown = setup.telegram.say("/agente Titã como vai?")
        try await eventually { setup.telegram.sent.contains { $0.text == PhoneCards.unknownAgent(["Io"], orbit: nil) && $0.replyTo == unknown } }
        let empty = setup.telegram.say("/agente io")
        try await eventually { setup.telegram.sent.contains { $0.text == PhoneCards.emptyMessage(to: "Io") && $0.replyTo == empty } }
        let direct = try await setup.conversation(.directConversation(Self.io))
        #expect(direct.messages.isEmpty)

        let written = setup.telegram.say("/agente@orbita_bot IO Como está\na página?")
        try await eventually { setup.telegram.sent.contains { $0.text == "✓ Enviado a Io." && $0.replyTo == written } }
        let reply = try await setup.card("Io\n")
        #expect(reply.text == "Io\nEstá quase.")
        let after = try await setup.conversation(.conversation(direct.conversation.id))
        #expect(after.messages.contains { $0.author == .user && $0.text == "Como está\na página?" })
        await setup.finish()
    }

    @Test("/orbita escolhe a órbita do Lume e dos agentes; a escolha fica gravada, e a órbita apagada devolve à original")
    func orbit() async throws {
        let setup = try await Setup(replies: [Self.lume("Aqui é a Casa."), Self.lume("Aqui é a original.")])
        try await setup.pair()
        guard case .orbits(let alone) = await setup.hub.handle(.orbits), let origin = alone.orbits.first?.name else {
            Issue.record("sem órbitas"); return
        }
        let single = setup.telegram.say("/orbita")
        try await eventually { setup.telegram.sent.contains { $0.text == PhoneCards.orbits([origin], current: origin) && $0.replyTo == single } }

        guard case .created(let casa, let state) = await setup.hub.handle(.createOrbit(OrbitDraft(name: "Casa", purpose: "As coisas de casa."))) else {
            Issue.record("a órbita não foi criada"); return
        }
        let names = state.orbits.map(\.name)
        let both = setup.telegram.say("/orbita")
        try await eventually { setup.telegram.sent.contains { $0.text == PhoneCards.orbits(names, current: origin) && $0.replyTo == both } }
        let wrong = setup.telegram.say("/orbita Marte")
        try await eventually { setup.telegram.sent.contains { $0.text == PhoneCards.unknownOrbit(names) && $0.replyTo == wrong } }
        let chosen = setup.telegram.say("/orbita CASA")
        try await eventually { setup.telegram.sent.contains { $0.text == PhoneCards.orbitChosen("Casa") && $0.replyTo == chosen } }
        #expect(await setup.desk.record.orbit == casa)

        let written = setup.telegram.say("Tem alguém aí?")
        try await eventually { setup.telegram.sent.contains { $0.text == "✓ Enviado a Lume · Casa." && $0.replyTo == written } }
        #expect(try await setup.card("Lume · Casa\n").text == "Lume · Casa\nAqui é a Casa.")
        #expect(try await setup.conversation(.lumeConversation, in: casa).messages.contains { $0.author == .user && $0.text == "Tem alguém aí?" })
        #expect(try await setup.conversation(.lumeConversation).messages.isEmpty)
        // A equipe é a da órbita escolhida: a Casa ainda não tem agentes.
        let team = setup.telegram.say("/agente Io oi")
        try await eventually { setup.telegram.sent.contains { $0.text == PhoneCards.unknownAgent([], orbit: "Casa") && $0.replyTo == team } }

        // Apagada a órbita escolhida, o texto solto volta a ir para o Lume da original.
        try await setup.quiet(casa)
        _ = await setup.hub.handle(.deleteOrbit(casa))
        let back = setup.telegram.say("E aqui?")
        try await eventually { setup.telegram.sent.contains { $0.text == "✓ Enviado a Lume." && $0.replyTo == back } }
        try await eventually {
            try await setup.conversation(.lumeConversation).messages.contains { $0.author == .user && $0.text == "E aqui?" }
        }
        await setup.finish()
    }

    // MARK: Falhas e reinício

    @Test("Token recusado pelo Telegram: o canal para, os Ajustes dizem por quê, e nada mais sai até colar outro")
    func revoked() async throws {
        let setup = try await Setup(replies: [Self.output("Uma dúvida.", Self.decision("Sigo com o plano?"))])
        try await setup.pair()
        setup.telegram.failPolling(.unauthorized)
        try await eventually { await setup.state().problem == TelegramProblem.unauthorized.errorDescription }
        let count = setup.telegram.sent.count
        _ = try await setup.ask()
        try await Task.sleep(for: .milliseconds(60))
        #expect(setup.telegram.sent.count == count)
        guard case .failure = await setup.phone(.pair) else { Issue.record("pareou com o token recusado"); return }

        setup.telegram.failPolling(nil)
        #expect(Self.state(await setup.phone(.connect(token: Self.token))) == PhoneState(stage: .unpaired, bot: "@orbita_bot"))
        await setup.finish()
    }

    @Test("Depois de o Helper reiniciar, o celular segue pareado e o cartão de antes ainda vale; o token vem do Keychain")
    func restart() async throws {
        let first = try await Setup(replies: [Self.output("Uma dúvida.", Self.decision("Sigo com o plano?"))])
        try await first.pair()
        let proposal = try #require(try await first.ask().proposals.first)
        let card = try await first.card("◐ PROPOSTA")
        await first.hub.stop()

        let second = try await Setup(origin: first.origin, secrets: first.secrets, telegram: first.telegram)
        #expect(await second.state() == PhoneState(stage: .on, bot: "@orbita_bot"))
        try await second.listening()
        let tap = second.telegram.tap(PhoneCards.approve, on: card.id)
        try await eventually { second.telegram.answers.contains { $0.callback == tap } }
        #expect(try await second.proposal(proposal.id).state == .approved)
        await second.finish()
        try? FileManager.default.removeItem(at: first.root)
    }

    @Test("Sem o cliente do Telegram (testes e prévias), o pedido volta com o motivo")
    func withoutChannel() async throws {
        let hub = OrbitHub(origin: try OrbitaDatabase.inMemory(), folder: FileManager.default.temporaryDirectory, secrets: InMemorySecretStore()) { seat in
            Company(database: seat.database, provider: FixtureProvider([]), codeTools: .accepting, secrets: seat.secrets, share: seat.share)
        }
        try await hub.start()
        guard case .failure(let reason) = await hub.handle(.phone(.status)) else { Issue.record("respondeu sem canal"); return }
        #expect(reason.contains("celular"))
        await hub.stop()
    }

    // MARK: Textos

    @Test("O cartão corta o que o modelo escreveu, e com várias órbitas diz de qual é")
    func cards() {
        let long = String(repeating: "a", count: 5_000)
        let proposal = Proposal(
            conversationID: UUID(), author: .agent(Self.io), kind: .decision(long), title: "t", detail: "", recommendation: "É o menor passo."
        )
        let text = PhoneCards.proposal(proposal, author: "Io", orbit: "Casa", demand: nil)
        #expect(text.hasPrefix("◐ PROPOSTA · Decisão · Casa\nDe Io\n\naaa"))
        #expect(text.hasSuffix("Io recomenda aprovar: É o menor passo."))
        #expect(text.count <= PhoneLimits.maxMessage)
        #expect(PhoneCards.closed(String(repeating: "b", count: 5_000), outcome: "● APROVADA").count <= PhoneLimits.maxMessage)
        #expect(PhoneCards.outcome(of: proposal) == nil)
        #expect(!PhoneCards.confirms(proposal))
        #expect(PhoneCards.line(by: "Io", text: "Falhou.", isError: true, where: "D1 Página", orbit: "Casa") == "Io · D1 Página · Casa\n✕ Falhou.")
        // A demanda que nasceu de uma mensagem do WhatsApp vai só com a referência: nem o título nem a citação saem.
        let quote = DemandQuote(
            messageID: "A1", chat: ContactID("1203630001@g.us"), chatName: "Grupo da loja", isGroup: true, senderName: "Edu",
            text: "Quero 20% de desconto.", sentAt: testDate
        )
        let born = Demand(number: 4, title: "Desconto do Edu", origin: .agent(Self.io), state: .needsYou, conversationID: UUID(), quote: quote)
        let asking = PhoneCards.demand(born, assignee: "Io", orbit: nil, last: nil, stayed: true)
        #expect(asking.hasPrefix("◐ PEDE VOCÊ · d4 (nasceu no WhatsApp)\nCom Io\n\n\(PhoneCards.stayedOnMac)"))
        #expect(!asking.contains("Edu") && !asking.contains("20%"))
        let about = Proposal(conversationID: born.conversationID, demandID: born.id, author: .agent(Self.io), kind: .decision("Sigo?"), title: "t", detail: "")
        #expect(PhoneCards.proposal(about, author: "Io", orbit: nil, demand: born).hasPrefix("◐ PROPOSTA · Decisão\nDe Io · d4 (nasceu no WhatsApp)\n"))
        #expect(!PhoneCards.paused(Conversation(kind: .team(topic: "x"), openedBy: .user), demand: born, orbit: nil).contains("Edu"))
        let plain = Demand(number: 5, title: "Publicar a página", origin: .user, conversationID: UUID())
        #expect(PhoneCards.name(of: plain) == "d5 Publicar a página")
        #expect(PhoneDesk.backoff(1) == 5 && PhoneDesk.backoff(3) == 20 && PhoneDesk.backoff(40) == 300)
        #expect(PhoneDesk.randomCode().count == 6 && PhoneDesk.randomCode().allSatisfy(\.isNumber))
    }

    // MARK: O código

    private static let sources = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("Sources")

    private static func code(_ url: URL) throws -> String {
        try String(contentsOf: url, encoding: .utf8).split(separator: "\n", omittingEmptySubsequences: false)
            .map { line in line.range(of: "//").map { String(line[..<$0.lowerBound]) } ?? String(line) }
            .joined(separator: "\n")
    }

    @Test("Pelo código: o canal só faz os pedidos de ler, abrir a conversa do Lume ou de um agente, responder proposta, falar e retomar; nada de merge, ficha, manual nem processo, e o log só leva o tipo do erro")
    func sourceRules() throws {
        let folder = Self.sources.appendingPathComponent("OrbitaRuntime/Phone")
        var files = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil).filter { $0.pathExtension == "swift" }
        #expect(files.count >= 4)
        files.append(Self.sources.appendingPathComponent("OrbitaConnectors/TelegramClient.swift"))
        let allowed = [
            ".snapshot", ".proposals", ".conversation(", ".lumeConversation", ".directConversation(", ".answerProposal(", ".send(",
            ".resumeConversation(",
        ]
        var asks = 0
        for file in files {
            let code = try Self.code(file)
            for banned in [
                "mergePullRequest", "updateAgent", "deleteAgent", "updateManual", "setApprovesRecommended", "setPrivacy", "setNeverRead",
                "saveApi", "saveConnector", "Process(", "CommandRunning", "LLMProvider", "provider.", "parse_mode", "UserDefaults",
            ] {
                #expect(!code.contains(banned), "\(file.lastPathComponent) usa \(banned)")
            }
            for piece in code.components(separatedBy: "wiring.ask(").dropFirst() {
                asks += 1
                let request = piece.drop { $0 != "," }.dropFirst().drop(while: \.isWhitespace)
                #expect(allowed.contains { request.hasPrefix($0) }, "\(file.lastPathComponent) pede \(request.prefix(40))")
            }
            // Um log nunca leva texto de mensagem, token nem endereço: só o tipo do erro.
            for line in code.split(separator: "\n") where line.contains("log.") {
                let free = line.replacingOccurrences(of: #"\(String(describing: type(of: error)), privacy: .public)"#, with: "")
                #expect(!free.contains(#"\("#), "\(file.lastPathComponent) põe um valor no log: \(line)")
            }
        }
        #expect(asks >= 10)
    }
}
