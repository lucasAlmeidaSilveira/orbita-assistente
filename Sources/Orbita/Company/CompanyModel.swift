import AppKit
import Foundation
import Observation
import OrbitaCore

/// O estado da empresa na janela: a equipe, o expediente, as conversas abertas e a conexão com o
/// Helper. Há uma assinatura só dos avisos; as telas leem daqui. Nada aqui chama o modelo por
/// efeito de tela: só o enviar de uma mensagem.
@Observable
@MainActor
final class CompanyModel {
    enum Connection: Equatable {
        case connecting
        case connected
        case unavailable(String)
    }

    private(set) var snapshot = CompanySnapshot.empty
    private(set) var connection = Connection.connecting
    /// As conversas que a janela já abriu, como o Helper as mandou por último.
    private(set) var conversations: [UUID: ConversationDetail] = [:]
    /// A conversa com o Lume, depois de aberta.
    private(set) var lumeConversation: UUID?
    /// A conversa direta escolhida na página de cada agente, enquanto a janela está aberta. Sem
    /// escolha, vale a mais recente dele (`directChoice(for:)`).
    private(set) var directChoices: [AgentID: DirectChoice] = [:]
    /// Todas as demandas, abertas e fechadas, da mais nova para a mais antiga: a tela Demandas pede.
    private(set) var allDemands: [Demand] = []
    /// As últimas propostas, respondidas ou não: a tela Propostas pede.
    private(set) var recentProposals: [Proposal] = []
    private(set) var manual = CompanyManual.empty
    private(set) var usage = UsageReport.empty
    /// `nil` antes de o Helper dizer; `.some(nil)` enquanto ele não leu o estado do Claude Code.
    private(set) var claudeCode: ClaudeCodeStatus??
    /// O notebook do Kaggle e se ele foi escolhido no lugar do Claude; `nil` antes de o Helper dizer.
    private(set) var kaggle: KaggleStatus?
    /// A troca entre o Claude e o Kaggle está a caminho do Helper (que testa o notebook antes).
    private(set) var isSwitchingEngine = false
    /// O WhatsApp: a conexão, "Nunca ler", a privacidade e se a transcrição pode ligar.
    private(set) var whatsapp = WhatsAppStatus(state: .disconnected)
    private(set) var neverRead: [ListenedChat] = []
    private(set) var privacy = PrivacySettings()
    private(set) var transcription = TranscriptionStatus.missing
    /// As skills do skills.sh instaladas e se dá para buscar e instalar.
    private(set) var skills = SkillsState.empty
    /// As APIs cadastradas, com as rotas de cada uma.
    private(set) var apis = ApiState.empty
    /// Os conectores cadastrados, com as ferramentas de cada um.
    private(set) var connectors = ConnectorState.empty
    /// Os aprendizados da equipe, do mais novo para o mais antigo.
    private(set) var lessons: [Lesson] = []
    /// As propostas com a resposta a caminho do Helper.
    private(set) var answering: Set<UUID> = []
    /// As conversas com uma mensagem a caminho do Helper.
    private(set) var sending: Set<UUID> = []
    /// As conversas com um Parar a caminho.
    private(set) var stopping: Set<UUID> = []
    /// Os agentes com uma conversa nova a caminho do Helper.
    private(set) var startingDirect: Set<AgentID> = []
    /// A última ação que não deu certo, em frase.
    var notice: String?
    /// As imagens das mensagens que a janela já mostrou, da mais antiga para a mais nova (`imageCacheLimit`).
    @ObservationIgnored private var imageCache: [(id: UUID, image: NSImage)] = []
    static let imageCacheLimit = 60

    @ObservationIgnored let client: any CompanyClient
    @ObservationIgnored private let registerHelper: @MainActor () async -> String?
    @ObservationIgnored private let repairHelper: (@MainActor () async -> Void)?
    @ObservationIgnored private var didRepair = false
    @ObservationIgnored private let retryDelay: Duration
    @ObservationIgnored private var loop: Task<Void, Never>?
    /// Quem acompanha os limites do plano (`PlanUsageModel`) e o que roda a cada conexão.
    @ObservationIgnored private var planSinks: [UUID: AsyncStream<PlanUsageState>.Continuation] = [:]
    @ObservationIgnored private var connectHandlers: [@MainActor () async -> Void] = []
    /// Chamado a cada proposta nova e a cada conversa que a trava pausa, para as notificações.
    @ObservationIgnored var onProposal: (@MainActor (Proposal) -> Void)?
    @ObservationIgnored var onPaused: (@MainActor (Conversation) -> Void)?
    @ObservationIgnored var onDeploy: (@MainActor (DeployReport) -> Void)?

    /// A ordem em que o usuário arrumou a equipe na barra lateral (`TeamOrder`).
    private(set) var teamOrder: TeamOrder
    /// Onde a ordem fica guardada. `nil` na demonstração e nos testes: vale só enquanto o app está aberto.
    @ObservationIgnored private let orderDefaults: UserDefaults?
    @ObservationIgnored private let orderKey: String

    init(
        client: any CompanyClient,
        registerHelper: @escaping @MainActor () async -> String? = { nil },
        repairHelper: (@MainActor () async -> Void)? = nil,
        retryDelay: Duration = .seconds(2),
        orderDefaults: UserDefaults? = nil,
        orderKey: String = TeamOrder.defaultsKey
    ) {
        self.orderDefaults = orderDefaults
        self.orderKey = orderKey
        teamOrder = orderDefaults.map { TeamOrder.load(from: $0, key: orderKey) } ?? TeamOrder()
        self.client = client
        self.registerHelper = registerHelper
        self.repairHelper = repairHelper
        self.retryDelay = retryDelay
    }

    // MARK: Leitura

    /// A equipe como a tela a mostra: na ordem que o usuário arrumou na barra lateral ou, sem
    /// arrumação, na de criação. `snapshot.agents` continua na ordem de criação, que é a das
    /// vagas do céu e a dos prompts.
    var agents: [Agent] { teamOrder.sorted(snapshot.agents, by: \.id) }
    var isConnected: Bool { connection == .connected }

    /// Uma lista por agente (o consumo, por exemplo) na mesma ordem da barra lateral.
    func inTeamOrder<Item>(_ items: [Item], by id: (Item) -> AgentID) -> [Item] { teamOrder.sorted(items, by: id) }

    /// Leva o agente para a posição `index` da barra lateral. Só muda a tela: nada vai ao Helper.
    func moveAgent(_ id: AgentID, to index: Int) {
        var order = teamOrder
        order.move(id, to: index, in: agents.map(\.id))
        setTeamOrder(order)
    }

    /// Volta à ordem de criação.
    func resetTeamOrder() { setTeamOrder(TeamOrder()) }

    private func setTeamOrder(_ order: TeamOrder) {
        guard order != teamOrder else { return }
        teamOrder = order
        if let orderDefaults { order.save(to: orderDefaults, key: orderKey) }
    }

    func agent(_ id: AgentID) -> Agent? { snapshot.agent(id) }

    func activity(of id: AgentID) -> AgentActivity { snapshot.activity[id] ?? .idle }

    /// O que a página do agente mostra na aba Conversa: uma conversa direta dele ou a conversa nova,
    /// que só existe no Helper depois da primeira mensagem.
    enum DirectChoice: Hashable {
        case conversation(UUID)
        case new
    }

    /// As conversas diretas do agente, na ordem da lista: a Geral em cima, depois as de assunto, da
    /// mais recente para a mais antiga.
    func directConversations(of agent: AgentID) -> [ConversationSummary] {
        let own = snapshot.conversations.filter { $0.conversation.agent == agent }
        return own.filter(\.conversation.isGeneral) + own.filter { !$0.conversation.isGeneral }.sorted { left, right in
            left.conversation.updatedAt == right.conversation.updatedAt
                ? left.conversation.number > right.conversation.number
                : left.conversation.updatedAt > right.conversation.updatedAt
        }
    }

    /// A escolha da página do agente; sem escolha, a conversa direta dele que andou por último.
    /// `nil`: ele ainda não tem nenhuma (a Geral nasce quando a página abre).
    func directChoice(for agent: AgentID) -> DirectChoice? {
        if let chosen = directChoices[agent] { return chosen }
        let latest = snapshot.conversations.first { $0.conversation.agent == agent }
        return latest.map { .conversation($0.id) }
    }

    func choose(_ choice: DirectChoice, for agent: AgentID) {
        directChoices[agent] = choice
    }

    /// Quantas coisas esperam o usuário: as propostas e as demandas em "pede você" que não têm
    /// uma proposta esperando (essas já contam pela proposta).
    var askingCount: Int {
        let proposed = Set(snapshot.proposals.compactMap(\.demandID))
        return snapshot.proposals.count + snapshot.demands.filter { $0.state == .needsYou && !proposed.contains($0.id) }.count
    }

    /// As demandas fechadas (concluídas e descartadas), da mais nova para a mais antiga.
    var closedDemands: [Demand] { allDemands.filter { !$0.state.isOpen } }

    /// Linha de estado do cabeçalho: "4 NA EQUIPE · 1 TRABALHANDO · 2 NA FILA · 1 PEDE VOCÊ".
    var statusLine: String {
        switch connection {
        case .connecting:
            return "CONECTANDO AO HELPER"
        case .unavailable:
            return "HELPER INDISPONÍVEL"
        case .connected:
            guard !agents.isEmpty else { return "EQUIPE VAZIA · PEÇA UM AGENTE AO LUME" }
            var parts = ["\(agents.count) NA EQUIPE"]
            let working = snapshot.activity.values.filter { $0 == .working }.count
            if working > 0 { parts.append("\(working) TRABALHANDO") }
            let queued = snapshot.activity.values.filter { $0 == .queued }.count
            if queued > 0 { parts.append("\(queued) NA FILA") }
            let asking = askingCount
            if asking > 0 { parts.append(asking == 1 ? "1 PEDE VOCÊ" : "\(asking) PEDEM VOCÊ") }
            if let until = snapshot.planPausedUntil {
                parts.append("PLANO ESGOTADO · VOLTA \(Self.clock(until))")
            } else if !snapshot.shiftIsOn, parts.count == 1 {
                parts.append("SÓ O LUME E AS CONVERSAS DIRETAS RESPONDEM")
            }
            return parts.joined(separator: " · ")
        }
    }

    /// "14:30" hoje, "06/12 09:00" em outro dia.
    private static func clock(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "pt_BR")
        formatter.dateFormat = Calendar.current.isDateInToday(date) ? "HH:mm" : "dd/MM HH:mm"
        return formatter.string(from: date)
    }

    // MARK: Conexão

    /// Liga ao Helper e fica ouvindo os avisos; se a conexão cair, tenta de novo com espera crescente.
    func start() {
        guard loop == nil else { return }
        loop = Task { [weak self] in
            var attempt = 0
            while !Task.isCancelled {
                guard let self else { return }
                let connected = await self.session()
                attempt = connected ? 0 : attempt + 1
                let wait = self.retryDelay * min(1 << min(attempt, 4), 15)
                try? await Task.sleep(for: wait)
            }
        }
    }

    func stop() {
        loop?.cancel()
        loop = nil
    }

    /// Uma conexão do começo ao fim. Devolve se chegou a conectar.
    private func session() async -> Bool {
        if let problem = await registerHelper() {
            connection = .unavailable(problem)
            return false
        }
        do {
            // Assina antes de pedir o estado, para não perder mudança entre um e outro.
            let updates = try await client.subscribe()
            switch try await client.send(.snapshot) {
            case .snapshot(let fresh): snapshot = fresh
            // Esta órbita não abriu no Helper: o motivo é dele.
            case .failure(let reason): throw HelperRefusal(reason: reason)
            default: throw HelperClientError.badReply
            }
            // O manual e o Claude Code chegam antes de a janela se dizer conectada: a primeira
            // tela já sai inteira.
            await loadSide()
            connection = .connected
            didRepair = false
            for handler in connectHandlers { Task { await handler() } }
            // As conversas abertas antes da queda: o Helper pode ter andado sem a janela ver.
            for id in conversations.keys { await reload(id) }
            for await update in updates { apply(update) }
            connection = .unavailable("A conexão com o Helper caiu. Tentando de novo.")
            return true
        } catch {
            connection = .unavailable(error.localizedDescription)
            // Registrado e sem resposta: conserta o registro uma vez e tenta de novo na hora.
            if let repairHelper, !didRepair {
                didRepair = true
                await repairHelper()
                return await session()
            }
            return false
        }
    }

    /// O que não vem no estado da empresa: o manual, o Claude Code e o WhatsApp. Os limites do
    /// plano são do `PlanUsageModel`, que pergunta a cada conexão.
    private func loadSide() async {
        if case .manual(let fresh)? = try? await client.send(.manual) { manual = fresh }
        if case .claudeCode(let status)? = try? await client.send(.claudeCodeStatus) { claudeCode = .some(status) }
        if case .kaggle(let status)? = try? await client.send(.kaggleStatus) { kaggle = status }
        if case .whatsapp(let status)? = try? await client.send(.whatsappStatus) { whatsapp = status }
        if case .neverRead(let list)? = try? await client.send(.neverRead) { neverRead = list }
        if case .privacy(let settings)? = try? await client.send(.privacy) { privacy = settings }
        if case .skills(let state)? = try? await client.send(.skills) { skills = state }
        if case .apis(let state)? = try? await client.send(.apis) { apis = state }
        if case .connectors(let state)? = try? await client.send(.connectors) { connectors = state }
        if case .lessons(let list)? = try? await client.send(.lessons) { lessons = list }
    }

    private func apply(_ update: CompanyUpdate) {
        switch update {
        case .snapshot(let fresh):
            snapshot = fresh
            drop(missingFrom: fresh)
        case .conversation(let detail):
            adopt(detail)
        case .proposalAdded(let proposal):
            onProposal?(proposal)
        case .conversationPaused(let conversation):
            onPaused?(conversation)
        case .deployFinished(let report):
            onDeploy?(report)
        case .claudeCode(let status):
            claudeCode = .some(status)
        case .planUsage(let state):
            planSinks.values.forEach { $0.yield(state) }
        case .kaggle(let status):
            kaggle = status
        case .whatsapp(let status):
            whatsapp = status
        case .neverRead(let list):
            neverRead = list
        case .privacy(let settings):
            privacy = settings
        case .skills(let state):
            skills = state
        case .apis(let state):
            apis = state
        case .connectors(let state):
            connectors = state
        case .lessons(let list):
            lessons = list
        }
    }

    /// Guarda a conversa que o Helper mandou; a do Lume fica marcada.
    private func adopt(_ detail: ConversationDetail) {
        let id = detail.conversation.id
        if case .lume = detail.conversation.kind { lumeConversation = id }
        // Uma resposta de pedido pode chegar depois do aviso mais novo: a mais curta não pisa na mais longa.
        if let known = conversations[id], known.messages.count > detail.messages.count,
           known.messages.first?.id == detail.messages.first?.id, !detail.messages.isEmpty {
            return
        }
        conversations[id] = detail
    }

    /// As conversas de quem saiu da equipe saem da janela.
    private func drop(missingFrom fresh: CompanySnapshot) {
        for agent in directChoices.keys where fresh.agent(agent) == nil { directChoices[agent] = nil }
        conversations = conversations.filter { _, detail in
            guard let agent = detail.conversation.agent else { return true }
            return fresh.agent(agent) != nil
        }
    }

    // MARK: Pedidos

    /// Manda o pedido e trata o que é comum: a falha vira `notice`, o estado novo é adotado.
    @discardableResult
    private func request(_ request: CompanyRequest) async -> CompanyResponse? {
        do {
            let response = try await client.send(request)
            switch response {
            case .failure(let message): notice = message
            case .snapshot(let fresh):
                snapshot = fresh
                drop(missingFrom: fresh)
            case .conversation(let detail): adopt(detail)
            case .demands(let list): allDemands = list
            case .proposals(let list): recentProposals = list
            case .manual(let fresh): manual = fresh
            case .usage(let fresh): usage = fresh
            case .claudeCode(let status): claudeCode = .some(status)
            case .kaggle(let status): kaggle = status
            case .whatsapp(let status): whatsapp = status
            case .neverRead(let list): neverRead = list
            case .privacy(let settings): privacy = settings
            case .transcription(let status): transcription = status
            case .skills(let state): skills = state
            case .apis(let state): apis = state
            case .connectors(let state): connectors = state
            case .lessons(let list): lessons = list
            case .ok, .invalid, .chats, .planUsage, .skillListings, .skillText, .image, .pullRequestReview, .connectorLogin: break
            }
            return response
        } catch {
            notice = error.localizedDescription
            return nil
        }
    }

    func setShift(_ isOn: Bool) async {
        notice = nil
        await request(.setShift(isOn))
    }

    /// Liga ou desliga a aprovação, sem o usuário, das propostas recomendadas.
    func setApprovesRecommended(_ isOn: Bool) async {
        notice = nil
        await request(.setApprovesRecommended(isOn))
    }

    /// Marca ou tira (`nil`) o horário em que o expediente liga sozinho.
    func setShiftStart(_ cron: String?) async {
        notice = nil
        await request(.setShiftStart(cron))
    }

    /// Abre (criando na primeira vez) a conversa com o Lume. Devolve o id dela.
    @discardableResult
    func openLume() async -> UUID? {
        if case .conversation(let detail)? = await request(.lumeConversation) { return detail.conversation.id }
        return nil
    }

    @discardableResult
    func openDirect(_ agent: AgentID) async -> UUID? {
        if case .conversation(let detail)? = await request(.directConversation(agent)) { return detail.conversation.id }
        return nil
    }

    /// Abre uma conversa direta de assunto com a primeira mensagem e a escolhe na página do agente.
    /// Devolve se a mensagem foi aceita (o campo esvazia).
    @discardableResult
    func startDirect(with agent: AgentID, text: String, attachments: DraftAttachments = DraftAttachments()) async -> Bool {
        let message = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !message.isEmpty || !attachments.isEmpty, !startingDirect.contains(agent) else { return false }
        startingDirect.insert(agent)
        defer { startingDirect.remove(agent) }
        notice = nil
        guard case .conversation(let detail)? = await request(.openDirectConversation(
            agent, text: message, images: attachments.images.map(\.data), files: attachments.files.map(\.file)
        ))
        else { return false }
        directChoices[agent] = .conversation(detail.conversation.id)
        return true
    }

    /// Troca o título de uma conversa direta. Devolve se trocou.
    @discardableResult
    func rename(_ conversation: UUID, to title: String) async -> Bool {
        notice = nil
        if case .conversation? = await request(.renameConversation(conversation, title: title)) { return true }
        return false
    }

    /// Exclui uma conversa direta de assunto (a Geral só esvazia). A página do agente volta para a
    /// conversa que andou por último.
    func deleteConversation(_ conversation: Conversation) async {
        notice = nil
        guard case .snapshot? = await request(.deleteConversation(conversation.id)), let agent = conversation.agent else { return }
        guard !conversation.isGeneral else { return }
        conversations[conversation.id] = nil
        if directChoices[agent] == .conversation(conversation.id) { directChoices[agent] = nil }
    }

    func reload(_ conversation: UUID) async {
        if case .conversation(let detail)? = try? await client.send(.conversation(conversation)) {
            conversations[conversation] = detail
        }
    }

    /// Devolve se a mensagem foi aceita (o campo esvazia). Com imagem ou arquivo, o texto pode ir vazio.
    @discardableResult
    func send(_ text: String, attachments: DraftAttachments = DraftAttachments(), to conversation: UUID) async -> Bool {
        let message = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !message.isEmpty || !attachments.isEmpty, !sending.contains(conversation) else { return false }
        sending.insert(conversation)
        defer { sending.remove(conversation) }
        notice = nil
        let request = CompanyRequest.send(
            conversation: conversation, text: message, images: attachments.images.map(\.data), files: attachments.files.map(\.file)
        )
        if case .conversation? = await self.request(request) { return true }
        return false
    }

    /// "Parar": interrompe quem pensa ou escreve na conversa. O que esperava resposta ali é descartado.
    func stopReply(in conversation: UUID) async {
        guard !stopping.contains(conversation) else { return }
        stopping.insert(conversation)
        defer { stopping.remove(conversation) }
        notice = nil
        await request(.stopConversation(conversation))
    }

    /// Uma imagem de mensagem, pedida ao Helper na primeira vez. `nil`: ela não existe mais.
    func image(_ id: UUID) async -> NSImage? {
        if let index = imageCache.firstIndex(where: { $0.id == id }) {
            let entry = imageCache.remove(at: index)
            imageCache.append(entry)
            return entry.image
        }
        guard case .image(let data)? = try? await client.send(.image(id)), let image = NSImage(data: data) else { return nil }
        imageCache.removeAll { $0.id == id }
        imageCache.append((id, image))
        if imageCache.count > Self.imageCacheLimit { imageCache.removeFirst(imageCache.count - Self.imageCacheLimit) }
        return image
    }

    /// Abre uma conversa de equipe com a primeira mensagem, que chama com `@`. Devolve o id dela.
    @discardableResult
    func openConversation(topic: String, text: String) async -> UUID? {
        notice = nil
        if case .conversation(let detail)? = await request(.openConversation(topic: topic, text: text)) { return detail.conversation.id }
        return nil
    }

    /// "Continuar" numa conversa pausada pela trava.
    func resume(_ conversation: UUID) async {
        notice = nil
        await request(.resumeConversation(conversation))
    }

    func loadDemands() async {
        await request(.demands)
    }

    func loadProposals() async {
        await request(.proposals)
    }

    /// Cria a demanda. Devolve o id da conversa dela.
    @discardableResult
    func createDemand(_ draft: DemandDraft) async -> UUID? {
        notice = nil
        if case .conversation(let detail)? = await request(.createDemand(draft)) { return detail.conversation.id }
        return nil
    }

    @discardableResult
    func updateDemand(_ demand: UUID, _ change: DemandChange) async -> Bool {
        notice = nil
        if case .snapshot? = await request(.updateDemand(demand, change)) { return true }
        return false
    }

    /// Lê de novo o estado do PR da demanda no GitHub ("Conferir").
    func refreshPullRequest(_ demand: UUID) async {
        notice = nil
        await request(.refreshPullRequest(demand))
    }

    /// Lê o PR para o painel Revisar PR. A falha volta em texto, para o painel dizer no lugar.
    func reviewPullRequest(demand: UUID, url: String) async -> (review: PullRequestReview?, problem: String?) {
        do {
            switch try await client.send(.pullRequestReview(demand: demand, url: url)) {
            case .pullRequestReview(let review): return (review, nil)
            case .failure(let message): return (nil, message)
            default: return (nil, "Resposta inesperada do Helper.")
            }
        } catch {
            return (nil, error.localizedDescription)
        }
    }

    /// O merge pedido no painel. Devolve o motivo quando não deu; feito, a conversa da demanda chega
    /// com o aviso.
    func mergePullRequest(demand: UUID, _ order: PullRequestMerge) async -> String? {
        do {
            switch try await client.send(.mergePullRequest(demand: demand, order)) {
            case .conversation(let detail):
                adopt(detail)
                return nil
            case .failure(let message): return message
            default: return "Resposta inesperada do Helper."
            }
        } catch {
            return error.localizedDescription
        }
    }

    func clearLume() async {
        notice = nil
        await request(.clearLumeConversation)
    }

    func answer(_ proposal: Proposal, with answer: ProposalAnswer) async {
        guard !answering.contains(proposal.id) else { return }
        answering.insert(proposal.id)
        defer { answering.remove(proposal.id) }
        notice = nil
        await request(.answerProposal(proposal.id, answer))
    }

    /// Grava a ficha. Devolve os problemas que o Helper achou; vazio se gravou ou se a falha foi outra
    /// (que vai para `notice`).
    func update(_ agent: Agent) async -> (saved: Bool, issues: [AgentIssue]) {
        notice = nil
        switch await request(.updateAgent(agent)) {
        case .snapshot?: return (true, [])
        case .invalid(let issues)?: return (false, issues)
        default: return (false, [])
        }
    }

    @discardableResult
    func delete(_ agent: AgentID) async -> Bool {
        notice = nil
        if case .snapshot? = await request(.deleteAgent(agent)) { return true }
        return false
    }

    @discardableResult
    func saveManual(_ text: String) async -> Bool {
        notice = nil
        if case .manual? = await request(.updateManual(text)) { return true }
        return false
    }

    // MARK: WhatsApp

    func connectWhatsApp() async {
        notice = nil
        await request(.whatsappConnect)
    }

    /// Encerra a sessão e apaga as mensagens lidas.
    func disconnectWhatsApp() async {
        notice = nil
        await request(.whatsappDisconnect)
    }

    /// As conversas do WhatsApp que casam com o texto; sem texto, as mais recentes.
    func chats(matching query: String) async -> [ChatSummary] {
        if case .chats(let list)? = await request(.listChats(query: query)) { return list }
        return []
    }

    func setNeverRead(_ chats: [ListenedChat]) async {
        notice = nil
        await request(.setNeverRead(chats))
    }

    @discardableResult
    func setPrivacy(_ settings: PrivacySettings) async -> Bool {
        notice = nil
        if case .privacy? = await request(.setPrivacy(settings)) { return true }
        return false
    }

    // MARK: Skills

    /// Um pedido das skills. A falha volta em texto, para o cartão dizer no lugar onde o clique foi.
    private func skillsRequest(_ request: CompanyRequest) async -> (response: CompanyResponse?, problem: String?) {
        do {
            let response = try await client.send(request)
            if case .failure(let message) = response { return (nil, message) }
            if case .skills(let state) = response { skills = state }
            return (response, nil)
        } catch {
            return (nil, error.localizedDescription)
        }
    }

    /// Procura no skills.sh pelo CLI. Não chama o modelo.
    func searchSkills(_ query: String) async -> (listings: [SkillListing], problem: String?) {
        let result = await skillsRequest(.searchSkills(query: query))
        if case .skillListings(let listings)? = result.response { return (listings, nil) }
        return ([], result.problem)
    }

    /// Instala a skill. Devolve o motivo quando não dá.
    func installSkill(source: String, name: String) async -> String? {
        await skillsRequest(.installSkill(source: source, name: name)).problem
    }

    func updateSkill(_ name: String) async -> String? {
        await skillsRequest(.updateSkill(name)).problem
    }

    func removeSkill(_ name: String) async -> String? {
        await skillsRequest(.removeSkill(name)).problem
    }

    /// O texto de uma skill instalada, como entra no prompt.
    func skillText(_ name: String) async -> String? {
        if case .skillText(let text)? = await skillsRequest(.skillText(name)).response { return text }
        return nil
    }

    // MARK: Rotas de API

    /// Um pedido das APIs. A falha volta em texto, para o cartão dizer no lugar do clique.
    private func apiRequest(_ request: CompanyRequest) async -> String? {
        do {
            let response = try await client.send(request)
            if case .failure(let message) = response { return message }
            if case .apis(let state) = response { apis = state }
            return nil
        } catch {
            return error.localizedDescription
        }
    }

    /// Grava a API com as rotas. A chave vai ao Helper e não volta. Devolve o motivo quando não dá.
    func saveApi(_ draft: ApiServiceDraft) async -> String? {
        await apiRequest(.saveApi(draft))
    }

    func removeApi(_ name: String) async -> String? {
        await apiRequest(.removeApi(name))
    }

    // MARK: Conectores

    /// Um pedido dos conectores. A falha volta em texto, para o cartão dizer no lugar do clique.
    private func connectorRequest(_ request: CompanyRequest) async -> (response: CompanyResponse?, problem: String?) {
        do {
            let response = try await client.send(request)
            if case .failure(let message) = response { return (nil, message) }
            if case .connectors(let state) = response { connectors = state }
            return (response, nil)
        } catch {
            return (nil, error.localizedDescription)
        }
    }

    /// Grava o conector. A chave vai ao Helper e não volta. Devolve o motivo quando não dá.
    func saveConnector(_ draft: ConnectorDraft) async -> String? {
        await connectorRequest(.saveConnector(draft)).problem
    }

    /// Começa o login com a conta do usuário: devolve a página para abrir no navegador.
    func connectConnector(_ name: String) async -> (page: URL?, problem: String?) {
        let result = await connectorRequest(.connectConnector(name))
        guard case .connectorLogin(let address)? = result.response else { return (nil, result.problem) }
        // O endereço vem do servidor do conector: só uma página da web é aberta.
        guard Connector.isAddress(address), let page = URL(string: address) else {
            return (nil, "O serviço mandou entrar por um endereço que não é https.")
        }
        return (page, nil)
    }

    func refreshConnector(_ name: String) async -> String? {
        await connectorRequest(.refreshConnector(name)).problem
    }

    func cancelConnectorLogin(_ name: String) async -> String? {
        await connectorRequest(.cancelConnectorLogin(name)).problem
    }

    func removeConnector(_ name: String) async -> String? {
        await connectorRequest(.removeConnector(name)).problem
    }

    // MARK: Aprendizados

    /// Um pedido dos aprendizados. A falha volta em texto, para a tela dizer no lugar do clique.
    private func lessonRequest(_ request: CompanyRequest) async -> String? {
        do {
            let response = try await client.send(request)
            if case .failure(let message) = response { return message }
            if case .lessons(let list) = response { lessons = list }
            return nil
        } catch {
            return error.localizedDescription
        }
    }

    /// Lê os aprendizados de novo: a contagem de uso muda a cada turno e não vem por aviso.
    func refreshLessons() async {
        _ = await lessonRequest(.lessons)
    }

    /// Grava o aprendizado escrito na tela (novo, ou a correção de um). Devolve o motivo quando não dá.
    func saveLesson(_ draft: LessonDraft) async -> String? {
        await lessonRequest(.saveLesson(draft))
    }

    func removeLesson(_ id: UUID) async -> String? {
        await lessonRequest(.removeLesson(id))
    }

    func loadTranscription() async {
        await request(.transcription)
    }

    func loadUsage() async {
        await request(.usage)
    }

    func refreshClaudeCode() async {
        notice = nil
        await request(.refreshClaudeCode)
    }

    /// Abre o Terminal com o login do Claude Code. Devolve se abriu.
    @discardableResult
    func loginToClaudeCode() async -> Bool {
        notice = nil
        if case .ok? = await request(.claudeCodeLogin) { return true }
        return false
    }

    func acceptClaudeCodeCredential() async {
        notice = nil
        await request(.confirmClaudeCodeAuth)
    }

    /// Liga a reserva no perfil do `ant` (`nil` desliga) e lê se o perfil tem login.
    func setClaudeCodeReserve(profile: String?) async {
        notice = nil
        await request(.setClaudeCodeReserve(profile: profile))
    }

    // MARK: Kaggle

    /// Claude ou Kaggle, para os turnos que vão começar.
    func selectEngine(usesKaggle: Bool) async {
        guard !isSwitchingEngine else { return }
        notice = nil
        isSwitchingEngine = true
        defer { isSwitchingEngine = false }
        await request(.selectEngine(usesKaggle: usesKaggle))
    }

    /// Guarda o endereço, o modelo e o token (se veio um) e testa. Devolve se o Helper aceitou.
    @discardableResult
    func saveKaggle(_ draft: KaggleDraft) async -> Bool {
        notice = nil
        if case .kaggle? = await request(.setKaggle(draft)) { return true }
        return false
    }

    func checkKaggle() async {
        notice = nil
        await request(.checkKaggle)
    }

    @discardableResult
    func removeKaggle() async -> Bool {
        notice = nil
        if case .kaggle? = await request(.removeKaggle) { return true }
        return false
    }
}

/// Os limites do plano do Claude Code passam por aqui: o `PlanUsageModel` guarda o estado.
extension CompanyModel: PlanUsageLink {
    var isHelperConnected: Bool { isConnected }

    func planUsageUpdates() -> AsyncStream<PlanUsageState> {
        let id = UUID()
        let (stream, sink) = AsyncStream.makeStream(of: PlanUsageState.self, bufferingPolicy: .bufferingNewest(8))
        planSinks[id] = sink
        sink.onTermination = { [weak self] _ in
            Task { @MainActor in self?.planSinks[id] = nil }
        }
        return stream
    }

    func onHelperConnect(_ handler: @escaping @MainActor () async -> Void) {
        connectHandlers.append(handler)
        if isConnected { Task { await handler() } }
    }

    func sendPlanUsage(_ request: PlanUsageRequest) async -> Result<PlanUsageState, PlanUsageRefusal> {
        let message: CompanyRequest = switch request {
        case .status: .planUsageStatus
        case .connect: .planUsageConnect
        case .disconnect: .planUsageDisconnect
        case .refresh(let maxAge): .planUsageRefresh(maxAge: maxAge)
        case .setPreferences(let preferences): .setPlanUsagePreferences(preferences)
        }
        do {
            switch try await client.send(message) {
            case .planUsage(let fresh): return .success(fresh)
            case .failure(let reason): return .failure(PlanUsageRefusal(message: reason))
            default: return .failure(PlanUsageRefusal(message: "Resposta inesperada do Helper."))
            }
        } catch {
            return .failure(PlanUsageRefusal(message: error.localizedDescription))
        }
    }
}
