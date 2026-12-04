import SwiftUI
import OrbitaCore
import OrbitaDesign

/// Sistema · Órbitas: o Lume no centro, os anéis e um planeta por agente.
/// O céu é um `Canvas` parado; planetas e controles são Views de verdade por cima.
struct OrbitsView: View {
    let model: SystemModel
    /// O foco do teclado no Sistema: o céu é a parada do grafo.
    let focus: FocusState<SystemFocus?>.Binding
    /// Abre a conversa com o Lume com esta mensagem; vazia (o clique na estrela), só abre.
    var onLume: (String) -> Void = { _ in }

    /// Setas mudam a seleção, Enter leva ao inspetor, Espaço pausa ou retoma (fase 6, decisão 6).
    private var keys: GraphKeyActions {
        GraphKeyActions(
            move: { model.move(toward: $0) },
            open: {
                // Sem planeta selecionado não há inspetor: o primeiro Enter escolhe um.
                if model.selectedAgent == nil { model.move(toward: .right) } else { focus.wrappedValue = .inspector }
            },
            toggle: { Task { await model.toggleSelected() } }
        )
    }

    var body: some View {
        GeometryReader { proxy in
            let layout = OrbitLayout(size: proxy.size)
            let positions = layout.positions(for: model.agents)
            let labels = layout.planetLabels(
                for: positions,
                orbits: Dictionary(uniqueKeysWithValues: model.agents.map { ($0.id, $0.orbit) }),
                sizes: Dictionary(uniqueKeysWithValues: model.agents.map { agent in
                    (agent.id, PlanetLabelMetrics.sizes(
                        of: agent, status: model.status(of: agent.id),
                        isSelected: model.selection == agent.id, isNew: model.isNew(agent.id)
                    ))
                }),
                selected: model.selection,
                waiting: Set(model.agents.map(\.id).filter { model.status(of: $0) == .waitingForYou })
            )

            ZStack(alignment: .topLeading) {
                // As teclas ficam nesta camada, e não na tela inteira: assim o que se digita na
                // barra do Lume não vira comando do grafo.
                OrbitSky(layout: layout, links: sourceLinks(layout, positions))
                    .graphKeyboard(focus, keys)

                ForEach(beams(layout, positions)) { beam in
                    Beam(start: beam.start, end: beam.end, control: beam.control, isFlowing: beam.isFlowing, isNew: beam.isNew)
                }

                Corona().position(layout.center)
                LumeNode { onLume("") }.position(x: layout.center.x, y: layout.center.y + LumeNode.centerOffset)

                ForEach(sources, id: \.self) { source in
                    SourceLabel(source: source).anchored(at: layout.sourceAnchor(source), alignment: .leading)
                }

                ForEach(model.agents) { agent in
                    if let point = positions[agent.id] {
                        let status = model.status(of: agent.id)
                        let isSelected = model.selection == agent.id
                        let isNew = model.isNew(agent.id)
                        PlanetNode(manifest: agent, status: status, isSelected: isSelected, isNew: isNew) {
                            model.selection = agent.id
                        }
                        .arrival(isNew)
                        .position(point)
                        PlanetLabel(
                            manifest: agent, status: status, isSelected: isSelected, isNew: isNew,
                            isCompact: labels.compactOrbits.contains(agent.orbit)
                        )
                        .placed(labels.sides[agent.id] ?? .trailing, at: point)
                    }
                }

                chrome(layout)
            }
        }
        .clipped()
    }

    // MARK: Camadas fixas

    @ViewBuilder
    private func chrome(_ layout: OrbitLayout) -> some View {
        VStack(alignment: .leading, spacing: Tokens.Space.s10) {
            Legend()
            // Só com o foco no grafo: é o indicador de foco dele, em texto.
            if focus.wrappedValue == .graph { KeyboardHint(keys: KeyboardHint.orbits) }
        }
        .padding(.leading, Tokens.Space.s24)
        .padding(.top, Tokens.Space.s18)

        ModePicker(model: model)
            .focused(focus, equals: .mode)
        .padding(.trailing, Tokens.Space.s24)
        .padding(.top, Tokens.Space.s12)
        .frame(maxWidth: .infinity, alignment: .trailing)

        if let offer = model.undo {
            UndoToast(name: offer.planet, detail: offer.detail) {
                Task { await model.undoLaunch() }
            }
            .padding(.top, Tokens.Size.header + Tokens.Space.s8)
            .frame(maxWidth: .infinity, alignment: .center)
        } else if let banner = connectionBanner {
            ConnectionBanner(title: banner.title, detail: banner.detail)
                .padding(.top, Tokens.Size.header + Tokens.Space.s8)
                .frame(maxWidth: .infinity, alignment: .center)
        } else if model.agents.isEmpty {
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

    private func sourceLinks(_ layout: OrbitLayout, _ positions: [AgentID: CGPoint]) -> [SkyLink] {
        model.snapshot.trajectories.compactMap { trajectory in
            guard case .source(let source) = trajectory.from, let end = positions[trajectory.to],
                  let agent = model.agents.first(where: { $0.id == trajectory.to })
            else { return nil }
            let anchor = layout.sourceAnchor(source)
            let start = CGPoint(x: anchor.x + Tokens.Size.sourceStar + Tokens.Space.s3, y: anchor.y + Tokens.Space.s8 + 1)
            let isPaused = trajectory.isPaused || !agent.isEnabled
            return SkyLink(
                start: start, end: end, control: layout.control(from: start, to: end, bend: OrbitLayout.sourceBend),
                kind: isPaused ? .paused : .source(agent.orbit)
            )
        }
    }

    private struct BeamPath: Identifiable {
        let id: UUID
        let start: CGPoint
        let end: CGPoint
        let control: CGPoint
        let isFlowing: Bool
        let isNew: Bool
    }

    /// Trajetórias entre agentes viram feixes; correm só quando os dois lados estão em órbita.
    private func beams(_ layout: OrbitLayout, _ positions: [AgentID: CGPoint]) -> [BeamPath] {
        model.snapshot.trajectories.compactMap { trajectory in
            guard case .agent(let origin) = trajectory.from, let start = positions[origin], let end = positions[trajectory.to]
            else { return nil }
            let enabled = Set(model.agents.filter(\.isEnabled).map(\.id))
            return BeamPath(
                id: trajectory.id, start: start, end: end, control: layout.control(from: start, to: end, bend: OrbitLayout.trajectoryBend),
                isFlowing: !trajectory.isPaused && enabled.contains(origin) && enabled.contains(trajectory.to),
                isNew: model.isNew(origin) || model.isNew(trajectory.to)
            )
        }
    }
}

/// Órbitas ou Fluxo. A seleção do agente vale nos dois.
struct ModePicker: View {
    let model: SystemModel

    var body: some View {
        SegmentedControl(
            "Visualização",
            options: [.init(SystemMode.orbitas, "Órbitas"), .init(SystemMode.fluxo, "Fluxo")],
            selection: Binding(get: { model.mode }, set: { model.mode = $0 }), fillsWidth: false
        )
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
        .help("Conversar com o Lume")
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
        .help(manifest.summary)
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

private struct PlanetLabel: View {
    let manifest: AgentManifest
    let status: AgentStatus
    let isSelected: Bool
    var isNew = false
    /// Órbita cheia: a linha mostra só o estado. A função continua no rótulo falado do planeta.
    var isCompact = false

    var body: some View {
        aligned(.leading)
    }

    private func aligned(_ alignment: HorizontalAlignment) -> some View {
        VStack(alignment: alignment, spacing: Tokens.Space.s2) {
            Text(manifest.planet)
                .font(Tokens.Fonts.planetName(isProminent: isSelected || status == .waitingForYou))
                .foregroundStyle(status == .eclipse ? Tokens.Colors.textTertiary : Tokens.Colors.textPrimary)
            StateLabel(manifest: manifest, status: status, isNew: isNew, isCompact: isCompact)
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
        .help(isEnabled ? "Pergunte, peça um agente ou uma mudança e tecle Enter" : "O Helper precisa estar no ar para conversar com o Lume")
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
                        .help(notice)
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

    static var previews: some View {
        SystemFocusHost { OrbitsView(model: model(), focus: $0) }
            .frame(width: OrbitLayout.designSize.width, height: OrbitLayout.designSize.height)
            .previewDisplayName("Órbitas · Proxima selecionado")
        SystemFocusHost { OrbitsView(model: model(select: "hypatia"), focus: $0) }
            .frame(width: OrbitLayout.designSize.width, height: OrbitLayout.designSize.height)
            .previewDisplayName("Órbitas · eclipse selecionado")
        SystemFocusHost { OrbitsView(model: model(.crowded), focus: $0) }
            .frame(width: OrbitLayout.designSize.width, height: OrbitLayout.designSize.height)
            .previewDisplayName("Órbitas · Projetos cheio, linha de estado curta")
        SystemFocusHost { OrbitsView(model: model(DemoSystem(agents: [], trajectories: [], approvals: [], decisions: [])), focus: $0) }
            .frame(width: Tokens.Size.orbitsMin.width, height: Tokens.Size.orbitsMin.height)
            .previewDisplayName("Órbitas · sem agentes, janela mínima")
        SystemFocusHost { OrbitsView(model: model(helperProblem: "Permita o Órbita em Ajustes do Sistema › Geral › Itens de Início."), focus: $0) }
            .frame(width: Tokens.Size.orbitsMin.width, height: Tokens.Size.orbitsMin.height)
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
