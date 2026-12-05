import SwiftUI
import OrbitaCore
import OrbitaDesign

/// Telas da navegação lateral.
enum Route: String, CaseIterable, Identifiable {
    case sistema, planetas, tarefas, aguardando, fontes, modelos

    var id: String { rawValue }

    var title: String {
        switch self {
        case .sistema: "Sistema"
        case .planetas: "Planetas"
        case .tarefas: "Tarefas"
        case .aguardando: "Aguardando você"
        case .fontes: "Fontes"
        case .modelos: "Modelos"
        }
    }

    var symbol: String {
        switch self {
        case .sistema: "circle"
        case .planetas: "globe"
        case .tarefas: "checkmark.square"
        case .aguardando: "sun.max"
        case .fontes: "star"
        case .modelos: "cpu"
        }
    }

    /// O voltar de uma tela aberta por cima desta, para o VoiceOver: "Voltar ao Sistema".
    var backLabel: String {
        self == .sistema ? "Voltar ao Sistema" : "Voltar para \(title)"
    }
}

/// Telas que abrem por cima de outra, sem item próprio na navegação.
enum ShellDetail: Hashable, Sendable {
    /// O editor de um planeta, por cima da tela em que se estava (Sistema, Planetas, Fontes),
    /// e o voltar leva de volta a ela.
    case config(AgentID)
    case log
    /// Lançar agente: a conversa com o Lume só para criar agente.
    case launch
}

/// A janela inteira: cabeçalho de 52 pt, navegação à esquerda e a tela escolhida.
struct AppShell: View {
    let model: SystemModel
    /// As ligações entre planetas: o arraste nas Órbitas, o inspetor da trajetória e o "Ligar" do ⌘K.
    let links: TrajectoryModel
    let providers: ProvidersModel
    /// Os limites do Claude Code: os mesmos da barra de menus.
    let plan: PlanUsageModel
    /// Pedidos de navegação que vêm de fora da janela (barra de menus, notificação).
    let router: AppRouter?
    @State private var route: Route
    @State private var detail: ShellDetail?
    @State private var tasks: TasksModel
    @State private var log: DecisionLogModel
    @State private var config: AgentConfigModel?
    @State private var launch: LaunchModel?
    /// A conversa do painel do Lume: continua viva quando o painel fecha ou se navega.
    @State private var lume: LaunchModel?
    @State private var isLumeOpen = false
    /// O chat de um agente: um por vez; a conversa fica no Helper.
    @State private var agentChat: AgentChatModel?
    @State private var isChatOpen = false
    @State private var sources: SourcesModel
    /// O ⌘K: a mesma lista do painel ⌥Espaço, por cima da janela.
    @State private var palette: CommandPaletteModel
    @State private var isPaletteOpen = false
    private let lumeScript: [String]
    private let showsPalette: Bool
    private let showsLume: Bool
    /// Onde ficam as sugestões dispensadas no editor do planeta; a demonstração usa um domínio só dela.
    private let defaults: UserDefaults
    private let chatAtLaunch: AgentID?

    /// Sem `plan`, usa o das ligações ou cria um (as prévias e os testes). Sem `legacy`, não há
    /// Orbita antigo; sem `loginItem`, o item de início fica na memória.
    init(
        model: SystemModel, links: TrajectoryModel? = nil, providers: ProvidersModel, plan: PlanUsageModel? = nil, router: AppRouter? = nil,
        defaults: UserDefaults = .standard, legacy: LegacyAppModel? = nil, loginItem: LoginItemModel? = nil,
        route: Route = .sistema, detail: ShellDetail? = nil, lumeScript: [String] = [], showsPalette: Bool = false,
        showsLume: Bool = false, chat: AgentID? = nil
    ) {
        self.chatAtLaunch = chat
        self.lumeScript = lumeScript
        self.showsPalette = showsPalette
        self.showsLume = showsLume
        self.router = router
        self.model = model
        self.defaults = defaults
        let plan = plan ?? links?.plan ?? {
            let own = PlanUsageModel(system: model)
            own.start()
            return own
        }()
        self.plan = plan
        self._sources = State(initialValue: SourcesModel(system: model, plan: plan, legacy: legacy, loginItem: loginItem))
        let links = links ?? TrajectoryModel(system: model, plan: plan)
        self.links = links
        self._palette = State(initialValue: CommandPaletteModel(system: model, links: links))
        self.providers = providers
        self._route = State(initialValue: detail == nil ? route : .sistema)
        self._detail = State(initialValue: detail)
        self._tasks = State(initialValue: TasksModel(client: model.client, hub: model.hub))
        self._log = State(initialValue: DecisionLogModel(client: model.client, hub: model.hub))
    }

    private func planet(_ id: AgentID) -> String {
        model.agents.first { $0.id == id }?.planet ?? id.rawValue.capitalized
    }

    private func openConfig(_ id: AgentID) {
        guard let agent = model.agents.first(where: { $0.id == id }) else { return }
        if config?.saved.id != id {
            config?.stop()
            config = AgentConfigModel(agent: agent, client: model.client, hub: model.hub, dismissals: SuggestionDismissals(defaults: defaults))
        }
        // Abre por cima da tela em que se está; o voltar leva a ela.
        detail = .config(id)
    }

    /// Abre o chat do agente por cima da tela em que se está. `script` vai em seguida, uma de cada
    /// vez (a captura pela linha de comando).
    private func openChat(_ id: AgentID, script: [String] = []) {
        if agentChat?.agent != id {
            agentChat?.stop()
            let fresh = AgentChatModel(agent: id, client: model.client, hub: model.hub)
            fresh.start()
            agentChat = fresh
        }
        isChatOpen = true
        guard let chat = agentChat, !script.isEmpty else { return }
        Task {
            for text in script {
                await chat.send(text)
                while chat.isThinking { try? await Task.sleep(for: .milliseconds(100)) }
            }
        }
    }

    /// O planeta do editor saiu (apagado): o editor fecha e volta para a tela de onde veio.
    private func dropDeleted() {
        if let chat = agentChat, !model.agents.contains(where: { $0.id == chat.agent }) {
            chat.stop()
            agentChat = nil
            isChatOpen = false
        }
        guard let config, !model.agents.contains(where: { $0.id == config.saved.id }) else { return }
        config.stop()
        self.config = nil
        if case .config = detail { detail = nil }
    }

    /// Sair de Lançar pela navegação descarta a conversa, como o Esc. A do Lume fica.
    private func leaveDetail() {
        if detail == .launch { launch?.cancel(); launch = nil }
        detail = nil
    }

    private func openLog(agent: AgentID?, correlation: UUID? = nil) {
        log.show(agent: agent, correlation: correlation)
        route = .sistema
        detail = .log
    }

    /// Abre Lançar com uma conversa nova. `first` vem da barra do Lume no Sistema.
    private func openLaunch(_ script: [String]) {
        launch?.cancel()
        let fresh = LaunchModel(client: model.client, hub: model.hub, agents: model.agents)
        launch = fresh
        route = .sistema
        detail = .launch
        fresh.start(script: script)
    }

    private func closeLaunch() {
        launch = nil
        detail = nil
    }

    /// Abre o painel do Lume por cima da tela em que se está; a conversa de antes continua, e
    /// `script` vai em seguida. O Lançar aberto atrás é descartado, como na navegação.
    private func openLume(_ script: [String]) {
        if detail == .launch { leaveDetail() }
        let conversation = lume ?? LaunchModel(client: model.client, hub: model.hub, agents: model.agents, kind: .assistant)
        lume = conversation
        isLumeOpen = true
        conversation.open(script: script)
    }

    /// Um cartão "Abrir" da conversa com o Lume: o painel fecha e a tela abre.
    private func open(_ destination: LumeDestination) {
        isLumeOpen = false
        switch destination {
        case .sistema: go(to: .route(.sistema))
        case .aguardando: go(to: .route(.aguardando))
        case .fontes: go(to: .route(.fontes))
        case .modelos: go(to: .route(.modelos))
        case .tarefas(let id?): go(to: .task(id))
        case .tarefas(nil): go(to: .route(.tarefas))
        case .log(let agent): go(to: .log(agent))
        case .config(let id): go(to: .config(id))
        }
    }

    /// Lançado na conversa com o Lume: o planeta já aparece novo no Sistema, e a conversa segue.
    private func launchedFromLume(_ agent: AgentManifest) {
        let detail = lume?.presentation.launchedDetail(agent) ?? "entrou em órbita"
        Task { await model.didLaunch(agent, detail: detail) }
    }

    /// A janela se apresenta ao roteador, que cuida de sair do Dock quando ela fecha.
    private var attachWindow: (@MainActor (NSWindow) -> Void)? {
        guard let router else { return nil }
        return { window in router.attach(window) }
    }

    private func openPalette() {
        palette.navigate = { destination in go(to: destination) }
        palette.close = { isPaletteOpen = false }
        isPaletteOpen = true
        Task { await palette.opened() }
    }

    /// Aplica o pedido de navegação que veio de fora da janela.
    private func follow() {
        guard let destination = router?.take() else { return }
        go(to: destination)
    }

    private func go(to destination: AppDestination) {
        switch destination {
        case .route(let target):
            leaveDetail()
            route = target
        case .log(let agent):
            leaveDetail()
            openLog(agent: agent)
        case .decision(let agent, let correlation):
            leaveDetail()
            openLog(agent: agent, correlation: correlation)
        case .config(let id):
            leaveDetail()
            openConfig(id)
        case .launch(let script):
            openLaunch(script)
        case .lume(let script):
            openLume(script)
        case .chat(let id):
            if detail == .launch { leaveDetail() }
            openChat(id)
        case .task(let id):
            leaveDetail()
            tasks.tab = .open
            tasks.selection = id
            route = .tarefas
        case .proposals, .conversation, .company:
            // Destinos da empresa: a casca antiga não tem essas telas.
            break
        }
    }

    private func launched(_ agent: AgentManifest) {
        let detail = launch?.presentation.launchedDetail(agent) ?? "entrou em órbita"
        // Marca como novo antes de voltar ao Sistema: o planeta já aparece em âmbar, entrando.
        Task {
            await model.didLaunch(agent, detail: detail)
            closeLaunch()
        }
    }

    private var system: some View {
        SystemScreen(
            model: model, links: links, onConfigure: openConfig, onLog: { openLog(agent: $0) }, onChat: { openChat($0) },
            onLume: { openLume($0.isEmpty ? [] : [$0]) }
        )
    }

    @ViewBuilder private var screen: some View {
        switch (detail, route) {
        case (.launch, _):
            if let launch {
                LaunchScreen(model: launch, onCancel: closeLaunch, onLaunched: launched)
            } else {
                system.task { openLaunch(lumeScript) }
            }
        case (.config(let id), _):
            if let config, config.saved.id == id {
                AgentConfigScreen(
                    model: config, origin: route, onBack: { detail = nil }, onLog: { openLog(agent: id) }, onChat: { openChat(id) },
                    // Apagado, o planeta sai de `model.agents` e o `dropDeleted` fecha o editor.
                    onDelete: { agent in Task { await model.deleteAgent(agent) } }
                )
            } else {
                // Aberta pela linha de comando antes de o sistema chegar: mostra o Sistema (que diz
                // se o Helper está fora do ar) e abre assim que o agente existir.
                system.task(id: model.agents.count) { openConfig(id) }
            }
        case (.log, _):
            DecisionLogScreen(model: log, agents: model.agents)
        case (nil, .planetas):
            PlanetsScreen(model: model, onEdit: openConfig, onChat: { openChat($0) }, onLaunch: { openLaunch([]) })
        case (nil, .modelos):
            ModelsScreen(model: providers, system: model)
        case (nil, .fontes):
            SourcesScreen(
                model: sources,
                onOpenSystem: { route = .sistema },
                onOpenConnection: openConfig
            )
        case (nil, .tarefas):
            TasksScreen(model: tasks, agentName: planet) { task in
                openLog(agent: task.origin.agents.first, correlation: task.correlationID)
            }
        case (nil, .aguardando):
            ApprovalsScreen(model: model) { openLog(agent: $0) }
        case (nil, _):
            system
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            HeaderBar(
                statusLine: model.statusLine, isOnline: model.connection == .connected,
                canLaunch: model.connection == .connected, onSearch: openPalette
            ) {
                // Já em Lançar, o botão não descarta a conversa em curso.
                if detail != .launch || launch == nil { openLaunch([]) }
            }
            HStack(spacing: 0) {
                Sidebar(
                    route: Binding(get: { route }, set: { route = $0; leaveDetail() }),
                    pendingCount: model.snapshot.pendingApprovals.count, taskCount: tasks.openCount,
                    isOnline: model.connection == .connected
                )
                screen.frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        // Com o painel do Lume aberto, a janela atrás não recebe clique nem atalho (Esc, ⌘↩).
        .disabled(isLumeOpen || isChatOpen)
        // Nem mostra balão de ajuda do que está embaixo do véu (do Lume, do chat ou do ⌘K).
        .environment(\.orbitaTipsEnabled, !isLumeOpen && !isChatOpen && !isPaletteOpen)
        .onChange(of: model.agents.map(\.id)) { dropDeleted() }
        .onChange(of: model.connection) { old, new in
            // Voltou depois de cair: o Helper reiniciou e a conversa com o Lume se perdeu.
            if new == .connected, old != .connected {
                launch?.helperRestarted()
                lume?.helperRestarted()
                agentChat?.helperRestarted()
            }
        }
        .overlay {
            if isLumeOpen, let lume {
                ZStack {
                    // Clicar fora fecha, como o Esc; a conversa fica.
                    Color.black.opacity(Tokens.Opacity.scrim)
                        .contentShape(Rectangle())
                        .onTapGesture { isLumeOpen = false }
                        .accessibilityHidden(true)
                    LumePanel(
                        model: lume, modelName: model.snapshot.lumeModel.displayName,
                        onClose: { isLumeOpen = false }, onOpen: open, onLaunched: launchedFromLume
                    )
                    .shadow(color: .black.opacity(Tokens.Glow.toast.opacity), radius: Tokens.Glow.toast.radius, y: Tokens.Glow.toast.y)
                    .padding(Tokens.Space.s32)
                    .accessibilityAddTraits(.isModal)
                }
            }
        }
        .overlay {
            if isChatOpen, let agentChat {
                ZStack {
                    // Clicar fora fecha, como o Esc; a conversa fica no Helper.
                    Color.black.opacity(Tokens.Opacity.scrim)
                        .contentShape(Rectangle())
                        .onTapGesture { isChatOpen = false }
                        .accessibilityHidden(true)
                    AgentChatPanel(
                        model: agentChat, agent: model.agents.first { $0.id == agentChat.agent },
                        onClose: { isChatOpen = false },
                        onLog: { id in
                            isChatOpen = false
                            openLog(agent: id)
                        }
                    )
                    .shadow(color: .black.opacity(Tokens.Glow.toast.opacity), radius: Tokens.Glow.toast.radius, y: Tokens.Glow.toast.y)
                    .padding(Tokens.Space.s32)
                    .accessibilityAddTraits(.isModal)
                }
            }
        }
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
        .task {
            if showsPalette { openPalette() }
            if showsLume { openLume(lumeScript) }
            if let chatAtLaunch { openChat(chatAtLaunch, script: lumeScript) }
        }
        // O pedido pode chegar com a janela aberta (muda) ou antes de ela existir (já está lá ao montar).
        .onChange(of: router?.pending, initial: true) { follow() }
        .frame(minWidth: Tokens.Size.windowMin.width, minHeight: Tokens.Size.windowMin.height)
        .background(Tokens.Colors.bg)
        .background(WindowChrome(onWindow: attachWindow))
        .background { if let router { WindowOpenerLink(router: router) } }
        .ignoresSafeArea()
        .preferredColorScheme(.dark)
        .foregroundStyle(Tokens.Colors.textPrimary)
        // A contagem da navegação precisa das tarefas antes de a tela delas abrir.
        .task(id: model.connection == .connected) {
            if model.connection == .connected { tasks.start() }
        }
    }
}

/// Linha fina de separação, na cor de borda sutil.
struct Hairline: View {
    enum Axis { case horizontal, vertical }
    let axis: Axis

    var body: some View {
        Rectangle()
            .fill(Tokens.Colors.borderSubtle)
            .frame(width: axis == .vertical ? Tokens.Stroke.hairline : nil, height: axis == .horizontal ? Tokens.Stroke.hairline : nil)
            .accessibilityHidden(true)
    }
}

struct HeaderBar: View {
    let statusLine: String
    let isOnline: Bool
    var canLaunch = false
    /// Abre o ⌘K.
    var onSearch: () -> Void = {}
    var onLaunch: () -> Void = {}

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

            Text(statusLine)
                .font(Tokens.Fonts.mono11)
                .tracking(Tokens.Tracking.status)
                .foregroundStyle(isOnline ? Tokens.Colors.textMuted : Tokens.Colors.attention)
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
            .orbitaTip("Buscar telas, agentes, pedidos e tarefas, ou pedir ao Lume", shortcut: "⌘K")
            .accessibilityLabel("Buscar ou comandar")

            Button(action: onLaunch) {
                Label("Lançar agente", systemImage: "plus").labelStyle(.titleAndIcon)
            }
            .buttonStyle(.orbita(.primary, height: Tokens.Size.buttonBar))
            .disabled(!canLaunch)
            .orbitaTip(isOnline ? "Criar um agente conversando com o Lume" : "O Helper precisa estar no ar para criar agentes")
        }
        .padding(.leading, Tokens.Size.brandLeading)
        .padding(.trailing, Tokens.Space.s16)
        .frame(height: Tokens.Size.header)
        .background(Tokens.Colors.bgChrome)
        .overlay(alignment: .bottom) { Hairline(axis: .horizontal) }
    }
}

struct Sidebar: View {
    @Binding var route: Route
    let pendingCount: Int
    var taskCount = 0
    let isOnline: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: Tokens.Space.s4) {
            ForEach(Route.allCases) { item in
                NavItem(
                    item: item, isSelected: route == item, badge: item == .aguardando ? pendingCount : 0,
                    count: item == .tarefas ? taskCount : 0
                ) {
                    route = item
                }
            }

            VStack(alignment: .leading, spacing: Tokens.Space.s8) {
                HUDLabel("Órbitas").accessibilityAddTraits(.isHeader)
                ForEach(Orbit.allCases, id: \.self) { orbit in
                    HStack(spacing: Tokens.Space.s8) {
                        Circle().fill(orbit.color).frame(width: Tokens.Size.dot, height: Tokens.Size.dot)
                        Text(orbit.displayName).font(Tokens.Fonts.caption).foregroundStyle(Tokens.Colors.textSecondary)
                    }
                }
            }
            .padding(.horizontal, Tokens.Space.s12)
            .padding(.top, Tokens.Space.s20)
            .accessibilityElement(children: .combine)

            Spacer(minLength: 0)

            HStack(spacing: Tokens.Space.s10) {
                LumeStar(size: Tokens.Size.lumeAvatar)
                VStack(alignment: .leading, spacing: Tokens.Space.s2) {
                    Text("Lume").font(Tokens.Fonts.captionSemibold)
                    Text(isOnline ? "ORQUESTRADOR · PRONTO" : "ORQUESTRADOR · FORA DO AR")
                        .font(Tokens.Fonts.hudLabel)
                        .foregroundStyle(Tokens.Colors.textMuted)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(Tokens.Space.s12)
            .overlay(RoundedRectangle(cornerRadius: Tokens.Radius.card).strokeBorder(Tokens.Colors.borderSubtle, lineWidth: Tokens.Stroke.hairline))
            .accessibilityElement(children: .combine)
        }
        .padding(.horizontal, Tokens.Size.sidebarPadding)
        .padding(.vertical, Tokens.Space.s16)
        .frame(width: Tokens.Size.sidebar)
        .background(Tokens.Colors.bgSidebar)
        .overlay(alignment: .trailing) { Hairline(axis: .vertical) }
    }
}

private struct NavItem: View {
    let item: Route
    let isSelected: Bool
    let badge: Int
    var count = 0
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: Tokens.Space.s10) {
                Group {
                    if item == .sistema {
                        OrbitaGlyph(size: Tokens.Size.navIcon, star: Tokens.Colors.accent)
                    } else {
                        Image(systemName: item.symbol).font(Tokens.Fonts.iconNav)
                    }
                }
                .frame(width: Tokens.Size.navIcon, height: Tokens.Size.navIcon)
                Text(item.title).font(isSelected ? Tokens.Fonts.bodyMedium : Tokens.Fonts.body)
                Spacer(minLength: 0)
                if count > 0 {
                    Text("\(count)").font(Tokens.Fonts.mono11).foregroundStyle(Tokens.Colors.textMuted)
                }
                if badge > 0 {
                    Text("\(badge)")
                        .font(Tokens.Fonts.badge)
                        .foregroundStyle(Tokens.Colors.onAttention)
                        .padding(.horizontal, Tokens.Space.s6)
                        .frame(minWidth: Tokens.Size.badge.width, minHeight: Tokens.Size.badge.height)
                        .background(Tokens.Colors.attention, in: Capsule())
                }
            }
            .foregroundStyle(isSelected ? Tokens.Colors.textPrimary : Tokens.Colors.textTertiary)
            .padding(.horizontal, Tokens.Space.s12)
            .frame(height: Tokens.Size.navItem)
            .background(isSelected ? Tokens.Colors.surfaceSelected : .clear, in: RoundedRectangle(cornerRadius: Tokens.Radius.control))
            .contentShape(RoundedRectangle(cornerRadius: Tokens.Radius.control))
        }
        .buttonStyle(.plain)
        .accessibilityLabel(badge > 0 ? "\(item.title), \(badge) pendentes" : count > 0 ? "\(item.title), \(count) abertas" : item.title)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

#if DEBUG
struct AppShell_Previews: PreviewProvider {
    static var previews: some View {
        let client = DemoRuntimeClient()
        let model = SystemModel(client: client)
        AppShell(model: model, providers: ProvidersModel(client: client))
            .task { model.start() }
            .frame(width: Tokens.Size.windowDefault.width, height: Tokens.Size.windowDefault.height)
            .previewDisplayName("Janela · sistema de demonstração")
        VStack(spacing: 0) {
            HeaderBar(statusLine: "LUME ONLINE · 3 EM ÓRBITA · 1 EM ECLIPSE", isOnline: true)
            HeaderBar(statusLine: "HELPER INDISPONÍVEL", isOnline: false)
        }
        .frame(width: Tokens.Size.windowMin.width)
        .previewDisplayName("Cabeçalho · conectado e fora do ar")
    }
}
#endif
