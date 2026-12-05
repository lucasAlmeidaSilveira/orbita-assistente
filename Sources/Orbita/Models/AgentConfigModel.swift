import Foundation
import Observation
import OrbitaCore
import OrbitaDesign

/// O editor de um planeta (fase 9), predefinido ou lançado pelo Lume: o manifesto inteiro
/// (identidade, instruções, gatilho, fontes, saídas, permissões, autonomia, modelo e esforço) e,
/// com a fonte WhatsApp, a conexão, quem escutar, projetos, privacidade e a prévia ao vivo.
///
/// Tudo é editado num rascunho. Só "Salvar" manda ao Helper; "Descartar" volta ao que está gravado.
/// A prévia roda sobre o rascunho e não grava nada. Nada aqui chama o modelo sozinho: só o
/// "Atualizar prévia" de quem escuta o WhatsApp.
@Observable
@MainActor
final class AgentConfigModel {
    enum ListTab: Hashable { case listening, people, groups, blocked }

    /// Os quatro jeitos de disparar um planeta, no seletor "Quando age".
    enum TriggerKind: Hashable, CaseIterable { case event, schedule, interval, manual }

    /// Uma linha de "Quem escutar": conversa vinda do WhatsApp ou só conhecida pelo manifesto.
    struct Contact: Identifiable, Hashable {
        let id: ContactID
        var name: String
        var isGroup: Bool
        var participantCount: Int?
        var lastMessageAt: Date?
    }

    enum PreviewState: Equatable {
        case idle, loading
        case failed(String)
    }

    private(set) var saved: AgentManifest
    private(set) var draft: AgentManifest
    private(set) var isEnabled: Bool

    /// O que vale sem instruções próprias, montado pelo Helper para o rascunho: o prompt nativo
    /// com o nome atual, ou o genérico. Só lê, não chama o modelo. `nil` até chegar.
    private(set) var original: String?
    /// Por que o original não chegou.
    private(set) var originalProblem: String?
    /// Os planetas e as ligações do último estado do Helper: o nome repetido e as ligações que
    /// mudam ao salvar saem daqui.
    private(set) var agents: [AgentManifest] = []
    private(set) var trajectories: [Trajectory] = []
    /// Os provedores, para o menu de modelo e o aviso do acesso que não está pronto.
    private(set) var providers: [ProviderStatus] = []

    private(set) var status = WhatsAppStatus(state: .disconnected)
    private(set) var isConnecting = false
    private(set) var connectionMessage: String?
    private(set) var chats: [ChatSummary] = []
    /// A lista inteira, da última carga sem busca: é dela que sai a sugestão do Lume.
    private var allChats: [ChatSummary] = []
    /// Sugestões dispensadas nesta tela, para o cartão sumir na hora.
    private var dismissedNow: Set<ContactID> = []

    private(set) var savedProjects: [Project] = []
    private(set) var projects: [Project] = []
    private(set) var savedPrivacy = PrivacySettings()
    private(set) var privacy = PrivacySettings()
    /// Se a transcrição local pode ser ligada neste Mac. `nil` até o Helper responder.
    private(set) var transcription: TranscriptionStatus?

    private(set) var preview: [PreviewItem] = []
    private(set) var previewState = PreviewState.idle
    /// Mensagens de hoje nas conversas escutadas e quantas ainda não têm prévia com o rascunho atual.
    private(set) var previewTotal = 0
    private(set) var previewPending = 0

    private(set) var isSaving = false
    /// Problemas da última tentativa de salvar, em frases.
    private(set) var notice: String?

    var tab = ListTab.listening
    var search = "" {
        didSet {
            guard search != oldValue else { return }
            scheduleChatSearch()
        }
    }

    @ObservationIgnored private let client: any RuntimeClient
    @ObservationIgnored private let hub: UpdateHub?
    @ObservationIgnored private let previewDelay: Duration
    @ObservationIgnored private var listener: Task<Void, Never>?
    @ObservationIgnored private var previewTask: Task<Void, Never>?
    @ObservationIgnored private var previewRound = 0
    @ObservationIgnored private var searchTask: Task<Void, Never>?
    @ObservationIgnored private var originalTask: Task<Void, Never>?
    /// O WhatsApp já foi carregado nesta tela. Ligar a fonte num planeta que não escutava carrega.
    @ObservationIgnored private var loadedWhatsApp = false
    /// O que o último pedido do original levou: o nome, a função, o resumo e as saídas.
    @ObservationIgnored private var askedOriginal: OriginalInputs?
    @ObservationIgnored private var names: [ContactID: String] = [:]
    @ObservationIgnored private let dismissals: SuggestionDismissals
    @ObservationIgnored private let now: () -> Date

    init(
        agent: AgentManifest, client: any RuntimeClient, hub: UpdateHub? = nil, previewDelay: Duration = .milliseconds(800),
        dismissals: SuggestionDismissals = SuggestionDismissals(defaults: .standard), now: @escaping () -> Date = { Date() }
    ) {
        self.saved = agent
        self.draft = agent
        self.isEnabled = agent.isEnabled
        self.client = client
        self.hub = hub
        self.previewDelay = previewDelay
        self.dismissals = dismissals
        self.now = now
    }

    // MARK: Carga e avisos

    func start() {
        guard listener == nil else { return }
        if let hub {
            let updates = hub.stream()
            listener = Task { [weak self] in
                for await update in updates { self?.apply(update) }
            }
        }
        Task { await load() }
    }

    func stop() {
        listener?.cancel()
        listener = nil
        previewTask?.cancel()
        searchTask?.cancel()
        originalTask?.cancel()
    }

    func load() async {
        // A tela pode ter ficado fechada (sem ouvir avisos) enquanto o manifesto mudava por fora,
        // por exemplo com uma regra criada por uma correção no log: relê antes de mostrar.
        if case .snapshot(let snapshot)? = try? await client.send(.snapshot) { absorb(snapshot) }
        if case .providers(let list)? = try? await client.send(.providerStatus) { providers = list }
        await loadOriginal()
        // O WhatsApp só para quem escuta: os outros planetas não têm conexão nem prévia.
        if hasWhatsApp { await loadWhatsApp() }
    }

    /// A conexão, os projetos, a privacidade, as conversas e a conferência da prévia.
    private func loadWhatsApp() async {
        loadedWhatsApp = true
        if case .whatsapp(let fresh)? = try? await client.send(.whatsappStatus) { status = fresh }
        if case .projects(let list)? = try? await client.send(.projects) {
            savedProjects = list
            projects = list
        }
        if case .privacy(let settings)? = try? await client.send(.privacy) {
            savedPrivacy = settings
            privacy = settings
        }
        await loadTranscription()
        await loadChats()
        await runPreview()
    }

    private func apply(_ update: RuntimeUpdate) {
        switch update {
        case .whatsapp(let fresh):
            let wasConnected = status.state == .connected
            status = fresh
            if fresh.state == .connected, !wasConnected, hasWhatsApp {
                connectionMessage = nil
                Task {
                    await loadChats()
                    await runPreview()
                }
            }
        case .snapshot(let snapshot):
            absorb(snapshot)
        case .projectsChanged(let list):
            let untouched = projects == savedProjects
            savedProjects = list
            if untouched { projects = list }
        case .providers(let fresh):
            providers = fresh
        default:
            break
        }
    }

    // MARK: Planeta

    /// Renomear muda só o nome: o id fica (o log, as tarefas e as ligações seguem por ele), e a
    /// página que confirmava o nome antigo sai.
    var planet: String {
        get { draft.planet }
        set {
            guard draft.planet != newValue else { return }
            draft.planet = newValue
            draft.planetSource = newValue == saved.planet ? saved.planetSource : nil
            changed()
        }
    }

    var planetMeaning: String {
        get { draft.planetMeaning }
        set { edit(\.planetMeaning, newValue) }
    }

    var role: String {
        get { draft.role }
        set { edit(\.role, newValue) }
    }

    var summary: String {
        get { draft.summary }
        set { edit(\.summary, newValue) }
    }

    var orbit: Orbit {
        get { draft.orbit }
        set { edit(\.orbit, newValue) }
    }

    var autonomy: Autonomy {
        get { draft.autonomy }
        set { edit(\.autonomy, newValue) }
    }

    // MARK: Quando age

    /// Os eventos oferecidos em "Quando age". O tique é do relógio do runtime e fica de fora.
    static let eventKinds: [PayloadKind] = [.message, .task, .alert, .metric, .summary, .codePrompt]

    var triggerKind: TriggerKind {
        get { Self.kind(of: draft.trigger) }
        set {
            guard newValue != triggerKind else { return }
            setTrigger(Self.trigger(newValue, saved: saved.trigger))
        }
    }

    static func kind(of trigger: Trigger) -> TriggerKind {
        switch trigger {
        case .event: .event
        case .schedule: .schedule
        case .continuous: .interval
        case .manual: .manual
        }
    }

    /// Ao trocar de jeito, volta ao gravado se ele é desse jeito; senão, um ponto de partida.
    static func trigger(_ kind: TriggerKind, saved: Trigger) -> Trigger {
        if Self.kind(of: saved) == kind { return saved }
        return switch kind {
        case .event: .event(.message)
        case .schedule: .schedule(cron: "0 9 * * *")
        case .interval: .continuous(everySeconds: 60)
        case .manual: .manual
        }
    }

    func setTrigger(_ trigger: Trigger) {
        edit(\.trigger, trigger)
    }

    /// O cron da agenda, como foi digitado: um cron inválido aparece nos problemas.
    var cron: String {
        get { if case .schedule(let cron) = draft.trigger { cron } else { "" } }
        set { setTrigger(.schedule(cron: newValue)) }
    }

    /// Os segundos do intervalo: menos de 10 aparece nos problemas.
    var intervalSeconds: Int {
        get { if case .continuous(let seconds) = draft.trigger { seconds } else { 60 } }
        set { setTrigger(.continuous(everySeconds: newValue)) }
    }

    /// A fonte Claude Code só entrega métricas: com ela ligada, o gatilho fica em "Nova métrica".
    var isTriggerLocked: Bool { hasSource(.claudeCode) }

    // MARK: Fontes, saídas e permissões

    func hasSource(_ source: SourceID) -> Bool {
        draft.sources.contains { $0.source == source }
    }

    /// Escuta o WhatsApp no rascunho: traz a conexão, quem escutar, projetos, privacidade e a prévia.
    var hasWhatsApp: Bool { hasSource(.whatsapp) }

    /// Ligar o WhatsApp liga a leitura de mensagens, presa enquanto a fonte estiver ligada. Ligar o
    /// Claude Code põe o gatilho em "Nova métrica", o único que ele aceita. As ligações acompanham
    /// ao salvar.
    func setSource(_ source: SourceID, _ isOn: Bool) {
        guard hasSource(source) != isOn else { return }
        if isOn {
            draft.sources.append(SourceRef(source: source))
            if source == .whatsapp { draft.permissions.insert(.readMessages) }
            if source == .claudeCode { draft.trigger = .event(.metric) }
        } else {
            draft.sources.removeAll { $0.source == source }
        }
        changed()
        if source == .whatsapp, isOn, !loadedWhatsApp { Task { await loadWhatsApp() } }
    }

    /// As saídas oferecidas: as que têm permissão própria. Outra que já esteja no manifesto
    /// (mensagem, métrica) fica como está.
    static let offeredOutputs: [PayloadKind] = [.task, .alert, .summary, .codePrompt]

    func hasOutput(_ kind: PayloadKind) -> Bool {
        draft.outputs.contains(kind)
    }

    /// Ligar uma saída liga a permissão que ela exige; desligar tira.
    func setOutput(_ kind: PayloadKind, _ isOn: Bool) {
        guard hasOutput(kind) != isOn else { return }
        if isOn {
            draft.outputs.insert(kind)
            if let permission = kind.requiredPermission { draft.permissions.insert(permission) }
        } else {
            draft.outputs.remove(kind)
            if let permission = kind.requiredPermission { draft.permissions.remove(permission) }
        }
        changed()
    }

    /// As permissões que não andam com uma saída: o que o planeta pode ler.
    static let readPermissions: [Permission] = [.readMessages, .readRepository]

    func hasPermission(_ permission: Permission) -> Bool {
        draft.permissions.contains(permission)
    }

    /// Ler mensagens fica presa enquanto a fonte WhatsApp estiver ligada.
    func isLocked(_ permission: Permission) -> Bool {
        permission == .readMessages && hasWhatsApp
    }

    func setPermission(_ permission: Permission, _ isOn: Bool) {
        guard !isLocked(permission), hasPermission(permission) != isOn else { return }
        if isOn { draft.permissions.insert(permission) } else { draft.permissions.remove(permission) }
        changed()
    }

    // MARK: Modelo

    /// O modelo do rascunho: vale ao salvar, como o resto. O esforço escolhido continua.
    func setModel(_ model: ModelRef) {
        guard !draft.model.isSameModel(as: model) else { return }
        draft.model = ModelRef(provider: model.provider, model: model.model, effort: draft.model.effort)
        changed()
    }

    /// `nil` volta ao padrão do agente.
    func setEffort(_ effort: Effort?) {
        edit(\.model.effort, effort)
    }

    var modelChoices: [ModelCatalog.Entry] { providers.modelChoices }

    /// "Falta a chave da Anthropic": o acesso do provedor do modelo do rascunho não está pronto.
    var accessWarning: String? { providers.accessWarning(for: draft.model.provider) }

    // MARK: Instruções

    /// O texto do cartão Instruções: as próprias, ou o original como ponto de partida.
    var instructionsText: String { draft.instructions ?? original ?? "" }

    var hasOwnInstructions: Bool { draft.instructions != nil }

    /// Sem instruções próprias e sem o original ainda, não há o que editar.
    var canEditInstructions: Bool { draft.instructions != nil || original != nil }

    /// Voltar exatamente ao original vale como original: grava `nil`, e o planeta segue o arquivo
    /// nativo e o nome atual.
    func setInstructions(_ text: String) {
        edit(\.instructions, text == original ? nil : text)
    }

    func restoreInstructions() {
        edit(\.instructions, nil)
    }

    /// "1.234 de 4.000 caracteres".
    var instructionsCount: String {
        let count = instructionsText.count
        let limit = ManifestValidator.limits.instructions
        return "\(count.formatted(.number.locale(Locale(identifier: "pt_BR")))) de \(limit.formatted(.number.locale(Locale(identifier: "pt_BR")))) caracteres"
    }

    /// Onde a forma do manifesto liga uma regra do runtime, que as instruções não mudam.
    var instructionNotes: [String] {
        var notes: [String] = []
        if draft.organizesTasks {
            notes.append("Disparado por tarefa e devolvendo tarefa, recebe as tarefas abertas com id e projeto; mover e mesclar passam por você.")
        }
        if draft.writesCodePrompts {
            notes.append("Escreve prompt de código: as cinco seções # são conferidas em código, e um prompt fora delas vira falha.")
        }
        return notes
    }

    /// O cartão de regras de quem cria tarefa de mensagem diz o que vira tarefa (o Proxima).
    var createsTasksFromMessages: Bool {
        draft.trigger == .event(.message) && draft.outputs.contains(.task)
    }

    /// O que o original depende do rascunho: o nativo leva o nome; o genérico, a função, o resumo
    /// e as saídas.
    private struct OriginalInputs: Equatable {
        let planet: String
        let role: String
        let summary: String
        let outputs: Set<PayloadKind>

        init(_ manifest: AgentManifest) {
            planet = manifest.planet
            role = manifest.role
            summary = manifest.summary
            outputs = manifest.outputs
        }
    }

    private func loadOriginal() async {
        let asked = draft
        askedOriginal = OriginalInputs(asked)
        do {
            switch try await client.send(.originalInstructions(asked)) {
            case .instructions(let text):
                // Um pedido mais novo já saiu: a resposta dele é que vale.
                guard askedOriginal == OriginalInputs(asked) else { return }
                original = text
                originalProblem = nil
            case .failure(let message):
                originalProblem = message
            default:
                originalProblem = RuntimeClientError.badReply.errorDescription
            }
        } catch {
            originalProblem = error.localizedDescription
        }
    }

    /// O original muda com o nome (nativo) ou com a função, o resumo e as saídas (genérico).
    private func scheduleOriginal() {
        askedOriginal = OriginalInputs(draft)
        originalTask?.cancel()
        originalTask = Task { [weak self, previewDelay] in
            try? await Task.sleep(for: previewDelay)
            guard !Task.isCancelled else { return }
            await self?.loadOriginal()
        }
    }

    // MARK: Conexão

    func connect() async {
        isConnecting = true
        defer { isConnecting = false }
        connectionMessage = nil
        do {
            switch try await client.send(.whatsappConnect) {
            case .whatsapp(let fresh): status = fresh
            case .failure(let message): connectionMessage = message
            default: connectionMessage = RuntimeClientError.badReply.errorDescription
            }
        } catch {
            connectionMessage = error.localizedDescription
        }
    }

    func disconnect() async {
        isConnecting = true
        defer { isConnecting = false }
        do {
            switch try await client.send(.whatsappDisconnect) {
            case .whatsapp(let fresh):
                status = fresh
                chats = []
                preview = []
                previewTotal = 0
                previewPending = 0
            case .failure(let message): connectionMessage = message
            default: connectionMessage = RuntimeClientError.badReply.errorDescription
            }
        } catch {
            connectionMessage = error.localizedDescription
        }
    }

    func setEnabled(_ value: Bool) async {
        guard case .ok? = try? await client.send(.setEnabled(saved.id, value)) else { return }
        isEnabled = value
    }

    /// "+55 11 •••• ••42": o número conectado, sem mostrar o miolo.
    var maskedNumber: String? {
        guard let me = status.me else { return nil }
        let digits = me.prefix { $0 != "@" && $0 != ":" }.filter(\.isNumber)
        guard digits.count >= 6 else { return nil }
        return "+\(digits.prefix(2)) \(digits.dropFirst(2).prefix(2)) •••• ••\(digits.suffix(2))"
    }

    // MARK: Quem escutar

    private func loadChats() async {
        guard status.state == .connected else { return }
        let query = search.trimmingCharacters(in: .whitespacesAndNewlines)
        guard case .chats(let list)? = try? await client.send(.listChats(query: query.isEmpty ? nil : query)) else { return }
        chats = list
        if query.isEmpty { allChats = list }
        for chat in list { names[chat.id] = chat.name }
    }

    // MARK: Lume sugere

    /// "Lume sugere: escutar Fulano": alguém de um projeto que este agente não escuta nem
    /// bloqueia e com quem você conversou nos últimos 7 dias. Sai da lista de conversas, sem modelo
    /// e sem ler mensagem alguma.
    var suggestion: ListenSuggestion? {
        guard status.state == .connected else { return nil }
        let agent = saved.id
        let moment = now()
        return ListenSuggestion.pick(
            chats: allChats, projects: projects, isListening: isListening, isBlocked: isBlocked,
            isDismissed: { [dismissedNow, dismissals] in dismissedNow.contains($0) || dismissals.isDismissed($0, for: agent, now: moment) },
            now: moment
        )
    }

    /// "Escutar Fulano": liga a conversa no rascunho, como o toggle da lista. Vale ao salvar.
    func acceptSuggestion() {
        guard let suggestion else { return }
        setListening(suggestion.contact, true)
    }

    /// "Agora não": a sugestão dessa pessoa descansa 7 dias para este agente.
    func dismissSuggestion() {
        guard let suggestion else { return }
        dismissals.dismiss(suggestion.contact, for: saved.id, now: now())
        dismissedNow.insert(suggestion.contact)
    }

    private func scheduleChatSearch() {
        searchTask?.cancel()
        searchTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(300))
            guard !Task.isCancelled else { return }
            await self?.loadChats()
        }
    }

    private var listenedChats: [ContactID] {
        draft.filters.compactMap { if case .chat(let id) = $0 { id } else { nil } }
    }

    var blocked: [ContactID] {
        draft.filters.compactMap { if case .never(let id) = $0 { id } else { nil } }
    }

    var listeningCount: Int {
        let blocked = Set(blocked)
        return listenedChats.filter { !blocked.contains($0) }.count
    }

    func isListening(_ id: ContactID) -> Bool {
        listenedChats.contains(id) && !blocked.contains(id)
    }

    func isBlocked(_ id: ContactID) -> Bool {
        blocked.contains(id)
    }

    func name(of id: ContactID) -> String {
        chats.first { $0.id == id }?.name ?? names[id] ?? Self.fallbackName(id)
    }

    /// "há 12 s", "há 3 min", "há 2 h": quando o WhatsApp sincronizou pela última vez.
    static func elapsed(since date: Date, now: Date = Date()) -> String {
        let seconds = max(0, Int(now.timeIntervalSince(date)))
        switch seconds {
        case ..<60: return "há \(seconds) s"
        case ..<3600: return "há \(seconds / 60) min"
        case ..<86_400: return "há \(seconds / 3600) h"
        default: return "há \(seconds / 86_400) d"
        }
    }

    /// Sem o WhatsApp conectado só há o identificador: mostra o número, ou "Grupo".
    static func fallbackName(_ id: ContactID) -> String {
        if id.hasSuffix("@g.us") { return "Grupo sem nome" }
        let digits = id.prefix { $0 != "@" }.filter(\.isNumber)
        return digits.isEmpty ? id : "+\(digits)"
    }

    /// As linhas da aba atual, já com a busca aplicada. Quem está no manifesto aparece mesmo
    /// que o WhatsApp não o tenha devolvido (desconectado, ou fora das conversas recentes).
    var contacts: [Contact] {
        var all = chats.map {
            Contact(id: $0.id, name: $0.name, isGroup: $0.isGroup, participantCount: $0.participantCount, lastMessageAt: $0.lastMessageAt)
        }
        let known = Set(all.map(\.id))
        for id in listenedChats + blocked where !known.contains(id) && !all.contains(where: { $0.id == id }) {
            all.append(Contact(id: id, name: name(of: id), isGroup: id.hasSuffix("@g.us")))
        }
        let needle = search.foldedForMatching
        // Em "Escutando" os bloqueados fecham a lista: é ali que se vê o que nunca é lido.
        if tab == .listening {
            all = all.filter { !isBlocked($0.id) } + all.filter { isBlocked($0.id) }
        }
        return all.filter { contact in
            let inTab: Bool = switch tab {
            case .listening: isListening(contact.id) || isBlocked(contact.id)
            case .people: !contact.isGroup && !isBlocked(contact.id)
            case .groups: contact.isGroup && !isBlocked(contact.id)
            case .blocked: isBlocked(contact.id)
            }
            return inTab && (needle.isEmpty || contact.name.foldedForMatching.contains(needle))
        }
    }

    /// Pessoas que podem ser escolhidas dentro de um grupo: as conversas diretas conhecidas
    /// mais quem já está na lista do grupo.
    func candidates(for group: ContactID) -> [Contact] {
        var people = chats.filter { !$0.isGroup }.map { Contact(id: $0.id, name: $0.name, isGroup: false) }
        for id in senders(of: group) ?? [] where !people.contains(where: { $0.id == id }) {
            people.append(Contact(id: id, name: name(of: id), isGroup: false))
        }
        return people
    }

    func setListening(_ id: ContactID, _ value: Bool) {
        // Quem você acabou de desligar não volta como sugestão do Lume: desligar vale como "Agora não".
        if !value, isListening(id) {
            dismissals.dismiss(id, for: saved.id, now: now())
            dismissedNow.insert(id)
        }
        draft.filters.removeAll { filter in
            switch filter {
            case .chat(let chat): chat == id
            case .never(let chat): chat == id
            case .groupSenders(let group, _): !value && group == id
            case .keyword: false
            }
        }
        if value { draft.filters.append(.chat(id)) }
        changed()
    }

    func setBlocked(_ id: ContactID, _ value: Bool) {
        draft.filters.removeAll { filter in
            switch filter {
            case .chat(let chat): chat == id
            case .never(let chat): chat == id
            case .groupSenders(let group, _): group == id
            case .keyword: false
            }
        }
        if value { draft.filters.append(.never(id)) }
        changed()
    }

    /// `nil` = ouve todos do grupo.
    func senders(of group: ContactID) -> [ContactID]? {
        for case .groupSenders(let id, let senders) in draft.filters where id == group { return senders }
        return nil
    }

    func setSenders(of group: ContactID, _ senders: [ContactID]?) {
        draft.filters.removeAll {
            if case .groupSenders(let id, _) = $0 { id == group } else { false }
        }
        if let senders, !senders.isEmpty { draft.filters.append(.groupSenders(group: group, senders: senders)) }
        changed()
    }

    func toggleSender(_ person: ContactID, in group: ContactID) {
        var list = senders(of: group) ?? []
        if let index = list.firstIndex(of: person) { list.remove(at: index) } else { list.append(person) }
        setSenders(of: group, list)
    }

    /// "Tudo", "Só Thiago e Ana", "Só 3 pessoas".
    func sendersLabel(of group: ContactID) -> String {
        guard let list = senders(of: group), !list.isEmpty else { return "Tudo" }
        let people = list.map { name(of: $0) }
        switch people.count {
        case 1: return "Só \(people[0])"
        case 2: return "Só \(people[0]) e \(people[1])"
        default: return "Só \(people.count) pessoas"
        }
    }

    func project(of contact: ContactID) -> Project? {
        projects.first { $0.people.contains(contact) }
    }

    // MARK: Projetos

    func saveProject(_ project: Project) {
        if let index = projects.firstIndex(where: { $0.id == project.id }) {
            projects[index] = project
        } else {
            projects.append(project)
        }
    }

    func removeProject(_ id: Project.ID) {
        projects.removeAll { $0.id == id }
    }

    /// Conversas que podem ser ligadas a um projeto: as escutadas, pessoas e grupos.
    var projectCandidates: [Contact] {
        listenedChats.filter { !isBlocked($0) }.map { id in
            let chat = chats.first { $0.id == id }
            return Contact(id: id, name: chat?.name ?? name(of: id), isGroup: chat?.isGroup ?? id.hasSuffix("@g.us"))
        }
    }

    // MARK: Regras e sensibilidade

    func rules(_ kind: Rule.Kind) -> [Rule] {
        draft.rules.filter { $0.kind == kind }
    }

    func addRule(_ text: String, kind: Rule.Kind) {
        let clean = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else { return }
        draft.rules.append(Rule(kind: kind, text: clean))
        changed()
    }

    func updateRule(_ id: Rule.ID, text: String) {
        let clean = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let index = draft.rules.firstIndex(where: { $0.id == id }) else { return }
        guard !clean.isEmpty else {
            removeRule(id)
            return
        }
        guard draft.rules[index].text != clean else { return }
        draft.rules[index].text = clean
        changed()
    }

    func removeRule(_ id: Rule.ID) {
        draft.rules.removeAll { $0.id == id }
        changed()
    }

    var sensitivity: Sensitivity {
        get { draft.sensitivity }
        set {
            guard draft.sensitivity != newValue else { return }
            draft.sensitivity = newValue
            changed()
        }
    }

    var retentionDays: Int {
        get { privacy.retentionDays }
        set { privacy.retentionDays = newValue }
    }

    // MARK: Transcrição

    var transcribeAudio: Bool {
        get { privacy.transcribeAudio }
        set { privacy.transcribeAudio = newValue }
    }

    /// Desligar sempre pode. Ligar, só se o Mac transcreve e a permissão não foi negada.
    var canToggleTranscription: Bool {
        privacy.transcribeAudio || Self.canTurnOn(transcription)
    }

    var transcriptionDetail: String {
        Self.transcriptionDetail(transcription, isOn: privacy.transcribeAudio)
    }

    static func canTurnOn(_ status: TranscriptionStatus?) -> Bool {
        status?.state != .denied && status?.state != .unavailable
    }

    /// A linha abaixo de "Transcrever áudios": o que ela faz e, se não pode ligar, por quê.
    static func transcriptionDetail(_ status: TranscriptionStatus?, isOn: Bool) -> String {
        let base = "Áudios das pessoas escutadas viram texto antes da análise"
        guard let status, status.state != .ready else { return base }
        let reason = status.reason ?? "A transcrição não está disponível."
        if isOn { return "Ligada, mas parada. \(reason)" }
        if status.state == .needsPermission { return "\(base) · ao salvar, o macOS pede a permissão de fala" }
        return reason
    }

    private func loadTranscription() async {
        if case .transcription(let status)? = try? await client.send(.transcription) { transcription = status }
    }

    // MARK: Salvar e descartar

    /// Quantas coisas mudaram desde o que está gravado: cada conversa, regra e projeto conta; dos
    /// outros campos do manifesto, cada um conta uma vez.
    var changeCount: Int {
        var count = filterChanges
        let rules = ruleChanges
        count += rules.added + rules.removed + rules.edited
        if draft.sensitivity != saved.sensitivity { count += 1 }
        count += projectChanges
        if privacy != savedPrivacy { count += 1 }
        return count + manifestLines.count
    }

    var hasChanges: Bool { changeCount > 0 }

    /// O que muda ao salvar, uma linha por campo: "Nome: Kepler → Vesta", "Saídas: − tarefa".
    var changeLines: [String] {
        var lines = manifestLines
        if filterChanges > 0 { lines.append("Quem escutar: \(Self.count(filterChanges, "mudança", "mudanças"))") }
        let rules = ruleChanges
        let ruleParts = [
            rules.added > 0 ? Self.count(rules.added, "nova", "novas") : nil,
            rules.removed > 0 ? Self.count(rules.removed, "removida", "removidas") : nil,
            rules.edited > 0 ? Self.count(rules.edited, "editada", "editadas") : nil,
        ].compactMap { $0 }
        if !ruleParts.isEmpty { lines.append("Regras: \(ruleParts.joined(separator: " · "))") }
        if draft.sensitivity != saved.sensitivity {
            lines.append("Sensibilidade: \(saved.sensitivity.displayName) → \(draft.sensitivity.displayName)")
        }
        if projectChanges > 0 { lines.append("Projetos: \(Self.count(projectChanges, "mudança", "mudanças"))") }
        if privacy != savedPrivacy { lines.append("Privacidade") }
        return lines
    }

    /// Os campos do manifesto fora do WhatsApp e das regras, um por linha.
    private var manifestLines: [String] {
        var lines: [String] = []
        if draft.planet != saved.planet { lines.append("Nome: \(saved.planet) → \(draft.planet)") }
        if draft.planetMeaning != saved.planetMeaning { lines.append("Sentido do nome") }
        if draft.role != saved.role { lines.append("Função: \(saved.role) → \(draft.role)") }
        if draft.summary != saved.summary { lines.append("Resumo") }
        if draft.orbit != saved.orbit { lines.append("Órbita: \(saved.orbit.displayName) → \(draft.orbit.displayName)") }
        if draft.instructions != saved.instructions {
            lines.append(draft.instructions == nil ? "Instruções: voltam ao original" : saved.instructions == nil ? "Instruções: suas, no lugar do original" : "Instruções")
        }
        if draft.trigger != saved.trigger { lines.append("Gatilho: \(saved.trigger.displayName) → \(draft.trigger.displayName)") }
        let sources = Self.diff(Set(saved.sources.map(\.source)), Set(draft.sources.map(\.source))) { $0.displayName }
        if !sources.isEmpty { lines.append("Fontes: \(sources)") }
        let outputs = Self.diff(saved.outputs, draft.outputs) { $0.singularName }
        if !outputs.isEmpty { lines.append("Saídas: \(outputs)") }
        // A permissão que acompanha uma saída ou a fonte WhatsApp não conta de novo.
        let implied = Self.implied(draft).symmetricDifference(Self.implied(saved))
        let permissions = Self.diff(saved.permissions.subtracting(implied), draft.permissions.subtracting(implied)) { $0.displayName.lowercased() }
        if !permissions.isEmpty { lines.append("Permissões: \(permissions)") }
        if draft.autonomy != saved.autonomy { lines.append("Autonomia: \(saved.autonomy.displayName) → \(draft.autonomy.displayName)") }
        if let tools = Self.toolsLine(saved.tools, draft.tools) { lines.append(tools) }
        if !draft.model.isSameModel(as: saved.model) { lines.append("Modelo: \(saved.model.displayName) → \(draft.model.displayName)") }
        if draft.model.effort != saved.model.effort {
            lines.append("Esforço: \(Self.effortName(saved)) → \(Self.effortName(draft))")
        }
        return lines
    }

    /// As ligações que entram, saem ou mudam ao salvar, como o Helper vai fazer
    /// (`TrajectoryRules.reconcile`): "Sai a ligação Kepler → Galileo · tarefa".
    var linkLines: [String] {
        guard let next = reconciled else { return [] }
        let rules = TrajectoryRules(agents: agentsWithDraft)
        return TrajectoryRules.changes(from: trajectories, to: next).map(rules.text(for:))
    }

    /// As ligações gravadas que entram no planeta ou saem dele: "WhatsApp → Proxima · mensagem".
    var currentLinks: [String] {
        let rules = TrajectoryRules(agents: agents)
        return trajectories.filter { $0.to == saved.id || $0.from == .agent(saved.id) }.map {
            "\(rules.name(of: $0.from)) → \(rules.name(of: $0.to)) · \(TrajectoryRules.list($0.carries))"
        }
    }

    /// O que impede o Salvar, em frases: os problemas do validador e a recusa das ligações.
    var problems: [String] {
        var lines = ManifestValidator().validate(normalized(draft), existing: agents).map { issue in
            // "Use no máximo 40 caracteres." não diz de onde: vai com o nome do campo.
            issue.message.hasPrefix("Use ")
                ? "\(Self.fieldName(issue.field)): \(issue.message.prefix(1).lowercased())\(issue.message.dropFirst())"
                : issue.message
        }
        if let next = reconciled, next != trajectories,
           let reason = TrajectoryRules(agents: agentsWithDraft).refusal(for: next, current: trajectories) {
            lines.append(reason)
        }
        return lines
    }

    var canSave: Bool { hasChanges && problems.isEmpty && !isSaving }

    /// As ligações depois de salvar o rascunho; `nil` sem mudança no manifesto.
    private var reconciled: [Trajectory]? {
        guard draft != saved else { return nil }
        return TrajectoryRules(agents: agentsWithDraft).reconcile(trajectories, changing: saved)
    }

    /// Os planetas com o rascunho no lugar do gravado.
    private var agentsWithDraft: [AgentManifest] {
        agents.contains { $0.id == draft.id } ? agents.map { $0.id == draft.id ? draft : $0 } : agents + [draft]
    }

    private var filterChanges: Int {
        Set(draft.filters).symmetricDifference(Set(saved.filters)).count
    }

    private var ruleChanges: (added: Int, removed: Int, edited: Int) {
        let before = Dictionary(saved.rules.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let after = Dictionary(draft.rules.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        return (
            Set(after.keys).subtracting(before.keys).count,
            Set(before.keys).subtracting(after.keys).count,
            after.filter { before[$0.key] != nil && before[$0.key] != $0.value }.count
        )
    }

    private var projectChanges: Int {
        let oldProjects = Dictionary(savedProjects.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let newProjects = Dictionary(projects.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        return Set(oldProjects.keys).symmetricDifference(Set(newProjects.keys)).count
            + newProjects.filter { oldProjects[$0.key] != nil && oldProjects[$0.key] != $0.value }.count
    }

    /// "+ WhatsApp, − Claude Code", na ordem do nome.
    private static func diff<Value: Hashable>(_ before: Set<Value>, _ after: Set<Value>, name: (Value) -> String) -> String {
        let added = after.subtracting(before).map(name).sorted().map { "+ \($0)" }
        let removed = before.subtracting(after).map(name).sorted().map { "− \($0)" }
        return (added + removed).joined(separator: ", ")
    }

    /// As permissões que vêm das saídas e da fonte WhatsApp.
    private static func implied(_ manifest: AgentManifest) -> Set<Permission> {
        var permissions = Set(manifest.outputs.compactMap(\.requiredPermission))
        if manifest.sources.contains(where: { $0.source == .whatsapp }) { permissions.insert(.readMessages) }
        return permissions
    }

    /// "baixo (padrão)" ou "alto".
    private static func effortName(_ manifest: AgentManifest) -> String {
        let name = manifest.effectiveEffort.displayName.lowercased()
        return manifest.model.effort == nil ? "\(name) (padrão)" : name
    }

    private static func fieldName(_ field: String) -> String {
        switch field {
        case "planet": "Nome"
        case "planetMeaning": "Sentido do nome"
        case "role": "Função"
        case "summary": "Resumo"
        case "instructions": "Instruções"
        case "rules": "Regras"
        case "trigger": "Gatilho"
        case "tools": "Ferramentas"
        case "model": "Modelo"
        case "permissions": "Permissões"
        default: field
        }
    }

    static func count(_ value: Int, _ one: String, _ many: String) -> String {
        "\(value) \(value == 1 ? one : many)"
    }

    /// O que vai ao Helper: os textos sem espaço nas pontas e, se as instruções voltaram a ser
    /// exatamente o original, `nil`.
    private func normalized(_ manifest: AgentManifest) -> AgentManifest {
        var clean = manifest
        clean.planet = manifest.planet.trimmingCharacters(in: .whitespacesAndNewlines)
        clean.planetMeaning = manifest.planetMeaning.trimmingCharacters(in: .whitespacesAndNewlines)
        clean.role = manifest.role.trimmingCharacters(in: .whitespacesAndNewlines)
        clean.summary = manifest.summary.trimmingCharacters(in: .whitespacesAndNewlines)
        if let original, clean.instructions == original { clean.instructions = nil }
        return clean
    }

    func discard() {
        draft = saved
        projects = savedProjects
        privacy = savedPrivacy
        notice = nil
        draftReplaced()
        if hasWhatsApp { schedulePreview(immediately: true) }
    }

    func save() async {
        guard hasChanges, !isSaving else { return }
        // O botão fica desligado com problema; quem chama direto recebe o motivo.
        if !problems.isEmpty {
            notice = problems.joined(separator: " ")
            return
        }
        isSaving = true
        defer { isSaving = false }
        notice = nil
        do {
            // O manifesto primeiro: é o único que a validação pode recusar, e nesse caso nada mais
            // é gravado (apagar um projeto solta as tarefas dele, e o Descartar não desfaria isso).
            if draft != saved {
                let outgoing = normalized(draft)
                try await expectOK(.upsertManifest(outgoing))
                // A versão, a data e as ligações quem põe é o Helper: o que vale é o que ele gravou.
                if case .snapshot(let snapshot) = try await client.send(.snapshot),
                   let fresh = snapshot.agents.first(where: { $0.id == saved.id }) {
                    agents = snapshot.agents
                    trajectories = snapshot.trajectories
                    saved = fresh
                    draft = fresh
                } else {
                    saved = outgoing
                    draft = outgoing
                }
                draftReplaced()
            }
            for removed in savedProjects where !projects.contains(where: { $0.id == removed.id }) {
                try await expectOK(.deleteProject(removed.id))
            }
            let projectsChanged = projects != savedProjects
            for project in projects where !savedProjects.contains(project) {
                try await expectOK(.upsertProject(project))
            }
            // A pasta com `~` e a stack detectada quem põe é o Helper: o que vale é o que ele gravou.
            if projectsChanged, case .projects(let stored)? = try? await client.send(.projects) {
                savedProjects = stored
                projects = stored
            } else {
                savedProjects = projects
            }

            if privacy != savedPrivacy {
                switch try await client.send(.setPrivacy(privacy)) {
                case .privacy(let stored):
                    savedPrivacy = stored
                    privacy = stored
                    await loadTranscription()
                case .failure(let message):
                    // A transcrição não ligou (sem permissão, sem reconhecimento local): o toggle volta
                    // e o motivo aparece. O resto da privacidade continua por salvar.
                    if privacy.transcribeAudio, !savedPrivacy.transcribeAudio { privacy.transcribeAudio = false }
                    await loadTranscription()
                    throw SaveError.message(message)
                default:
                    throw SaveError.message("A privacidade não foi gravada.")
                }
            }
            if hasWhatsApp { schedulePreview(immediately: true) }
        } catch let error as SaveError {
            notice = error.text
        } catch {
            notice = error.localizedDescription
        }
    }

    private enum SaveError: Error {
        case message(String)
        var text: String {
            switch self { case .message(let text): text }
        }
    }

    private func expectOK(_ request: RuntimeRequest) async throws {
        switch try await client.send(request) {
        case .ok: return
        case .invalid(let issues): throw SaveError.message(issues.map(\.message).joined(separator: " "))
        case .failure(let message): throw SaveError.message(message)
        default: throw SaveError.message(RuntimeClientError.badReply.errorDescription ?? "")
        }
    }

    /// O que o Helper tem gravado. Mudou por fora (pausa, autonomia ou modelo pelo inspetor, regra
    /// criada por uma correção)? Junta campo a campo: o que o rascunho mexeu fica, o resto vem do
    /// que o Helper gravou, para o Salvar não desfazer nada.
    private func absorb(_ snapshot: SystemSnapshot) {
        agents = snapshot.agents
        trajectories = snapshot.trajectories
        guard let fresh = snapshot.agents.first(where: { $0.id == saved.id }) else { return }
        isEnabled = fresh.isEnabled
        guard fresh != saved else { return }
        let merged = Self.merge(fresh: fresh, saved: saved, draft: draft)
        let decidesDifferently = Self.decisionInputs(merged) != Self.decisionInputs(draft)
        saved = fresh
        draft = merged
        draftReplaced()
        if decidesDifferently, hasWhatsApp { schedulePreview(immediately: true) }
    }

    /// O rascunho que junta o gravado por fora (`fresh`) com o que esta tela mudou desde `saved`.
    /// Uma regra que chegou por fora entra também num rascunho com regras mexidas.
    static func merge(fresh: AgentManifest, saved: AgentManifest, draft: AgentManifest) -> AgentManifest {
        var merged = fresh
        func keep<Value: Equatable>(_ key: WritableKeyPath<AgentManifest, Value>) {
            if draft[keyPath: key] != saved[keyPath: key] { merged[keyPath: key] = draft[keyPath: key] }
        }
        keep(\.planet)
        keep(\.planetMeaning)
        keep(\.planetSource)
        keep(\.role)
        keep(\.summary)
        keep(\.orbit)
        keep(\.trigger)
        keep(\.sources)
        keep(\.filters)
        keep(\.sensitivity)
        keep(\.autonomy)
        keep(\.permissions)
        keep(\.outputs)
        keep(\.instructions)
        keep(\.tools)
        keep(\.model.effort)
        if !draft.model.isSameModel(as: saved.model) {
            merged.model.provider = draft.model.provider
            merged.model.model = draft.model.model
        }
        if draft.rules != saved.rules {
            let added = fresh.rules.filter { rule in
                !saved.rules.contains { $0.id == rule.id } && !draft.rules.contains { $0.id == rule.id }
            }
            merged.rules = draft.rules + added
        }
        return merged
    }

    /// O que pesa numa decisão: o manifesto sem a versão, as datas e o ligado.
    private static func decisionInputs(_ manifest: AgentManifest) -> AgentManifest {
        var inputs = manifest
        inputs.isEnabled = false
        inputs.version = 0
        inputs.createdAt = .distantPast
        inputs.updatedAt = .distantPast
        return inputs
    }

    /// O rascunho mudou de uma vez (descartar, salvar, mudança por fora): o original segue.
    private func draftReplaced() {
        if askedOriginal != OriginalInputs(draft) { scheduleOriginal() }
    }

    /// Uma mudança num campo: a prévia (de quem escuta o WhatsApp) e o original acompanham.
    func edit<Value: Equatable>(_ key: WritableKeyPath<AgentManifest, Value>, _ value: Value) {
        guard draft[keyPath: key] != value else { return }
        draft[keyPath: key] = value
        changed()
    }

    // MARK: Prévia

    var previewTasks: Int { preview.filter { $0.verdict == .task }.count }
    var previewIgnored: Int { preview.filter { $0.verdict == .ignored }.count }

    private func changed() {
        if hasWhatsApp { schedulePreview(immediately: false) }
        if askedOriginal != OriginalInputs(draft) { scheduleOriginal() }
    }

    /// "12 de 20 mensagens sem prévia"; `nil` quando todas têm.
    var previewPendingText: String? {
        guard previewPending > 0 else { return nil }
        if previewTotal <= 1 { return "1 mensagem sem prévia" }
        return "\(previewPending) de \(previewTotal) mensagens sem prévia"
    }

    /// O botão "Atualizar prévia": a única coisa nesta tela que chama o modelo. Conta no consumo
    /// do agente, uma chamada por mensagem sem prévia.
    func refreshPreview() async {
        previewTask?.cancel()
        await runPreview(refresh: true)
    }

    /// Depois de uma mudança, confere o que ainda vale da prévia. Não chama o modelo: o Helper
    /// devolve o que tem no cache e quantas mensagens ficaram sem prévia. Espera a digitação assentar.
    private func schedulePreview(immediately: Bool) {
        previewTask?.cancel()
        previewTask = Task { [weak self, previewDelay] in
            if !immediately { try? await Task.sleep(for: previewDelay) }
            guard !Task.isCancelled else { return }
            await self?.runPreview()
        }
    }

    private func runPreview(refresh: Bool = false) async {
        let asked = draft
        previewRound += 1
        let round = previewRound
        // "Atualizando" é só para quando o modelo está sendo chamado; a conferência do cache é imediata.
        if refresh { previewState = .loading }
        do {
            let response = try await client.send(.previewRules(asked, refresh: refresh))
            // Uma resposta atrasada não pisa na de um pedido mais novo. Compara a rodada, não o
            // rascunho: ele também muda por fora (pausa, versão) sem que outra prévia seja pedida,
            // e a tela ficaria presa em "carregando".
            guard round == previewRound else { return }
            switch response {
            case .preview(let result):
                preview = result.items
                previewTotal = result.total
                previewPending = result.pending
                previewState = .idle
            case .failure(let message):
                previewState = .failed(message)
            default:
                previewState = .failed(RuntimeClientError.badReply.errorDescription ?? "")
            }
        } catch {
            guard round == previewRound else { return }
            previewState = .failed(error.localizedDescription)
        }
    }
}
