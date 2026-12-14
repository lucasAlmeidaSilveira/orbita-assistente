import SwiftUI
import OrbitaCore
import OrbitaDesign

/// O que está escolhido no céu: um planeta ou a ligação entre dois.
enum OrbitFocus: Hashable, Sendable {
    case planet(AgentID)
    case link(AgentPair)
}

/// A tela Órbitas: o Lume no centro, a equipe nos anéis e uma linha entre quem divide uma
/// conversa de equipe. Enquanto um agente responde ao chamado de um colega, um tracejado corre
/// de quem chamou para ele. Tudo sai do retrato que a janela já tem: abrir a tela não pede nada
/// ao Helper nem ao modelo. O painel ao lado diz em texto o que o céu mostra.
struct OrbitsView: View {
    let model: CompanyModel
    /// Abre outra tela: o Lume, a conversa ou a ficha de um agente, uma conversa de equipe.
    let go: (CompanyRoute) -> Void

    @State private var chosen: OrbitFocus?

    var body: some View {
        let scene = OrbitScene(snapshot: model.snapshot, chosen: chosen)
        HStack(spacing: 0) {
            sky(scene)
            Hairline(axis: .vertical)
            OrbitsPanel(scene: scene, isConnected: model.isConnected, choose: { chosen = $0 }, go: go)
                .frame(width: Tokens.Size.inspector)
        }
        .onExitCommand { chosen = nil }
    }

    private func sky(_ scene: OrbitScene) -> some View {
        GeometryReader { proxy in
            let layout = OrbitLayout(size: proxy.size)
            let at = layout.positions(for: scene.agents.map(\.id))
            let sides = scene.labelSides(layout, at)
            ZStack(alignment: .topLeading) {
                OrbitSky(layout: layout, links: scene.links(layout, at))
                    // O clique no céu vazio solta a escolha.
                    .contentShape(Rectangle())
                    .onTapGesture { chosen = nil }
                SkySignals(scene.signals(layout, at))
                ForEach(scene.relations) { relation in
                    if let start = at[relation.pair.first], let end = at[relation.pair.second] {
                        // A lista de ligações do painel é o caminho do teclado e do VoiceOver.
                        Color.clear
                            .contentShape(SkyCurve(start: start, end: end, control: layout.control(from: start, to: end)).hitArea)
                            .onTapGesture { chosen = .link(relation.pair) }
                            .accessibilityHidden(true)
                    }
                }
                LumeNode(isThinking: scene.snapshot.lumeIsThinking, at: layout.center) { go(.lume) }
                ForEach(scene.agents) { agent in
                    if let point = at[agent.id] {
                        PlanetNode(
                            agent: agent, state: scene.state(of: agent.id), isFailing: scene.isFailing(agent.id),
                            isSelected: scene.focus == .planet(agent.id), spoken: scene.spoken(agent), at: point,
                            side: sides[agent.id] ?? .below
                        ) { chosen = .planet(agent.id) }
                    }
                }
                OrbitLegend()
                    .padding(.horizontal, Tokens.Space.s24)
                    .padding(.vertical, Tokens.Space.s20)
            }
        }
        .clipped()
    }
}

/// O que a tela mostra, tirado do retrato da empresa: quem está nos anéis, as ligações, os sinais
/// e a escolha, já sem o que deixou de existir.
struct OrbitScene {
    let snapshot: CompanySnapshot
    let relations: [AgentRelation]
    let calls: [AgentCall]
    /// A escolha que ainda vale: o planeta que continua na equipe, a ligação que continua existindo.
    let focus: OrbitFocus?

    init(snapshot: CompanySnapshot, chosen: OrbitFocus?) {
        self.snapshot = snapshot
        relations = snapshot.relations
        calls = snapshot.liveCalls
        switch chosen {
        case .planet(let id)? where snapshot.agent(id) != nil: focus = chosen
        case .link(let pair)? where relations.contains(where: { $0.pair == pair }) || calls.contains(where: { $0.pair == pair }): focus = chosen
        default: focus = nil
        }
    }

    var agents: [Agent] { snapshot.agents }

    func name(_ id: AgentID) -> String { snapshot.agent(id)?.planet ?? id.rawValue }

    func isFailing(_ id: AgentID) -> Bool {
        if case .failing = snapshot.activity[id] { return true }
        return false
    }

    private func memberState(_ id: AgentID) -> (text: String, tone: CompanyPresentation.Tone) {
        CompanyPresentation.memberState(snapshot.activity[id] ?? .idle, needsUser: snapshot.needsUser(id))
    }

    /// O estado embaixo do nome no céu. Quem está em espera mostra só o nome.
    func state(of id: AgentID) -> (text: String, tone: CompanyPresentation.Tone)? {
        let isResting = (snapshot.activity[id] ?? .idle) == .idle && !snapshot.needsUser(id)
        return isResting ? nil : memberState(id)
    }

    /// O estado no painel, sempre por extenso e com a demanda que ocupa o agente, como na barra lateral.
    func fullState(of id: AgentID) -> (text: String, tone: CompanyPresentation.Tone) {
        CompanyPresentation.memberState(snapshot.activity[id] ?? .idle, needsUser: snapshot.needsUser(id), work: snapshot.work(of: id))
    }

    func relations(of id: AgentID) -> [AgentRelation] { relations.filter { $0.pair.contains(id) } }

    func relation(_ pair: AgentPair) -> AgentRelation? { relations.first { $0.pair == pair } }

    func calls(of focus: OrbitFocus?) -> [AgentCall] {
        switch focus {
        case nil: calls
        case .planet(let id)?: calls.filter { $0.pair.contains(id) }
        case .link(let pair)?: calls.filter { $0.pair == pair }
        }
    }

    /// As conversas de equipe de um agente, da mais recente para a mais antiga.
    func conversations(of id: AgentID) -> [ConversationSummary] {
        snapshot.teamConversations.filter { $0.conversation.participants.contains(id) }
    }

    func summary(of conversation: Conversation) -> ConversationSummary {
        snapshot.conversations.first { $0.id == conversation.id } ?? ConversationSummary(conversation: conversation)
    }

    func topic(of conversation: UUID) -> String? {
        snapshot.conversations.first { $0.id == conversation }?.conversation.topic
    }

    func spoken(_ agent: Agent) -> String {
        let state = String(memberState(agent.id).text.dropFirst(2)).lowercased()
        let answering = calls.filter { $0.to == agent.id }.map { name($0.from) }
        let linked = relations(of: agent.id).compactMap { $0.pair.other(than: agent.id) }.map(name)
        return OrbitsPresentation.spokenPlanet(agent, state: state, answering: answering, linked: linked)
    }

    // MARK: Desenho

    private func emphasis(of pair: AgentPair) -> SkyLink.Emphasis {
        let isChosen: Bool
        switch focus {
        case nil: return .normal
        case .planet(let id)?: isChosen = pair.contains(id)
        case .link(let chosen)?: isChosen = pair == chosen
        }
        guard isChosen else { return .dimmed }
        // Com um sinal correndo, a linha cheia na mesma cor esconderia o tracejado.
        return calls.contains { $0.pair == pair } ? .normal : .highlighted
    }

    func links(_ layout: OrbitLayout, _ at: [AgentID: CGPoint]) -> [SkyLink] {
        relations.compactMap { relation in
            guard let start = at[relation.pair.first], let end = at[relation.pair.second] else { return nil }
            return SkyLink(start: start, end: end, control: layout.control(from: start, to: end), emphasis: emphasis(of: relation.pair))
        }
    }

    /// O lado do texto de cada planeta, para as linhas cruzarem o mínimo de nomes.
    func labelSides(_ layout: OrbitLayout, _ at: [AgentID: CGPoint]) -> [AgentID: OrbitLayout.LabelSide] {
        var sizes: [AgentID: CGSize] = [:]
        for agent in agents { sizes[agent.id] = OrbitsPresentation.labelSize(name: agent.planet, state: state(of: agent.id)?.text) }
        let curves = links(layout, at).map { OrbitLayout.Curve(start: $0.start, end: $0.end, control: $0.control) }
        return layout.labelSides(for: agents.map(\.id), at: at, sizes: sizes, curves: curves)
    }

    /// Um tracejado por par e sentido, mesmo que a chamada tenha vindo de duas conversas.
    func signals(_ layout: OrbitLayout, _ at: [AgentID: CGPoint]) -> [SkySignal] {
        var seen: Set<[AgentID]> = []
        return calls.compactMap { call in
            guard seen.insert([call.from, call.to]).inserted, let start = at[call.from], let end = at[call.to] else { return nil }
            // A mesma curva da ligação, nos dois sentidos: o controle sai do par, não do sentido.
            let pair = call.pair
            guard let first = at[pair.first], let second = at[pair.second] else { return nil }
            return SkySignal(start: start, end: end, control: layout.control(from: first, to: second))
        }
    }
}

// MARK: Astros

/// O texto de um astro, centrado logo abaixo (ou acima) da esfera. O clique é da esfera: o texto
/// não o toma.
private struct NodeLabel<Content: View>: View {
    let point: CGPoint
    let drop: CGFloat
    var side = OrbitLayout.LabelSide.below
    @ViewBuilder let content: () -> Content

    var body: some View {
        VStack(spacing: Tokens.Space.s2) { content() }
            .fixedSize()
            // Legível por cima das linhas do céu.
            .shadow(color: Tokens.Colors.bg, radius: Tokens.Space.s2)
            .frame(width: 0, height: 0, alignment: side == .below ? .top : .bottom)
            .position(x: point.x, y: side == .below ? point.y + drop : point.y - drop)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }
}

/// O Lume, no centro: o clique abre a conversa com ele.
private struct LumeNode: View {
    let isThinking: Bool
    let at: CGPoint
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            LumeStar()
                .frame(width: Tokens.Size.coronaInner, height: Tokens.Size.coronaInner)
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .orbitaTip("Abrir a conversa com o Lume")
        .accessibilityLabel(isThinking ? "Lume, recepção, escrevendo" : "Lume, recepção")
        .accessibilityHint("Abre a conversa com o Lume")
        .position(at)
        NodeLabel(point: at, drop: Tokens.Size.lumeGraph / 2 + Tokens.Space.s10) {
            Text("Lume").font(Tokens.Fonts.bodySemibold).foregroundStyle(Tokens.Colors.lumeTitle)
            if isThinking {
                Shimmer { Text("escrevendo…").font(Tokens.Fonts.small).foregroundStyle(Tokens.Colors.textTertiary) }
            }
        }
    }
}

/// Um agente no anel: a esfera na cor da ficha, o nome e, fora da espera, o estado em texto.
private struct PlanetNode: View {
    let agent: Agent
    let state: (text: String, tone: CompanyPresentation.Tone)?
    let isFailing: Bool
    let isSelected: Bool
    let spoken: String
    let at: CGPoint
    let side: OrbitLayout.LabelSide
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            PlanetSphere(
                color: agent.color, isFailing: isFailing,
                size: isSelected ? Tokens.Size.planetGraphSelected : Tokens.Size.planetGraph, isSelected: isSelected
            )
            .frame(width: Tokens.Size.planetHit, height: Tokens.Size.planetHit)
            .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .orbitaTip("\(agent.planet) · \(agent.role)")
        .accessibilityLabel(spoken)
        .accessibilityHint("Mostra as ligações no painel")
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .position(at)
        NodeLabel(point: at, drop: OrbitLayout.labelDrop, side: side) {
            Text(agent.planet)
                .font(Tokens.Fonts.bodySemibold)
                .foregroundStyle(isSelected ? Tokens.Colors.accent : Tokens.Colors.textPrimary)
            if let state { HUDLabel(state.text, color: state.tone.color, tracking: Tokens.Tracking.legend) }
        }
    }
}

// MARK: Painel

/// O painel ao lado do céu. Sem escolha, o resumo: os sinais de agora e as ligações. Com um
/// planeta, com quem ele fala e as conversas dele; com uma ligação, as conversas dos dois.
private struct OrbitsPanel: View {
    let scene: OrbitScene
    let isConnected: Bool
    let choose: (OrbitFocus?) -> Void
    let go: (CompanyRoute) -> Void

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Tokens.Space.s16) {
                switch scene.focus {
                case nil: overview
                case .planet(let id)?:
                    if let agent = scene.snapshot.agent(id) { planet(agent) }
                case .link(let pair)?:
                    link(pair)
                }
            }
            .padding(.horizontal, Tokens.Space.s20)
            .padding(.vertical, Tokens.Space.s20)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .background(Tokens.Colors.bgChrome)
    }

    // MARK: Resumo

    @ViewBuilder
    private var overview: some View {
        VStack(alignment: .leading, spacing: Tokens.Space.s6) {
            Text("Órbitas").font(Tokens.Fonts.inspectorName).accessibilityAddTraits(.isHeader)
            Text(isConnected
                ? OrbitsPresentation.summary(agents: scene.agents.count, relations: scene.relations.count, calls: scene.calls.count)
                : "A equipe aparece quando o Helper responder.")
                .font(Tokens.Fonts.caption)
                .foregroundStyle(Tokens.Colors.textTertiary)
        }
        if scene.agents.isEmpty {
            if isConnected {
                note("Ainda não há planetas em órbita. Peça o primeiro agente ao Lume.")
                Button("Falar com o Lume") { go(.lume) }.buttonStyle(.orbita(.primary, height: Tokens.Size.buttonBar))
            }
        } else {
            now(scene.calls, empty: scene.snapshot.shiftIsOn
                ? "Ninguém está respondendo a um colega agora. Quando um agente chama outro com @, a linha entre os dois acende até a resposta sair."
                : "O expediente está desligado: o que um agente pede ao outro fica guardado até você ligar.")
            section("Ligações")
            if scene.relations.isEmpty {
                note("Ainda não há ligações. Elas nascem quando dois agentes entram na mesma conversa de equipe.")
            }
            ForEach(scene.relations) { relation in relationRow(relation, as: nil) }
        }
    }

    // MARK: Planeta

    @ViewBuilder
    private func planet(_ agent: Agent) -> some View {
        let state = scene.fullState(of: agent.id)
        back
        HStack(alignment: .top, spacing: Tokens.Space.s12) {
            PlanetSphere(color: agent.color, isFailing: scene.isFailing(agent.id), size: Tokens.Size.avatar)
                .frame(width: Tokens.Size.avatar, height: Tokens.Size.avatar)
            VStack(alignment: .leading, spacing: Tokens.Space.s4) {
                Text(agent.planet).font(Tokens.Fonts.inspectorName).accessibilityAddTraits(.isHeader)
                Text(agent.role).font(Tokens.Fonts.caption).foregroundStyle(Tokens.Colors.textTertiary)
                HUDLabel(state.text, color: state.tone.color, tracking: Tokens.Tracking.legend)
                    .accessibilityLabel(String(state.text.dropFirst(2)).lowercased())
            }
        }
        HStack(spacing: Tokens.Space.s8) {
            Button("Conversar") { go(.agent(agent.id, .chat)) }.buttonStyle(.orbita(.primary, height: Tokens.Size.buttonBar))
            Button("Ficha") { go(.agent(agent.id, .ficha)) }.buttonStyle(.orbita(.secondary, height: Tokens.Size.buttonBar))
        }
        let calls = scene.calls(of: .planet(agent.id))
        if !calls.isEmpty { now(calls, empty: "") }
        section("Na mesma conversa que")
        let relations = scene.relations(of: agent.id)
        if relations.isEmpty {
            note("\(agent.planet) ainda não dividiu conversa de equipe com ninguém.")
        }
        ForEach(relations) { relation in relationRow(relation, as: agent.id) }
        let conversations = scene.conversations(of: agent.id)
        if !conversations.isEmpty {
            section("Conversas de equipe")
            ForEach(conversations.prefix(Self.conversationLimit)) { conversationRow($0) }
        }
    }

    // MARK: Ligação

    @ViewBuilder
    private func link(_ pair: AgentPair) -> some View {
        let relation = scene.relation(pair)
        back
        HStack(spacing: Tokens.Space.s12) {
            ParticipantStack([pair.first, pair.second].compactMap { scene.snapshot.agent($0) })
            Text("\(scene.name(pair.first)) e \(scene.name(pair.second))")
                .font(Tokens.Fonts.launchTitle)
                .accessibilityAddTraits(.isHeader)
        }
        if let relation {
            Text(OrbitsPresentation.relationLine(relation)).font(Tokens.Fonts.caption).foregroundStyle(Tokens.Colors.textTertiary)
        }
        let calls = scene.calls(of: .link(pair))
        if !calls.isEmpty { now(calls, empty: "") }
        section("Conversas dos dois")
        ForEach((relation?.conversations ?? []).prefix(Self.conversationLimit)) { conversationRow(scene.summary(of: $0)) }
    }

    /// Quantas conversas o painel lista de cada vez, da mais recente para a mais antiga.
    private static let conversationLimit = 12

    // MARK: Peças

    private var back: some View {
        Button { choose(nil) } label: {
            HStack(spacing: Tokens.Space.s6) {
                Image(systemName: "chevron.left").font(Tokens.Fonts.iconArrow)
                Text("Órbitas").font(Tokens.Fonts.caption)
            }
            .foregroundStyle(Tokens.Colors.textTertiary)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Voltar ao resumo das órbitas")
    }

    private func section(_ title: String) -> some View {
        HUDLabel(title).padding(.top, Tokens.Space.s4).accessibilityAddTraits(.isHeader)
    }

    private func note(_ text: String) -> some View {
        Text(text)
            .font(Tokens.Fonts.caption)
            .foregroundStyle(Tokens.Colors.textMuted)
            .fixedSize(horizontal: false, vertical: true)
    }

    /// Os sinais em curso, em texto: quem chamou quem e em que conversa. O clique abre a conversa.
    @ViewBuilder
    private func now(_ calls: [AgentCall], empty: String) -> some View {
        HUDLabel("Agora", color: calls.isEmpty ? Tokens.Colors.textMuted : Tokens.Colors.accent)
            .padding(.top, Tokens.Space.s4)
            .accessibilityAddTraits(.isHeader)
        if calls.isEmpty { note(empty) }
        ForEach(calls, id: \.self) { call in
            let title = OrbitsPresentation.call(from: scene.name(call.from), to: scene.name(call.to))
            let detail = OrbitsPresentation.callDetail(to: scene.name(call.to), topic: scene.topic(of: call.conversation))
            row(label: "\(title). \(detail). Abre a conversa.") { go(.conversation(call.conversation)) } content: {
                VStack(alignment: .leading, spacing: Tokens.Space.s3) {
                    Text("● \(scene.name(call.from)) → \(scene.name(call.to))")
                        .font(Tokens.Fonts.bodySemibold)
                        .foregroundStyle(Tokens.Colors.accent)
                    Text(detail).font(Tokens.Fonts.small).foregroundStyle(Tokens.Colors.textTertiary).lineLimit(2)
                }
            }
        }
    }

    /// Uma ligação. Com `as`, a linha é a do outro lado ("Ceres"); sem, a dos dois ("Ceres e Titã").
    private func relationRow(_ relation: AgentRelation, as viewer: AgentID?) -> some View {
        let others = viewer.flatMap { relation.pair.other(than: $0) }.map { [$0] } ?? [relation.pair.first, relation.pair.second]
        let title = OrbitsPresentation.list(others.map(scene.name))
        let detail = OrbitsPresentation.relationLine(relation)
        let isLive = scene.calls.contains { $0.pair == relation.pair }
        return row(label: "\(title), \(detail)\(isLive ? ", chamando agora" : ""). Mostra as conversas dos dois.") {
            choose(.link(relation.pair))
        } content: {
            ParticipantStack(others.compactMap { scene.snapshot.agent($0) })
            VStack(alignment: .leading, spacing: Tokens.Space.s3) {
                Text(title).font(Tokens.Fonts.bodyMedium).foregroundStyle(Tokens.Colors.textPrimary)
                Text(detail).font(Tokens.Fonts.small).foregroundStyle(Tokens.Colors.textMuted)
            }
            Spacer(minLength: 0)
            if isLive { HUDLabel("● Agora", color: Tokens.Colors.accent, tracking: Tokens.Tracking.legend) }
        }
    }

    private func conversationRow(_ summary: ConversationSummary) -> some View {
        let conversation = summary.conversation
        let topic = conversation.topic ?? "Conversa"
        let isPaused = conversation.state == .paused
        let detail = OrbitsPresentation.conversationLine(summary) { scene.snapshot.agent($0)?.planet }
        return row(label: "Conversa \(topic)\(isPaused ? ", pausada" : ""). Abre a conversa.") { go(.conversation(conversation.id)) } content: {
            VStack(alignment: .leading, spacing: Tokens.Space.s3) {
                HStack(alignment: .firstTextBaseline, spacing: Tokens.Space.s6) {
                    Text("#").font(Tokens.Fonts.mono12).foregroundStyle(Tokens.Colors.textMuted)
                    Text(topic).font(Tokens.Fonts.bodyMedium).foregroundStyle(Tokens.Colors.textPrimary).lineLimit(1)
                    Spacer(minLength: 0)
                    if isPaused { HUDLabel("◐ Pausada", color: Tokens.Colors.attention, tracking: Tokens.Tracking.legend) }
                }
                Text(detail).font(Tokens.Fonts.small).foregroundStyle(Tokens.Colors.textMuted).lineLimit(1)
            }
        }
    }

    private func row(label: String, action: @escaping () -> Void, @ViewBuilder content: () -> some View) -> some View {
        Button(action: action) {
            HStack(spacing: Tokens.Space.s10) { content() }
                .padding(.horizontal, Tokens.Space.s12)
                .padding(.vertical, Tokens.Space.s10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Tokens.Colors.surfaceRaised, in: RoundedRectangle(cornerRadius: Tokens.Radius.control))
                .overlay(RoundedRectangle(cornerRadius: Tokens.Radius.control).strokeBorder(Tokens.Colors.borderSubtle, lineWidth: Tokens.Stroke.hairline))
                .contentShape(RoundedRectangle(cornerRadius: Tokens.Radius.control))
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(label)
        .accessibilityAddTraits(.isButton)
    }
}

#if DEBUG
struct OrbitsView_Previews: PreviewProvider {
    @MainActor
    private static func orbits(_ sample: DemoCompanyClient.Sample) -> some View {
        let model = CompanyModel(client: DemoCompanyClient(sample: sample))
        return OrbitsView(model: model) { _ in }
            .task { model.start() }
            .frame(width: Tokens.Size.windowDefault.width - Tokens.Size.sidebar, height: Tokens.Size.windowDefault.height - Tokens.Size.header)
            .background(Tokens.Colors.bg)
            .foregroundStyle(Tokens.Colors.textPrimary)
    }

    static var previews: some View {
        orbits(.team).previewDisplayName("Órbitas · a equipe, com um sinal correndo")
        orbits(.team).environment(\.orbitaMotionDisabled, true).previewDisplayName("Órbitas · sinal parado (Reduce Motion)")
        orbits(.empty).previewDisplayName("Órbitas · só o Lume")
    }
}
#endif
