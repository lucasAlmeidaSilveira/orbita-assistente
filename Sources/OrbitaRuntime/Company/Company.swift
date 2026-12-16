import Foundation
import os
import OrbitaConnectors
import OrbitaCore
import OrbitaProviders
import OrbitaStore

/// A empresa no Helper (`docs/ARCHITECTURE.md`): dona dos agentes, do manual, do expediente, das
/// conversas e das propostas. Recebe os pedidos do app, roda os turnos e avisa as telas.
///
/// Toda chamada ao modelo sai pelo provedor que recebe (o Claude Code), com o medidor na frente.
/// O modelo só escreve mensagens e propõe: o que muda a empresa é executado aqui, em código.
public actor Company {
    static let log = Logger(subsystem: OrbitaXPC.appBundleID, category: "empresa")

    static let manualKey = "company.manual"
    static let shiftKey = "company.shift"

    /// Quantas mensagens de cada conversa entram num turno.
    static let historyLimit = 30
    /// Quantas mensagens da conversa com o Lume entram numa rodada dele.
    static let lumeHistoryLimit = 40
    /// Com quantas mensagens fora da janela, e ainda fora do resumo, o turno pede o resumo novo.
    static let digestStep = 10
    /// Quantas dessas mensagens o turno mostra para resumir: as mais próximas da janela.
    static let digestBatch = 30
    /// Rodadas do Lume por resposta: a última não lê mais nada.
    static let lumeRounds = 3
    /// Ações que uma resposta do Lume pode propor.
    static let lumeActions = 3
    /// Quantas respostas seguidas do Lume podem pedir algo à equipe sem o usuário escrever. Não é
    /// limite de consumo: é a trava que impede o Lume e a equipe de andarem em círculo sozinhos.
    static let lumeAskRounds = 6
    static let lumeHeldBack = "O Lume já foi à equipe \(lumeAskRounds) vezes seguidas sem você escrever: os pedidos novos não saíram. "
        + "Escreva para ele continuar."
    /// Quanto do pedido aparece no aviso da conversa com o Lume; o texto inteiro fica na conversa direta do agente.
    static let lumeRequestPreview = 240
    /// Em quantas das últimas mensagens da conversa direta se procura o que o turno escreveu.
    static let lumeReportWindow = 40
    /// Prazo de um turno de agente.
    static let turnTimeout: TimeInterval = 300
    /// Dias de turnos e de pendências já consumidas que ficam no banco.
    static let retentionDays = 30

    let database: OrbitaDatabase
    let provider: any LLMProvider
    let meter: UsageMeter
    let assembler: TurnAssembler
    let validator = AgentValidator()
    let now: @Sendable () -> Date
    /// O estado do Claude Code do Mac; `nil` nos testes que não tratam dele.
    let claudeCode: (any ClaudeCodeAccessing)?
    /// O notebook do Kaggle, que responde no lugar do Claude quando o usuário escolhe; `nil` nos testes que não tratam dele.
    let kaggle: (any KaggleAccessing)?
    let terminal: any TerminalLauncher
    let plan: PlanUsageMonitor
    /// O `git` e o `gh` do trabalho de código, sempre fora do sandbox do agente.
    let workspaces: CodeWorkspace
    /// O que os comandos dos agentes usam deste Mac: a pasta dos pacotes baixados e o Docker.
    let codeTools: CodeTools
    let pullRequests: PullRequestService
    /// O WhatsApp (somente leitura); `nil` quando o pacote foi montado sem o bridge.
    let whatsapp: (any WhatsAppLine)?
    /// O CLI do skills.sh, por onde o usuário procura, instala e remove skills.
    let skillsCLI: SkillsCLI
    /// Quem roda as consultas aos bancos (somente leitura); `nil` quando o pacote foi montado sem o conector.
    let databaseRunner: (any DatabaseQuerying)?
    /// Onde ficam as chaves das APIs: no app, o Keychain; nos testes, memória.
    let secrets: any SecretStore
    /// Quem faz as chamadas às rotas de API.
    let apiCaller: any ApiCalling
    /// Quem fala com os servidores dos conectores, e quem entra neles com a conta do usuário.
    let mcp: any McpCalling
    let connectorAuthorizer: any ConnectorAuthorizing
    /// `ConnectorLimits.setupTimeout`; os testes encurtam.
    let connectorSetupTimeout: TimeInterval
    let calendar: Calendar

    var agents: [Agent] = []
    /// As skills do skills.sh instaladas, em ordem de nome. O texto de cada uma fica no banco.
    var packs: [SkillPack] = []
    /// O CLI está instalando ou removendo: um pedido por vez na pasta dele.
    var skillsBusy = false
    /// As APIs cadastradas, em ordem de nome, com as rotas.
    var apiServices: [ApiService] = []
    /// Os conectores cadastrados, em ordem de nome, com as ferramentas.
    var connectors: [Connector] = []
    /// Os logins de conector que esperam o navegador.
    var connectorLogins: [String: (id: UUID, task: Task<Void, Never>, cancel: @Sendable () -> Void)] = [:]
    /// O login de cada conector que está sendo renovado agora.
    var connectorRefreshes: [String: Task<ConnectorCredential, any Error>] = [:]
    /// Os aprendizados da equipe, do mais novo para o mais antigo.
    /// Os aprendizados da equipe, prontos para a busca dos turnos.
    var lessonIndex = LessonIndex()
    /// Os mesmos, do mais novo para o mais antigo, para a tela.
    var lessons: [Lesson] { lessonIndex.lessons }
    var manual = CompanyManual.empty
    var shiftIsOn = false
    /// O horário em que o expediente liga sozinho, e a tarefa que dorme até ele.
    var shiftStart: ShiftStart?
    var shiftStartTask: Task<Void, Never>?
    /// O Órbita aprova sozinho o que quem propôs recomenda (`Company+Automatic.swift`).
    var approvesRecommended = false

    /// Quem está num turno. O `id` deixa o turno que terminou saber se ainda é o dono da vez.
    var workers: [AgentID: (id: UUID, task: Task<Void, Never>)] = [:]
    /// As pendências que o turno em andamento de cada agente leva, com o `id` do trabalhador que o
    /// roda: é por elas que o Parar sabe se o turno é da conversa que o usuário interrompeu.
    var turnPendings: [AgentID: (worker: UUID, ids: Set<UUID>)] = [:]
    /// Quem recebeu pendência enquanto trabalhava: olha de novo antes de parar.
    var rewake: Set<AgentID> = []
    /// A vez dos turnos com ferramentas, por ordem de chegada. O agente a pega antes de o turno ser
    /// montado: o provedor roda `ClaudeCodeProvider.toolConcurrency` execuções ao mesmo tempo, e um
    /// turno montado antes de esperar rodaria sem o que os colegas escreveram enquanto ele estava na fila.
    /// É a mesma fila para todas as órbitas.
    nonisolated let toolTurns: ClaudeCodeSlots
    /// As preferências do app inteiro ("Nunca ler", a privacidade), no banco da órbita original.
    let sharedSettings: SettingsStore
    /// Cuida do Claude Code e dos limites do plano; as outras órbitas seguem (`followClaudeCode`).
    let leadsClaudeCode: Bool
    /// Chamado depois de cada leitura do Claude Code ou dos limites, para as outras órbitas.
    var tellFollowers: (@Sendable () async -> Void)?
    /// A órbita desta empresa; `nil` numa empresa montada sozinha.
    private(set) var orbit: Orbit?
    /// Quem espera a vez agora, com o bilhete dele na fila: é por ele que a fala do usuário o passa
    /// para a frente. Aparece como "na fila", e não como trabalhando.
    var queued: [AgentID: UUID] = [:]
    /// O motivo da falha do último turno de cada agente; sai no próximo turno que der certo.
    var failures: [AgentID: String] = [:]
    /// A resposta do Lume em andamento.
    var lumeWork: (id: UUID, task: Task<Void, Never>)?
    /// Quantas respostas do Lume pediram algo à equipe desde a última fala do usuário.
    var lumeAsked = 0
    /// As conversas pausadas pela trava: as pendências delas esperam o usuário destravar.
    var paused: Set<UUID> = []
    /// O plano do Claude Code esgotou: os turnos esperam até a hora da volta, e a tarefa acorda todos.
    var planWait: (until: Date, task: Task<Void, Never>)?
    /// A conferência dos PRs abertos em andamento.
    var pullRequestCheck: Task<Void, Never>?
    /// O deploy de cada PR que teve merge pelo Órbita e ainda roda, pelo endereço do PR.
    var deployWatches: [String: Task<Void, Never>] = [:]
    let sleep: @Sendable (Duration) async throws -> Void
    /// As conversas em "Nunca ler": nada delas é guardado, seja quem for que escute.
    var neverRead: [ListenedChat] = []
    var whatsappPump: Task<Void, Never>?
    /// As conversas do WhatsApp com mensagem esperando a conversa parar, desde quando.
    var chatWaits: [ContactID: (first: Date, id: UUID, task: Task<Void, Never>)] = [:]
    var storedSinceCapCheck = 0
    /// A tarefa que dorme até a próxima rotina de cada agente, com o horário de que ela partiu.
    var routines: [AgentID: (source: String, task: Task<Void, Never>)] = [:]
    var housekeeping: Task<Void, Never>?
    /// A ronda que retoma as demandas paradas (`Company+Resume.swift`).
    var resumeRound: Task<Void, Never>?
    /// As demandas paradas de que a conversa já foi avisada que o Órbita deixou de chamar.
    var resumesEnded: Set<UUID> = []

    private var subscribers: [UUID: AsyncStream<CompanyUpdate>.Continuation] = [:]
    private var isChanging = false
    private var waitingToChange: [CheckedContinuation<Void, Never>] = []

    public init(
        database: OrbitaDatabase, provider: any LLMProvider, claudeCode: (any ClaudeCodeAccessing)? = nil,
        kaggle: (any KaggleAccessing)? = nil, terminal: any TerminalLauncher = SystemTerminal(), planUsage: (any PlanUsageFetching)? = nil,
        calendar: Calendar = .current, prompts: CompanyPrompts = .bundled, codeTools: CodeTools = .system,
        whatsapp: (any WhatsAppLine)? = nil, skills: SkillsCLI? = nil, databases: (any DatabaseQuerying)? = nil,
        secrets: (any SecretStore)? = nil, apis: (any ApiCalling)? = nil,
        mcp: (any McpCalling)? = nil, connectorAuthorizer: (any ConnectorAuthorizing)? = nil,
        connectorSetupTimeout: TimeInterval = ConnectorLimits.setupTimeout,
        share: CompanyShare? = nil, toolTurns: ClaudeCodeSlots? = nil,
        now: @escaping @Sendable () -> Date = { Date() },
        schedulerSleep: (@Sendable (Duration) async throws -> Void)? = nil
    ) {
        self.database = database
        self.provider = provider
        self.claudeCode = claudeCode
        self.kaggle = kaggle
        self.terminal = terminal
        self.now = now
        self.whatsapp = whatsapp
        // Sem o CLI (testes e prévias), nada busca nem instala: o que já está no banco segue valendo.
        skillsCLI = skills ?? SkillsCLI(
            runner: codeTools.runner, npx: nil,
            folder: FileManager.default.temporaryDirectory.appendingPathComponent("orbita-skills-\(UUID().uuidString)", isDirectory: true)
        )
        databaseRunner = databases
        // Sem o Keychain e sem a rede (testes e prévias), as chaves ficam na memória e nenhuma chamada sai.
        self.secrets = secrets ?? InMemorySecretStore()
        apiCaller = apis ?? NoApiCalls()
        self.mcp = mcp ?? NoConnectors()
        self.connectorAuthorizer = connectorAuthorizer ?? NoConnectors()
        self.connectorSetupTimeout = connectorSetupTimeout
        self.calendar = calendar
        self.toolTurns = share?.toolTurns ?? toolTurns ?? ClaudeCodeSlots(capacity: ClaudeCodeProvider.toolConcurrency)
        sharedSettings = share?.settings ?? database.settings
        leadsClaudeCode = share?.leadsClaudeCode ?? true
        self.codeTools = codeTools
        workspaces = CodeWorkspace(tools: codeTools, folderTag: share?.folderTag)
        pullRequests = PullRequestService(tools: codeTools)
        sleep = schedulerSleep ?? { try await Task.sleep(for: $0) }
        plan = PlanUsageMonitor(settings: database.settings, source: planUsage, now: now, sleep: schedulerSleep)
        meter = UsageMeter(store: database.usage, calendar: calendar, now: now)
        assembler = TurnAssembler(prompts: prompts, calendar: calendar)
    }

    // MARK: Subida

    /// Lê a empresa do banco e acorda quem ficou com pendência de antes (o Helper reiniciou no
    /// meio de um turno, ou o expediente estava ligado).
    public func start() async throws {
        await beginChange()
        defer { endChange() }
        agents = try await database.agents.all()
        packs = try await database.skillPacks.all()
        apiServices = try await database.apiServices.all()
        connectors = try await database.connectors.all()
        lessonIndex = LessonIndex(try await database.lessons.all())
        if let text = try await database.settings.value(for: Self.manualKey) {
            manual = (try? OrbitaJSON.decode(CompanyManual.self, from: text)) ?? .empty
        }
        shiftIsOn = try await database.settings.value(for: Self.shiftKey) == "1"
        try await loadShiftStart()
        approvesRecommended = try await database.settings.value(for: Self.approvesRecommendedKey) == "1"
        paused = Set(try await database.conversations.paused())
        let limit = now().addingTimeInterval(-Double(Self.retentionDays) * 86_400)
        try? await database.pendings.prune(before: limit)
        try? await database.turns.prune(before: limit)
        await startClaudeCode()
        await startKaggle()
        await startOutside()
        await resumeDeploys()
        await wakeWaiting()
        scheduleShiftStart()
        startResumeRound()
    }

    /// Encerra o que está em andamento. As pendências ficam no banco para a próxima subida.
    public func stop() async {
        await plan.stop()
        shiftStartTask?.cancel()
        shiftStartTask = nil
        resumeRound?.cancel()
        resumeRound = nil
        workers.values.forEach { $0.task.cancel() }
        workers.removeAll()
        turnPendings.removeAll()
        lumeWork?.task.cancel()
        lumeWork = nil
        planWait?.task.cancel()
        planWait = nil
        pullRequestCheck?.cancel()
        pullRequestCheck = nil
        deployWatches.values.forEach { $0.cancel() }
        deployWatches.removeAll()
        connectorLogins.keys.forEach(dropConnectorLogin)
        connectorRefreshes.removeAll()
        await stopOutside()
        subscribers.values.forEach { $0.finish() }
        subscribers.removeAll()
    }

    // MARK: A órbita

    /// O nome e a descrição da órbita, que entram nos prompts. O turno em andamento segue com os de antes.
    public func setOrbit(_ orbit: Orbit) {
        self.orbit = orbit
    }

    func setFollowers(_ tell: @escaping @Sendable () async -> Void) {
        tellFollowers = tell
    }

    /// A órbita vai ser apagada: ninguém mais trabalha, as pastas de trabalho do código vão para o
    /// Lixo (as branches ficam nos repositórios) e as chaves saem do Keychain.
    func leave() async {
        await beginChange()
        defer { endChange() }
        await stop()
        for agent in agents { await endGrants(of: agent) }
        let accounts = apiServices.map(\.keychainAccount) + connectors.map(\.keychainAccount)
        // Sem cadastro, um login de conector que ainda terminasse não seria guardado.
        apiServices = []
        connectors = []
        for account in accounts { try? secrets.setSecret(nil, for: account) }
    }

    // MARK: Uma mudança por vez

    /// O actor solta a vez a cada `await`: sem esta fila, dois pedidos (ou um pedido e o fim de um
    /// turno) se cruzariam no meio de uma gravação.
    func beginChange() async {
        guard isChanging else {
            isChanging = true
            return
        }
        await withCheckedContinuation { waitingToChange.append($0) }
    }

    func endChange() {
        if waitingToChange.isEmpty {
            isChanging = false
        } else {
            waitingToChange.removeFirst().resume()
        }
    }

    // MARK: Telas

    public func updates() -> AsyncStream<CompanyUpdate> {
        let id = UUID()
        let (stream, continuation) = AsyncStream.makeStream(of: CompanyUpdate.self, bufferingPolicy: .bufferingNewest(100))
        subscribers[id] = continuation
        continuation.onTermination = { [weak self] _ in
            Task { await self?.removeSubscriber(id) }
        }
        return stream
    }

    private func removeSubscriber(_ id: UUID) {
        subscribers.removeValue(forKey: id)
    }

    func broadcast(_ update: CompanyUpdate) {
        for continuation in subscribers.values { continuation.yield(update) }
    }

    func broadcastSnapshot() async {
        guard !subscribers.isEmpty else { return }
        broadcast(.snapshot(await snapshot()))
    }

    func broadcastConversation(_ id: UUID) async {
        guard !subscribers.isEmpty, let detail = try? await detail(of: id) else { return }
        broadcast(.conversation(detail))
    }

    public func snapshot() async -> CompanySnapshot {
        let waiting = (try? await database.pendings.waiting()) ?? []
        // Quem escreveu cada menção que espera, para o retrato dizer quem chamou quem.
        let mentioned = waiting.compactMap { pending -> UUID? in
            if case .mention(_, let message) = pending.reason { message } else { nil }
        }
        let authors = mentioned.isEmpty ? [:] : ((try? await database.conversations.authors(of: mentioned)) ?? [:])
        let last = (try? await database.conversations.lastMessages()) ?? [:]
        let conversations = ((try? await database.conversations.all()) ?? []).map { conversation in
            let message = last[conversation.id]
            return ConversationSummary(
                conversation: conversation, lastAuthor: message?.author,
                lastText: message.map { PromptText.oneLine($0.text, limit: 120) }
            )
        }
        let proposals = (try? await database.proposals.pending()) ?? []
        let demands = (try? await database.demands.open()) ?? []
        // Daqui para baixo, nenhum `await`: quem trabalha e se o Lume responde saem do mesmo instante.
        // Lidos em momentos diferentes, o retrato podia dizer que ninguém trabalha bem na hora em que
        // o Lume passa o pedido a um agente.
        var held: [AgentID: Int] = [:]
        for pending in waiting where !isEligible(pending) {
            held[pending.agent, default: 0] += 1
        }
        var activity: [AgentID: AgentActivity] = [:]
        for agent in agents {
            if workers[agent.id] != nil {
                activity[agent.id] = queued[agent.id] == nil ? .working : .queued
            } else if let reason = failures[agent.id] {
                activity[agent.id] = .failing(reason)
            } else if let count = held[agent.id] {
                activity[agent.id] = .holding(count)
            } else {
                activity[agent.id] = .idle
            }
        }
        return CompanySnapshot(
            agents: agents, activity: activity, shiftIsOn: shiftIsOn, shiftStart: shiftStart?.cron, conversations: conversations,
            proposals: proposals, demands: demands,
            lumeIsThinking: lumeWork != nil, planPausedUntil: planWait.flatMap { $0.until > now() ? $0.until : nil },
            calls: calls(in: waiting, authors: authors), approvesRecommended: approvesRecommended
        )
    }

    /// Quem está num turno porque um colega o chamou: tem trabalhador e uma menção de outro
    /// agente que ainda espera (a pendência só é consumida depois de o turno gravar tudo). A
    /// chamada do usuário não entra: o sinal é entre planetas. `authors` diz quem escreveu cada menção.
    private func calls(in waiting: [Pending], authors: [UUID: Author]) -> [AgentCall] {
        var calls: [AgentCall] = []
        for pending in waiting where workers[pending.agent] != nil && isEligible(pending) {
            guard case .mention(let conversation, let message) = pending.reason,
                  case .agent(let from)? = authors[message], from != pending.agent,
                  agents.contains(where: { $0.id == from }) else { continue }
            let call = AgentCall(from: from, to: pending.agent, conversation: conversation)
            if !calls.contains(call) { calls.append(call) }
        }
        return calls
    }

    /// Quem está num turno por causa desta conversa: tem trabalhador e uma pendência dela que
    /// ainda espera. A pendência só é consumida depois de o turno gravar tudo.
    func workingAgents(in conversation: UUID) async -> [AgentID] {
        let waiting = ((try? await database.pendings.waiting()) ?? []).filter { $0.conversationID == conversation && isEligible($0) }
        return agents.map(\.id).filter { id in workers[id] != nil && waiting.contains { $0.agent == id } }
    }

    func detail(of id: UUID) async throws -> ConversationDetail? {
        guard let conversation = try await database.conversations.get(id) else { return nil }
        return try await detail(of: conversation)
    }

    func detail(of conversation: Conversation) async throws -> ConversationDetail {
        // Antes de ler o banco: quem responde só deixa de "responder" depois de gravar tudo, então
        // um "não está respondendo" lido aqui garante que as mensagens lidas depois estão inteiras.
        var working: [AgentID] = []
        var isThinking = false
        switch conversation.kind {
        case .lume:
            // Quem atende um pedido do Lume aparece aqui: é nesta conversa que a resposta chega.
            let asked = await askedByLume()
            working = agents.map(\.id).filter { workers[$0] != nil && asked.contains($0) }
            isThinking = lumeWork != nil || !working.isEmpty
        case .direct, .team:
            working = await workingAgents(in: conversation.id)
            isThinking = !working.isEmpty
        }
        let messages = try await database.conversations.messages(of: conversation.id, limit: ConversationDetail.messageLimit)
        let proposals = try await database.proposals.all(of: conversation.id)
        var demand: Demand?
        if let id = conversation.demandID { demand = try await database.demands.get(id) }
        return ConversationDetail(
            conversation: conversation, messages: messages, proposals: proposals, isThinking: isThinking,
            working: working, demand: demand
        )
    }

    // MARK: Pedidos

    public func handle(_ request: CompanyRequest) async -> CompanyResponse {
        let changes = Self.changesCompany(request)
        if changes { await beginChange() }
        defer { if changes { endChange() } }
        do {
            return try await respond(to: request)
        } catch {
            Self.log.error("Pedido falhou: \(String(describing: type(of: error)), privacy: .public)")
            return .failure(message: Self.text(of: error))
        }
    }

    private static func changesCompany(_ request: CompanyRequest) -> Bool {
        switch request {
        case .setShift, .setShiftStart, .setApprovesRecommended, .send, .clearLumeConversation, .answerProposal, .updateAgent, .deleteAgent, .updateManual,
             .openConversation, .resumeConversation, .stopConversation, .createDemand, .updateDemand, .refreshPullRequest, .mergePullRequest,
             .openDirectConversation, .renameConversation, .deleteConversation,
             .whatsappDisconnect, .setNeverRead, .setPrivacy:
            true
        default:
            false
        }
    }

    private func respond(to request: CompanyRequest) async throws -> CompanyResponse {
        switch request {
        case .snapshot:
            return .snapshot(await snapshot())
        case .setShift(let isOn):
            return try await setShift(isOn)
        case .setShiftStart(let cron):
            return try await setShiftStart(cron)
        case .setApprovesRecommended(let isOn):
            return try await setApprovesRecommended(isOn)
        case .lumeConversation:
            return .conversation(try await detail(of: try await database.conversations.open(.lume, now: now())))
        case .directConversation(let agent):
            guard agents.contains(where: { $0.id == agent }) else { return .failure(message: Self.unknownAgent) }
            let existed = try await database.conversations.all().contains { $0.agent == agent }
            let conversation = try await database.conversations.open(.direct(agent), now: now())
            if !existed { await broadcastSnapshot() }
            return .conversation(try await detail(of: conversation))
        case .openDirectConversation(let agent, let text, let images, let files):
            return try await openDirectConversation(with: agent, text: text, images: images, files: files)
        case .renameConversation(let id, let title):
            return try await renameConversation(id, to: title)
        case .deleteConversation(let id):
            return try await deleteConversation(id)
        case .conversation(let id):
            guard let detail = try await detail(of: id) else { return .failure(message: Self.unknownConversation) }
            return .conversation(detail)
        case .send(let conversation, let text, let images, let files):
            return try await send(text, images: images, files: files, to: conversation)
        case .image(let id):
            return imageResponse(id)
        case .openConversation(let topic, let text):
            return try await openConversation(topic: topic, text: text)
        case .resumeConversation(let id):
            return try await resumeConversation(id)
        case .stopConversation(let id):
            return try await stopConversation(id)
        case .demands:
            // Quem abre o quadro vê os PRs como estão: a conferência corre depois da resposta.
            refreshOpenPullRequests()
            return .demands(try await database.demands.recent(limit: Self.demandListLimit))
        case .createDemand(let draft):
            return try await createDemand(draft)
        case .updateDemand(let id, let change):
            return try await updateDemand(id, change)
        case .refreshPullRequest(let id):
            return try await refreshPullRequest(id)
        case .pullRequestReview(let demand, let url):
            return try await reviewPullRequest(demand: demand, url: url)
        case .mergePullRequest(let demand, let order):
            return try await mergePullRequest(demand: demand, order)
        case .proposals:
            return .proposals(try await database.proposals.recent(limit: Self.proposalListLimit))
        case .clearLumeConversation:
            return try await clearLumeConversation()
        case .answerProposal(let id, let answer):
            return try await answerProposal(id, with: answer)
        case .updateAgent(let agent):
            return try await updateAgent(agent)
        case .deleteAgent(let id):
            return try await deleteAgent(id)
        case .manual:
            return .manual(manual)
        case .updateManual(let text):
            return try await updateManual(text)
        case .usage:
            return .usage(await usageReport())
        case .claudeCodeStatus, .refreshClaudeCode, .confirmClaudeCodeAuth, .claudeCodeLogin, .setClaudeCodeReserve,
             .planUsageStatus, .planUsageConnect, .planUsageDisconnect, .planUsageRefresh, .setPlanUsagePreferences:
            return try await respondToClaudeCode(request)
        case .kaggleStatus, .setKaggle, .selectEngine, .checkKaggle, .removeKaggle:
            return try await respondToKaggle(request)
        case .whatsappStatus, .whatsappConnect, .whatsappDisconnect, .listChats, .neverRead, .setNeverRead,
             .privacy, .setPrivacy, .transcription:
            return try await respondToWhatsApp(request)
        case .skills, .searchSkills, .installSkill, .updateSkill, .removeSkill, .skillText:
            return try await respondToSkills(request)
        case .apis, .saveApi, .removeApi:
            return try await respondToApis(request)
        case .connectors, .saveConnector, .removeConnector, .connectConnector, .refreshConnector, .cancelConnectorLogin:
            return try await respondToConnectors(request)
        case .lessons, .saveLesson, .removeLesson:
            return try await respondToLessons(request)
        }
    }

    /// Quantas propostas, respondidas ou não, a tela Propostas recebe.
    static let proposalListLimit = 100

    static let unknownAgent = "Esse agente não existe mais."
    static let unknownConversation = "Essa conversa não existe mais."

    static func text(of error: any Error) -> String {
        (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
    }

    // MARK: Expediente e manual

    func isEligible(_ pending: Pending) -> Bool {
        (shiftIsOn || pending.isDirect) && !paused.contains(pending.conversationID)
    }

    private func updateManual(_ text: String) async throws -> CompanyResponse {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count <= CompanyManual.maxText else {
            return .failure(message: "O manual passa de \(UsageMeter.grouped(CompanyManual.maxText)) caracteres.")
        }
        try await setManual(trimmed)
        return .manual(manual)
    }

    /// Grava o manual e fecha as propostas de mudá-lo que ainda esperavam: elas partiam do texto antigo.
    func setManual(_ text: String, keeping proposal: UUID? = nil) async throws {
        guard text != manual.text else { return }
        let updated = CompanyManual(text: text, updatedAt: now())
        try await database.settings.set(try OrbitaJSON.encodeString(updated), for: Self.manualKey)
        manual = updated
        await expireProposals(note: "O manual mudou depois desta proposta.", keeping: proposal) { proposal in
            if case .editManual = proposal.kind { return true }
            return false
        }
    }

    // MARK: Agentes

    /// As regras da ficha, com as skills instaladas de agora.
    func issues(in agent: Agent, mode: AgentValidator.Mode) -> [AgentIssue] {
        validator.validate(agent, existing: agents, mode: mode, installed: Set(packs.map(\.name)))
    }

    func agent(named name: String) -> Agent? {
        let handle = AgentID(planet: name.trimmingCharacters(in: CharacterSet(charactersIn: "@ \n\t"))).rawValue
        return agents.first { $0.handle == handle } ?? agents.first { $0.id.rawValue == handle }
    }

    /// A ficha editada na tela. Criar é só pelo Lume, com proposta aprovada.
    private func updateAgent(_ incoming: Agent) async throws -> CompanyResponse {
        guard let current = agents.first(where: { $0.id == incoming.id }) else { return .failure(message: Self.unknownAgent) }
        guard incoming.version == current.version else {
            return .failure(message: "A ficha de \(current.planet) mudou enquanto você editava. Abra de novo.")
        }
        var edited = incoming
        edited.planet = incoming.planet.trimmingCharacters(in: .whitespacesAndNewlines)
        edited.role = incoming.role.trimmingCharacters(in: .whitespacesAndNewlines)
        edited.context = incoming.context.trimmingCharacters(in: .whitespacesAndNewlines)
        edited.memory = incoming.memory.trimmingCharacters(in: .whitespacesAndNewlines)
        if let routine = edited.routine?.trimmingCharacters(in: .whitespaces) {
            edited.routine = routine.isEmpty ? nil : routine
        }
        edited.packs = AgentDraft.normalized(incoming.packs)
        // Uma habilidade que sai leva junto o que só ela usa.
        if !edited.skills.contains(.readWhatsApp) { edited.listen = [] }
        if !edited.skills.contains(.code) { edited.repositories = [] }
        if !edited.skills.contains(.database) { edited.databases = [] }
        if !edited.skills.contains(.api) { edited.apis = [] }
        edited.apis.sort()
        if !edited.skills.contains(.connectors) { edited.connectors = [] }
        edited.connectors.sort { $0.name < $1.name }
        edited.databases = edited.databases.map {
            AgentDatabase(
                name: $0.name.trimmingCharacters(in: .whitespacesAndNewlines), envFile: $0.envFile,
                host: $0.host.trimmingCharacters(in: .whitespacesAndNewlines)
            )
        }
        edited.createdAt = current.createdAt
        guard edited != current else { return .snapshot(await snapshot()) }

        let issues = issues(in: edited, mode: .update)
        guard issues.isEmpty else { return .invalid(issues) }
        if let issue = await repositoryProblem(in: edited, from: current) { return .invalid([issue]) }
        if let issue = databaseProblem(in: edited, from: current) { return .invalid([issue]) }
        if let issue = apiProblem(in: edited, from: current) { return .invalid([issue]) }
        if let issue = connectorProblem(in: edited, from: current) { return .invalid([issue]) }
        try await store(edited, replacing: current)
        let snapshot = await snapshot()
        broadcast(.snapshot(snapshot))
        return .snapshot(snapshot)
    }

    /// Grava uma ficha mudada pelo usuário (na tela ou aprovando uma proposta): a versão sobe, e as
    /// propostas de mudar esse agente que ainda esperavam expiram, porque partiam da ficha antiga.
    func store(_ agent: Agent, replacing current: Agent, keeping proposal: UUID? = nil) async throws {
        var edited = agent
        edited.version = current.version + 1
        edited.updatedAt = now()
        try await database.agents.upsert(edited)
        if let index = agents.firstIndex(where: { $0.id == edited.id }) { agents[index] = edited }
        await refreshOutside()
        await expireProposals(note: "A ficha mudou depois desta proposta.", keeping: proposal) {
            Self.changesAgent($0.kind) == edited.id
        }
    }

    private func deleteAgent(_ id: AgentID) async throws -> CompanyResponse {
        guard let agent = agents.first(where: { $0.id == id }) else { return .failure(message: Self.unknownAgent) }
        let owedLume = await askedByLume().contains(id)
        workers.removeValue(forKey: id)?.task.cancel()
        turnPendings[id] = nil
        rewake.remove(id)
        failures[id] = nil
        try await database.agents.delete(id)
        await sweepImages()
        agents.removeAll { $0.id == id }
        await refreshOutside()
        await expireProposals(note: "\(agent.planet) saiu da equipe.") { proposal in
            proposal.author == .agent(id) || Self.changesAgent(proposal.kind) == id
        }
        await endGrants(of: agent)
        await releaseReviews(of: agent)
        await releaseDemands(of: agent)
        if owedLume { await lumeLost("\(agent.planet) saiu da equipe antes de responder ao pedido do Lume.") }
        let snapshot = await snapshot()
        broadcast(.snapshot(snapshot))
        return .snapshot(snapshot)
    }

    // MARK: Conversas

    /// O que impede a mensagem do usuário de sair; `nil` se ela pode.
    private static func messageProblem(_ trimmed: String, images: [Data], files: [MessageFile]) -> String? {
        if trimmed.isEmpty && images.isEmpty && files.isEmpty { return "Escreva a mensagem." }
        if trimmed.count > ConversationMessage.maxText {
            return "A mensagem passa de \(UsageMeter.grouped(ConversationMessage.maxText)) caracteres."
        }
        if images.count > OrbitaImage.perMessage { return "Uma mensagem leva no máximo \(OrbitaImage.perMessage) imagens." }
        if files.count > OrbitaFile.perMessage { return "Uma mensagem leva no máximo \(OrbitaFile.perMessage) arquivos." }
        return nil
    }

    /// Os arquivos que a tela mandou, conferidos de novo: é o Helper quem garante o formato.
    private static func checkedFiles(_ files: [MessageFile]) -> Result<[MessageFile], FileProblem> {
        Result { try files.map { try $0.checked() } }.mapError { $0 as? FileProblem ?? .notText }
    }

    private func send(
        _ text: String, images uploads: [Data] = [], files sent: [MessageFile] = [], to id: UUID
    ) async throws -> CompanyResponse {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if let problem = Self.messageProblem(trimmed, images: uploads, files: sent) { return .failure(message: problem) }
        let files: [MessageFile]
        switch Self.checkedFiles(sent) {
        case .success(let checked): files = checked
        case .failure(let problem): return .failure(message: problem.text)
        }
        guard let conversation = try await database.conversations.get(id) else { return .failure(message: Self.unknownConversation) }
        if case .direct(let agent) = conversation.kind, !agents.contains(where: { $0.id == agent }) {
            return .failure(message: Self.unknownAgent)
        }
        let images: [UUID]
        do {
            images = try await saveUserImages(uploads)
        } catch let problem as ImageProblem {
            return .failure(message: problem.text)
        }
        do {
            switch conversation.kind {
            case .lume:
                try await post(trimmed, by: .user, in: conversation, images: images, files: files)
                startLume(in: conversation)
            case .direct(let agent):
                let message = try await post(trimmed, by: .user, in: conversation, images: images, files: files)
                try await database.pendings.insert(
                    Pending(agent: agent, reason: .directMessage(conversation: id, message: message.id), createdAt: message.createdAt)
                )
                wake(agent)
            case .team:
                try await userSpoke(trimmed, in: conversation, images: images, files: files)
            }
            database.images.settle(images)
        } catch {
            // A mensagem pode ter sido gravada antes do erro: a faxina tira só a imagem que ninguém cita.
            database.images.settle(images)
            await sweepImages()
            throw error
        }
        await broadcastSnapshot()
        guard let detail = try await detail(of: id) else { return .failure(message: Self.unknownConversation) }
        broadcast(.conversation(detail))
        return .conversation(detail)
    }

    /// Uma conversa direta de assunto, que nasce com a primeira mensagem do usuário: sem ela, a
    /// lista não guarda conversa vazia. O título vem na primeira resposta do agente.
    private func openDirectConversation(
        with agent: AgentID, text: String, images: [Data], files: [MessageFile]
    ) async throws -> CompanyResponse {
        guard agents.contains(where: { $0.id == agent }) else { return .failure(message: Self.unknownAgent) }
        if let problem = Self.messageProblem(text.trimmingCharacters(in: .whitespacesAndNewlines), images: images, files: files) {
            return .failure(message: problem)
        }
        if case .failure(let problem) = Self.checkedFiles(files) { return .failure(message: problem.text) }
        let created = try await database.conversations.create(Conversation(kind: .direct(agent), createdAt: now(), isGeneral: false))
        let response: CompanyResponse
        do {
            response = try await send(text, images: images, files: files, to: created.id)
        } catch {
            _ = try? await database.conversations.remove(created.id, keeping: false)
            throw error
        }
        if case .failure = response { _ = try? await database.conversations.remove(created.id, keeping: false) }
        return response
    }

    /// O título que o usuário dá a uma conversa direta. Vazio tira o título, e a conversa de
    /// assunto volta a esperar o do agente.
    private func renameConversation(_ id: UUID, to raw: String) async throws -> CompanyResponse {
        guard let conversation = try await database.conversations.get(id) else { return .failure(message: Self.unknownConversation) }
        guard conversation.agent != nil else { return .failure(message: "Só a conversa direta com um agente tem título.") }
        let title = Conversation.normalizedTitle(raw)
        guard title.count <= Conversation.maxTitle else {
            return .failure(message: "O título passa de \(Conversation.maxTitle) caracteres.")
        }
        let wanted = title.isEmpty ? nil : title
        if wanted != conversation.title { try await database.conversations.setTitle(wanted, of: id) }
        await broadcastSnapshot()
        guard let detail = try await detail(of: id) else { return .failure(message: Self.unknownConversation) }
        broadcast(.conversation(detail))
        return .conversation(detail)
    }

    /// Exclui uma conversa direta de assunto, com as mensagens, as propostas e o que esperava por
    /// ela. A Geral só esvazia: é para ela que vão o Lume, o WhatsApp e a rotina, e o que ainda vai
    /// chegar do WhatsApp e da rotina continua. Com o agente respondendo ali, espera a resposta.
    private func deleteConversation(_ id: UUID) async throws -> CompanyResponse {
        guard let conversation = try await database.conversations.get(id) else { return .failure(message: Self.unknownConversation) }
        guard let agentID = conversation.agent else { return .failure(message: "Só a conversa direta com um agente sai por aqui.") }
        let planet = agents.first { $0.id == agentID }?.planet ?? agentID.rawValue
        guard await workingAgents(in: id).isEmpty else {
            return .failure(message: "\(planet) está respondendo nesta conversa: tente de novo quando a resposta chegar.")
        }
        let removed = try await database.conversations.remove(id, keeping: conversation.isGeneral)
        paused.remove(id)
        await sweepImages()
        if removed.contains(where: \.isLumeRequest) {
            await lumeLost("A conversa Geral de \(planet) foi limpa antes da resposta ao pedido do Lume.")
        }
        if conversation.isGeneral { await broadcastConversation(id) }
        let snapshot = await snapshot()
        broadcast(.snapshot(snapshot))
        return .snapshot(snapshot)
    }

    /// "Nova conversa" com o Lume: apaga as mensagens e as propostas dela e cancela a resposta em andamento.
    private func clearLumeConversation() async throws -> CompanyResponse {
        lumeWork?.task.cancel()
        lumeWork = nil
        lumeAsked = 0
        let conversation = try await database.conversations.open(.lume, now: now())
        try await database.conversations.clear(conversation.id)
        await sweepImages()
        let detail = try await detail(of: conversation)
        broadcast(.conversation(detail))
        await broadcastSnapshot()
        return .conversation(detail)
    }

    /// A conversa como um turno a vê: as últimas `limit` mensagens e as propostas. Quando já há
    /// `digestStep` mensagens fora dessa janela que o resumo não cobre, vêm também elas (até
    /// `digestBatch`), para quem responde escrever o resumo novo antes de elas sumirem.
    func context(of conversation: Conversation, limit: Int) async -> TurnAssembler.ConversationContext {
        let tail = try? await database.conversations.tail(of: conversation.id, limit: limit)
        let messages = tail?.messages ?? []
        let proposals = (try? await database.proposals.all(of: conversation.id)) ?? []
        var context = TurnAssembler.ConversationContext(conversation: conversation, messages: messages, proposals: proposals)
        let outside = (tail?.total ?? messages.count) - messages.count
        let uncovered = outside - min(conversation.digest?.covered ?? 0, outside)
        guard uncovered >= Self.digestStep else { return context }
        let take = Swift.min(uncovered, Self.digestBatch)
        context.leaving = (try? await database.conversations.messages(of: conversation.id, from: outside - take, limit: take)) ?? []
        if !context.leaving.isEmpty { context.digestCovers = outside }
        return context
    }

    /// Grava o resumo que um turno escreveu para uma conversa que o pediu. O texto que passa do
    /// teto é cortado. `false`: outro turno já tinha resumido até ali, ou a conversa não existe mais.
    @discardableResult
    func storeDigest(_ text: String, covering covered: Int, of conversation: UUID, by author: Author) async -> Bool {
        var text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return false }
        if text.count > ConversationDigest.maxText { text = String(text.prefix(ConversationDigest.maxText - 1)) + "…" }
        let digest = ConversationDigest(text: text, covered: covered, by: author, updatedAt: now())
        return ((try? await database.conversations.setDigest(digest, of: conversation)) ?? nil) != nil
    }

    /// Uma mensagem escrita pelo próprio Órbita na conversa (um aviso ou uma falha).
    func notice(_ text: String, in conversation: UUID, isError: Bool = false, turn: UUID? = nil) async {
        let message = ConversationMessage(
            conversationID: conversation, author: .system, text: text, turnID: turn, isError: isError, createdAt: now()
        )
        do {
            try await database.conversations.append(message)
        } catch {
            Self.log.error("Aviso não pôde ser gravado: \(String(describing: type(of: error)), privacy: .public)")
        }
    }

    // MARK: Consumo

    func metered(account: AgentID, purpose: UsagePurpose) -> any LLMProvider {
        MeteredProvider(base: provider, meter: meter, account: account, purpose: purpose)
    }

    /// O consumo de hoje: o Lume primeiro, depois os agentes na ordem da equipe, e o que saiu pela
    /// reserva, à parte.
    private func usageReport() async -> UsageReport {
        var lines = [await meter.line(for: .lume)]
        for agent in agents {
            lines.append(await meter.line(for: agent.id))
        }
        return UsageReport(lines: lines, reserve: await meter.reserveLine(), demands: await demandSpending(), week: await weekSpending())
    }

    /// O que os turnos de cada agente da equipe gastaram nos últimos dias e, para quem revisa, em
    /// quantas demandas ele deu veredito e quantas voltaram a quem fez. Só medida. A segunda rodada
    /// de revisão só existe depois de um pedido de mudança: por isso ela conta como uma que voltou.
    private func weekSpending() async -> [UsageReport.AgentLine] {
        let since = now().addingTimeInterval(-Double(UsageReport.weekDays) * 86_400)
        let spent = (try? await database.turns.spending(since: since)) ?? [:]
        let reviews = ((try? await database.demands.reviewed()) ?? []).compactMap(\.review)
            .filter { $0.updatedAt >= since && ($0.state == .approved || $0.state == .changes) }
        return agents.map { agent in
            let line = spent[agent.id] ?? (0, 0, 0)
            let own = reviews.filter { $0.reviewer == agent.id }
            return UsageReport.AgentLine(
                account: agent.id, tokens: line.tokens, calls: line.calls, turns: line.turns,
                reviews: own.count, changes: own.filter { $0.state == .changes || $0.rounds > 1 }.count
            )
        }
    }

    /// As demandas que mais gastaram nos turnos registrados (30 dias), da maior para a menor. Só
    /// medida: nada segura um turno por causa dela.
    private func demandSpending() async -> [UsageReport.DemandLine] {
        let spent = (try? await database.turns.spending()) ?? [:]
        var lines: [UsageReport.DemandLine] = []
        for (id, line) in spent.sorted(by: { ($0.value.tokens, $0.key.uuidString) > ($1.value.tokens, $1.key.uuidString) })
            .prefix(UsageReport.maxDemands * 2) {
            // A demanda apagada (ou a de um banco de antes) fica de fora.
            guard let demand = try? await database.demands.get(id) else { continue }
            lines.append(UsageReport.DemandLine(
                demand: id, number: demand.number, title: demand.title, state: demand.state,
                tokens: line.tokens, calls: line.calls, turns: line.turns
            ))
            if lines.count == UsageReport.maxDemands { break }
        }
        return lines
    }
}
