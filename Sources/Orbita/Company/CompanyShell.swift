import SwiftUI
import OrbitaCore
import OrbitaDesign

/// Onde a janela da empresa está.
enum CompanyRoute: Hashable, Sendable {
    enum AgentTab: Hashable, Sendable { case chat, ficha }

    /// A conversa com o Lume: a recepção.
    case lume
    /// O céu: a equipe nos anéis, quem divide conversa com quem e quem responde a quem agora.
    case sky
    /// Todas as órbitas: abrir, criar, editar e apagar.
    case orbits
    case agent(AgentID, AgentTab)
    /// O quadro de demandas.
    case demands
    case proposals
    /// O que a equipe aprendeu resolvendo pedidos.
    case lessons
    /// Uma conversa de equipe.
    case conversation(UUID)
    case newConversation
    case settings

    var agent: AgentID? {
        if case .agent(let id, _) = self { return id }
        return nil
    }
}

/// A janela da empresa de uma órbita (`docs/ARCHITECTURE.md`): o cabeçalho com o expediente, a barra lateral (a
/// equipe, Demandas, Propostas e as conversas de equipe) e, no meio, a tela escolhida.
struct CompanyShell: View {
    let model: CompanyModel
    /// Todas as órbitas, para o seletor; `nil` nas prévias de uma empresa só.
    let orbits: OrbitsModel?
    /// Os limites do plano do Claude Code, os mesmos da barra de menus.
    let plan: PlanUsageModel?
    /// Pedidos de fora da janela (a barra de menus).
    let router: AppRouter?
    /// As mensagens que a linha de comando manda à conversa aberta (`--lume=`), uma depois da outra.
    private let script: [String]

    /// A tela aberta, os rascunhos e as edições: ficam com a órbita, não com a janela.
    @State private var memory: ShellMemory
    /// A conversa pedida na abertura pelo número (`--screen=conversa:3`), até o retrato chegar.
    @State private var wantedConversation: Int?
    /// O PR da demanda pedida na abertura pelo número (`--screen=pr:6`), até o retrato chegar.
    @State private var wantedReview: Int?
    /// O PR aberto no painel Revisar PR, por cima da janela.
    @State private var reviewing: PullRequestTarget?
    @State private var didRunScript = false
    @State private var confirmsClearing = false
    /// O ⌘K: o painel de comando por cima da janela.
    @State private var palette: CommandPaletteModel
    @State private var isPaletteOpen = false
    private let showsPalette: Bool
    /// O que o painel de comando mandou dizer ao Lume e ainda não foi.
    @State private var lumeOutbox: [String] = []
    /// A proposta em que a próxima conversa deve parar: o "Responder" da faixa do agente e da tela Propostas.
    @State private var spotlight: UUID?

    private typealias DraftKey = ShellMemory.DraftKey

    private var route: CompanyRoute {
        get { memory.route }
        nonmutating set { memory.route = newValue }
    }

    init(
        model: CompanyModel, orbits: OrbitsModel? = nil, plan: PlanUsageModel? = nil, router: AppRouter? = nil,
        memory: ShellMemory? = nil, route: CompanyRoute = .lume,
        conversation: Int? = nil, review: Int? = nil, script: [String] = [], showsPalette: Bool = false
    ) {
        self.model = model
        self.orbits = orbits
        self.plan = plan
        self.showsPalette = showsPalette
        self._palette = State(initialValue: CommandPaletteModel(company: model, orbits: orbits))
        self.router = router
        self.script = script
        self._memory = State(initialValue: memory ?? ShellMemory(route: route))
        self._wantedConversation = State(initialValue: conversation)
        self._wantedReview = State(initialValue: review)
    }

    var body: some View {
        VStack(spacing: 0) {
            CompanyHeader(model: model, onSearch: openPalette)
            HStack(spacing: 0) {
                CompanySidebar(model: model, orbits: orbits, route: $memory.route)
                screen.frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .frame(minWidth: Tokens.Size.windowMin.width, minHeight: Tokens.Size.windowMin.height)
        .background(Tokens.Colors.bg)
        .background(WindowChrome(onWindow: attachWindow))
        .background { if let router { WindowOpenerLink(router: router) } }
        .ignoresSafeArea()
        .preferredColorScheme(.dark)
        .foregroundStyle(Tokens.Colors.textPrimary)
        .environment(\.orbitaTipsEnabled, !isPaletteOpen)
        .overlay {
            if isPaletteOpen {
                ZStack(alignment: .top) {
                    // Clicar fora fecha, como o Esc.
                    Color.black.opacity(Tokens.Opacity.scrim)
                        .contentShape(Rectangle())
                        .onTapGesture { isPaletteOpen = false }
                        .accessibilityHidden(true)
                    CommandPaletteView(model: palette)
                        .shadow(color: .black.opacity(Tokens.Glow.toast.opacity), radius: Tokens.Glow.toast.radius, y: Tokens.Glow.toast.y)
                        .padding(.top, Tokens.Size.commandPaletteTop)
                        .accessibilityAddTraits(.isModal)
                }
            }
        }
        .sheet(item: $reviewing) { target in PullRequestReviewSheet(model: model, target: target) }
        .task { if showsPalette { openPalette() } }
        // Abre a conversa da tela no Helper: ao chegar nela e de novo quando a conexão volta.
        .task(id: Opening(route: route, isConnected: model.isConnected, direct: route.agent.flatMap(model.directChoice(for:)))) {
            await openConversation()
        }
        .onChange(of: model.agents.map(\.id)) { dropDeleted() }
        .onChange(of: model.snapshot.conversations.map(\.id), initial: true) {
            openWanted()
            openWantedReview()
        }
        .onChange(of: router?.pending, initial: true) { follow() }
    }

    private struct Opening: Hashable {
        let route: CompanyRoute
        let isConnected: Bool
        /// Na página do agente, a conversa direta escolhida na lista.
        let direct: CompanyModel.DirectChoice?
    }

    /// A janela se apresenta ao roteador, que cuida de sair do Dock quando ela fecha.
    private var attachWindow: (@MainActor (NSWindow) -> Void)? {
        guard let router else { return nil }
        return { window in router.attach(window) }
    }

    /// Da barra de menus, das notificações e do painel de comando chegam o Lume, as Propostas, uma
    /// conversa ou outra tela da janela.
    private func follow() {
        guard let destination = router?.take(in: orbits?.currentID) else { return }
        go(to: destination)
    }

    private func go(to destination: AppDestination) {
        switch destination {
        case .lume(let texts):
            route = .lume
            // "Pedir ao Lume": a mensagem vai assim que a conversa com ele abrir.
            lumeOutbox += texts
            Task { await flushLume() }
        case .proposals: route = .proposals
        case .conversation(let id): open(id)
        case .company(let wanted): route = wanted
        }
    }

    private func flushLume() async {
        guard !lumeOutbox.isEmpty, model.isConnected, let lume = await model.openLume() else { return }
        let texts = lumeOutbox
        lumeOutbox = []
        for text in texts {
            guard await model.send(text, to: lume) else { return }
        }
    }

    private func openPalette() {
        palette.navigate = { destination in go(to: destination) }
        palette.close = { isPaletteOpen = false }
        isPaletteOpen = true
        Task { await palette.opened() }
    }

    /// A conversa pedida pelo número abre quando o retrato a traz.
    /// `--screen=pr:<número>`: a conversa da demanda, com o primeiro PR aberto dela no painel.
    private func openWantedReview() {
        guard let number = wantedReview, let demand = model.snapshot.demands.first(where: { $0.number == number }) else { return }
        wantedReview = nil
        open(demand.conversationID)
        if let request = demand.openPullRequests.first { reviewing = PullRequestTarget(demand: demand.id, url: request.url) }
    }

    private func openWanted() {
        guard let number = wantedConversation,
              let found = model.snapshot.conversations.first(where: { $0.conversation.number == number })?.conversation else { return }
        wantedConversation = nil
        go(to: found)
    }

    /// Vai à tela da conversa; a direta fica escolhida na lista da página do agente.
    private func go(to conversation: Conversation) {
        if let agent = conversation.agent { model.choose(.conversation(conversation.id), for: agent) }
        route = CompanyShell.route(to: conversation)
    }

    /// A tela de uma conversa: a do Lume, a direta na aba do agente, a de equipe.
    static func route(to conversation: Conversation) -> CompanyRoute {
        switch conversation.kind {
        case .lume: .lume
        case .direct(let agent): .agent(agent, .chat)
        case .team: .conversation(conversation.id)
        }
    }

    /// Abre a conversa em que se responde ao que o agente espera: na proposta, a tela para no cartão;
    /// na demanda com um PR aberto só, o painel Revisar PR abre por cima da conversa dela.
    private func open(_ ask: AgentAsk) {
        if case .proposal(let proposal) = ask { spotlight = proposal.id }
        open(ask.conversationID)
        if case .demand(let demand) = ask, demand.openPullRequests.count == 1, let request = demand.openPullRequests.first {
            reviewing = PullRequestTarget(demand: demand.id, url: request.url)
        }
    }

    private func open(_ conversation: UUID) {
        if let known = model.snapshot.conversations.first(where: { $0.id == conversation })?.conversation {
            go(to: known)
        } else {
            route = .conversation(conversation)
        }
    }

    private func openConversation() async {
        guard model.isConnected else { return }
        var conversation: UUID?
        switch route {
        case .lume: conversation = await model.openLume()
        case .agent(let id, _):
            switch model.directChoice(for: id) {
            case .conversation(let chosen)?:
                // A escolha fica: a lista não troca a conversa aberta quando outra anda.
                model.choose(.conversation(chosen), for: id)
                await model.reload(chosen)
                conversation = model.conversations[chosen] == nil ? nil : chosen
            case .new?:
                return
            case nil:
                // Nenhuma conversa ainda: a Geral nasce.
                conversation = await model.openDirect(id)
            }
        case .conversation(let id):
            await model.reload(id)
            conversation = model.conversations[id] == nil ? nil : id
        case .sky, .orbits, .demands, .proposals, .lessons, .newConversation, .settings: return
        }
        if route == .lume { await flushLume() }
        guard let conversation, !didRunScript, !script.isEmpty else { return }
        didRunScript = true
        for text in script {
            guard await model.send(text, to: conversation) else { return }
            let deadline = ContinuousClock.now + .seconds(20)
            while model.conversations[conversation]?.isThinking == true, ContinuousClock.now < deadline {
                try? await Task.sleep(for: .milliseconds(50))
            }
        }
    }

    /// Quem saiu da equipe sai da tela, com a edição que estava aberta.
    private func dropDeleted() {
        let alive = Set(model.agents.map(\.id))
        memory.fichas = memory.fichas.filter { alive.contains($0.key) }
        memory.messageDrafts = memory.messageDrafts.filter { entry in
            if case .agent(let id) = entry.key { return alive.contains(id) }
            return true
        }
        memory.attachmentDrafts = memory.attachmentDrafts.filter { entry in
            if case .agent(let id) = entry.key { return alive.contains(id) }
            return true
        }
        // Antes de conectar a equipe ainda não chegou: a tela pedida na abertura espera.
        if model.isConnected, let agent = route.agent, !alive.contains(agent) { route = .lume }
    }

    private func messageDraft(_ key: DraftKey) -> Binding<String> {
        Binding(get: { memory.messageDrafts[key] ?? "" }, set: { memory.messageDrafts[key] = $0.isEmpty ? nil : $0 })
    }

    private func attachmentDraft(_ key: DraftKey) -> Binding<DraftAttachments> {
        Binding(get: { memory.attachmentDrafts[key] ?? DraftAttachments() }, set: { memory.attachmentDrafts[key] = $0.isEmpty ? nil : $0 })
    }

    private func ficha(_ agent: Agent) -> Binding<FichaDraft> {
        Binding(get: { memory.fichas[agent.id] ?? FichaDraft(agent) }, set: { memory.fichas[agent.id] = $0 })
    }

    // MARK: Telas

    @ViewBuilder
    private var screen: some View {
        switch route {
        case .lume:
            lume
        case .sky:
            SkyView(model: model) { route = $0 }
        case .orbits:
            if let orbits { OrbitsView(orbits: orbits) }
        case .agent(let id, let tab):
            if let agent = model.agent(id) {
                agentScreen(agent, tab: tab)
            } else {
                missingAgent
            }
        case .demands:
            DemandsView(model: model, open: open)
        case .proposals:
            ProposalsView(model: model) { open(.proposal($0)) }
        case .lessons:
            LessonsView(model: model)
        case .conversation(let id):
            TeamConversationScreen(
                model: model, conversation: id, draft: messageDraft(.conversation(id)), attachments: attachmentDraft(.conversation(id)),
                spotlight: $spotlight, review: { reviewing = $0 }
            )
                // O campo e a rolagem são desta conversa: outra conversa, outra tela.
                .id(id)
        case .newConversation:
            NewConversationView(model: model, open: open)
        case .settings:
            CompanySettingsView(
                model: model, plan: plan, phone: orbits?.phone, orbit: orbits?.hasSeveral == true ? orbits?.currentOrbit : nil,
                manualDraft: $memory.manualDraft
            )
        }
    }

    private var lume: some View {
        let detail = model.lumeConversation.flatMap { model.conversations[$0] }
        return VStack(spacing: 0) {
            HStack(spacing: Tokens.Space.s12) {
                LumeStar(size: Tokens.Size.avatar)
                VStack(alignment: .leading, spacing: Tokens.Space.s2) {
                    Text("Lume").font(Tokens.Fonts.inspectorName).accessibilityAddTraits(.isHeader)
                    Text("Recepção · aciona a equipe para o que você pede; cria e ajusta os agentes e o manual com o seu Aprovar")
                        .font(Tokens.Fonts.caption)
                        .foregroundStyle(Tokens.Colors.textTertiary)
                }
                Spacer(minLength: Tokens.Space.s12)
                Button("Limpar conversa…") { confirmsClearing = true }
                    .buttonStyle(.orbita(.secondary, height: Tokens.Size.buttonBar))
                    .disabled(detail?.messages.isEmpty != false || !model.isConnected)
                    .orbitaTip("Apaga as mensagens desta conversa. A equipe e o manual ficam.")
            }
            .padding(.horizontal, Tokens.Space.s24)
            .padding(.vertical, Tokens.Space.s14)
            Hairline(axis: .horizontal)
            ConversationView(
                model: model, conversation: model.lumeConversation, speaker: .lume,
                opening: .init(
                    title: model.agents.isEmpty ? "Comece a equipe pelo Lume" : "Fale com o Lume",
                    text: "O Lume é o agente principal da empresa: cria agentes, ajusta a ficha de cada um e o manual, e aciona a equipe para atender o que você pede, com o expediente ligado ou não. O que muda a equipe vira um cartão, e nada muda antes do seu Aprovar.",
                    suggestions: ["Quero criar um agente", "Quem está na equipe?", "O que você consegue fazer?"]
                ),
                draft: messageDraft(.lume), attachments: attachmentDraft(.lume)
            )
        }
        .alert("Limpar a conversa com o Lume?", isPresented: $confirmsClearing) {
            Button("Limpar", role: .destructive) { Task { await model.clearLume() } }
            Button("Cancelar", role: .cancel) {}
        } message: {
            Text("As mensagens e as propostas ainda sem resposta saem. Os agentes e o manual ficam.")
        }
    }

    private func agentScreen(_ agent: Agent, tab: CompanyRoute.AgentTab) -> some View {
        let asks = model.snapshot.asks(of: agent.id)
        // O mesmo estado da barra lateral: quem espera você diz "◐ PEDE VOCÊ" aqui também.
        let work = model.snapshot.work(of: agent.id)
        let activity = CompanyPresentation.memberState(model.activity(of: agent.id), needsUser: !asks.isEmpty, work: work)
        return VStack(spacing: 0) {
            HStack(spacing: Tokens.Space.s12) {
                PlanetSphere(color: agent.color, size: Tokens.Size.avatar)
                    .frame(width: Tokens.Size.avatar, height: Tokens.Size.avatar)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: Tokens.Space.s2) {
                    HStack(alignment: .firstTextBaseline, spacing: Tokens.Space.s10) {
                        Text(agent.planet).font(Tokens.Fonts.inspectorName).accessibilityAddTraits(.isHeader)
                        HUDLabel(activity.text, color: activity.tone.color, tracking: Tokens.Tracking.legend)
                            .accessibilityLabel(
                                CompanyPresentation.spokenMemberState(model.activity(of: agent.id), needsUser: !asks.isEmpty, work: work)
                            )
                    }
                    Text("\(agent.role) · \(ModelCatalog.label(of: agent.model.model) ?? agent.model.model)")
                        .font(Tokens.Fonts.caption)
                        .foregroundStyle(Tokens.Colors.textTertiary)
                        .lineLimit(1)
                }
                Spacer(minLength: Tokens.Space.s12)
                SegmentedControl(
                    "O que ver de \(agent.planet)",
                    options: [.init(CompanyRoute.AgentTab.chat, "Conversa"), .init(.ficha, memory.fichas[agent.id]?.isDirty == true ? "Ficha ◐" : "Ficha")],
                    selection: Binding(get: { tab }, set: { route = .agent(agent.id, $0) }),
                    fillsWidth: false
                )
            }
            .padding(.horizontal, Tokens.Space.s24)
            .padding(.vertical, Tokens.Space.s14)
            if case .failing(let reason) = model.activity(of: agent.id) {
                Text("✕ O último turno de \(agent.planet) falhou: \(reason)")
                    .font(Tokens.Fonts.caption)
                    .foregroundStyle(Tokens.Colors.danger)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, Tokens.Space.s24)
                    .padding(.bottom, Tokens.Space.s10)
            }
            if !asks.isEmpty {
                // O que o agente espera de você, a um clique: vale nas duas abas.
                AsksBand(asks.map { CompanyPresentation.askLine($0, in: model.snapshot) }) { id in
                    if let ask = asks.first(where: { $0.id == id }) { open(ask) }
                }
                .frame(maxWidth: Tokens.Size.conversationColumn, alignment: .leading)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, Tokens.Space.s24)
                .padding(.bottom, Tokens.Space.s12)
                // A faixa é deste agente: o "Mais N" aberto não passa para o seguinte.
                .id(agent.id)
            }
            Hairline(axis: .horizontal)
            switch tab {
            case .chat:
                HStack(spacing: 0) {
                    DirectConversationsList(model: model, agent: agent) { open($0) }
                    Hairline(axis: .vertical)
                    directConversation(agent)
                }
                .id(agent.id)
            case .ficha:
                AgentFichaView(model: model, saved: agent, draft: ficha(agent)) { route = .lume }
                    .id(agent.id)
            }
        }
    }

    /// A conversa escolhida na lista do agente, ou a nova, que nasce com a primeira mensagem.
    @ViewBuilder
    private func directConversation(_ agent: Agent) -> some View {
        let speaker = Speaker.agent(name: agent.planet, color: agent.color)
        switch model.directChoice(for: agent.id) {
        case .new?:
            ConversationView(
                model: model, conversation: nil, speaker: speaker,
                opening: .init(
                    title: "Nova conversa com \(agent.planet)",
                    text: "Uma conversa para um assunto só: \(agent.planet) lê só o que estiver nela e dá o título na primeira resposta. Responde mesmo com o expediente desligado."
                ),
                draft: messageDraft(.agent(agent.id)), attachments: attachmentDraft(.agent(agent.id)),
                start: { text, attachments in await model.startDirect(with: agent.id, text: text, attachments: attachments) },
                isStarting: model.startingDirect.contains(agent.id)
            )
            .id("nova-\(agent.id.rawValue)")
        case .conversation(let id)?:
            let isGeneral = model.snapshot.conversations.first { $0.id == id }?.conversation.isGeneral ?? false
            ConversationView(
                model: model, conversation: id, speaker: speaker,
                opening: isGeneral
                    ? .init(
                        title: "Converse com \(agent.planet)",
                        text: "A Geral recebe também os pedidos do Lume, o WhatsApp e a rotina de \(agent.planet), e responde mesmo com o expediente desligado. Para um assunto só, abra uma conversa nova."
                    )
                    : .init(
                        title: "Converse com \(agent.planet)",
                        text: "A conversa responde mesmo com o expediente desligado. Para mudar como \(agent.planet) trabalha, edite a ficha ou peça ao Lume."
                    ),
                draft: messageDraft(.conversation(id)), attachments: attachmentDraft(.conversation(id)), spotlight: $spotlight
            )
            // O campo e a rolagem são desta conversa: outra conversa, outra tela.
            .id(id)
        case nil:
            ConversationView(
                model: model, conversation: nil, speaker: speaker,
                opening: .init(title: "Converse com \(agent.planet)", text: "Abrindo a conversa…"),
                draft: messageDraft(.agent(agent.id)), attachments: attachmentDraft(.agent(agent.id))
            )
        }
    }

    private var missingAgent: some View {
        VStack(spacing: Tokens.Space.s8) {
            Text(model.isConnected ? "Esse agente não está mais na equipe." : "Esperando o Helper para abrir o agente…")
                .font(Tokens.Fonts.body)
                .foregroundStyle(Tokens.Colors.textTertiary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

// MARK: Cabeçalho

/// A barra de cima: a marca, a chave do expediente e a linha de estado.
struct CompanyHeader: View {
    let model: CompanyModel
    /// Abre o ⌘K.
    var onSearch: () -> Void = {}

    var body: some View {
        HStack(spacing: Tokens.Space.s16) {
            HStack(spacing: Tokens.Space.s10) {
                OrbitaGlyph()
                Text("Órbita")
                    .font(Tokens.Fonts.brand)
                    .tracking(Tokens.Tracking.brand)
            }
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(.isHeader)

            ShiftSwitch(isOn: model.snapshot.shiftIsOn, held: model.snapshot.heldCount) { isOn in
                Task { await model.setShift(isOn) }
            }
            .disabled(!model.isConnected)

            Text(model.statusLine)
                .font(Tokens.Fonts.mono11)
                .tracking(Tokens.Tracking.status)
                .foregroundStyle(model.isConnected ? Tokens.Colors.textMuted : Tokens.Colors.attention)
                .lineLimit(1)

            Spacer(minLength: Tokens.Space.s16)

            Button(action: onSearch) {
                HStack(spacing: Tokens.Space.s8) {
                    Image(systemName: "magnifyingglass").font(Tokens.Fonts.iconSearch)
                    Text("Buscar ou comandar").font(Tokens.Fonts.body)
                    Spacer()
                    Text("⌘K").font(Tokens.Fonts.mono11)
                }
                .foregroundStyle(Tokens.Colors.textMuted)
                .padding(.horizontal, Tokens.Space.s12)
                .frame(width: Tokens.Size.searchField, height: Tokens.Size.buttonBar)
                .background(Tokens.Colors.surfaceRaised, in: RoundedRectangle(cornerRadius: Tokens.Radius.control))
                .overlay(RoundedRectangle(cornerRadius: Tokens.Radius.control).strokeBorder(Tokens.Colors.border, lineWidth: Tokens.Stroke.hairline))
            }
            .buttonStyle(.plain)
            .keyboardShortcut("k", modifiers: .command)
            .orbitaTip("Buscar telas, agentes, demandas e propostas, ligar o expediente ou pedir ao Lume", shortcut: "⌘K")
            .accessibilityLabel("Buscar ou comandar")
        }
        .padding(.leading, Tokens.Size.brandLeading)
        .padding(.trailing, Tokens.Space.s16)
        .frame(height: Tokens.Size.header)
        .background(Tokens.Colors.bgChrome)
        .overlay(alignment: .bottom) { Hairline(axis: .horizontal) }
    }
}

// MARK: Barra lateral

/// A barra lateral: o seletor de órbitas, o Lume, o céu, a equipe com o estado de cada um em texto e os Ajustes.
struct CompanySidebar: View {
    let model: CompanyModel
    var orbits: OrbitsModel?
    @Binding var route: CompanyRoute

    private var claudeCodeNeedsYou: Bool {
        guard case .some(.some(let status)) = model.claudeCode else { return false }
        return !status.isReady
    }

    private var pending: Int { model.snapshot.proposals.count }

    var body: some View {
        VStack(alignment: .leading, spacing: Tokens.Space.s4) {
            if let orbits {
                OrbitSwitcher(orbits: orbits) { route = .orbits }
                    .padding(.bottom, Tokens.Space.s8)
            }
            SidebarRow(isSelected: route == .lume, label: model.snapshot.lumeIsThinking ? "Lume, recepção, escrevendo" : "Lume, recepção") { route = .lume } content: {
                LumeStar(size: Tokens.Size.lumeBar)
                Text("Lume").font(Tokens.Fonts.bodySemibold)
                Spacer(minLength: 0)
                Text(model.snapshot.lumeIsThinking ? "escrevendo…" : "recepção")
                    .font(Tokens.Fonts.small)
                    .foregroundStyle(Tokens.Colors.textMuted)
            }
            sky

            ScrollView {
                VStack(alignment: .leading, spacing: Tokens.Space.s2) {
                    HUDLabel("Equipe")
                        .padding(.horizontal, Tokens.Space.s12)
                        .padding(.top, Tokens.Space.s12)
                        .padding(.bottom, Tokens.Space.s4)
                        .accessibilityAddTraits(.isHeader)
                    if model.agents.isEmpty {
                        Text(model.isConnected ? "Ainda não há agentes. Peça o primeiro ao Lume." : "A equipe aparece quando o Helper responder.")
                            .font(Tokens.Fonts.caption)
                            .foregroundStyle(Tokens.Colors.textMuted)
                            .fixedSize(horizontal: false, vertical: true)
                            .padding(.horizontal, Tokens.Space.s12)
                    }
                    TeamList(model: model, route: $route)

                    board
                    lessons
                    conversations
                }
            }

            Spacer(minLength: 0)

            SidebarRow(isSelected: route == .settings, label: claudeCodeNeedsYou ? "Ajustes, o Claude Code pede você" : "Ajustes") { route = .settings } content: {
                Image(systemName: "gearshape").font(Tokens.Fonts.iconNav).frame(width: Tokens.Size.lumeBar)
                Text("Ajustes").font(route == .settings ? Tokens.Fonts.bodyMedium : Tokens.Fonts.body)
                Spacer(minLength: 0)
                if claudeCodeNeedsYou {
                    Text("◐ CLAUDE CODE").font(Tokens.Fonts.hudLabel).foregroundStyle(Tokens.Colors.attention)
                }
            }
        }
        .padding(.horizontal, Tokens.Size.sidebarPadding)
        .padding(.vertical, Tokens.Space.s16)
        .frame(width: Tokens.Size.sidebar)
        .background(Tokens.Colors.bgSidebar)
        .overlay(alignment: .trailing) { Hairline(axis: .vertical) }
    }

    /// A tela Céu, com o selo de quantos sinais correm agora.
    private var sky: some View {
        let signals = model.snapshot.liveCalls.count
        let spoken = signals == 0 ? "Céu" : signals == 1 ? "Céu, 1 agente responde a um colega agora" : "Céu, \(signals) agentes respondem a colegas agora"
        return SidebarRow(isSelected: route == .sky, label: spoken) { route = .sky } content: {
            OrbitaGlyph(size: Tokens.Size.lumeBar)
            Text("Céu").font(route == .sky ? Tokens.Fonts.bodyMedium : Tokens.Fonts.body)
            Spacer(minLength: 0)
            if let badge = SkyPresentation.signalsBadge(signals) {
                Text(badge).font(Tokens.Fonts.hudLabel).foregroundStyle(Tokens.Colors.accent)
            }
        }
    }

    /// Demandas e Propostas, com quantas estão abertas e quantas esperam você.
    @ViewBuilder
    private var board: some View {
        let open = model.snapshot.demands.count
        SidebarRow(
            isSelected: route == .demands,
            label: open == 1 ? "Demandas, 1 aberta" : "Demandas, \(open) abertas"
        ) { route = .demands } content: {
            Text("Demandas").font(route == .demands ? Tokens.Fonts.bodyMedium : Tokens.Fonts.body)
            Spacer(minLength: 0)
            Text("\(open)").font(Tokens.Fonts.mono11).foregroundStyle(Tokens.Colors.textMuted)
        }
        .padding(.top, Tokens.Space.s12)
        SidebarRow(
            isSelected: route == .proposals,
            label: pending == 0 ? "Propostas, nenhuma espera você" : pending == 1 ? "Propostas, 1 espera você" : "Propostas, \(pending) esperam você"
        ) { route = .proposals } content: {
            Text("Propostas").font(route == .proposals ? Tokens.Fonts.bodyMedium : Tokens.Fonts.body)
            Spacer(minLength: 0)
            if pending == 0 {
                Text("0").font(Tokens.Fonts.mono11).foregroundStyle(Tokens.Colors.textMuted)
            } else {
                Text("\(pending)")
                    .font(Tokens.Fonts.badge)
                    .foregroundStyle(Tokens.Colors.onAttention)
                    .padding(.horizontal, Tokens.Space.s6)
                    .frame(minWidth: Tokens.Size.badge.width, minHeight: Tokens.Size.badge.height)
                    .background(Tokens.Colors.attention, in: Capsule())
            }
        }
    }

    /// Os aprendizados da equipe, com quantos são.
    private var lessons: some View {
        let count = model.lessons.count
        return SidebarRow(
            isSelected: route == .lessons,
            label: count == 0 ? "Aprendizados, nenhum ainda" : count == 1 ? "Aprendizados, 1" : "Aprendizados, \(count)"
        ) { route = .lessons } content: {
            Text("Aprendizados").font(route == .lessons ? Tokens.Fonts.bodyMedium : Tokens.Fonts.body)
            Spacer(minLength: 0)
            Text("\(count)").font(Tokens.Fonts.mono11).foregroundStyle(Tokens.Colors.textMuted)
        }
    }

    /// As conversas de equipe, da mais recente para a mais antiga, e o botão de abrir uma.
    @ViewBuilder
    private var conversations: some View {
        HStack(spacing: Tokens.Space.s8) {
            HUDLabel("Conversas").accessibilityAddTraits(.isHeader)
            Spacer(minLength: 0)
            Button { route = .newConversation } label: {
                Image(systemName: "plus")
                    .font(Tokens.Fonts.iconArrow)
                    .foregroundStyle(route == .newConversation ? Tokens.Colors.accent : Tokens.Colors.textTertiary)
                    .frame(width: Tokens.Size.avatarSmall, height: Tokens.Size.avatarSmall)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(!model.isConnected)
            .orbitaTip("Nova conversa de equipe")
            .accessibilityLabel("Nova conversa de equipe")
        }
        .padding(.leading, Tokens.Space.s12)
        .padding(.trailing, Tokens.Space.s6)
        .padding(.top, Tokens.Space.s12)
        let team = model.snapshot.teamConversations
        if team.isEmpty {
            Text("As conversas de equipe aparecem aqui: as de cada demanda e as que você ou os agentes abrirem.")
                .font(Tokens.Fonts.caption)
                .foregroundStyle(Tokens.Colors.textMuted)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, Tokens.Space.s12)
        }
        ForEach(team) { summary in
            let conversation = summary.conversation
            let isPaused = conversation.state == .paused
            let demand = summary.demandRef
            SidebarRow(
                isSelected: route == .conversation(conversation.id),
                label: "Conversa \(conversation.topic ?? "")\(summary.demandNumber.map { ", demanda \($0)" } ?? "")\(isPaused ? ", pausada" : "")"
            ) { route = .conversation(conversation.id) } content: {
                Text("#").font(Tokens.Fonts.mono12).foregroundStyle(Tokens.Colors.textMuted)
                Text(conversation.topic ?? "Conversa")
                    .font(route == .conversation(conversation.id) ? Tokens.Fonts.bodyMedium : Tokens.Fonts.body)
                    .lineLimit(1)
                Spacer(minLength: 0)
                if isPaused {
                    Text("◐ PAUSADA").font(Tokens.Fonts.hudLabel).foregroundStyle(Tokens.Colors.attention)
                }
                if let demand {
                    HUDLabel(demand, color: Tokens.Colors.textMuted, tracking: Tokens.Tracking.legend)
                        .fixedSize()
                }
            }
        }
    }
}

/// A equipe na barra lateral, na ordem que o usuário arruma: arrastando uma linha para cima ou
/// para baixo, ou pelo menu de contexto ("Mover para cima", "Mover para baixo"). A ordem é só da
/// tela (`CompanyModel.moveAgent`): nada vai ao Helper.
private struct TeamList: View {
    let model: CompanyModel
    @Binding var route: CompanyRoute
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// A linha que o usuário arrasta e quanto ela já andou, em pontos.
    @State private var drag: Drag?
    @State private var rowHeight: CGFloat = 0

    private struct Drag: Equatable {
        let agent: AgentID
        var translation: CGFloat
    }

    private struct RowHeight: PreferenceKey {
        static let defaultValue: CGFloat = 0
        static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = max(value, nextValue()) }
    }

    private static let spacing = Tokens.Space.s2
    /// O arrasto começa depois disto: abaixo, é clique.
    private static let slop: CGFloat = 6

    private var stride: CGFloat { rowHeight + Self.spacing }
    private var settle: Animation? { reduceMotion ? nil : .snappy(duration: Tokens.Motion.toggle) }

    var body: some View {
        let agents = model.agents
        let source = drag.flatMap { drag in agents.firstIndex { $0.id == drag.agent } }
        let target = source.map { TeamOrder.landing(from: $0, translation: drag?.translation ?? 0, stride: stride, count: agents.count) }
        VStack(alignment: .leading, spacing: Self.spacing) {
            ForEach(Array(agents.enumerated()), id: \.element.id) { index, agent in
                let isDragged = drag?.agent == agent.id
                TeamMemberRow(
                    agent, activity: model.activity(of: agent.id), needsUser: model.snapshot.needsUser(agent.id),
                    work: model.snapshot.work(of: agent.id), isSelected: route.agent == agent.id || isDragged
                ) {
                    // Já neste agente, o clique não troca a aba.
                    if route.agent != agent.id { route = .agent(agent.id, .chat) }
                }
                .background(GeometryReader { Color.clear.preference(key: RowHeight.self, value: $0.size.height) })
                .offset(y: source.flatMap { source in
                    target.map { TeamOrder.shift(of: index, source: source, target: $0, translation: drag?.translation ?? 0, stride: stride, count: agents.count) }
                } ?? 0)
                .zIndex(isDragged ? 1 : 0)
                .animation(isDragged ? nil : settle, value: target)
                // No espaço da janela: a linha anda com o mouse, e o deslocamento dela não entra na conta.
                .highPriorityGesture(
                    DragGesture(minimumDistance: Self.slop, coordinateSpace: .global)
                        .onChanged { drag = Drag(agent: agent.id, translation: $0.translation.height) }
                        .onEnded { value in
                            let landing = TeamOrder.landing(from: index, translation: value.translation.height, stride: stride, count: agents.count)
                            withAnimation(settle) {
                                model.moveAgent(agent.id, to: landing)
                                drag = nil
                            }
                        },
                    including: agents.count > 1 ? .all : .subviews
                )
                .contextMenu { menu(for: agent, at: index, of: agents.count) }
                .accessibilityAction(named: "Mover para cima") { move(agent, to: index - 1) }
                .accessibilityAction(named: "Mover para baixo") { move(agent, to: index + 1) }
            }
        }
        .onPreferenceChange(RowHeight.self) { rowHeight = $0 }
    }

    @ViewBuilder
    private func menu(for agent: Agent, at index: Int, of count: Int) -> some View {
        Button("Mover para cima") { move(agent, to: index - 1) }.disabled(index == 0)
        Button("Mover para baixo") { move(agent, to: index + 1) }.disabled(index == count - 1)
        Divider()
        Button("Voltar à ordem de criação") { withAnimation(settle) { model.resetTeamOrder() } }
            .disabled(!model.teamOrder.isCustom)
    }

    private func move(_ agent: Agent, to index: Int) {
        withAnimation(settle) { model.moveAgent(agent.id, to: index) }
    }
}

/// Uma linha clicável da barra lateral.
private struct SidebarRow<Content: View>: View {
    let isSelected: Bool
    let label: String
    let action: () -> Void
    @ViewBuilder let content: () -> Content

    var body: some View {
        Button(action: action) {
            HStack(spacing: Tokens.Space.s10) { content() }
                .foregroundStyle(isSelected ? Tokens.Colors.textPrimary : Tokens.Colors.textSecondary)
                .padding(.horizontal, Tokens.Space.s12)
                .frame(height: Tokens.Size.navItem)
                .background(isSelected ? Tokens.Colors.surfaceSelected : .clear, in: RoundedRectangle(cornerRadius: Tokens.Radius.control))
                .contentShape(RoundedRectangle(cornerRadius: Tokens.Radius.control))
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

#if DEBUG
struct CompanyShell_Previews: PreviewProvider {
    @MainActor
    static func shell(
        _ sample: DemoCompanyClient.Sample, route: CompanyRoute = .lume, conversation: Int? = nil,
        claudeCode: ClaudeCodeStatus? = DemoCompany.connected
    ) -> some View {
        let model = CompanyModel(client: DemoCompanyClient(sample: sample, claudeCode: claudeCode))
        let plan = PlanUsageModel(link: model)
        return CompanyShell(model: model, plan: plan, route: route, conversation: conversation)
            .task {
                plan.start()
                model.start()
            }
            .frame(width: Tokens.Size.windowMin.width, height: Tokens.Size.windowMin.height)
    }

    @MainActor
    static var offline: some View {
        let model = CompanyModel(client: DeadCompanyClient(), retryDelay: .seconds(60))
        return CompanyShell(model: model)
            .task { model.start() }
            .frame(width: Tokens.Size.windowMin.width, height: Tokens.Size.windowMin.height)
    }

    static var previews: some View {
        shell(.team).previewDisplayName("Empresa · Lume com proposta")
        shell(.team, route: .agent(AgentID("tita"), .chat)).previewDisplayName("Empresa · conversa direta")
        shell(.team, route: .agent(AgentID("tita"), .ficha)).previewDisplayName("Empresa · ficha")
        shell(.team, route: .sky).previewDisplayName("Empresa · Céu")
        shell(.team, route: .demands).previewDisplayName("Empresa · Demandas")
        shell(.team, route: .proposals).previewDisplayName("Empresa · Propostas")
        shell(.team, route: .newConversation).previewDisplayName("Empresa · nova conversa")
        shell(.team, conversation: 3).previewDisplayName("Empresa · conversa de equipe")
        shell(.team, conversation: 8).previewDisplayName("Empresa · conversa pausada pela trava")
        shell(.team, route: .settings).previewDisplayName("Empresa · Ajustes")
        shell(.team, route: .settings, claudeCode: ClaudeCodeStatus(state: .signedOut, version: "2.1.337"))
            .previewDisplayName("Empresa · Ajustes sem login")
        shell(.empty).previewDisplayName("Empresa · primeiro dia")
        offline.previewDisplayName("Empresa · sem Helper")
    }
}
#endif
