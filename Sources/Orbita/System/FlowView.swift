import SwiftUI
import OrbitaCore
import OrbitaDesign

/// Sistema · Fluxo (`Fluxo.dc.html`): uma faixa por órbita, Fontes → agentes → Saídas.
/// A geometria vem do `FlowGraphLayout`, calculado fora da main thread; aqui só se desenha,
/// com tudo multiplicado pelo zoom (as linhas ficam nítidas em qualquer escala).
struct FlowView: View {
    let model: FlowModel
    var onLume: (String) -> Void = { _ in }

    /// Cartão sendo arrastado e onde ele estava quando o arraste começou.
    @State private var moving: (id: AgentID, start: CGPoint)?

    private static let space = "fluxo"
    /// Barra de cima (12 + 32 + 12) e a área da barra do Lume embaixo (16 + 52 + 12).
    private static let toolbarArea: CGFloat = Tokens.Space.s12 * 2 + Tokens.Size.buttonBar
    private static let commandArea: CGFloat = Tokens.Space.s16 + Tokens.Size.commandBar + Tokens.Space.s12

    private var scale: CGFloat { CGFloat(model.zoom) / 100 }
    private var system: SystemModel { model.system }

    var body: some View {
        GeometryReader { proxy in
            let input = model.layoutInput(width: proxy.size.width / scale)
            ZStack(alignment: .top) {
                ScrollView([.horizontal, .vertical]) {
                    // Menor que a área, o conteúdo ficaria centrado: preso no canto de cima.
                    Group {
                        if let layout = model.layout { canvas(layout) }
                    }
                    .frame(
                        minWidth: proxy.size.width,
                        minHeight: max(0, proxy.size.height - Self.toolbarArea - Self.commandArea),
                        alignment: .topLeading
                    )
                }
                .padding(.top, Self.toolbarArea)
                .padding(.bottom, Self.commandArea)

                toolbar
                notices
                bottomBar
            }
            .task(id: input) { await model.relayout(input) }
        }
        .background(Tokens.Colors.bg)
        .clipped()
        .task { await model.run() }
    }

    // MARK: Área do grafo

    private func canvas(_ layout: FlowGraphLayout) -> some View {
        let s = scale
        let lit = model.connection.map { model.compatibleTargets(for: $0.origin) } ?? []
        return ZStack(alignment: .topLeading) {
            ForEach(layout.lanes, id: \.orbit) { lane in
                FlowLaneBand(orbit: lane.orbit)
                    .frame(width: lane.frame.width * s, height: lane.frame.height * s)
                    .offset(y: lane.frame.minY * s)
            }

            ForEach(layout.edges) { edge in
                FlowLine(curve: scaled(edge.curve), style: style(edge, layout), isSelected: isSelected(edge))
                hitArea(edge)
            }

            if let connection = model.connection, let start = outPort(of: connection.origin, in: layout) {
                FlowCurveShape(scaled(FlowGraphLayout.curve(from: start, to: connection.point)))
                    .stroke(Tokens.Colors.accent, style: StrokeStyle(lineWidth: Tokens.Stroke.beam, lineCap: .round, dash: Tokens.Stroke.flowDragDash))
                    .allowsHitTesting(false)
            }

            ForEach(layout.nodes) { node in
                nodeView(node, layout)
                    .scaleEffect(s)
                    .position(x: node.frame.midX * s, y: node.frame.midY * s)
            }

            ForEach(layout.nodes) { node in
                ports(node, layout, lit: lit)
            }

            ForEach(layout.edges.filter(\.showsLabel)) { edge in
                FlowEdgeLabel(edge.label, spoken: spoken(edge), isSelected: isSelected(edge), action: selectAction(edge))
                    .scaleEffect(s)
                    .position(x: edge.labelFrame.midX * s, y: edge.labelFrame.midY * s)
            }

            ForEach(Array(layout.columns.enumerated()), id: \.offset) { _, column in
                HUDLabel(column.title)
                    .position(x: column.centerX * s, y: (layout.columnTitleY + Tokens.Space.s6) * s)
                    .accessibilityHidden(true)
            }

            hints(s)
        }
        .frame(width: layout.size.width * s, height: layout.size.height * s, alignment: .topLeading)
        .coordinateSpace(name: Self.space)
    }

    private func scaled(_ curve: FlowGraphLayout.Curve) -> FlowGraphLayout.Curve {
        curve.scaled(by: scale)
    }

    // MARK: Nós

    @ViewBuilder
    private func nodeView(_ node: FlowGraphLayout.Node, _ layout: FlowGraphLayout) -> some View {
        switch node.id {
        case .source(let source):
            FlowSourceNode(source: source)
        case .agent(let id):
            if let agent = model.agent(id) {
                FlowAgentCard(
                    manifest: agent, status: system.status(of: id),
                    isSelected: model.selectedTrajectory == nil && system.selection == id
                ) {
                    model.select(agent: id)
                }
                .help(agent.summary)
                .simultaneousGesture(moveGesture(id, from: node.frame.origin))
            }
        case .output(let output):
            // Parada (só agentes em eclipse a alimentam), fica sem número, como no design.
            let isActive = layout.edges.contains { $0.to == node.id && !$0.isPaused }
            FlowOutputNode(output: output, count: isActive ? model.count(of: output) : nil, isActive: isActive)
        }
    }

    /// Arrastar o corpo do cartão o muda de lugar; a posição fica guardada no app.
    private func moveGesture(_ id: AgentID, from origin: CGPoint) -> some Gesture {
        DragGesture(minimumDistance: Tokens.Space.s6, coordinateSpace: .named(Self.space))
            .onChanged { value in
                if moving?.id != id { moving = (id, origin) }
                model.move(id, to: moved(moving?.start ?? origin, by: value.translation))
            }
            .onEnded { value in
                model.move(id, to: moved(moving?.start ?? origin, by: value.translation), isFinal: true)
                moving = nil
            }
    }

    private func moved(_ start: CGPoint, by translation: CGSize) -> CGPoint {
        let delta = FlowGraphLayout.layoutPoint(CGPoint(x: translation.width, y: translation.height), zoom: model.zoom)
        return CGPoint(x: start.x + delta.x, y: start.y + delta.y)
    }

    // MARK: Portas

    @ViewBuilder
    private func ports(_ node: FlowGraphLayout.Node, _ layout: FlowGraphLayout, lit: Set<AgentID>) -> some View {
        switch node.id {
        case .source(let source):
            outPortView(.source(source), node, layout)
        case .agent(let id):
            inPortView(node, layout, isLit: lit.contains(id))
            outPortView(.agent(id), node, layout)
        case .output:
            inPortView(node, layout, isLit: false)
        }
    }

    private func inPortView(_ node: FlowGraphLayout.Node, _ layout: FlowGraphLayout, isLit: Bool) -> some View {
        let incoming = layout.edges.filter { $0.to == node.id }
        let style: FlowPort.Style = if isLit {
            .lit
        } else if incoming.contains(where: isSelected) {
            .line(Tokens.Colors.accent)
        } else if let edge = incoming.first(where: { !$0.isPaused }) {
            .line(color(of: edge.from, layout))
        } else {
            .idle
        }
        return FlowPort(style)
            .scaleEffect(scale)
            .position(x: node.inPort.x * scale, y: node.inPort.y * scale)
            .allowsHitTesting(false)
    }

    /// A porta de saída é de onde se arrasta para ligar.
    private func outPortView(_ origin: EmitterID, _ node: FlowGraphLayout.Node, _ layout: FlowGraphLayout) -> some View {
        let outgoing = layout.edges.filter { $0.from == node.id }
        let style: FlowPort.Style = if outgoing.contains(where: isSelected) {
            .line(Tokens.Colors.accent)
        } else if outgoing.contains(where: { !$0.isPaused }) {
            .line(color(of: node.id, layout))
        } else {
            .idle
        }
        return FlowPort(style)
            .frame(width: Tokens.Size.flowPortHit, height: Tokens.Size.flowPortHit)
            .contentShape(Circle())
            .scaleEffect(scale)
            .position(x: node.outPort.x * scale, y: node.outPort.y * scale)
            .gesture(
                DragGesture(minimumDistance: Tokens.Space.s2, coordinateSpace: .named(Self.space))
                    .onChanged { value in
                        model.drag(from: origin, to: FlowGraphLayout.layoutPoint(value.location, zoom: model.zoom))
                    }
                    .onEnded { value in
                        let point = FlowGraphLayout.layoutPoint(value.location, zoom: model.zoom)
                        Task { await model.drop(at: point) }
                    }
            )
            .help("Arraste até a entrada de um agente para ligar")
            .accessibilityHidden(true)
    }

    private func outPort(of origin: EmitterID, in layout: FlowGraphLayout) -> CGPoint? {
        let id: FlowNodeID? = switch origin {
        case .source(let source): .source(source)
        case .agent(let agent): .agent(agent)
        case .lume, .user: nil
        }
        return id.flatMap { layout.node($0)?.outPort }
    }

    // MARK: Linhas

    private func color(of node: FlowNodeID, _ layout: FlowGraphLayout) -> Color {
        switch node {
        case .agent(let id): model.agent(id)?.orbit.color ?? Tokens.Colors.accent
        case .source: layout.node(node)?.orbit.color ?? Tokens.Colors.accent
        case .output: Tokens.Colors.moon
        }
    }

    /// Entre agentes, o feixe corre; da fonte e para as saídas, traço contínuo; pausada, parada.
    private func style(_ edge: FlowGraphLayout.Edge, _ layout: FlowGraphLayout) -> FlowLine.Style {
        if edge.isPaused { return .paused }
        let color = color(of: edge.from, layout)
        if case .agent = edge.from, case .agent = edge.to { return .beam(color) }
        return .solid(color)
    }

    private func isSelected(_ edge: FlowGraphLayout.Edge) -> Bool {
        if case .trajectory(let id) = edge.id { return id == model.selectedTrajectory }
        return false
    }

    private func selectAction(_ edge: FlowGraphLayout.Edge) -> (() -> Void)? {
        guard case .trajectory(let id) = edge.id else { return nil }
        return { model.select(trajectory: id) }
    }

    private func name(_ node: FlowNodeID) -> String {
        switch node {
        case .source(let source): source.displayName
        case .agent(let id): model.agent(id)?.planet ?? id.rawValue
        case .output(let output): output.title
        }
    }

    private func spoken(_ edge: FlowGraphLayout.Edge) -> String {
        switch edge.id {
        case .trajectory:
            FlowText.spokenEdge(from: name(edge.from), to: name(edge.to), kinds: edge.kinds, count: edge.count, isPaused: edge.isPaused)
        case .output(_, let output):
            FlowText.spokenOutput(from: name(edge.from), to: output, kinds: edge.kinds, count: edge.count)
        }
    }

    /// Clicar na linha seleciona a trajetória. Sem rótulo à vista, é ela que fala ao VoiceOver.
    @ViewBuilder
    private func hitArea(_ edge: FlowGraphLayout.Edge) -> some View {
        if case .trajectory(let id) = edge.id {
            Color.clear
                .contentShape(CurveHitShape(curve: scaled(edge.curve)))
                .onTapGesture { model.select(trajectory: id) }
                .accessibilityElement()
                .accessibilityLabel(spoken(edge))
                .accessibilityAddTraits(.isButton)
                .accessibilityAction { model.select(trajectory: id) }
                .accessibilityHidden(edge.showsLabel)
        }
    }

    // MARK: Balões e avisos

    @ViewBuilder
    private func hints(_ s: CGFloat) -> some View {
        if let connection = model.connection, let hint = model.connectionHint {
            FlowDropHint(title: hint.title, detail: hint.detail)
                .anchored(at: CGPoint(x: (connection.point.x + Tokens.Space.s24) * s, y: (connection.point.y - Tokens.Space.s32) * s), alignment: .bottomLeading)
                .allowsHitTesting(false)
        } else if let refusal = model.refusal {
            FlowDropHint(title: "Não dá para ligar", detail: refusal.text, isRefusal: true)
                .anchored(at: CGPoint(x: (refusal.point.x + Tokens.Space.s24) * s, y: (refusal.point.y - Tokens.Space.s8) * s), alignment: .bottomLeading)
                .onTapGesture { model.dismissRefusal() }
        }
    }

    private var toolbar: some View {
        HStack(spacing: Tokens.Space.s10) {
            ModePicker(model: system)
            FlowToolbarButton("Auto-organizar", systemImage: "rectangle.3.group") { model.autoArrange() }
                .help("Volta os cartões para o lugar calculado")
            FlowToolbarButton("Mostrar em eclipse", isOn: model.showsEclipse) { model.showsEclipse.toggle() }
            Spacer(minLength: Tokens.Space.s12)
            FlowZoomControl(
                percent: model.zoom, canZoomOut: model.canZoomOut, canZoomIn: model.canZoomIn,
                zoomOut: model.zoomOut, zoomIn: model.zoomIn
            )
            .background(zoomShortcuts)
        }
        .padding(.horizontal, Tokens.Space.s16)
        .padding(.top, Tokens.Space.s12)
        .frame(maxHeight: .infinity, alignment: .top)
    }

    /// ⌘+ (ou ⌘=) e ⌘− mudam o zoom.
    private var zoomShortcuts: some View {
        ZStack {
            Button("", action: model.zoomIn).keyboardShortcut("+", modifiers: .command)
            Button("", action: model.zoomIn).keyboardShortcut("=", modifiers: .command)
            Button("", action: model.zoomOut).keyboardShortcut("-", modifiers: .command)
        }
        .opacity(0)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    @ViewBuilder
    private var notices: some View {
        Group {
            if let offer = system.undo {
                UndoToast(name: offer.planet, detail: offer.detail) { Task { await system.undoLaunch() } }
            } else if model.removal != nil {
                UndoToast(name: "Trajetória", detail: "removida") { Task { await model.undoRemoval() } }
            } else if case .unavailable(let reason) = system.connection {
                ConnectionBanner(title: "Helper indisponível", detail: reason)
            } else if system.connection == .connected, system.agents.isEmpty {
                Text("Nenhum agente em órbita ainda.")
                    .font(Tokens.Fonts.body)
                    .foregroundStyle(Tokens.Colors.textMuted)
            }
        }
        .padding(.top, Self.toolbarArea + Tokens.Space.s8)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }

    private var bottomBar: some View {
        HStack(alignment: .bottom, spacing: Tokens.Space.s12) {
            CommandBar(isEnabled: system.connection == .connected, submit: onLume)
            if let approval = system.snapshot.pendingApprovals.first {
                ApprovalCard(
                    approval: approval,
                    planet: model.agent(approval.agent)?.planet ?? approval.agent.rawValue,
                    isBusy: system.busy.contains(approval.agent)
                ) { approve in
                    Task { await system.resolve(approval, approve: approve) }
                }
            }
        }
        .padding(Tokens.Space.s16)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
    }
}

/// Faixa larga em volta da curva: onde o clique pega a linha.
private struct CurveHitShape: Shape {
    let curve: FlowGraphLayout.Curve

    func path(in rect: CGRect) -> Path {
        FlowCurveShape(curve).path(in: rect).strokedPath(StrokeStyle(lineWidth: Tokens.Size.flowLineHit, lineCap: .round))
    }
}

// MARK: Inspetor da trajetória

/// Origem → destino, o que viaja, condição, entrega, o que passou hoje, pausar e remover.
struct TrajectoryInspector: View {
    let model: FlowModel
    let trajectory: Trajectory

    private var destination: AgentManifest? { model.agent(trajectory.to) }

    private var isBatched: Bool {
        if case .batched = trajectory.delivery { return true }
        return false
    }

    private var presets: [String] {
        PayloadKind.allCases.filter(trajectory.carries.contains).flatMap(\.conditionPresets)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Tokens.Space.s18) {
            TrajectoryHeader(
                origin: end(trajectory.from), destination: end(.agent(trajectory.to)),
                sentence: FlowText.sentence(
                    from: model.name(of: trajectory.from), to: destination,
                    destinationName: model.name(of: .agent(trajectory.to)), kinds: trajectory.carries
                )
            )
            if let notice = model.notice {
                Text(notice)
                    .font(Tokens.Fonts.caption)
                    .foregroundStyle(Tokens.Colors.danger)
                    .fixedSize(horizontal: false, vertical: true)
            }
            PayloadSection(kinds: trajectory.carries)
            Group {
                ConditionPicker(presets: presets, condition: trajectory.condition?.text) { text in
                    Task { await model.setCondition(trajectory.id, text) }
                }
                .id(trajectory.id)
                DeliveryPicker(isBatched: Binding(
                    get: { isBatched },
                    set: { value in Task { await model.setBatched(trajectory.id, value) } }
                ))
            }
            // A tela muda depois do ok: até lá, outra mudança sairia da lista velha.
            .disabled(model.isSending || model.system.connection != .connected)
            ScrollView {
                PassageList(passages: model.passages, pending: model.pendingLine(for: trajectory.id))
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .scrollIndicators(.never)
            Spacer(minLength: 0)
            HStack(spacing: Tokens.Space.s8) {
                Button(trajectory.isPaused ? "Retomar" : "Pausar trajetória") {
                    Task { await model.setPaused(trajectory.id, !trajectory.isPaused) }
                }
                .buttonStyle(.orbita(.secondary, fillsWidth: true))
                Button("Remover") {
                    Task { await model.remove(trajectory.id) }
                }
                .buttonStyle(.orbita(.danger, fillsWidth: true))
            }
            .disabled(model.isSending || model.system.connection != .connected)
        }
        .padding(Tokens.Space.s20)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Inspetor da trajetória")
    }

    private func end(_ emitter: EmitterID) -> TrajectoryHeader.End {
        switch emitter {
        case .source(let source):
            return .source(source)
        case .agent(let id):
            let agent = model.agent(id)
            return .agent(name: agent?.planet ?? id.rawValue, orbit: agent?.orbit ?? .comunicacao, status: model.system.status(of: id))
        case .lume, .user:
            return .source(.whatsapp)
        }
    }
}
