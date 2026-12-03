import Foundation
import Observation
import OrbitaCore

/// Estado do Log de decisões: a lista com filtros, o detalhe da decisão selecionada e o
/// formulário de correção. A decisão nunca muda; corrigir grava uma `Correction` pelo Helper.
@Observable
@MainActor
final class DecisionLogModel {
    enum Quick: Hashable { case actions, ignored, lowConfidence, corrected }

    /// O que deveria ter acontecido.
    enum Choice: Hashable {
        case task, ignore, confirm, right
        /// Só em decisão de quem organiza tarefas: o projeto estava errado, ou a tarefa não era repetida.
        case project, notDuplicate

        var title: String {
            switch self {
            case .task: "Virar tarefa"
            case .ignore: "Ignorar"
            case .confirm: "Pedir minha confirmação"
            case .right: "Estava certo"
            case .project: "Projeto errado"
            case .notDuplicate: "Não era duplicata"
            }
        }

        func verdict(for decision: Decision) -> Verdict {
            switch self {
            case .task, .notDuplicate: .task
            case .ignore: .ignored
            case .confirm: .needsApproval
            // "Projeto errado" mantém o veredito: o que muda é o projeto, em `taskOverride`.
            case .right, .project: decision.verdict
            }
        }
    }

    /// O projeto certo, em "Projeto errado".
    enum Destination: Hashable { case inbox, project(String) }

    enum Due: Hashable { case none, today, tomorrow }

    enum ProposalState: Equatable {
        case none, loading
        case ready
        case unavailable(String)
    }

    struct DaySection: Identifiable {
        let id: Date
        let title: String
        let entries: [DecisionEntry]
    }

    private(set) var entries: [DecisionEntry] = []
    private(set) var todayStats = (decisions: 0, actions: 0, corrected: 0)
    private(set) var projects: [Project] = []
    private(set) var detail: DecisionDetail?
    private(set) var notice: String?
    private(set) var isApplying = false

    var agentFilter: AgentID? { didSet { if agentFilter != oldValue { reload() } } }
    var quick: Quick? { didSet { if quick != oldValue { reload() } } }
    var search = "" { didSet { if search != oldValue { reload(after: .milliseconds(300)) } } }

    var selection: Decision.ID? {
        didSet {
            guard selection != oldValue else { return }
            resetForm()
            Task { await loadDetail() }
        }
    }

    // Formulário de correção
    var choice: Choice? { didSet { if choice != oldValue { choiceChanged() } } }
    var taskTitle = ""
    var projectName: String?
    /// Em "Projeto errado": para onde a tarefa vai. `nil` até você escolher.
    var destination: Destination? { didSet { if destination != oldValue { schedulePropose() } } }
    var due = Due.none
    /// Digitar o motivo não chama o modelo: a regra com ele sai pelo botão (`proposeAgain`).
    var reason = ""
    var ruleText = ""
    var makesRule = true
    private(set) var proposal: RuleProposal?
    private(set) var proposalState = ProposalState.none
    /// O motivo que foi junto no último pedido de regra.
    private(set) var proposedReason: String?

    @ObservationIgnored private let client: any RuntimeClient
    @ObservationIgnored private let hub: UpdateHub?
    @ObservationIgnored private let now: () -> Date
    @ObservationIgnored private var listener: Task<Void, Never>?
    @ObservationIgnored private var loadTask: Task<Void, Never>?
    @ObservationIgnored private var proposeTask: Task<Void, Never>?

    static let pageSize = 200
    /// Decisão a selecionar quando a lista chegar (vinda de "Ver no log" de uma tarefa).
    @ObservationIgnored private var wanted: UUID?

    /// Abre o log num agente e, se der, já na decisão que criou algo (pela correlação).
    func show(agent: AgentID?, correlation: UUID? = nil) {
        wanted = correlation
        quick = nil
        search = ""
        agentFilter = agent
        reload()
    }

    init(client: any RuntimeClient, hub: UpdateHub? = nil, now: @escaping () -> Date = { Date() }) {
        self.client = client
        self.hub = hub
        self.now = now
    }

    func start() {
        if listener == nil, let hub {
            let updates = hub.stream()
            listener = Task { [weak self] in
                for await update in updates {
                    switch update {
                    case .decisionAppended: self?.reload(after: .milliseconds(400))
                    case .projectsChanged(let list): self?.projects = list
                    default: break
                    }
                }
            }
        }
        reload()
    }

    // MARK: Lista

    private var query: DecisionQuery {
        var query = DecisionQuery(limit: Self.pageSize)
        if let agentFilter { query.agents = [agentFilter] }
        switch quick {
        case .actions: query.verdicts = Verdict.allCases.filter { $0 != .ignored && $0 != .failed }
        case .ignored: query.verdicts = [.ignored]
        case .lowConfidence: query.maxConfidence = .medium
        case .corrected: query.onlyCorrected = true
        case nil: break
        }
        let text = search.trimmingCharacters(in: .whitespacesAndNewlines)
        if !text.isEmpty { query.search = text }
        return query
    }

    private func reload(after delay: Duration = .zero) {
        loadTask?.cancel()
        loadTask = Task { [weak self] in
            if delay > .zero { try? await Task.sleep(for: delay) }
            guard !Task.isCancelled else { return }
            await self?.load()
        }
    }

    func load() async {
        let asked = query
        do {
            guard case .decisionLog(let list) = try await client.send(.decisionLog(asked)) else {
                throw RuntimeClientError.badReply
            }
            guard asked == query else { return }
            entries = list
            notice = nil
            // O resumo do dia olha tudo, não só o que o filtro deixou passar.
            if case .decisionLog(let all)? = try? await client.send(.decisionLog(DecisionQuery(limit: 500))) {
                let start = Calendar.current.startOfDay(for: now())
                let today = all.filter { $0.decision.createdAt >= start }
                todayStats = (
                    today.count,
                    today.filter { $0.decision.verdict != .ignored && $0.decision.verdict != .failed }.count,
                    today.filter(\.isCorrected).count
                )
            }
            if case .projects(let list)? = try? await client.send(.projects) { projects = list }
        } catch {
            notice = error.localizedDescription
        }
        if let wanted, let match = entries.first(where: { $0.decision.correlationID == wanted }) {
            self.wanted = nil
            if selection == match.id { await loadDetail() } else { selection = match.id }
        } else if selection == nil || !entries.contains(where: { $0.id == selection }) {
            selection = entries.first?.id
        } else {
            await loadDetail()
        }
    }

    /// "Hoje: 38 decisões · 6 ações · 1 em correção"
    var summary: String {
        var parts = ["\(todayStats.decisions) \(todayStats.decisions == 1 ? "decisão" : "decisões")"]
        parts.append("\(todayStats.actions) \(todayStats.actions == 1 ? "ação" : "ações")")
        if todayStats.corrected > 0 {
            parts.append("\(todayStats.corrected) \(todayStats.corrected == 1 ? "corrigida" : "corrigidas")")
        }
        return "Hoje: " + parts.joined(separator: " · ")
    }

    var sections: [DaySection] {
        let calendar = Calendar.current
        let grouped = Dictionary(grouping: entries) { calendar.startOfDay(for: $0.decision.createdAt) }
        return grouped.keys.sorted(by: >).map { day in
            DaySection(
                id: day, title: DayLabel.text(for: day, relativeTo: now(), calendar: calendar).uppercased(),
                entries: grouped[day] ?? []
            )
        }
    }

    // MARK: Detalhe

    private func loadDetail() async {
        guard let id = selection else {
            detail = nil
            return
        }
        guard case .decisionDetail(let fresh)? = try? await client.send(.decisionDetail(id)), id == selection else {
            if id == selection, detail?.entry.id != id { detail = nil }
            return
        }
        detail = fresh
    }

    // MARK: Correção

    /// As opções que fazem sentido para esta decisão: o que ela já fez não é oferecido, e quem
    /// diz que tipo de correção cabe é o Helper (`DecisionDetail.mode`).
    func choices(for detail: DecisionDetail) -> [Choice] {
        let decision = detail.entry.decision
        var options: [Choice]
        switch detail.mode {
        case .verdict: options = [.task, .ignore, .confirm].filter { $0.verdict(for: decision) != decision.verdict }
        case .project: options = [.project]
        case .duplicate: options = [.notDuplicate]
        case .confirmOnly: options = []
        }
        if decision.verdict != .failed { options.append(.right) }
        return options
    }

    /// Por que só dá para confirmar, quando é o caso.
    func confirmOnlyHint(for detail: DecisionDetail) -> String? {
        guard detail.mode == .confirmOnly else { return nil }
        switch detail.entry.decision.verdict {
        case .failed: return "Uma falha não tem o que corrigir aqui: a tarefa ficou como estava."
        case .promptGenerated: return "Para refazer o prompt, use “Gerar de novo” na tarefa."
        case .needsApproval, .task, .reclassified: return "Mover ou mesclar tarefas se decide em “Aguardando você”."
        default: return "Esta decisão só aceita confirmação."
        }
    }

    var needsTask: Bool { choice == .task || choice == .confirm }

    var canApply: Bool {
        guard let choice, let detail, !detail.entry.isCorrected, !isApplying else { return false }
        if choice == .task || choice == .confirm {
            return !taskTitle.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
        if choice == .project { return destination != nil }
        return true
    }

    /// "Escolher o projeto…", "Caixa geral" ou o nome do projeto.
    var destinationTitle: String {
        switch destination {
        case nil: "Escolher o projeto…"
        case .some(let chosen): Self.title(of: chosen)
        }
    }

    /// O exemplo no campo do motivo muda com o que está sendo corrigido.
    var reasonPrompt: String {
        switch choice {
        case .project: "Ex.: pedido sobre o site é do Site novo."
        case .notDuplicate: "Ex.: são dois clientes diferentes."
        default: "Ex.: quando me marcam com @, é comigo."
        }
    }

    /// "Loja · hoje"
    var placement: String {
        var parts = [projectName ?? "Caixa geral"]
        switch due {
        case .none: break
        case .today: parts.append("hoje")
        case .tomorrow: parts.append("amanhã")
        }
        return parts.joined(separator: " · ")
    }

    private func resetForm() {
        proposeTask?.cancel()
        choice = nil
        taskTitle = ""
        projectName = nil
        destination = nil
        due = .none
        reason = ""
        ruleText = ""
        makesRule = true
        proposal = nil
        proposalState = .none
        proposedReason = nil
    }

    func cancelCorrection() {
        resetForm()
    }

    private func choiceChanged() {
        // Parte da tarefa que o agente chegou a propor, quando houve.
        if needsTask, taskTitle.isEmpty, let detail {
            for output in detail.outputs {
                if case .task(let draft) = output.payload {
                    taskTitle = draft.title
                    projectName = projects.first { $0.name.foldedForMatching == draft.projectHint?.foldedForMatching }?.name
                    break
                }
            }
        }
        // Sem sugestão do agente, o projeto vem de quem mandou a mensagem.
        if needsTask, projectName == nil, let message = detail?.entry.message {
            projectName = projects.first { $0.people.contains(message.chat) || $0.people.contains(message.sender) }?.name
        }
        schedulePropose()
    }

    private func correction(for detail: DecisionDetail, choice: Choice) -> Correction {
        var override: TaskDraft?
        if choice == .task || choice == .confirm {
            let calendar = Calendar.current
            let dueDate: Date? = switch due {
            case .none: nil
            case .today: calendar.date(bySettingHour: 18, minute: 0, second: 0, of: now())
            case .tomorrow: calendar.date(byAdding: .day, value: 1, to: now()).flatMap {
                calendar.date(bySettingHour: 18, minute: 0, second: 0, of: $0)
            }
            }
            override = TaskDraft(
                title: taskTitle.trimmingCharacters(in: .whitespacesAndNewlines), projectHint: projectName, due: dueDate,
                sourceMessageIDs: detail.entry.message.map { [$0.id] } ?? []
            )
        }
        if choice == .project, let destination {
            // O título é o da tarefa que o organizador recebeu; o Helper confere e grava o de agora.
            var title = ""
            for output in detail.outputs {
                if case .task(let draft) = output.payload { title = draft.title; break }
            }
            var name: String?
            if case .project(let chosen) = destination { name = chosen }
            override = TaskDraft(title: title, projectHint: name)
        }
        let why = reason.trimmingCharacters(in: .whitespacesAndNewlines)
        return Correction(
            decision: detail.entry.id, expected: choice.verdict(for: detail.entry.decision), taskOverride: override,
            reason: why.isEmpty ? nil : why
        )
    }

    private var trimmedReason: String { reason.trimmingCharacters(in: .whitespacesAndNewlines) }

    /// O motivo mudou desde a regra que está na tela: dá para pedir outra, agora com ele. É um
    /// botão, e não a digitação, que chama o modelo.
    var canProposeAgain: Bool {
        guard let choice, choice != .right, choice != .project || destination != nil else { return false }
        guard proposalState != .none, proposalState != .loading, let proposedReason else { return false }
        return trimmedReason != proposedReason
    }

    func proposeAgain() {
        guard canProposeAgain else { return }
        schedulePropose(keepingShown: true)
    }

    /// Os destinos de "Projeto certo": a Caixa geral e os projetos, menos onde o agente pôs a
    /// tarefa, que é justamente o que está errado.
    var destinationChoices: [Destination] {
        let all = [Destination.inbox] + projects.map { .project($0.name) }
        guard let detail else { return all }
        for output in detail.outputs {
            guard case .task(let draft) = output.payload else { continue }
            let placed = draft.projectHint?.foldedForMatching ?? ""
            return all.filter { choice in
                switch choice {
                case .inbox: !placed.isEmpty
                case .project(let name): name.foldedForMatching != placed
                }
            }
        }
        return all
    }

    static func title(of destination: Destination) -> String {
        switch destination {
        case .inbox: "Caixa geral"
        case .project(let name): name
        }
    }

    /// Pede a regra que resultaria da correção que está no formulário. Só é chamado por uma escolha
    /// (a opção, o projeto certo) ou pelo botão de propor de novo.
    /// - Parameter keepingShown: o motivo mudou, a correção é a mesma: a regra que está na tela
    ///   continua valendo até a nova chegar. Quando a opção ou o projeto mudam, ela sai na hora:
    ///   quem aplicar nesse meio-tempo não leva a regra de outra correção.
    private func schedulePropose(keepingShown: Bool = false) {
        proposeTask?.cancel()
        if !keepingShown { proposal = nil }
        // Em "Projeto errado" a regra só é proposta depois de o projeto certo ser escolhido.
        guard let detail, let choice, choice != .right, choice != .project || destination != nil else {
            proposal = nil
            proposalState = .none
            proposedReason = nil
            return
        }
        let shown = proposal
        if shown == nil { proposalState = .loading }
        let asked = correction(for: detail, choice: choice)
        let destination = self.destination
        proposedReason = asked.reason ?? ""
        proposeTask = Task { [weak self] in
            guard let self else { return }
            let response = try? await self.client.send(.proposeRule(asked))
            guard !Task.isCancelled, self.selection == detail.entry.id, self.choice == choice,
                  self.destination == destination else { return }
            switch response {
            case .ruleProposal(let fresh):
                // Texto que a pessoa já editou à mão não é trocado pela proposta nova.
                if shown == nil || self.ruleText == shown?.rule.text { self.ruleText = fresh.rule.text }
                self.proposal = fresh
                self.proposalState = .ready
            case .failure(let message):
                self.proposal = nil
                self.proposalState = .unavailable(message)
            default:
                self.proposal = nil
                self.proposalState = .unavailable("Não deu para propor uma regra agora.")
            }
        }
    }

    func applyCorrection() async {
        guard canApply, let detail, let choice else { return }
        isApplying = true
        defer { isApplying = false }
        var rule: Rule?
        var similar = 0
        if choice != .right, makesRule, let proposal, proposalState == .ready {
            let text = ruleText.trimmingCharacters(in: .whitespacesAndNewlines)
            if !text.isEmpty {
                rule = Rule(id: proposal.rule.id, kind: proposal.rule.kind, text: text, origin: proposal.rule.origin)
                similar = proposal.similar.count
            }
        }
        let base = correction(for: detail, choice: choice)
        let correction = Correction(
            id: base.id, decision: base.decision, expected: base.expected, taskOverride: base.taskOverride,
            reason: base.reason, reprocessSimilar: rule != nil && similar > 0
        )
        do {
            switch try await client.send(.correct(correction, rule: rule)) {
            case .ok:
                resetForm()
                await load()
                notice = nil
            case .invalid(let issues): notice = issues.map(\.message).joined(separator: " ")
            case .failure(let message): notice = message
            default: notice = RuntimeClientError.badReply.errorDescription
            }
        } catch {
            notice = error.localizedDescription
        }
    }
}
