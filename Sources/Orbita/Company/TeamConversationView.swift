import SwiftUI
import OrbitaCore
import OrbitaDesign

/// Uma conversa de equipe: o tema, a demanda de que ela trata (com a prioridade, o responsável e
/// o estado, que mudam ali), quem participa, a pausa da trava e as falas.
struct TeamConversationScreen: View {
    let model: CompanyModel
    let conversation: UUID
    @Binding var draft: String
    var attachments: Binding<DraftAttachments> = .constant(DraftAttachments())
    /// A proposta em que a conversa deve parar ao abrir.
    var spotlight: Binding<UUID?> = .constant(nil)
    /// Abre o painel Revisar PR de um PR da demanda.
    var review: (PullRequestTarget) -> Void = { _ in }

    private var detail: ConversationDetail? { model.conversations[conversation] }
    private var summary: Conversation? {
        detail?.conversation ?? model.snapshot.conversations.first { $0.id == conversation }?.conversation
    }
    /// A demanda como está agora: o retrato traz as abertas, a conversa traz também a fechada.
    private var demand: Demand? {
        guard let id = summary?.demandID else { return nil }
        return model.snapshot.demand(id) ?? detail?.demand
    }

    var body: some View {
        if let summary {
            VStack(spacing: 0) {
                header(summary)
                if let quote = demand?.quote { DemandQuoteBlock(quote: quote) }
                if let demand, demand.state.isOpen, !demand.openPullRequests.isEmpty { waiting(demand) }
                if let demand, !demand.deployingPullRequests.isEmpty { deploying(demand) }
                if summary.state == .paused { paused }
                Hairline(axis: .horizontal)
                ConversationView(
                    model: model, conversation: detail == nil ? nil : conversation, speaker: .lume,
                    opening: .init(title: "# \(summary.topic ?? "Conversa")", text: "Chame alguém com @ para começar."),
                    isTeam: true,
                    hint: model.snapshot.shiftIsOn ? nil : "Expediente desligado: a equipe guarda o que você escrever aqui e responde quando ele ligar.",
                    draft: $draft, attachments: attachments, spotlight: spotlight
                )
            }
        } else {
            Text(model.isConnected ? "Essa conversa não existe mais." : "Esperando o Helper para abrir a conversa…")
                .font(Tokens.Fonts.body)
                .foregroundStyle(Tokens.Colors.textTertiary)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    // MARK: Cabeçalho

    private func header(_ conversation: Conversation) -> some View {
        let opener = CompanyPresentation.origin(conversation.openedBy) { model.agent($0)?.planet }
        return HStack(alignment: .center, spacing: Tokens.Space.s12) {
            VStack(alignment: .leading, spacing: Tokens.Space.s6) {
                Text("# \(conversation.topic ?? "Conversa")")
                    .font(Tokens.Fonts.inspectorName)
                    .lineLimit(1)
                    .accessibilityAddTraits(.isHeader)
                HStack(spacing: Tokens.Space.s8) {
                    if let demand {
                        BoardTag(demand.ref).accessibilityLabel("Demanda \(demand.number)")
                        priorityMenu(demand)
                        assigneeMenu(demand)
                        stateMenu(demand)
                        if !demand.pullRequests.isEmpty { pullRequestMenu(demand) }
                    }
                    HUDLabel("Aberta por \(opener)", tracking: Tokens.Tracking.legend)
                }
            }
            Spacer(minLength: Tokens.Space.s12)
            ParticipantStack(conversation.participants.compactMap(model.agent))
        }
        .padding(.horizontal, Tokens.Space.s24)
        .padding(.vertical, Tokens.Space.s14)
    }

    private func change(_ demand: Demand, _ change: DemandChange) {
        Task { _ = await model.updateDemand(demand.id, change) }
    }

    /// Os PRs abertos da demanda, logo embaixo do cabeçalho: cada linha abre o painel Revisar PR.
    private func waiting(_ demand: Demand) -> some View {
        let requests = demand.openPullRequests
        return AsksBand(requests.map(CompanyPresentation.pullRequestAsk)) { id in
            guard let request = requests.first(where: { CompanyPresentation.pullRequestID($0) == id }) else { return }
            review(PullRequestTarget(demand: demand.id, url: request.url))
        }
        .frame(maxWidth: Tokens.Size.conversationColumn, alignment: .leading)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, Tokens.Space.s24)
        .padding(.bottom, Tokens.Space.s12)
    }

    /// Os PRs que tiveram merge pelo Órbita e ainda fazem deploy no GitHub: cada linha abre o que
    /// falhou ou o que roda no navegador.
    private func deploying(_ demand: Demand) -> some View {
        DeployBand(demand.deployingPullRequests) { link in
            guard let url = URL(string: link), url.scheme == "https" else { return }
            NSWorkspace.shared.open(url)
        }
        .frame(maxWidth: Tokens.Size.conversationColumn, alignment: .leading)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, Tokens.Space.s24)
        .padding(.bottom, Tokens.Space.s12)
    }

    /// Os PRs da demanda, um por repositório: o aberto abre o painel Revisar PR (onde o merge é
    /// feito), cada um abre no GitHub, e o Conferir lê o estado de todos de novo.
    private func pullRequestMenu(_ demand: Demand) -> some View {
        let requests = demand.pullRequests
        let tag = CompanyPresentation.pullRequestsTag(requests)
        let seen = requests.map(\.checkedAt).max() ?? Date()
        return OrbitaMenu {
            requests.flatMap { request -> [OrbitaMenuEntry] in
                let place: [String?] = [request.title, request.repository.isEmpty ? nil : request.repository, request.branch]
                var entries = [OrbitaMenuEntry.header(place.compactMap { $0 }.joined(separator: " · "))]
                if request.state == .open {
                    entries.append(.item(
                        requests.count == 1 ? "Revisar e fazer merge…" : "Revisar o \(request.title)…",
                        detail: "Checks, arquivos e diff", tone: .attention
                    ) { review(PullRequestTarget(demand: demand.id, url: request.url)) })
                }
                entries.append(.item(
                    requests.count == 1 ? "Abrir no GitHub" : "Abrir o \(request.title) no GitHub",
                    detail: request.state == .open ? nil : request.state.label.capitalized
                ) {
                    guard let url = URL(string: request.url), url.scheme == "https" else { return }
                    NSWorkspace.shared.open(url)
                })
                if let deploy = CompanyPresentation.deployMenuItem(request) {
                    // O deploy depois do merge: abre o que falhou ou o que roda; sem nada a abrir, só diz.
                    let tone: OrbitaMenuEntry.Tone = switch deploy.tone {
                    case .danger: .danger
                    case .attention: .attention
                    default: .normal
                    }
                    if let link = request.deploy?.link {
                        entries.append(.item(deploy.text, detail: deploy.detail, tone: tone) {
                            guard let url = URL(string: link), url.scheme == "https" else { return }
                            NSWorkspace.shared.open(url)
                        })
                    } else {
                        entries.append(.note([deploy.text, deploy.detail].compactMap { $0 }.joined(separator: " · "), tone: tone))
                    }
                }
                return entries
            }
            OrbitaMenuEntry.divider
            OrbitaMenuEntry.item("Conferir agora", detail: "Visto \(CompanyPresentation.time(seen))") {
                Task { await model.refreshPullRequest(demand.id) }
            }
        } label: { isOpen in
            BoardTag(String(tag.text.dropFirst(2)), tone: tag.tone, showsMenuIndicator: true, isOpen: isOpen)
        }
        .disabled(!model.isConnected)
        .accessibilityLabel(CompanyPresentation.pullRequests(requests) ?? "PR")
    }

    private func priorityMenu(_ demand: Demand) -> some View {
        OrbitaMenu {
            OrbitaMenuEntry.header("Prioridade")
            Demand.Priority.allCases.map { priority in
                .item(priority.label, isChecked: demand.priority == priority) { change(demand, DemandChange(priority: priority)) }
            }
        } label: { isOpen in
            BoardTag(demand.priority.label, tone: CompanyPresentation.priorityTone(demand.priority), showsMenuIndicator: true, isOpen: isOpen)
        }
        .disabled(!model.isConnected)
        .accessibilityLabel("Prioridade: \(demand.priority.label.lowercased())")
    }

    private func assigneeMenu(_ demand: Demand) -> some View {
        let name = demand.assignee.map { model.agent($0)?.planet ?? $0.rawValue }
        return OrbitaMenu {
            OrbitaMenuEntry.header("Responsável")
            model.agents.map { agent in
                .item(agent.planet, detail: agent.role, isChecked: demand.assignee == agent.id) {
                    change(demand, DemandChange(assignee: .agent(agent.id)))
                }
            }
            OrbitaMenuEntry.divider
            OrbitaMenuEntry.item("Ninguém", detail: "Volta a ser nova", isChecked: demand.assignee == nil) {
                change(demand, DemandChange(assignee: DemandChange.Assignment.none))
            }
        } label: { isOpen in
            BoardTag(name ?? "Sem responsável", showsMenuIndicator: true, isOpen: isOpen)
        }
        .disabled(!model.isConnected)
        .accessibilityLabel("Responsável: \(name ?? "ninguém")")
    }

    private func stateMenu(_ demand: Demand) -> some View {
        let state = CompanyPresentation.demandState(demand.state)
        // "Pede você" é o que o responsável marca; aqui só aparece quando é o estado atual.
        let states = Demand.State.allCases.filter { $0 != .needsYou || demand.state == .needsYou }
        return OrbitaMenu {
            OrbitaMenuEntry.header("Estado")
            states.map { option in
                let needsOwner = option == .queued || option == .inProgress || option == .needsYou
                return .item(
                    option.label, detail: option == .new ? "Sem responsável" : nil, isChecked: demand.state == option,
                    isEnabled: !needsOwner || demand.assignee != nil
                ) { change(demand, DemandChange(state: option)) }
            }
        } label: { isOpen in
            BoardTag(String(state.text.dropFirst(2)), tone: state.tone, showsMenuIndicator: true, isOpen: isOpen)
        }
        .disabled(!model.isConnected)
        .accessibilityLabel("Estado: \(demand.state.label.lowercased())")
    }

    // MARK: Trava

    private var paused: some View {
        HStack(alignment: .center, spacing: Tokens.Space.s12) {
            Text("◐ Pausada pela trava: \(Conversation.streakLimit) mensagens seguidas da equipe, sem proposta nem mudança de demanda. Escreva nela ou continue.")
                .font(Tokens.Fonts.caption)
                .foregroundStyle(Tokens.Colors.attention)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: Tokens.Space.s8)
            Button("Continuar") { Task { await model.resume(conversation) } }
                .buttonStyle(.orbita(.attention, height: Tokens.Size.reply))
                .disabled(!model.isConnected)
                .orbitaTip("Destrava a conversa: a equipe volta a responder nela")
        }
        .padding(.horizontal, Tokens.Space.s24)
        .padding(.bottom, Tokens.Space.s12)
    }
}

/// Abrir uma conversa de equipe: o tema e a primeira mensagem, que chama alguém com "@".
struct NewConversationView: View {
    let model: CompanyModel
    /// Abre a conversa criada.
    let open: (UUID) -> Void

    @State private var topic = ""
    @State private var text = ""
    @State private var isSaving = false
    @FocusState private var topicIsFocused: Bool

    private var canSave: Bool {
        !topic.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !isSaving && model.isConnected
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Tokens.Space.s16) {
                VStack(alignment: .leading, spacing: Tokens.Space.s6) {
                    Text("Nova conversa").font(Tokens.Fonts.inspectorName).accessibilityAddTraits(.isHeader)
                    Text("Uma conversa de equipe tem um tema e começa chamando alguém com @. Só quem é chamado acorda; quem responde pode chamar os outros.")
                        .font(Tokens.Fonts.body)
                        .foregroundStyle(Tokens.Colors.textTertiary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                FichaCard("Sobre o que é", caption: nil, count: (topic.count, Conversation.maxTopic)) {
                    FichaField("Tema") {
                        PromptField("Tema da conversa", text: $topic, prompt: "Revisão semanal dos contextos")
                            .focused($topicIsFocused)
                    }
                    FichaField("Primeira mensagem") {
                        PromptField("Primeira mensagem, arroba chama alguém", text: $text, prompt: "@Nome, o que você precisa", lines: 3...10)
                    }
                    if model.agents.isEmpty {
                        Text("Ainda não há agentes para chamar. Peça o primeiro ao Lume.")
                            .font(Tokens.Fonts.caption)
                            .foregroundStyle(Tokens.Colors.textMuted)
                    } else {
                        FlowLayout(spacing: Tokens.Space.s6) {
                            ForEach(model.agents) { agent in
                                ChoiceChip("@\(agent.planet)", isSelected: false) { call(agent.planet) }
                                    .accessibilityLabel("Chamar \(agent.planet)")
                            }
                        }
                    }
                    if !model.snapshot.shiftIsOn {
                        Text("◐ Expediente desligado: a conversa abre, e quem foi chamado responde quando ele ligar.")
                            .font(Tokens.Fonts.caption)
                            .foregroundStyle(Tokens.Colors.attention)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    if let notice = model.notice {
                        Text("✕ \(notice)")
                            .font(Tokens.Fonts.caption)
                            .foregroundStyle(Tokens.Colors.danger)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    HStack(spacing: Tokens.Space.s8) {
                        Button("Abrir conversa", action: save)
                            .buttonStyle(.orbita(.primary, height: Tokens.Size.buttonBar))
                            .disabled(!canSave)
                        if isSaving {
                            Text("◌ abrindo…").font(Tokens.Fonts.caption).foregroundStyle(Tokens.Colors.textTertiary)
                        }
                    }
                }
            }
            .frame(maxWidth: Tokens.Size.readingColumn, alignment: .leading)
            .padding(.horizontal, Tokens.Space.s24)
            .padding(.vertical, Tokens.Space.s20)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .onAppear { topicIsFocused = true }
    }

    /// Põe o "@Nome" na mensagem: completa o "@" em andamento ou acrescenta no fim.
    private func call(_ name: String) {
        if CompanyPresentation.mentionQuery(in: text) != nil {
            text = CompanyPresentation.completingMention(in: text, with: name)
        } else {
            text += (text.isEmpty || text.hasSuffix(" ") || text.hasSuffix("\n") ? "" : " ") + "@\(name) "
        }
    }

    private func save() {
        guard canSave else { return }
        isSaving = true
        Task {
            let conversation = await model.openConversation(topic: topic, text: text)
            isSaving = false
            if let conversation { open(conversation) }
        }
    }
}
