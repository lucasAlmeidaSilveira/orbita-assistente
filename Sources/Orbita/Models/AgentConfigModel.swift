import Foundation
import Observation
import OrbitaCore

/// Estado da tela de configuração de um agente que escuta o WhatsApp (o Proxima):
/// conexão, quem escutar, projetos, regras, sensibilidade, privacidade e a prévia ao vivo.
///
/// Tudo é editado num rascunho. Só "Salvar" manda ao Helper; "Descartar" volta ao que está gravado.
/// A prévia roda sobre o rascunho e não grava nada.
@Observable
@MainActor
final class AgentConfigModel {
    enum ListTab: Hashable { case listening, people, groups, blocked }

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
    }

    func load() async {
        // A tela pode ter ficado fechada (sem ouvir avisos) enquanto o manifesto mudava por fora,
        // por exemplo com uma regra criada por uma correção no log: relê antes de mostrar.
        if case .snapshot(let snapshot)? = try? await client.send(.snapshot) { absorb(snapshot) }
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
            if fresh.state == .connected, !wasConnected {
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
        default:
            break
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

    /// Quantas coisas mudaram desde o que está gravado.
    var changeCount: Int {
        var count = Set(draft.filters).symmetricDifference(Set(saved.filters)).count
        let before = Dictionary(saved.rules.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let after = Dictionary(draft.rules.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        count += Set(before.keys).symmetricDifference(Set(after.keys)).count
        count += after.filter { before[$0.key] != nil && before[$0.key] != $0.value }.count
        if draft.sensitivity != saved.sensitivity { count += 1 }
        let oldProjects = Dictionary(savedProjects.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let newProjects = Dictionary(projects.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        count += Set(oldProjects.keys).symmetricDifference(Set(newProjects.keys)).count
        count += newProjects.filter { oldProjects[$0.key] != nil && oldProjects[$0.key] != $0.value }.count
        if privacy != savedPrivacy { count += 1 }
        return count
    }

    var hasChanges: Bool { changeCount > 0 }

    func discard() {
        draft = saved
        projects = savedProjects
        privacy = savedPrivacy
        notice = nil
        schedulePreview(immediately: true)
    }

    func save() async {
        guard hasChanges, !isSaving else { return }
        isSaving = true
        defer { isSaving = false }
        notice = nil
        do {
            // O manifesto primeiro: é o único que a validação pode recusar, e nesse caso nada mais
            // é gravado (apagar um projeto solta as tarefas dele, e o Descartar não desfaria isso).
            if draft != saved {
                try await expectOK(.upsertManifest(draft))
                // A versão e a data quem põe é o Helper: o que vale é o que ele gravou.
                if case .snapshot(let snapshot) = try await client.send(.snapshot),
                   let fresh = snapshot.agents.first(where: { $0.id == saved.id }) {
                    saved = fresh
                    draft = fresh
                } else {
                    saved = draft
                }
            }
            for removed in savedProjects where !projects.contains(where: { $0.id == removed.id }) {
                try await expectOK(.deleteProject(removed.id))
            }
            for project in projects where !savedProjects.contains(project) {
                try await expectOK(.upsertProject(project))
            }
            savedProjects = projects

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
            schedulePreview(immediately: true)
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

    /// O que o Helper tem gravado para este agente. Mudou por fora (pausa, autonomia, regra criada
    /// por uma correção)? O rascunho guarda só o que esta tela edita; o resto vem do que o Helper
    /// gravou, para o Salvar não desfazer nada.
    private func absorb(_ snapshot: SystemSnapshot) {
        guard let fresh = snapshot.agents.first(where: { $0.id == saved.id }) else { return }
        isEnabled = fresh.isEnabled
        guard fresh != saved else { return }
        let added = fresh.rules.filter { rule in !saved.rules.contains { $0.id == rule.id } }
        var merged = fresh
        if draft != saved {
            merged.filters = draft.filters
            merged.sensitivity = draft.sensitivity
            merged.rules = draft.rules + added.filter { rule in !draft.rules.contains { $0.id == rule.id } }
        }
        let decidesDifferently = merged.rules != draft.rules || merged.filters != draft.filters
            || merged.sensitivity != draft.sensitivity || merged.model != draft.model
        saved = fresh
        draft = merged
        if decidesDifferently { schedulePreview(immediately: true) }
    }

    // MARK: Prévia

    var previewTasks: Int { preview.filter { $0.verdict == .task }.count }
    var previewIgnored: Int { preview.filter { $0.verdict == .ignored }.count }

    private func changed() {
        schedulePreview(immediately: false)
    }

    /// "12 de 20 mensagens sem prévia"; `nil` quando todas têm.
    var previewPendingText: String? {
        guard previewPending > 0 else { return nil }
        if previewTotal <= 1 { return "1 mensagem sem prévia" }
        return "\(previewPending) de \(previewTotal) mensagens sem prévia"
    }

    /// O botão "Atualizar prévia": a única coisa nesta tela que chama o modelo. Gasta do orçamento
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
