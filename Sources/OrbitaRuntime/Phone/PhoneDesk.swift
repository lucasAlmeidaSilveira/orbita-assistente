import Foundation
import os
import OrbitaConnectors
import OrbitaCore
import OrbitaProviders
import OrbitaStore

/// O celular do usuário no Helper (`docs/ARCHITECTURE.md`): um bot privado do Telegram por onde
/// saem as propostas, as demandas que pedem o usuário e as conversas pausadas de todas as órbitas,
/// e por onde ele aprova, recusa, comenta, fala na conversa de uma delas e fala com o Lume e com
/// os agentes.
///
/// É outro cliente dos pedidos que a tela já faz (`answerProposal`, `send`, `resumeConversation`,
/// `lumeConversation`, `directConversation`), com as mesmas conferências: não chama o modelo, não
/// muda ficha e não faz merge. Só o chat
/// pareado é ouvido. O token do bot fica no Keychain e na memória; nunca num log, no banco, num
/// prompt ou no argumento de um processo.
public actor PhoneDesk {
    static let log = Logger(subsystem: OrbitaXPC.appBundleID, category: "celular")

    /// Onde o pareamento e as mensagens mandadas ficam, no banco da órbita original.
    static let settingsKey = "phone.telegram"
    static let keychainAccount = "telegram.bot"

    /// O que o canal usa do `OrbitHub`.
    public struct Wiring: Sendable {
        /// Os avisos de todas as órbitas.
        var updates: @Sendable () async -> AsyncStream<HelperUpdate>
        /// Um pedido à empresa de uma órbita, como a tela faria.
        var ask: @Sendable (OrbitID, CompanyRequest) async -> CompanyResponse
        var orbits: @Sendable () async -> [Orbit]
        /// Dos turnos dados, os que não podem ter o texto mandado ao celular.
        var outsideTurns: @Sendable (OrbitID, [UUID]) async -> Set<UUID>
        /// O estado mudou: os Ajustes ficam sabendo.
        var publish: @Sendable (PhoneState) async -> Void
    }

    /// Uma mensagem mandada ao celular e do que ela trata: é por ela que um toque ou uma resposta
    /// acha a proposta, a demanda ou a conversa.
    struct Link: Codable, Sendable, Hashable {
        enum Target: Codable, Sendable, Hashable {
            /// `confirms`: aprovar pede um segundo toque.
            case proposal(UUID, conversation: UUID, confirms: Bool)
            case demand(UUID, conversation: UUID)
            case paused(conversation: UUID)
            /// A fala de um agente: a resposta a ela vai para a conversa.
            case talk(conversation: UUID)
        }

        let message: Int
        let orbit: OrbitID
        let target: Target
        /// Os botões ainda valem.
        var isOpen: Bool

        var conversation: UUID {
            switch target {
            case .proposal(_, let conversation, _), .demand(_, let conversation), .paused(let conversation), .talk(let conversation):
                conversation
            }
        }

        var proposal: UUID? {
            if case .proposal(let id, _, _) = target { return id }
            return nil
        }
    }

    /// O que sobrevive ao reinício do Helper. O token não está aqui.
    struct Record: Codable, Sendable {
        /// O chat pareado; `nil` sem celular.
        var chat: Int64?
        var bot: String?
        /// A próxima novidade a pedir ao Telegram.
        var offset = 0
        var links: [Link] = []
        /// A órbita do Lume e dos agentes com quem o usuário fala por iniciativa dele (`/orbita`);
        /// `nil`, ou uma que já não existe, é a original.
        var orbit: OrbitID?
    }

    /// O que o canal sabe de uma órbita, tirado do retrato dela.
    struct Board {
        var names: [AgentID: String]
        /// As demandas abertas.
        var demands: [UUID: Demand]
        /// As que pedem o usuário.
        var asking: Set<UUID>

        init(_ snapshot: CompanySnapshot) {
            names = Dictionary(snapshot.agents.map { ($0.id, $0.planet) }, uniquingKeysWith: { first, _ in first })
            demands = Dictionary(snapshot.demands.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
            asking = Set(snapshot.demands.filter { $0.state == .needsYou }.map(\.id))
        }

        func name(of author: Author) -> String {
            switch author {
            case .user: "Você"
            case .lume: "Lume"
            case .system: "Órbita"
            case .agent(let id): names[id] ?? id.rawValue
            }
        }
    }

    struct Place: Hashable {
        let orbit: OrbitID
        let conversation: UUID
    }

    /// Uma conversa em que o usuário respondeu pelo celular: as próximas falas dela seguem para lá.
    struct Follow {
        /// As mensagens que já estavam lá, ou que já foram mandadas.
        var seen: Set<UUID>
        var sent = 0
        let until: Date
        /// Quantas falas seguem, no máximo.
        let limit: Int
        /// Para de seguir quando quem responde termina. Na conversa com o Lume não: ele responde,
        /// vai à equipe e volta, e entre uma coisa e outra ninguém está respondendo.
        let endsWhenQuiet: Bool
    }

    let telegram: any TelegramCalling
    let settings: SettingsStore
    let secrets: any SecretStore
    let wiring: Wiring
    let now: @Sendable () -> Date
    let sleep: @Sendable (Duration) async throws -> Void
    let makeCode: @Sendable () -> String
    let pollSeconds: Int

    var record = Record()
    var token: TelegramToken?
    /// `from`: a primeira novidade do Telegram que pode trazer o código. O que foi buscado antes de
    /// ele existir não pareia nem conta como erro.
    var pairing: (code: String, until: Date, misses: Int, from: Int)?
    var problem: String?
    /// O Telegram recusou o token: nada sai até o usuário colar outro.
    var isRevoked = false
    var orbits: [Orbit] = []
    var boards: [OrbitID: Board] = [:]
    var follows: [Place: Follow] = [:]
    /// A última vez que cada demanda foi avisada, pela hora da mudança dela: um retrato atrasado não avisa de novo.
    var toldDemands: [UUID: Date] = [:]

    private var pollWork: (id: UUID, task: Task<Void, Never>)?
    private var feedWork: Task<Void, Never>?
    private var isChanging = false

    /// Quantos lotes de novidades antigas um código novo joga fora (100 por lote).
    static let backlogRounds = 10
    static let busy = "Outra mudança no celular está em andamento. Tente de novo."
    static let noToken = "Cole primeiro o token do bot."

    public init(
        telegram: any TelegramCalling, settings: SettingsStore, secrets: any SecretStore, wiring: Wiring,
        now: @escaping @Sendable () -> Date = { Date() },
        sleep: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) },
        makeCode: @escaping @Sendable () -> String = PhoneDesk.randomCode,
        pollSeconds: Int = PhoneLimits.pollSeconds
    ) {
        self.telegram = telegram
        self.settings = settings
        self.secrets = secrets
        self.wiring = wiring
        self.now = now
        self.sleep = sleep
        self.makeCode = makeCode
        self.pollSeconds = pollSeconds
    }

    /// Seis algarismos, do gerador do sistema.
    public static func randomCode() -> String {
        var generator = SystemRandomNumberGenerator()
        return String(format: "%06d", Int.random(in: 0...999_999, using: &generator))
    }

    // MARK: Subida

    public func start() async {
        if let text = try? await settings.value(for: Self.settingsKey), let saved = try? OrbitaJSON.decode(Record.self, from: text) {
            record = saved
        }
        if secrets.hasSecret(for: Self.keychainAccount) {
            do {
                token = try secrets.secret(for: Self.keychainAccount).flatMap { TelegramToken($0) }
            } catch {
                problem = "O Keychain não entregou o token do bot."
                Self.log.error("Token do bot não pôde ser lido: \(String(describing: type(of: error)), privacy: .public)")
            }
        }
        arrange()
    }

    public func stop() {
        stopLoops()
    }

    private func stopLoops() {
        pollWork?.task.cancel()
        pollWork = nil
        feedWork?.cancel()
        feedWork = nil
    }

    /// Liga e desliga o que o estado de agora pede: ouvir o Telegram só com celular pareado ou
    /// código esperando, e ouvir as órbitas só com celular pareado.
    func arrange() {
        let listens = token != nil && !isRevoked && (record.chat != nil || pairing != nil)
        if listens, pollWork == nil, let token {
            let id = UUID()
            pollWork = (id, Task { await self.poll(token, id: id) })
        } else if !listens, let work = pollWork {
            work.task.cancel()
            pollWork = nil
        }
        let feeds = token != nil && !isRevoked && record.chat != nil
        if feeds, feedWork == nil {
            feedWork = Task { await self.feed() }
        } else if !feeds {
            feedWork?.cancel()
            feedWork = nil
            boards = [:]
            follows = [:]
            toldDemands = [:]
        }
    }

    // MARK: Estado

    public var state: PhoneState {
        let stage: PhoneState.Stage
        if token == nil {
            stage = .off
        } else if let pairing, pairing.until > now() {
            stage = .pairing(code: pairing.code, until: pairing.until)
        } else if record.chat != nil {
            stage = .on
        } else {
            stage = .unpaired
        }
        return PhoneState(stage: stage, bot: token == nil ? nil : record.bot, problem: problem)
    }

    func announce() async {
        await wiring.publish(state)
    }

    func save() async {
        do {
            try await settings.set(try OrbitaJSON.encodeString(record), for: Self.settingsKey)
        } catch {
            Self.log.error("Celular não pôde ser gravado: \(String(describing: type(of: error)), privacy: .public)")
        }
    }

    // MARK: Pedidos dos Ajustes

    public func handle(_ request: PhoneRequest) async -> HelperResponse {
        if case .status = request { return .phone(state) }
        guard !isChanging else { return .failure(message: Self.busy) }
        isChanging = true
        defer { isChanging = false }
        switch request {
        case .status:
            return .phone(state)
        case .connect(let text):
            return await connect(text)
        case .pair:
            guard token != nil else { return .failure(message: Self.noToken) }
            if isRevoked { return .failure(message: TelegramProblem.unauthorized.errorDescription ?? Self.noToken) }
            if let reason = await discardBacklog() { return .failure(message: reason) }
            pairing = (makeCode(), now().addingTimeInterval(PhoneLimits.pairingWindow), 0, record.offset)
            problem = nil
            arrange()
            await announce()
            return .phone(state)
        case .disconnect:
            do {
                try secrets.setSecret(nil, for: Self.keychainAccount)
            } catch {
                return .failure(message: Company.text(of: error))
            }
            stopLoops()
            token = nil
            forget()
            await save()
            arrange()
            await announce()
            return .phone(state)
        }
    }

    /// Confere o token com o Telegram antes de guardar. Um bot novo começa sem celular.
    private func connect(_ text: String) async -> HelperResponse {
        guard let fresh = TelegramToken(text) else {
            return .failure(message: "Esse texto não tem a forma de um token do @BotFather (123456:AA…).")
        }
        let name: String
        do {
            name = try await telegram.botName(fresh)
        } catch {
            return .failure(message: Self.text(of: error))
        }
        do {
            try secrets.setSecret(fresh.keychainValue, for: Self.keychainAccount)
        } catch {
            return .failure(message: Company.text(of: error))
        }
        stopLoops()
        token = fresh
        forget()
        record.bot = "@\(name)"
        await save()
        arrange()
        await announce()
        return .phone(state)
    }

    /// Sem ninguém ouvindo, o Telegram guarda o que escreveram ao bot. Antes de um código novo valer,
    /// isso é jogado fora: o que foi mandado antes de o código existir não pareia nem conta como erro.
    /// Devolve o motivo quando o Telegram não respondeu.
    private func discardBacklog() async -> String? {
        guard pollWork == nil, let token else { return nil }
        do {
            for _ in 0..<Self.backlogRounds {
                let stale = try await telegram.updates(token, from: record.offset, waiting: 0)
                guard let last = stale.map(\.id).max() else { break }
                record.offset = last + 1
            }
            await save()
            return nil
        } catch {
            await note(error)
            return Self.text(of: error)
        }
    }

    private func forget() {
        record = Record()
        pairing = nil
        problem = nil
        isRevoked = false
    }

    /// O motivo em frase, sem o endereço da chamada: o erro do sistema o traria, com o token.
    static func text(of error: any Error) -> String {
        (error as? TelegramProblem)?.errorDescription ?? "O Telegram não respondeu."
    }

    // MARK: Ouvir o Telegram

    /// Pergunta ao Telegram por novidades, numa conexão de saída que fica esperando. Cada lote é
    /// dado por recebido antes de ser tratado: um toque nunca vale duas vezes, e o que se perder
    /// num reinício o usuário repete.
    private func poll(_ token: TelegramToken, id: UUID) async {
        var failures = 0
        while !Task.isCancelled {
            if let pairing, pairing.until <= now() {
                self.pairing = nil
                await announce()
                if record.chat == nil { break }
            }
            do {
                let updates = try await telegram.updates(token, from: record.offset, waiting: pollSeconds)
                if Task.isCancelled { return }
                failures = 0
                if problem != nil {
                    problem = nil
                    await announce()
                }
                if let last = updates.map(\.id).max() {
                    record.offset = last + 1
                    await save()
                }
                for update in updates {
                    await receive(update)
                    if Task.isCancelled { return }
                }
            } catch is CancellationError {
                return
            } catch {
                if Task.isCancelled { return }
                if await note(error) { break }
                failures += 1
                let isConflict = (error as? TelegramProblem) == .conflict
                if failures >= 3 || isConflict, problem == nil {
                    problem = Self.text(of: error)
                    await announce()
                }
                try? await sleep(.seconds(isConflict ? 60 : Self.backoff(failures)))
            }
        }
        if pollWork?.id == id { pollWork = nil }
    }

    /// 5, 10, 20… até 5 minutos.
    static func backoff(_ failures: Int) -> Int {
        min(300, 5 << min(max(failures - 1, 0), 6))
    }

    /// Registra a falha, só pelo tipo. `true` quando o Telegram recusou o token: o canal para até
    /// o usuário colar outro.
    @discardableResult
    func note(_ error: any Error) async -> Bool {
        Self.log.error("Telegram falhou: \(String(describing: type(of: error)), privacy: .public)")
        guard (error as? TelegramProblem) == .unauthorized else { return false }
        isRevoked = true
        problem = TelegramProblem.unauthorized.errorDescription
        arrange()
        await announce()
        return true
    }

    // MARK: Mandar

    /// Manda ao celular pareado. `nil` quando não saiu.
    @discardableResult
    func post(_ text: String, buttons: [[TelegramButton]] = [], replyTo: Int? = nil) async -> Int? {
        guard let token, let chat = record.chat, !isRevoked else { return nil }
        for attempt in 0..<2 {
            do {
                return try await telegram.send(token, to: chat, text: text, buttons: buttons, replyTo: replyTo)
            } catch TelegramProblem.slowDown(seconds: let seconds) where attempt == 0 {
                try? await sleep(.seconds(min(seconds, 30)))
            } catch {
                await note(error)
                return nil
            }
        }
        return nil
    }

    /// Troca o texto e os botões de uma mensagem mandada. `text` `nil` troca só os botões.
    func redraw(_ message: Int, text: String?, buttons: [[TelegramButton]]) async {
        guard let token, let chat = record.chat, !isRevoked else { return }
        do {
            try await telegram.edit(token, chat: chat, message: message, text: text, buttons: buttons)
        } catch {
            await note(error)
        }
    }

    func answer(_ callback: String, _ text: String?) async {
        guard let token else { return }
        do {
            try await telegram.answer(token, callback: callback, text: text.map { PhoneCards.clip($0, to: 190) })
        } catch {
            await note(error)
        }
    }

    // MARK: O que foi mandado

    func remember(_ link: Link) async {
        record.links.append(link)
        if record.links.count > PhoneLimits.rememberedMessages {
            record.links.removeFirst(record.links.count - PhoneLimits.rememberedMessages)
        }
        await save()
    }

    func link(for message: Int) -> Link? {
        record.links.last { $0.message == message }
    }

    /// Os botões dessa mensagem deixam de valer.
    func shut(_ message: Int) {
        for index in record.links.indices where record.links[index].message == message { record.links[index].isOpen = false }
    }

    /// O nome da órbita, quando há mais de uma.
    func label(of orbit: OrbitID) -> String? {
        orbits.count > 1 ? orbits.first { $0.id == orbit }?.name : nil
    }

    /// A órbita do Lume e dos agentes com quem o usuário fala por iniciativa dele.
    var targetOrbit: OrbitID {
        if let chosen = record.orbit, orbits.contains(where: { $0.id == chosen }) { return chosen }
        return .origin
    }

    /// Sem acento nem maiúscula, para achar um agente ou uma órbita pelo nome digitado no celular.
    static func folded(_ text: String) -> String {
        text.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: nil)
            .split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }
}
