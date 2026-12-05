import SwiftUI
import OrbitaCore
import OrbitaDesign

/// Onde a janela da empresa está.
enum CompanyRoute: Hashable, Sendable {
    enum AgentTab: Hashable, Sendable { case chat, ficha }

    /// A conversa com o Lume: a recepção.
    case lume
    case agent(AgentID, AgentTab)
    case settings

    var agent: AgentID? {
        if case .agent(let id, _) = self { return id }
        return nil
    }
}

/// A janela da empresa (`docs/EMPRESA.md`): o cabeçalho com o expediente, a equipe na barra lateral
/// e, no meio, a conversa com o Lume, um agente (conversa ou ficha) ou os Ajustes.
struct CompanyShell: View {
    let model: CompanyModel
    /// Pedidos de fora da janela (a barra de menus).
    let router: AppRouter?
    /// As mensagens que a linha de comando manda à conversa aberta (`--lume=`), uma depois da outra.
    private let script: [String]

    @State private var route: CompanyRoute
    /// O que está escrito e não enviado em cada conversa; `nil` é a do Lume.
    @State private var messageDrafts: [AgentID?: String] = [:]
    /// As fichas em edição.
    @State private var fichas: [AgentID: FichaDraft] = [:]
    @State private var manualDraft: String?
    @State private var didRunScript = false
    @State private var confirmsClearing = false

    init(model: CompanyModel, router: AppRouter? = nil, route: CompanyRoute = .lume, script: [String] = []) {
        self.model = model
        self.router = router
        self.script = script
        self._route = State(initialValue: route)
    }

    var body: some View {
        VStack(spacing: 0) {
            CompanyHeader(model: model)
            HStack(spacing: 0) {
                CompanySidebar(model: model, route: $route)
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
        // Abre a conversa da tela no Helper: ao chegar nela e de novo quando a conexão volta.
        .task(id: Opening(route: route, isConnected: model.isConnected)) { await openConversation() }
        .onChange(of: model.agents.map(\.id)) { dropDeleted() }
        .onChange(of: router?.pending, initial: true) { follow() }
    }

    private struct Opening: Hashable {
        let route: CompanyRoute
        let isConnected: Bool
    }

    /// A janela se apresenta ao roteador, que cuida de sair do Dock quando ela fecha.
    private var attachWindow: (@MainActor (NSWindow) -> Void)? {
        guard let router else { return nil }
        return { window in router.attach(window) }
    }

    /// Da barra de menus só chega "abrir no Lume"; os outros destinos são da casca antiga.
    private func follow() {
        guard let destination = router?.take() else { return }
        if case .lume = destination { route = .lume }
    }

    private func openConversation() async {
        guard model.isConnected else { return }
        var conversation: UUID?
        switch route {
        case .lume: conversation = await model.openLume()
        case .agent(let id, _): conversation = await model.openDirect(id)
        case .settings: return
        }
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
        fichas = fichas.filter { alive.contains($0.key) }
        messageDrafts = messageDrafts.filter { $0.key.map(alive.contains) ?? true }
        // Antes de conectar a equipe ainda não chegou: a tela pedida na abertura espera.
        if model.isConnected, let agent = route.agent, !alive.contains(agent) { route = .lume }
    }

    private func messageDraft(_ agent: AgentID?) -> Binding<String> {
        Binding(get: { messageDrafts[agent] ?? "" }, set: { messageDrafts[agent] = $0.isEmpty ? nil : $0 })
    }

    private func ficha(_ agent: Agent) -> Binding<FichaDraft> {
        Binding(get: { fichas[agent.id] ?? FichaDraft(agent) }, set: { fichas[agent.id] = $0 })
    }

    // MARK: Telas

    @ViewBuilder
    private var screen: some View {
        switch route {
        case .lume:
            lume
        case .agent(let id, let tab):
            if let agent = model.agent(id) {
                agentScreen(agent, tab: tab)
            } else {
                missingAgent
            }
        case .settings:
            CompanySettingsView(model: model, manualDraft: $manualDraft)
        }
    }

    private var lume: some View {
        let detail = model.lumeConversation.flatMap { model.conversations[$0] }
        return VStack(spacing: 0) {
            HStack(spacing: Tokens.Space.s12) {
                LumeStar(size: Tokens.Size.avatar)
                VStack(alignment: .leading, spacing: Tokens.Space.s2) {
                    Text("Lume").font(Tokens.Fonts.inspectorName).accessibilityAddTraits(.isHeader)
                    Text("Recepção · cria e ajusta os agentes e o manual, sempre com o seu Aprovar")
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
                    text: "O Lume é a recepção da empresa: cria agentes, ajusta a ficha de cada um e o manual, e responde sobre a equipe. O que ele propõe vira um cartão, e nada muda antes do seu Aprovar.",
                    suggestions: ["Quero criar um agente", "Quem está na equipe?", "O que você consegue fazer?"]
                ),
                draft: messageDraft(nil)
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
        let activity = CompanyPresentation.activity(model.activity(of: agent.id))
        return VStack(spacing: 0) {
            HStack(spacing: Tokens.Space.s12) {
                PlanetSphere(color: agent.color, size: Tokens.Size.avatar)
                    .frame(width: Tokens.Size.avatar, height: Tokens.Size.avatar)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: Tokens.Space.s2) {
                    HStack(alignment: .firstTextBaseline, spacing: Tokens.Space.s10) {
                        Text(agent.planet).font(Tokens.Fonts.inspectorName).accessibilityAddTraits(.isHeader)
                        HUDLabel(activity.text, color: activity.tone.color, tracking: Tokens.Tracking.legend)
                    }
                    Text("\(agent.role) · \(ModelCatalog.label(of: agent.model.model) ?? agent.model.model)")
                        .font(Tokens.Fonts.caption)
                        .foregroundStyle(Tokens.Colors.textTertiary)
                        .lineLimit(1)
                }
                Spacer(minLength: Tokens.Space.s12)
                SegmentedControl(
                    "O que ver de \(agent.planet)",
                    options: [.init(CompanyRoute.AgentTab.chat, "Conversa"), .init(.ficha, fichas[agent.id]?.isDirty == true ? "Ficha ◐" : "Ficha")],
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
            Hairline(axis: .horizontal)
            switch tab {
            case .chat:
                ConversationView(
                    model: model, conversation: model.directConversations[agent.id],
                    speaker: .agent(name: agent.planet, color: agent.color),
                    opening: .init(
                        title: "Converse com \(agent.planet)",
                        text: "A conversa direta responde mesmo com o expediente desligado. Para mudar como \(agent.planet) trabalha, edite a ficha ou peça ao Lume."
                    ),
                    draft: messageDraft(agent.id)
                )
                // O campo e a rolagem são desta conversa: outra conversa, outra tela.
                .id(agent.id)
            case .ficha:
                AgentFichaView(model: model, saved: agent, draft: ficha(agent)) { route = .lume }
                    .id(agent.id)
            }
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
        }
        .padding(.leading, Tokens.Size.brandLeading)
        .padding(.trailing, Tokens.Space.s16)
        .frame(height: Tokens.Size.header)
        .background(Tokens.Colors.bgChrome)
        .overlay(alignment: .bottom) { Hairline(axis: .horizontal) }
    }
}

// MARK: Barra lateral

/// A barra lateral: o Lume, a equipe com o estado de cada um em texto e os Ajustes.
struct CompanySidebar: View {
    let model: CompanyModel
    @Binding var route: CompanyRoute

    private var claudeCodeNeedsYou: Bool {
        guard case .some(.some(let status)) = model.claudeCode else { return false }
        return !status.isReady
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Tokens.Space.s4) {
            SidebarRow(isSelected: route == .lume, label: lumeLabel) { route = .lume } content: {
                LumeStar(size: Tokens.Size.lumeBar)
                Text("Lume").font(Tokens.Fonts.bodySemibold)
                Spacer(minLength: 0)
                if model.snapshot.proposals.isEmpty {
                    Text(model.snapshot.lumeIsThinking ? "escrevendo…" : "recepção")
                        .font(Tokens.Fonts.small)
                        .foregroundStyle(Tokens.Colors.textMuted)
                } else {
                    Text("\(model.snapshot.proposals.count)")
                        .font(Tokens.Fonts.badge)
                        .foregroundStyle(Tokens.Colors.onAttention)
                        .padding(.horizontal, Tokens.Space.s6)
                        .frame(minWidth: Tokens.Size.badge.width, minHeight: Tokens.Size.badge.height)
                        .background(Tokens.Colors.attention, in: Capsule())
                }
            }

            HUDLabel("Equipe")
                .padding(.horizontal, Tokens.Space.s12)
                .padding(.top, Tokens.Space.s16)
                .padding(.bottom, Tokens.Space.s4)
                .accessibilityAddTraits(.isHeader)
            if model.agents.isEmpty {
                Text(model.isConnected ? "Ainda não há agentes. Peça o primeiro ao Lume." : "A equipe aparece quando o Helper responder.")
                    .font(Tokens.Fonts.caption)
                    .foregroundStyle(Tokens.Colors.textMuted)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, Tokens.Space.s12)
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: Tokens.Space.s2) {
                        ForEach(model.agents) { agent in
                            TeamMemberRow(agent, activity: model.activity(of: agent.id), isSelected: route.agent == agent.id) {
                                // Já neste agente, o clique não troca a aba.
                                if route.agent != agent.id { route = .agent(agent.id, .chat) }
                            }
                        }
                    }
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

    private var lumeLabel: String {
        let count = model.snapshot.proposals.count
        if count > 0 { return "Lume, recepção, \(count == 1 ? "1 proposta espera você" : "\(count) propostas esperam você")" }
        return model.snapshot.lumeIsThinking ? "Lume, recepção, escrevendo" : "Lume, recepção"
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
    static func shell(_ sample: DemoCompanyClient.Sample, route: CompanyRoute = .lume, claudeCode: ClaudeCodeStatus? = DemoCompany.connected) -> some View {
        let model = CompanyModel(client: DemoCompanyClient(sample: sample, claudeCode: claudeCode))
        return CompanyShell(model: model, route: route)
            .task { model.start() }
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
        shell(.team, route: .settings).previewDisplayName("Empresa · Ajustes")
        shell(.team, route: .settings, claudeCode: ClaudeCodeStatus(state: .signedOut, version: "2.1.337"))
            .previewDisplayName("Empresa · Ajustes sem login")
        shell(.empty).previewDisplayName("Empresa · primeiro dia")
        offline.previewDisplayName("Empresa · sem Helper")
    }
}
#endif
