import SwiftUI
import OrbitaCore
import OrbitaDesign

/// Sistema · Órbitas: o Lume no centro, os anéis, um planeta por agente e as ligações entre eles.
/// O céu é um `Canvas` parado; planetas, ligações e controles são Views de verdade por cima.
/// Arrastar um planeta até outro liga os dois; clicar numa ligação a seleciona, e o inspetor da
/// direita passa a ser o dela.
struct OrbitsView: View {
    let model: SystemModel
    /// As ligações: o arraste, a selecionada e o Desfazer da removida.
    let links: TrajectoryModel
    /// O foco do teclado no Sistema: o céu é a parada do grafo.
    let focus: FocusState<SystemFocus?>.Binding
    /// Abre a conversa com o Lume com esta mensagem; vazia (o clique na estrela), só abre.
    var onLume: (String) -> Void = { _ in }

    /// As ações "Ligar a…" de cada planeta só são montadas com o VoiceOver ligado.
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver

    private static let space = "céu"

    /// Setas mudam a seleção, Enter leva ao inspetor, Espaço pausa ou retoma (fase 6, decisão 6).
    /// T passa pelas ligações do planeta selecionado, ⌫ remove a selecionada e Esc volta ao planeta.
    private var keys: GraphKeyActions {
        GraphKeyActions(
            move: { links.move(toward: $0) },
            open: {
                // Sem nada selecionado não há inspetor: o primeiro Enter escolhe um planeta.
                if links.selected == nil, model.selectedAgent == nil { links.move(toward: .right) } else { focus.wrappedValue = .inspector }
            },
            toggle: { Task { await links.toggleSelected() } },
            letter: { letter in
                guard letter == "t" else { return false }
                links.cycleTrajectory()
                return true
            },
            delete: {
                guard links.selected != nil else { return false }
                Task { await links.removeSelected() }
                return true
            },
            escape: { links.cancelKeyboard() }
        )
    }

    var body: some View {
        GeometryReader { proxy in
            let layout = OrbitLayout(size: proxy.size)
            let positions = layout.positions(for: model.agents)
            // Com uma ligação selecionada, nenhum planeta fica com a mira: o destaque é dela.
            let selectedPlanet = links.selected == nil ? model.selection : nil
            let paths = trajectoryPaths(layout, positions)
            let labelSides = layout.labelSides(
                for: positions,
                sizes: Dictionary(uniqueKeysWithValues: model.agents.map { agent in
                    (agent.id, PlanetLabelMetrics.size(
                        of: agent, status: model.status(of: agent.id), isSelected: selectedPlanet == agent.id
                    ))
                }),
                selected: selectedPlanet,
                waiting: Set(model.agents.map(\.id).filter { model.status(of: $0) == .waitingForYou })
            )
            let canLink = model.connection == .connected

            ZStack(alignment: .topLeading) {
                // As teclas ficam nesta camada, e não na tela inteira: assim o que se digita na
                // barra do Lume não vira comando do grafo.
                OrbitSky(layout: layout, links: paths.compactMap(\.skyLink))
                    .graphKeyboard(focus, keys)
                    // O clique no céu vazio solta a ligação selecionada e volta ao planeta.
                    .simultaneousGesture(TapGesture().onEnded {
                        if links.selectedTrajectory != nil { links.selectedTrajectory = nil }
                    })

                ForEach(paths) { path in
                    if path.isSelected, let link = path.skyLink { SelectedSourceLink(link) }
                    if path.skyLink == nil {
                        Beam(
                            start: path.start, end: path.end, control: path.control,
                            isFlowing: path.isFlowing, isNew: path.isNew, isSelected: path.isSelected
                        )
                    }
                    hitArea(path)
                }

                Corona().position(layout.center)
                LumeNode { onLume("") }.position(x: layout.center.x, y: layout.center.y + LumeNode.centerOffset)

                ForEach(sources, id: \.self) { source in
                    SourceLabel(source: source).anchored(at: layout.sourceAnchor(source), alignment: .leading)
                }

                ForEach(model.agents) { agent in
                    if let point = positions[agent.id] {
                        let status = model.status(of: agent.id)
                        let isSelected = selectedPlanet == agent.id
                        let isNew = model.isNew(agent.id)
                        PlanetNode(manifest: agent, status: status, isSelected: isSelected, isNew: isNew) {
                            links.select(agent: agent.id)
                        }
                        .simultaneousGesture(linkGesture(agent.id, positions), including: canLink ? .all : .subviews)
                        .accessibilityActions { linkActions(agent.id, at: point, isOffered: canLink) }
                        .arrival(isNew)
                        .position(point)
                        PlanetLabel(manifest: agent, status: status, isSelected: isSelected)
                            .placed(labelSides[agent.id] ?? .trailing, at: point)
                    }
                }

                LinkLayer(links: links, layout: layout, positions: positions)

                chrome(layout)
            }
            .coordinateSpace(name: Self.space)
        }
        .clipped()
        // Fora do Sistema, nenhuma ligação fica selecionada e o arraste termina sem ligar.
        .onDisappear { links.leave() }
    }

    // MARK: Ligar

    /// Arrastar um planeta até outro liga os dois; solto fora de um planeta (ou nele mesmo), nada
    /// muda. A ligação nova fica selecionada, com o foco no grafo: ⌫ a desfaz na hora.
    private func linkGesture(_ id: AgentID, _ positions: [AgentID: CGPoint]) -> some Gesture {
        DragGesture(minimumDistance: Tokens.Space.s6, coordinateSpace: .named(Self.space))
            .onChanged { value in
                links.drag(from: id, to: value.location, over: OrbitLayout.planet(at: value.location, in: positions))
            }
            .onEnded { value in
                let target = OrbitLayout.planet(at: value.location, in: positions)
                Task {
                    await links.drop(at: value.location, on: target)
                    if links.selected != nil { focus.wrappedValue = .graph }
                }
            }
    }

    /// Uma ação por planeta que aceita a ligação ("Ligar a Kepler"): o caminho do VoiceOver para
    /// ligar sem arrastar. A recusa do Helper aparece no balão, ao lado do planeta.
    @ViewBuilder
    private func linkActions(_ id: AgentID, at point: CGPoint, isOffered: Bool) -> some View {
        if voiceOver, isOffered {
            ForEach(links.linkTargets(for: .agent(id))) { target in
                Button("Ligar a \(target.planet)") {
                    Task { await links.connect(.agent(id), to: target.id, at: point) }
                }
            }
        }
    }

    private func select(_ id: Trajectory.ID) {
        links.select(trajectory: id)
        focus.wrappedValue = .graph
    }

    /// A faixa em volta da curva pega o clique; o VoiceOver acha a ligação no meio dela.
    @ViewBuilder
    private func hitArea(_ path: TrajectoryPath) -> some View {
        Color.clear
            .contentShape(CurveHit(start: path.start, end: path.end, control: path.control))
            .onTapGesture { select(path.id) }
            .accessibilityHidden(true)
        Color.clear
            .frame(width: Tokens.Size.linkHit * 2, height: Tokens.Size.linkHit * 2)
            .position(path.middle)
            .allowsHitTesting(false)
            .accessibilityElement()
            .accessibilityLabel(path.spoken)
            .accessibilityHint("Abre o inspetor da ligação")
            .accessibilityAddTraits(path.isSelected ? [.isButton, .isSelected] : .isButton)
            .accessibilityAction { select(path.id) }
    }

    // MARK: Camadas fixas

    @ViewBuilder
    private func chrome(_ layout: OrbitLayout) -> some View {
        VStack(alignment: .leading, spacing: Tokens.Space.s10) {
            Legend()
            // Só com o foco no grafo: é o indicador de foco dele, em texto.
            if focus.wrappedValue == .graph {
                KeyboardHint(keys: links.selected == nil ? KeyboardHint.orbits : KeyboardHint.trajectory)
            }
        }
        .padding(.leading, Tokens.Space.s24)
        .padding(.top, Tokens.Space.s18)

        Group {
            if let offer = model.undo {
                UndoToast(name: offer.planet, detail: offer.detail) {
                    Task { await model.undoLaunch() }
                }
            } else if links.removal != nil {
                UndoToast(name: "Ligação", detail: "removida") { Task { await links.undoRemoval() } }
                    // ⌘Z desfaz enquanto o foco está no grafo; na barra do Lume, ⌘Z continua do texto.
                    .background { if focus.wrappedValue == .graph { undoShortcut } }
            } else if let banner = connectionBanner {
                ConnectionBanner(title: banner.title, detail: banner.detail)
            }
        }
        .padding(.top, Tokens.Size.header + Tokens.Space.s8)
        .frame(maxWidth: .infinity, alignment: .center)

        if model.agents.isEmpty, connectionBanner == nil {
            Text("Nenhum agente em órbita ainda.")
                .font(Tokens.Fonts.body)
                .foregroundStyle(Tokens.Colors.textMuted)
                .position(x: layout.center.x, y: layout.center.y + layout.radii(for: .comunicacao).height + Tokens.Space.s24)
        }

        HStack(alignment: .bottom, spacing: Tokens.Space.s12) {
            CommandBar(isEnabled: model.connection == .connected, focus: focus, submit: onLume)
            if let approval = model.snapshot.pendingApprovals.first {
                ApprovalCard(
                    approval: approval,
                    planet: model.agents.first { $0.id == approval.agent }?.planet ?? approval.agent.rawValue,
                    isBusy: model.busy.contains(approval.agent)
                ) { approve in
                    Task { await model.resolve(approval, approve: approve) }
                }
            }
        }
        .padding(Tokens.Space.s24)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
    }

    private var undoShortcut: some View {
        Button("") { Task { await links.undoRemoval() } }
            .keyboardShortcut("z", modifiers: .command)
            .opacity(0)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }

    private var connectionBanner: (title: String, detail: String)? {
        switch model.connection {
        case .connected: nil
        case .connecting: model.agents.isEmpty ? ("Conectando ao Helper", "O runtime do Órbita está subindo.") : nil
        case .unavailable(let reason): ("Helper indisponível", reason)
        }
    }

    // MARK: Linhas

    private var sources: [SourceID] {
        var seen: [SourceID] = []
        for trajectory in model.snapshot.trajectories {
            if case .source(let source) = trajectory.from, !seen.contains(source) { seen.append(source) }
        }
        return seen
    }

    /// Uma ligação no céu: o feixe entre dois planetas ou a linha pontilhada de uma fonte.
    private struct TrajectoryPath: Identifiable {
        let id: Trajectory.ID
        let start: CGPoint
        let end: CGPoint
        let control: CGPoint
        /// De uma fonte: a linha parada do céu. Entre planetas, `nil`: o feixe.
        let skyLink: SkyLink?
        let isFlowing: Bool
        let isNew: Bool
        let isSelected: Bool
        let spoken: String

        /// O meio da curva (t = 0,5).
        var middle: CGPoint {
            CGPoint(
                x: 0.25 * start.x + 0.5 * control.x + 0.25 * end.x,
                y: 0.25 * start.y + 0.5 * control.y + 0.25 * end.y
            )
        }
    }

    /// Trajetórias entre agentes viram feixes, que correm só quando os dois lados estão em órbita;
    /// as de uma fonte, linhas pontilhadas desde a estrela dela.
    private func trajectoryPaths(_ layout: OrbitLayout, _ positions: [AgentID: CGPoint]) -> [TrajectoryPath] {
        let agents = Dictionary(uniqueKeysWithValues: model.agents.map { ($0.id, $0) })
        let selected = links.selected?.id
        return model.snapshot.trajectories.compactMap { trajectory in
            guard let end = positions[trajectory.to], let destination = agents[trajectory.to] else { return nil }
            let spoken = TrajectoryText.spokenEdge(
                from: links.name(of: trajectory.from), to: destination.planet, kinds: trajectory.carries, isPaused: trajectory.isPaused
            )
            switch trajectory.from {
            case .source(let source):
                let anchor = layout.sourceAnchor(source)
                let start = CGPoint(x: anchor.x + Tokens.Size.sourceStar + Tokens.Space.s3, y: anchor.y + Tokens.Space.s8 + 1)
                let control = layout.control(from: start, to: end, bend: OrbitLayout.sourceBend)
                let isPaused = trajectory.isPaused || !destination.isEnabled
                return TrajectoryPath(
                    id: trajectory.id, start: start, end: end, control: control,
                    skyLink: SkyLink(start: start, end: end, control: control, kind: isPaused ? .paused : .source(destination.orbit)),
                    isFlowing: !isPaused, isNew: false, isSelected: trajectory.id == selected, spoken: spoken
                )
            case .agent(let origin):
                guard let start = positions[origin] else { return nil }
                return TrajectoryPath(
                    id: trajectory.id, start: start, end: end,
                    control: layout.control(from: start, to: end, bend: OrbitLayout.trajectoryBend), skyLink: nil,
                    isFlowing: !trajectory.isPaused && agents[origin]?.isEnabled == true && destination.isEnabled,
                    isNew: model.isNew(origin) || model.isNew(trajectory.to),
                    isSelected: trajectory.id == selected, spoken: spoken
                )
            case .lume, .user:
                return nil
            }
        }
    }
}

/// A faixa em volta de uma ligação onde o clique a pega.
private struct CurveHit: Shape {
    let start: CGPoint
    let end: CGPoint
    let control: CGPoint

    func path(in rect: CGRect) -> Path {
        SkyCurve(start: start, end: end, control: control).path(in: rect)
            .strokedPath(StrokeStyle(lineWidth: Tokens.Size.linkHit, lineCap: .round))
    }
}

/// O que o arraste de ligar desenha por cima do céu: o anel de cada planeta que aceita a ligação, a
/// linha até o cursor e o balão; e, depois de soltar, o balão da recusa. Fica numa view só dela: o
/// arraste muda a cada movimento do mouse, e só esta parte é refeita.
private struct LinkLayer: View {
    let links: TrajectoryModel
    let layout: OrbitLayout
    let positions: [AgentID: CGPoint]

    var body: some View {
        ZStack(alignment: .topLeading) {
            if let connection = links.connection, let start = positions[connection.origin] {
                ForEach(links.litTargets.sorted { $0.rawValue < $1.rawValue }, id: \.self) { id in
                    if let point = positions[id] {
                        LinkTargetRing(isHovered: connection.target == id).position(point)
                    }
                }
                // Sobre um planeta que aceita, a linha já chega nele.
                let end = connection.target.flatMap { links.litTargets.contains($0) ? positions[$0] : nil } ?? connection.point
                LinkDragLine(start: start, end: end, control: layout.control(from: start, to: end, bend: OrbitLayout.trajectoryBend))
                if let hint = links.connectionHint {
                    LinkHint(title: hint.title, detail: hint.detail)
                        .bubble(at: connection.point, in: layout.size)
                        .allowsHitTesting(false)
                }
            } else if let refusal = links.refusal {
                LinkHint(title: "Não dá para ligar", detail: refusal.text, isRefusal: true)
                    .bubble(at: refusal.point, in: layout.size)
                    .onTapGesture { links.dismissRefusal() }
            }
        }
    }
}

extension View {
    /// O balão ao lado do cursor: acima e à direita; perto da borda direita ou de cima, do outro lado.
    fileprivate func bubble(at point: CGPoint, in size: CGSize) -> some View {
        let opensLeft = point.x > size.width * 0.6
        let opensDown = point.y < Tokens.Size.header + Tokens.Space.s32
        let x = point.x + (opensLeft ? -Tokens.Space.s24 : Tokens.Space.s24)
        let y = point.y + (opensDown ? Tokens.Space.s24 : -Tokens.Space.s16)
        let alignment: Alignment = switch (opensLeft, opensDown) {
        case (false, false): .bottomLeading
        case (true, false): .bottomTrailing
        case (false, true): .topLeading
        case (true, true): .topTrailing
        }
        return anchored(at: CGPoint(x: x, y: y), alignment: alignment)
    }
}

// MARK: Nós do grafo

/// A estrela no centro. Clicar abre a conversa com o Lume.
private struct LumeNode: View {
    /// A estrela fica no centro; o conjunto estrela + nome é deslocado para compensar o nome.
    static let centerOffset: CGFloat = (Tokens.Space.s6 + Tokens.Size.planetNameLine) / 2
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            VStack(spacing: Tokens.Space.s6) {
                LumeStar()
                Text("Lume")
                    .font(Tokens.Fonts.planetName())
                    .foregroundStyle(Tokens.Colors.lumeLabel)
                    .frame(height: Tokens.Size.planetNameLine)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Lume, orquestrador central")
        .accessibilityHint("Abre a conversa com o Lume")
        .accessibilityAddTraits(.isButton)
        .orbitaTip("Conversar com o Lume")
    }
}

private struct PlanetNode: View {
    let manifest: AgentManifest
    let status: AgentStatus
    let isSelected: Bool
    var isNew = false
    let action: () -> Void

    var body: some View {
        let frame = isSelected ? Tokens.Size.reticle : Tokens.Size.planetGraph + Tokens.Space.s16
        Button(action: action) {
            ZStack {
                if isSelected { Reticle() }
                if isNew, status == .orbiting {
                    NewPlanetSphere(size: isSelected ? Tokens.Size.planetGraphSelected : Tokens.Size.planetGraph, glows: true)
                } else {
                    PlanetSphere(
                        orbit: manifest.orbit, status: status,
                        size: isSelected ? Tokens.Size.planetGraphSelected : Tokens.Size.planetGraph, isSelected: isSelected
                    )
                }
                if isSelected, status != .eclipse { moons }
            }
            .frame(width: frame, height: frame)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(manifest.spokenLabel(status, isSelected: isSelected, isNew: isNew))
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .orbitaTip("\(manifest.summary)\nArraste até outro planeta para ligar os dois.")
    }

    /// Uma lua por tipo de saída, no canto de cima à direita da mira.
    private var moons: some View {
        ForEach(Array(manifest.outputs.sorted { $0.rawValue < $1.rawValue }.enumerated()), id: \.offset) { index, _ in
            let angle = (OrbitLayout.moonStart + Double(index) * OrbitLayout.moonStep) * .pi / 180
            Circle()
                .fill(Tokens.Colors.moon)
                .frame(width: Tokens.Size.moon, height: Tokens.Size.moon)
                .offset(x: Tokens.Size.moonOrbit * cos(angle), y: Tokens.Size.moonOrbit * sin(angle))
        }
        .accessibilityHidden(true)
    }
}

/// O nome do planeta e, fora de órbita, o estado embaixo ("◐ PEDE VOCÊ"). A função e o modelo
/// ficam no inspetor, no balão e no rótulo falado do planeta.
private struct PlanetLabel: View {
    let manifest: AgentManifest
    let status: AgentStatus
    let isSelected: Bool

    var body: some View {
        aligned(.leading)
    }

    private func aligned(_ alignment: HorizontalAlignment) -> some View {
        VStack(alignment: alignment, spacing: Tokens.Space.s2) {
            Text(manifest.planet)
                .font(Tokens.Fonts.planetName(isProminent: isSelected || status == .waitingForYou))
                .foregroundStyle(status == .eclipse ? Tokens.Colors.textTertiary : Tokens.Colors.textPrimary)
            if StateLabel.orbitsText(status) != nil {
                StateLabel(status: status, orbit: manifest.orbit)
            }
        }
        .fixedSize()
        // O botão do planeta já fala nome, função e estado.
        .accessibilityHidden(true)
        .allowsHitTesting(false)
    }

    /// Posiciona o texto em relação ao centro do planeta, com as distâncias do design
    /// (as mesmas com que `OrbitLayout.labelSides` evita cruzar outro texto).
    func placed(_ side: OrbitLayout.LabelSide, at point: CGPoint) -> some View {
        let isWaiting = status == .waitingForYou
        let reach = OrbitLayout.labelReach(isWaiting: isWaiting)
        let lift = isWaiting ? OrbitLayout.labelLiftWaiting : OrbitLayout.labelLift
        let gap = OrbitLayout.labelGap(isSelected: isSelected)
        let shift = OrbitLayout.labelShift
        return Group {
            switch side {
            case .trailing:
                aligned(.leading).anchored(at: CGPoint(x: point.x + reach, y: point.y + lift), alignment: .topLeading)
            case .leading:
                aligned(.leading).anchored(at: CGPoint(x: point.x - reach, y: point.y + lift), alignment: .topTrailing)
            case .belowTrailing:
                aligned(.trailing).anchored(at: CGPoint(x: point.x + shift, y: point.y + gap), alignment: .topTrailing)
            case .belowLeading:
                aligned(.leading).anchored(at: CGPoint(x: point.x - shift, y: point.y + gap), alignment: .topLeading)
            case .aboveTrailing:
                aligned(.trailing).anchored(at: CGPoint(x: point.x + shift, y: point.y - gap), alignment: .bottomTrailing)
            case .aboveLeading:
                aligned(.leading).anchored(at: CGPoint(x: point.x - shift, y: point.y - gap), alignment: .bottomLeading)
            }
        }
    }
}

private struct SourceLabel: View {
    let source: SourceID

    var body: some View {
        HStack(spacing: Tokens.Space.s8) {
            SourceStar()
                .fill(Tokens.Colors.sourceStar)
                .frame(width: Tokens.Size.sourceStar, height: Tokens.Size.sourceStar)
            HUDLabel("Fonte · \(source.displayName)", color: Tokens.Colors.textTertiary, tracking: Tokens.Tracking.legend)
        }
        .fixedSize()
        .offset(x: -Tokens.Size.sourceStar / 2)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Fonte \(source.displayName)")
    }
}

/// Entrada do planeta recém-lançado: cresce uma vez até o tamanho certo. Não é ciclo; com
/// Reduce Motion (ou `orbitaMotionDisabled`) ele já aparece parado no lugar.
private struct Arrival: ViewModifier {
    let isNew: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.orbitaMotionDisabled) private var motionDisabled
    @State private var scale: CGFloat = 1
    @State private var opacity: Double = 1

    func body(content: Content) -> some View {
        content
            .scaleEffect(scale)
            .opacity(opacity)
            .onAppear { if isNew { enter() } }
            // A marca de novo pode chegar depois de o planeta já estar na tela.
            .onChange(of: isNew) { if isNew { enter() } }
    }

    private func enter() {
        guard !reduceMotion, !motionDisabled else { return }
        var still = Transaction()
        still.disablesAnimations = true
        withTransaction(still) {
            scale = Tokens.Motion.arrivalScale
            opacity = 0
        }
        Task { @MainActor in
            withAnimation(.easeOut(duration: Tokens.Motion.arrival)) {
                scale = 1
                opacity = 1
            }
        }
    }
}

extension View {
    fileprivate func arrival(_ isNew: Bool) -> some View {
        modifier(Arrival(isNew: isNew))
    }

    /// Prende um canto (ou lado) da view num ponto do espaço do pai.
    func anchored(at point: CGPoint, alignment: Alignment) -> some View {
        Color.clear
            .frame(width: 0, height: 0)
            .overlay(alignment: alignment) { self.fixedSize() }
            .position(point)
    }
}

// MARK: Sobre o céu

private struct Legend: View {
    var body: some View {
        HStack(spacing: Tokens.Space.s16) {
            item("Em órbita") { Circle().fill(Tokens.Colors.orbitComunicacao) }
            item("Erupção · pede você") { Circle().fill(Tokens.Colors.attention) }
            item("Eclipse · pausado") { Circle().strokeBorder(Tokens.Colors.textMuted, lineWidth: Tokens.Stroke.hairline) }
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Legenda: em órbita, erupção pede você, eclipse pausado")
    }

    private func item(_ text: String, @ViewBuilder dot: () -> some View) -> some View {
        HStack(spacing: Tokens.Space.s6) {
            dot().frame(width: Tokens.Size.dot, height: Tokens.Size.dot)
            HUDLabel(text, tracking: Tokens.Tracking.legend)
        }
    }
}

struct ConnectionBanner: View {
    let title: String
    let detail: String

    var body: some View {
        VStack(alignment: .leading, spacing: Tokens.Space.s4) {
            HUDLabel("✕ \(title)", color: Tokens.Colors.attention, tracking: Tokens.Tracking.legend)
            Text(detail)
                .font(Tokens.Fonts.caption)
                .foregroundStyle(Tokens.Colors.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.horizontal, Tokens.Space.s14)
        .padding(.vertical, Tokens.Space.s10)
        .frame(maxWidth: Tokens.Size.banner, alignment: .leading)
        .background(Tokens.Colors.attentionBg, in: RoundedRectangle(cornerRadius: Tokens.Radius.panel))
        .overlay(RoundedRectangle(cornerRadius: Tokens.Radius.panel).strokeBorder(Tokens.Colors.attentionBorder, lineWidth: Tokens.Stroke.hairline))
        .accessibilityElement(children: .combine)
    }
}

/// Barra de comando do Lume: o que você digitar abre a conversa com o Lume com essa primeira mensagem.
struct CommandBar: View {
    var isEnabled: Bool
    /// O foco do Sistema: a barra é a parada `.lume`.
    let focus: FocusState<SystemFocus?>.Binding
    var submit: (String) -> Void
    @State private var text = ""

    var body: some View {
        HStack(spacing: Tokens.Space.s12) {
            LumeStar(size: Tokens.Size.lumeBar)
            TextField(
                "", text: $text,
                prompt: Text("Pergunte ou peça qualquer coisa ao Lume…").foregroundStyle(Tokens.Colors.textMuted)
            )
            .textFieldStyle(.plain)
            .font(Tokens.Fonts.bodyLarge)
            .lineLimit(1)
            .focused(focus, equals: .lume)
            .onSubmit {
                // Enter encerra o ditado, com texto ou sem: o microfone desliga antes de o campo esvaziar.
                Dictation.shared.stop()
                let message = text.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !message.isEmpty else { return }
                text = ""
                submit(message)
            }
            .accessibilityLabel("Comando para Lume")
            Spacer(minLength: 0)
            MicButton(text: $text)
        }
        .padding(.horizontal, Tokens.Space.s16)
        .frame(height: Tokens.Size.commandBar)
        .background(Tokens.Colors.commandBar, in: RoundedRectangle(cornerRadius: Tokens.Radius.panel))
        .overlay(RoundedRectangle(cornerRadius: Tokens.Radius.panel).strokeBorder(Tokens.Colors.border, lineWidth: Tokens.Stroke.hairline))
        .disabled(!isEnabled)
        .opacity(isEnabled ? 1 : Tokens.Opacity.disabled)
        .orbitaTip(isEnabled ? "Pergunte, peça um agente ou uma mudança e tecle Enter" : "O Helper precisa estar no ar para conversar com o Lume")
    }
}

struct ApprovalCard: View {
    let approval: ApprovalRequest
    let planet: String
    let isBusy: Bool
    /// `nil`: ocupa a largura que tiver (painel da barra de menus).
    var width: CGFloat? = Tokens.Size.approvalCard
    let resolve: (Bool) -> Void

    var body: some View {
        HStack(spacing: Tokens.Space.s12) {
            VStack(alignment: .leading, spacing: Tokens.Space.s2) {
                HUDLabel("\(planet) pede", color: Tokens.Colors.attention, tracking: Tokens.Tracking.legend)
                Text(approval.title)
                    .font(Tokens.Fonts.caption)
                    .foregroundStyle(Tokens.Colors.textPrimary)
                    .lineLimit(approval.notice == nil ? 2 : 1)
                if let notice = approval.notice {
                    // O que sai junto ao aprovar: cabe numa linha; inteiro no balão de ajuda.
                    Text(notice)
                        .font(Tokens.Fonts.small)
                        .foregroundStyle(Tokens.Colors.attention)
                        .lineLimit(1)
                        .orbitaTip(notice)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            Button("Aprovar") { resolve(true) }
                .buttonStyle(.orbita(.attention, height: Tokens.Size.buttonBar))
            Button { resolve(false) } label: {
                Image(systemName: "xmark")
                    .font(Tokens.Fonts.iconClose)
                    .foregroundStyle(Tokens.Colors.attention)
                    .frame(width: Tokens.Size.buttonBar, height: Tokens.Size.buttonBar)
                    .overlay(RoundedRectangle(cornerRadius: Tokens.Radius.control).strokeBorder(Tokens.Colors.attentionBorder, lineWidth: Tokens.Stroke.hairline))
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Recusar")
        }
        .disabled(isBusy)
        .padding(.horizontal, Tokens.Space.s14)
        .frame(width: width, height: Tokens.Size.commandBar)
        .frame(maxWidth: width == nil ? .infinity : nil)
        .background(Tokens.Colors.attentionBg, in: RoundedRectangle(cornerRadius: Tokens.Radius.panel))
        .overlay(RoundedRectangle(cornerRadius: Tokens.Radius.panel).strokeBorder(Tokens.Colors.attentionBorder, lineWidth: Tokens.Stroke.hairline))
    }
}

#if DEBUG
struct OrbitsView_Previews: PreviewProvider {
    @MainActor
    private static func model(_ sample: DemoSystem = .design, select id: String? = nil, helperProblem: String? = nil) -> SystemModel {
        let model = SystemModel(client: DemoRuntimeClient(sample: sample), registerHelper: { helperProblem })
        model.start()
        if let id { model.selection = AgentID(id) }
        return model
    }

    @MainActor
    private static func orbits(_ model: SystemModel, size: CGSize = OrbitLayout.designSize) -> some View {
        SystemFocusHost { OrbitsView(model: model, links: TrajectoryModel(system: model), focus: $0) }
            .frame(width: size.width, height: size.height)
    }

    /// A ligação Draugr → Kepler selecionada: o feixe com halo e nenhum planeta com a mira.
    @MainActor
    private static func linked() -> some View {
        let model = model(.linked)
        let links = TrajectoryModel(system: model)
        return SystemFocusHost { OrbitsView(model: model, links: links, focus: $0) }
            .frame(width: OrbitLayout.designSize.width, height: OrbitLayout.designSize.height)
            .task {
                while model.snapshot.trajectories.isEmpty { try? await Task.sleep(for: .milliseconds(50)) }
                if let id = model.snapshot.trajectories.first(where: { $0.from == .agent(AgentID("draugr")) })?.id {
                    links.select(trajectory: id)
                }
            }
    }

    static var previews: some View {
        orbits(model()).previewDisplayName("Órbitas · Proxima selecionado")
        orbits(model(select: "hypatia")).previewDisplayName("Órbitas · eclipse selecionado")
        orbits(model(.crowded)).previewDisplayName("Órbitas · Projetos cheio")
        linked().previewDisplayName("Órbitas · ligação Draugr → Kepler selecionada")
        orbits(model(DemoSystem(agents: [], trajectories: [], approvals: [], decisions: [])), size: Tokens.Size.orbitsMin)
            .previewDisplayName("Órbitas · sem agentes, janela mínima")
        orbits(model(helperProblem: "Permita o Órbita em Ajustes do Sistema › Geral › Itens de Início."), size: Tokens.Size.orbitsMin)
            .previewDisplayName("Órbitas · Helper indisponível")
        VStack(spacing: Tokens.Space.s12) {
            ApprovalCard(approval: approval(), planet: "Kepler", isBusy: false) { _ in }
            ApprovalCard(approval: approval(notice: "O prompt de “Banner novo da home” sai junto."), planet: "Kepler", isBusy: false) { _ in }
            ApprovalCard(approval: approval(), planet: "Kepler", isBusy: true) { _ in }
        }
        .padding()
        .background(Tokens.Colors.bg)
        .previewDisplayName("Pedido · simples, mesclando com prompt, enviando")
    }

    private static func approval(notice: String? = nil) -> ApprovalRequest {
        ApprovalRequest(
            agent: AgentID("kepler"), decision: UUID(), title: "Mesclar 2 tarefas em “Loja”",
            proposed: [], notice: notice
        )
    }
}
#endif
