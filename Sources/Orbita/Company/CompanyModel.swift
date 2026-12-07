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
    /// A conversa com o Lume e a direta de cada agente, depois de abertas.
    private(set) var lumeConversation: UUID?
    private(set) var directConversations: [AgentID: UUID] = [:]
    /// Todas as demandas, abertas e fechadas, da mais nova para a mais antiga: a tela Demandas pede.
    private(set) var allDemands: [Demand] = []
    /// As últimas propostas, respondidas ou não: a tela Propostas pede.
    private(set) var recentProposals: [Proposal] = []
    private(set) var manual = CompanyManual.empty
    private(set) var usage = UsageReport.empty
    /// `nil` antes de o Helper dizer; `.some(nil)` enquanto ele não leu o estado do Claude Code.
    private(set) var claudeCode: ClaudeCodeStatus??
    /// O WhatsApp: a conexão, "Nunca ler", a privacidade e se a transcrição pode ligar.
    private(set) var whatsapp = WhatsAppStatus(state: .disconnected)
    private(set) var neverRead: [ListenedChat] = []
    private(set) var privacy = PrivacySettings()
    private(set) var transcription = TranscriptionStatus.missing
    /// As skills do skills.sh instaladas e se dá para buscar e instalar.
    private(set) var skills = SkillsState.empty
    /// As APIs cadastradas, com as rotas de cada uma.
    private(set) var apis = ApiState.empty
    /// As propostas com a resposta a caminho do Helper.
    private(set) var answering: Set<UUID> = []
    /// As conversas com uma mensagem a caminho do Helper.
    private(set) var sending: Set<UUID> = []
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

    init(
        client: any CompanyClient,
        registerHelper: @escaping @MainActor () async -> String? = { nil },
        repairHelper: (@MainActor () async -> Void)? = nil,
        retryDelay: Duration = .seconds(2)
    ) {
        self.client = client
        self.registerHelper = registerHelper
        self.repairHelper = repairHelper
        self.retryDelay = retryDelay
    }

    // MARK: Leitura

    var agents: [Agent] { snapshot.agents }
    var isConnected: Bool { connection == .connected }

    func agent(_ id: AgentID) -> Agent? { snapshot.agent(id) }

    func activity(of id: AgentID) -> AgentActivity { snapshot.activity[id] ?? .idle }

    /// Quantas coisas esperam o usuário: as propostas e as demandas em "pede você" que não têm
    /// uma proposta esperando (essas já contam pela proposta).
    var askingCount: Int {
        let proposed = Set(snapshot.proposals.compactMap(\.demandID))
        return snapshot.proposals.count + snapshot.demands.filter { $0.state == .needsYou && !proposed.contains($0.id) }.count
    }

    /// As demandas fechadas (concluídas e descartadas), da mais nova para a mais antiga.
    var closedDemands: [Demand] { allDemands.filter { !$0.state.isOpen } }

    /// Linha de estado do cabeçalho: "4 NA EQUIPE · 2 TRABALHANDO · 1 PEDE VOCÊ".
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
            guard case .snapshot(let fresh) = try await client.send(.snapshot) else { throw HelperClientError.badReply }
            snapshot = fresh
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
        if case .whatsapp(let status)? = try? await client.send(.whatsappStatus) { whatsapp = status }
        if case .neverRead(let list)? = try? await client.send(.neverRead) { neverRead = list }
        if case .privacy(let settings)? = try? await client.send(.privacy) { privacy = settings }
        if case .skills(let state)? = try? await client.send(.skills) { skills = state }
        if case .apis(let state)? = try? await client.send(.apis) { apis = state }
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
        case .claudeCode(let status):
            claudeCode = .some(status)
        case .planUsage(let state):
            planSinks.values.forEach { $0.yield(state) }
        case .whatsapp(let status):
            whatsapp = status
        case .skills(let state):
            skills = state
        case .apis(let state):
            apis = state
        }
    }

    /// Guarda a conversa se a janela a acompanha (já abriu) ou se é a do Lume ou a de um agente.
    private func adopt(_ detail: ConversationDetail) {
        let id = detail.conversation.id
        switch detail.conversation.kind {
        case .lume: lumeConversation = id
        case .direct(let agent): directConversations[agent] = id
        case .team: break
        }
        // Uma resposta de pedido pode chegar depois do aviso mais novo: a mais curta não pisa na mais longa.
        if let known = conversations[id], known.messages.count > detail.messages.count,
           known.messages.first?.id == detail.messages.first?.id, !detail.messages.isEmpty {
            return
        }
        conversations[id] = detail
    }

    /// As conversas de quem saiu da equipe saem da janela.
    private func drop(missingFrom fresh: CompanySnapshot) {
        for (agent, id) in directConversations where fresh.agent(agent) == nil {
            directConversations[agent] = nil
            conversations[id] = nil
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
            case .whatsapp(let status): whatsapp = status
            case .neverRead(let list): neverRead = list
            case .privacy(let settings): privacy = settings
            case .transcription(let status): transcription = status
            case .skills(let state): skills = state
            case .apis(let state): apis = state
            case .ok, .invalid, .chats, .planUsage, .skillListings, .skillText, .image: break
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

    func reload(_ conversation: UUID) async {
        if case .conversation(let detail)? = try? await client.send(.conversation(conversation)) {
            conversations[conversation] = detail
        }
    }

    /// Devolve se a mensagem foi aceita (o campo esvazia). Com imagem, o texto pode ir vazio.
    @discardableResult
    func send(_ text: String, images: [DraftImage] = [], to conversation: UUID) async -> Bool {
        let message = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !message.isEmpty || !images.isEmpty, !sending.contains(conversation) else { return false }
        sending.insert(conversation)
        defer { sending.remove(conversation) }
        notice = nil
        if case .conversation? = await request(.send(conversation: conversation, text: message, images: images.map(\.data))) { return true }
        return false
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
