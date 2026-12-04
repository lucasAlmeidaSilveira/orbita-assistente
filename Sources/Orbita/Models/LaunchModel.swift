import Foundation
import Observation
import OrbitaCore
import OrbitaDesign

/// Estado de uma conversa com o Lume: a do Lançar (só criar agente; fase 4, decisões 10 a 19) ou
/// a do painel do Lume (`kind: .assistant`), que também mostra os cartões de ação. O Lume roda no
/// Helper; aqui só se pede e se mostra.
@Observable
@MainActor
final class LaunchModel {
    enum Kind: Sendable { case launch, assistant }

    enum Entry: Identifiable {
        case user(id: UUID, text: String)
        case lume(LumeMessage)
        /// O que o app escreve na conversa ("✓ Draugr entrou em órbita").
        case note(id: UUID, text: String)

        var id: UUID {
            switch self {
            case .user(let id, _), .note(let id, _): id
            case .lume(let message): message.id
            }
        }
    }

    static let testDays = 7

    let kind: Kind
    private(set) var conversationID = UUID()
    private(set) var entries: [Entry] = []
    private(set) var draft: AgentManifest?
    private(set) var inferred: Set<ManifestField> = []
    private(set) var questions: [OpenQuestion] = []
    private(set) var issues: [ManifestIssue] = []
    /// Campos corrigidos à mão: nunca voltam a "deduzido".
    private(set) var userDefined: Set<ManifestField> = []
    private(set) var isThinking = false
    private(set) var isTesting = false
    private(set) var isLaunching = false
    private(set) var testResult: [PreviewItem]?
    /// O comportamento que o teste cobriu; mudou o rascunho, precisa testar de novo.
    private(set) var tested: AgentManifestDraft?
    /// Conexões sugeridas pelo Lume e as que você aceitou.
    private(set) var suggested: [Trajectory] = []
    private(set) var accepted: Set<UUID> = []
    private(set) var declined: Set<UUID> = []
    /// Respostas escolhidas nos cartões de pergunta, pela pergunta.
    var answers: [String: String] = [:]
    private(set) var chats: [ChatSummary] = []
    private(set) var agents: [AgentManifest]
    /// O Helper reiniciou e a conversa se perdeu (decisão 2).
    private(set) var isLost = false
    var notice: String?
    /// Painel do Lume: o estado de agora de cada cartão, pelo id (a mensagem guarda o de quando chegou).
    private(set) var cards: [UUID: LumeActionCard] = [:]
    /// Cartões esperando a resposta do Helper ao clique.
    private(set) var resolving: Set<UUID> = []

    @ObservationIgnored private let client: any RuntimeClient
    @ObservationIgnored private let hub: UpdateHub?
    @ObservationIgnored private var listener: Task<Void, Never>?
    @ObservationIgnored private var script: [String] = []

    init(client: any RuntimeClient, hub: UpdateHub? = nil, agents: [AgentManifest] = [], kind: Kind = .launch) {
        self.client = client
        self.hub = hub
        self.agents = agents
        self.kind = kind
    }

    // MARK: Leitura

    var presentation: LaunchPresentation { LaunchPresentation(chats: chats, agents: agents) }

    /// Ajustar depois do primeiro teste de um rascunho completo. Uma correção que pede teste novo
    /// não volta ao Descrever: o cabeçalho passa a "FALTA TESTAR".
    var step: LaunchStepper.Step {
        draft != nil && issues.isEmpty && questions.isEmpty && testResult != nil ? .adjust : .describe
    }

    var isTested: Bool {
        guard let draft, let tested else { return false }
        return AgentManifestDraft(draft) == tested
    }

    var isReadyToLaunch: Bool {
        draft != nil && issues.isEmpty && questions.isEmpty && isTested
    }

    /// As conexões que vão no lançamento.
    var acceptedTrajectories: [Trajectory] {
        suggested.filter { accepted.contains($0.id) }
    }

    func state(of field: ManifestField) -> ManifestFieldRow.State {
        LaunchPresentation.state(
            of: field, hasDraft: draft != nil, isThinking: isThinking, inferred: inferred,
            asking: Set(questions.compactMap { ManifestField(rawValue: $0.field) }), userDefined: userDefined, issues: issues
        )
    }

    func value(of field: ManifestField) -> String {
        guard let draft else { return "" }
        let value = presentation.value(of: field, in: draft, connections: acceptedTrajectories)
        return state(of: field) == .answer ? LaunchPresentation.asked(field, value) : value
    }

    var definedCount: Int {
        guard draft != nil else { return 0 }
        return ManifestField.allCases.filter {
            switch state(of: $0) {
            case .defined, .inferred: true
            default: false
            }
        }.count
    }

    /// Todas as perguntas abertas têm resposta escolhida.
    var hasAllAnswers: Bool {
        !questions.isEmpty && questions.allSatisfy { answers[$0.question] != nil }
    }

    // MARK: Ciclo

    /// - Parameter script: mensagens mandadas em ordem, cada uma depois da resposta à anterior
    ///   (a primeira vem da barra do Lume; as outras, da linha de comando nas capturas).
    func start(script: [String] = []) {
        guard listener == nil else { return }
        if let hub {
            let updates = hub.stream()
            listener = Task { [weak self] in
                for await update in updates { self?.apply(update) }
            }
        }
        self.script = script
        Task {
            await loadContext()
            sendNextScripted()
        }
    }

    func stop() {
        listener?.cancel()
        listener = nil
    }

    /// Painel do Lume: abre de novo com mensagens para mandar; a conversa de antes continua.
    func open(script more: [String]) {
        guard listener != nil else {
            start(script: more)
            return
        }
        script += more
        sendNextScripted()
    }

    /// Esc: descarta a conversa no Helper, sem perguntar.
    func cancel() {
        stop()
        let id = conversationID
        let client = client
        Task { _ = try? await client.send(.lumeCancel(conversationID: id)) }
    }

    private func loadContext() async {
        if case .snapshot(let snapshot)? = try? await client.send(.snapshot) { agents = snapshot.agents }
        // Sem WhatsApp conectado a lista fica vazia: a fonte mostra o fim do número.
        if case .chats(let list)? = try? await client.send(.listChats(query: nil)) { chats = list }
    }

    func apply(_ update: RuntimeUpdate) {
        switch update {
        case .lumeMessage(let id, let message) where id == conversationID:
            receive(message)
        case .snapshot(let snapshot):
            agents = snapshot.agents
        default:
            break
        }
    }

    private func receive(_ message: LumeMessage) {
        entries.append(.lume(message))
        isThinking = false
        for card in message.actions { cards[card.id] = card }
        // Conversa achada pela busca do Lume: fora das recentes carregadas, mas o rascunho a usa.
        let known = Set(chats.map(\.id))
        chats += message.chats.filter { !known.contains($0.id) }
        guard message.error == nil else {
            sendNextScripted()
            return
        }
        if let manifest = message.manifestDraft {
            draft = manifest
            inferred = Set(message.inferredFields.compactMap(ManifestField.init(rawValue:)))
            questions = message.questions
            issues = message.issues
            answers = answers.filter { key, _ in questions.contains { $0.question == key } }
        }
        if !message.connections.isEmpty { suggested = message.connections }
        // O Helper só manda o resultado quando ele vale para o rascunho que acompanha a mensagem.
        if let result = message.testResult, let manifest = message.manifestDraft ?? draft {
            testResult = result
            if Self.counts(result) { tested = AgentManifestDraft(manifest) }
        }
        sendNextScripted()
    }

    private func sendNextScripted() {
        guard !script.isEmpty, !isThinking else { return }
        let next = script.removeFirst()
        Task { await send(next) }
    }

    // MARK: Conversa

    func send(_ text: String) async {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !isThinking, !isLost else { return }
        entries.append(.user(id: UUID(), text: trimmed))
        isThinking = true
        notice = nil
        let request: RuntimeRequest = switch kind {
        case .launch: .lumeSend(conversationID: conversationID, text: trimmed)
        case .assistant: .lumeAsk(conversationID: conversationID, text: trimmed)
        }
        do {
            switch try await client.send(request) {
            case .ok: break
            case .failure(let message): fail(message)
            default: fail(RuntimeClientError.badReply.errorDescription ?? "")
            }
        } catch {
            fail(error.localizedDescription)
        }
    }

    /// As respostas escolhidas nos cartões viram uma mensagem só ("Só o grupo Produção · Notificação + tarefa").
    func confirmAnswers() async {
        let text = questions.compactMap { answers[$0.question] }.joined(separator: " · ")
        await send(text)
    }

    private func fail(_ message: String) {
        isThinking = false
        notice = message
    }

    /// O Helper caiu e voltou: a conversa dele se perdeu (decisão 2). Sem isso a tela ficaria
    /// "pensando" para sempre, e a próxima mensagem começaria uma conversa vazia sem aviso.
    func helperRestarted() {
        guard !entries.isEmpty else { return }
        isThinking = false
        isLost = true
        notice = nil
    }

    // MARK: Correções

    /// Uma correção à mão (campo, opção de nome ou JSON). O Helper valida e devolve os problemas.
    @discardableResult
    func update(_ incoming: AgentManifest) async -> Bool {
        // O mesmo formato que o Helper guarda: o id sai do nome (decisão 9). Sem isso, trocar o nome
        // deixaria o id antigo aqui, e as conexões e o Desfazer apontariam para um agente que não existe.
        let manifest = AgentManifestDraft(incoming).manifest(now: Date(), previous: draft)
        do {
            let response = try await client.send(.lumeUpdateDraft(conversationID: conversationID, manifest))
            switch response {
            case .ok, .invalid:
                let changed = ManifestField.changed(from: draft, to: manifest)
                userDefined.formUnion(changed)
                inferred.subtract(changed)
                questions.removeAll { ManifestField(rawValue: $0.field).map(changed.contains) ?? false }
                if let old = draft?.id, old != manifest.id { renameConnections(from: old, to: manifest.id) }
                draft = manifest
                if case .invalid(let found) = response { issues = found } else { issues = [] }
                notice = nil
                return issues.isEmpty
            case .failure(let message):
                if message.hasPrefix("A conversa com o Lume foi perdida") { isLost = true }
                notice = message
            default:
                notice = RuntimeClientError.badReply.errorDescription
            }
        } catch {
            notice = error.localizedDescription
        }
        return false
    }

    func choose(_ option: PlanetNameCandidate) async {
        guard var manifest = draft else { return }
        manifest.planet = option.name
        manifest.planetMeaning = option.meaning
        manifest.planetSource = option.source
        await update(manifest)
    }

    /// Recomeça depois de o Helper perder a conversa, com o rascunho atual como primeira mensagem.
    /// Sem rascunho (só no painel do Lume), começa uma conversa vazia.
    func restart() async {
        guard let draft, let json = try? OrbitaJSON.encode(AgentManifestDraft(draft)) else {
            reset()
            return
        }
        conversationID = UUID()
        isLost = false
        await send("Continue deste rascunho: " + String(decoding: json, as: UTF8.self))
    }

    /// "Nova conversa" no painel do Lume: descarta a de agora no Helper e começa outra, vazia.
    func reset() {
        let old = conversationID
        let client = client
        Task { _ = try? await client.send(.lumeCancel(conversationID: old)) }
        conversationID = UUID()
        entries = []
        clearDraft()
        cards = [:]
        resolving = []
        isThinking = false
        isLost = false
        notice = nil
        script = []
    }

    private func clearDraft() {
        draft = nil
        inferred = []
        questions = []
        issues = []
        userDefined = []
        testResult = nil
        tested = nil
        suggested = []
        accepted = []
        declined = []
        answers = [:]
    }

    // MARK: Cartões

    /// O cartão com o estado de agora.
    func current(_ card: LumeActionCard) -> LumeActionCard {
        cards[card.id] ?? card
    }

    /// O clique num cartão. Devolve o destino de um cartão "Abrir", para a casca navegar.
    @discardableResult
    func resolve(_ card: LumeActionCard, approve: Bool) async -> LumeDestination? {
        guard current(card).state == .pending, !resolving.contains(card.id), !isLost else { return nil }
        resolving.insert(card.id)
        defer { resolving.remove(card.id) }
        notice = nil
        do {
            let response = try await client.send(.lumeConfirm(conversationID: conversationID, action: card.id, approve: approve))
            var settled = current(card)
            switch response {
            case .ok:
                settled.state = approve ? .done : .declined
                cards[card.id] = settled
                return approve ? card.destination : nil
            case .failure(let message):
                if message.hasPrefix("A conversa com o Lume foi perdida") {
                    isLost = true
                    return nil
                }
                settled.state = .failed
                settled.error = message
                cards[card.id] = settled
            default:
                notice = RuntimeClientError.badReply.errorDescription
            }
        } catch {
            notice = error.localizedDescription
        }
        return nil
    }

    // MARK: Conexões

    /// O nome mudou e o id junto: as conexões sugeridas seguem o agente, com o mesmo id de conexão.
    private func renameConnections(from old: AgentID, to new: AgentID) {
        suggested = suggested.map { trajectory in
            Trajectory(
                id: trajectory.id, from: trajectory.from == .agent(old) ? .agent(new) : trajectory.from,
                to: trajectory.to == old ? new : trajectory.to, carries: trajectory.carries,
                condition: trajectory.condition, delivery: trajectory.delivery, isPaused: trajectory.isPaused
            )
        }
    }

    func accept(_ trajectory: Trajectory) {
        accepted.insert(trajectory.id)
        declined.remove(trajectory.id)
    }

    func decline(_ trajectory: Trajectory) {
        declined.insert(trajectory.id)
        accepted.remove(trajectory.id)
    }

    // MARK: Teste e lançamento

    func test() async {
        guard let draft, !isTesting else { return }
        isTesting = true
        defer { isTesting = false }
        do {
            switch try await client.send(.testOnHistory(draft, days: Self.testDays)) {
            case .testResult(let items):
                testResult = items
                if Self.counts(items) {
                    tested = AgentManifestDraft(draft)
                    notice = nil
                } else {
                    notice = "O teste não conseguiu decidir nenhuma mensagem. Confira a conexão e a chave e teste de novo."
                }
            case .failure(let message): notice = message
            default: notice = RuntimeClientError.badReply.errorDescription
            }
        } catch {
            notice = error.localizedDescription
        }
    }

    /// Lança e devolve o agente lançado. Só sai do botão "Lançar em órbita" (⌘↩). No painel do Lume
    /// o Helper lança o rascunho que guarda na conversa, e a conversa segue.
    func launch() async -> AgentManifest? {
        guard isReadyToLaunch, let draft, !isLaunching else { return nil }
        isLaunching = true
        defer { isLaunching = false }
        let request: RuntimeRequest = switch kind {
        case .launch: .launch(draft, trajectories: acceptedTrajectories)
        case .assistant: .lumeLaunch(conversationID: conversationID, trajectories: acceptedTrajectories)
        }
        do {
            switch try await client.send(request) {
            case .ok:
                var launched = draft
                launched.isEnabled = true
                switch kind {
                case .launch:
                    cancel()
                case .assistant:
                    clearDraft()
                    entries.append(.note(id: UUID(), text: "✓ \(launched.planet) entrou em órbita."))
                }
                return launched
            case .invalid(let found):
                issues = found
                notice = found.map(\.message).joined(separator: " ")
            case .failure(let message):
                notice = message
            default:
                notice = RuntimeClientError.badReply.errorDescription
            }
        } catch {
            notice = error.localizedDescription
        }
        return nil
    }

    /// O mesmo critério do Helper: teste em que tudo falhou não vale como teste.
    static func counts(_ items: [PreviewItem]) -> Bool {
        items.isEmpty || items.contains { $0.verdict != .failed }
    }

    // MARK: JSON

    var json: String {
        guard let draft, let data = try? OrbitaJSON.encode(AgentManifestDraft(draft), pretty: true) else { return "" }
        return String(decoding: data, as: UTF8.self)
    }

    /// Problemas do JSON digitado: fora do formato, ou o que o validador recusa.
    func problems(inJSON text: String) -> [String] {
        let draftFromText: AgentManifestDraft
        do {
            draftFromText = try OrbitaJSON.decode(AgentManifestDraft.self, from: text)
        } catch {
            return ["O JSON não está no formato do manifesto: \(Self.describe(error))"]
        }
        let manifest = draftFromText.manifest(now: Date(), previous: draft)
        return ManifestValidator().validate(manifest, existing: agents, mode: .create).map(\.message)
    }

    func applyJSON(_ text: String) async -> Bool {
        guard problems(inJSON: text).isEmpty, let decoded = try? OrbitaJSON.decode(AgentManifestDraft.self, from: text) else {
            return false
        }
        return await update(decoded.manifest(now: Date(), previous: draft))
    }

    private static func describe(_ error: any Error) -> String {
        switch error {
        case DecodingError.keyNotFound(let key, _): "falta o campo “\(key.stringValue)”."
        case DecodingError.typeMismatch(_, let context), DecodingError.valueNotFound(_, let context):
            "valor errado em “\(context.codingPath.map(\.stringValue).joined(separator: "."))”."
        case DecodingError.dataCorrupted(let context):
            context.codingPath.isEmpty ? "texto que não é JSON." : "valor inválido em “\(context.codingPath.map(\.stringValue).joined(separator: "."))”."
        default: error.localizedDescription
        }
    }
}
