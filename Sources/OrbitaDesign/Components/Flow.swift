import SwiftUI
import OrbitaCore

// Peças do modo Fluxo (`Fluxo.dc.html`). Posição e tamanho vêm do `FlowGraphLayout`; aqui fica o desenho.

// MARK: Nós

/// Cartão de agente: esfera, nome, função e estado com o modelo. Em eclipse, borda tracejada.
public struct FlowAgentCard: View {
    private let manifest: AgentManifest
    private let status: AgentStatus
    private let isSelected: Bool
    private let action: () -> Void

    public init(manifest: AgentManifest, status: AgentStatus, isSelected: Bool = false, action: @escaping () -> Void = {}) {
        self.manifest = manifest
        self.status = status
        self.isSelected = isSelected
        self.action = action
    }

    public var body: some View {
        let shape = RoundedRectangle(cornerRadius: Tokens.Radius.panel)
        let isEclipse = status == .eclipse
        Button(action: action) {
            HStack(spacing: Tokens.Space.s10) {
                // No Fluxo o "pede você" fica no texto do estado: o arco não cabe no cartão.
                PlanetSphere(orbit: manifest.orbit, status: status.withoutFlare, size: Tokens.Size.flowSphere, isSelected: isSelected)
                VStack(alignment: .leading, spacing: Tokens.Space.s3) {
                    HStack(alignment: .firstTextBaseline, spacing: Tokens.Space.s6) {
                        Text(manifest.planet)
                            .font(Tokens.Fonts.planetName(isProminent: true))
                            .foregroundStyle(isEclipse ? Tokens.Colors.textTertiary : Tokens.Colors.cardName)
                            .lineLimit(1)
                            .layoutPriority(1)
                        Text(manifest.role)
                            .font(Tokens.Fonts.small)
                            .foregroundStyle(Tokens.Colors.textMuted)
                            .lineLimit(1)
                            .truncationMode(.tail)
                    }
                    Text(FlowText.cardState(manifest, status: status))
                        .font(Tokens.Fonts.hudLabel)
                        .tracking(Tokens.Tracking.tag)
                        .foregroundStyle(status.color(in: manifest.orbit))
                        .lineLimit(1)
                }
            }
            .padding(.horizontal, Tokens.Space.s12)
            .frame(width: Tokens.Size.flowCard.width, height: Tokens.Size.flowCard.height, alignment: .leading)
            .background(Tokens.Colors.surfaceRaised, in: shape)
            .overlay(
                shape.strokeBorder(
                    isSelected ? Tokens.Colors.accent : isEclipse ? Tokens.Colors.border : Tokens.Colors.borderStrong,
                    style: StrokeStyle(
                        lineWidth: isSelected ? Tokens.Stroke.cardSelected : Tokens.Stroke.hairline,
                        dash: isEclipse && !isSelected ? Tokens.Stroke.cardDash : []
                    )
                )
            )
            .contentShape(shape)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(manifest.spokenLabel(status, isSelected: isSelected))
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

/// Fonte (o WhatsApp): estrela e nome numa pílula.
public struct FlowSourceNode: View {
    private let source: SourceID

    public init(source: SourceID) {
        self.source = source
    }

    public var body: some View {
        HStack(spacing: Tokens.Space.s8) {
            SourceStar()
                .fill(Tokens.Colors.sourceStar)
                .frame(width: Tokens.Size.navIcon, height: Tokens.Size.navIcon)
            Text(source.displayName)
                .font(Tokens.Fonts.captionMedium)
                .foregroundStyle(Tokens.Colors.textSecondary)
                .lineLimit(1)
        }
        .padding(.horizontal, Tokens.Space.s10)
        .frame(width: Tokens.Size.flowSource.width, height: Tokens.Size.flowSource.height, alignment: .leading)
        .background(Tokens.Colors.surface, in: Capsule())
        .overlay(Capsule().strokeBorder(Tokens.Colors.borderStrong, lineWidth: Tokens.Stroke.hairline))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Fonte \(source.displayName)")
    }
}

/// Saída fixa (Tarefas, Notificações, Notas, Widgets). Sem nada chegando, tracejada e apagada.
public struct FlowOutputNode: View {
    private let output: FlowOutput
    private let count: Int?
    private let isActive: Bool

    public init(output: FlowOutput, count: Int? = nil, isActive: Bool = true) {
        self.output = output
        self.count = count
        self.isActive = isActive
    }

    public var body: some View {
        let shape = RoundedRectangle(cornerRadius: Tokens.Radius.control)
        HStack(spacing: Tokens.Space.s8) {
            Circle()
                .fill(isActive ? Tokens.Colors.moon : Tokens.Colors.outputIdle)
                .frame(width: Tokens.Size.dot, height: Tokens.Size.dot)
            Text(output.title)
                .font(Tokens.Fonts.caption)
                .foregroundStyle(isActive ? Tokens.Colors.textSecondary : Tokens.Colors.textMuted)
                .lineLimit(1)
            Spacer(minLength: 0)
            if let count {
                Text("\(count)")
                    .font(Tokens.Fonts.mono11)
                    .foregroundStyle(Tokens.Colors.textMuted)
            }
        }
        .padding(.horizontal, Tokens.Space.s12)
        .frame(width: Tokens.Size.flowOutput.width, height: Tokens.Size.flowOutput.height)
        .background(Tokens.Colors.surface, in: shape)
        .overlay(shape.strokeBorder(
            Tokens.Colors.borderStrong,
            style: StrokeStyle(lineWidth: Tokens.Stroke.hairline, dash: isActive ? [] : Tokens.Stroke.cardDash)
        ))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(count.map { "Saída \(output.title), \($0)" } ?? "Saída \(output.title)")
    }
}

/// Porta de entrada ou saída de um nó.
public struct FlowPort: View {
    public enum Style: Equatable, Sendable {
        /// Na cor da linha que passa por ela.
        case line(Color)
        /// Sem linha, ou linha pausada.
        case idle
        /// Entrada compatível durante o arraste.
        case lit
    }

    private let style: Style

    public init(_ style: Style) {
        self.style = style
    }

    public var body: some View {
        let color: Color = switch style {
        case .line(let color): color
        case .idle: Tokens.Colors.outputIdle
        case .lit: Tokens.Colors.accent
        }
        Circle()
            .fill(Tokens.Colors.bg)
            .overlay(Circle().strokeBorder(color, lineWidth: Tokens.Stroke.port))
            .frame(width: Tokens.Size.flowPort, height: Tokens.Size.flowPort)
            .shadow(color: style == .lit ? Tokens.Colors.accent : .clear, radius: Tokens.Size.flowPort / 2)
            .accessibilityHidden(true)
    }
}

// MARK: Linhas

/// A curva de uma linha do Fluxo, em coordenadas da área toda.
public struct FlowCurveShape: Shape {
    private let curve: FlowGraphLayout.Curve

    public init(_ curve: FlowGraphLayout.Curve) {
        self.curve = curve
    }

    public func path(in rect: CGRect) -> Path {
        var path = Path()
        path.move(to: curve.start)
        path.addCurve(to: curve.end, control1: curve.control1, control2: curve.control2)
        return path
    }
}

/// Linha entre dois nós. Entre agentes, o feixe corre (camada do Core Animation, parado com
/// Reduzir movimento); da fonte e para as saídas, traço contínuo. Pausada: tracejado cinza parado.
/// Selecionada: mais grossa, na cor de destaque, com halo.
public struct FlowLine: View {
    public enum Style: Equatable, Sendable {
        case solid(Color)
        case beam(Color)
        case paused
    }

    private let curve: FlowGraphLayout.Curve
    private let style: Style
    private let isSelected: Bool

    public init(curve: FlowGraphLayout.Curve, style: Style, isSelected: Bool = false) {
        self.curve = curve
        self.style = style
        self.isSelected = isSelected
    }

    public var body: some View {
        ZStack {
            if isSelected {
                FlowCurveShape(curve)
                    .stroke(Tokens.Colors.accent.opacity(Tokens.Opacity.flowHalo), lineWidth: Tokens.Stroke.flowHalo)
            }
            switch style {
            case .paused:
                FlowCurveShape(curve)
                    .stroke(Tokens.Colors.pausedLine, style: StrokeStyle(lineWidth: Tokens.Stroke.beam, lineCap: .round, dash: Tokens.Stroke.flowPausedDash))
            case .solid(let color) where !isSelected:
                FlowCurveShape(curve)
                    .stroke(color.opacity(Tokens.Opacity.flowLine), style: StrokeStyle(lineWidth: Tokens.Stroke.beam, lineCap: .round))
            case .solid(let color), .beam(let color):
                SkyLayer(animation: .flowBeam(curve, color: color, isSelected: isSelected))
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

/// Rótulo em pílula no meio da linha: "tarefa · 2". Numa trajetória é o alvo do clique que a seleciona.
public struct FlowEdgeLabel: View {
    private let text: String
    private let spoken: String
    private let isSelected: Bool
    private let action: (() -> Void)?

    public init(_ text: String, spoken: String, isSelected: Bool = false, action: (() -> Void)? = nil) {
        self.text = text
        self.spoken = spoken
        self.isSelected = isSelected
        self.action = action
    }

    public var body: some View {
        if let action {
            Button(action: action) { pill }
                .buttonStyle(.plain)
                .accessibilityLabel(spoken)
                .accessibilityAddTraits(isSelected ? .isSelected : [])
        } else {
            pill
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(spoken)
        }
    }

    private var pill: some View {
        Text(text)
            .font(Tokens.Fonts.hudLabel)
            .tracking(Tokens.Tracking.label)
            .foregroundStyle(isSelected ? Tokens.Colors.textPrimary : Tokens.Colors.textTertiary)
            .lineLimit(1)
            .fixedSize()
            .padding(.horizontal, Tokens.Space.s8)
            .frame(height: Tokens.Size.flowLabel)
            .background(isSelected ? Tokens.Colors.flowLabelSelected : Tokens.Colors.surface, in: Capsule())
            .overlay(Capsule().strokeBorder(isSelected ? Tokens.Colors.accent : Tokens.Colors.border, lineWidth: Tokens.Stroke.hairline))
            .contentShape(Capsule())
    }
}

/// Faixa de uma órbita: fundo na cor dela, borda em cima e o nome.
public struct FlowLaneBand: View {
    private let orbit: Orbit

    public init(orbit: Orbit) {
        self.orbit = orbit
    }

    public var body: some View {
        ZStack(alignment: .topLeading) {
            Rectangle().fill(orbit.color.opacity(Tokens.Opacity.laneFill))
            Rectangle().fill(orbit.color.opacity(Tokens.Opacity.laneEdge)).frame(height: Tokens.Stroke.hairline)
            Text("ÓRBITA · \(orbit.displayName.uppercased())")
                .font(Tokens.Fonts.hudLabel)
                .tracking(Tokens.Tracking.section)
                .foregroundStyle(orbit.color.opacity(Tokens.Opacity.laneEdge))
                .padding(.leading, Tokens.Space.s16)
                .padding(.top, Tokens.Space.s8)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Órbita \(orbit.displayName)")
    }
}

/// Balão que acompanha o arraste. Na recusa, mostra o motivo que o runtime deu.
public struct FlowDropHint: View {
    private let title: String
    private let detail: String?
    private let isRefusal: Bool

    public init(title: String, detail: String? = nil, isRefusal: Bool = false) {
        self.title = title
        self.detail = detail
        self.isRefusal = isRefusal
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: Tokens.Space.s2) {
            Text(title)
                .font(Tokens.Fonts.caption)
                .foregroundStyle(isRefusal ? Tokens.Colors.danger : Tokens.Colors.textPrimary)
            if let detail {
                Text(detail)
                    .font(Tokens.Fonts.small)
                    .foregroundStyle(Tokens.Colors.textMuted)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(maxWidth: Tokens.Size.banner, alignment: .leading)
        .fixedSize()
        .padding(.horizontal, Tokens.Space.s10)
        .padding(.vertical, Tokens.Space.s8)
        .background(Tokens.Colors.hintBg, in: RoundedRectangle(cornerRadius: Tokens.Radius.control))
        .overlay(RoundedRectangle(cornerRadius: Tokens.Radius.control).strokeBorder(
            isRefusal ? Tokens.Colors.dangerBorder : Tokens.Colors.correctionBorder, lineWidth: Tokens.Stroke.hairline
        ))
        .shadow(color: .black.opacity(Tokens.Glow.toast.opacity), radius: Tokens.Glow.toast.radius, y: Tokens.Glow.toast.y)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.updatesFrequently)
    }
}

/// "Ligar a…": os destinos que aceitam uma ligação nova do cartão selecionado. Abre com L,
/// ↑ ↓ escolhem, Enter liga, Esc fecha; o clique numa linha também liga.
public struct FlowLinkMenu: View {
    public struct Target: Identifiable, Equatable {
        public let id: AgentID
        public let planet: String
        public let orbit: Orbit
        public let status: AgentStatus
        /// O que a ligação leva: "tarefa", "mensagem e tarefa".
        public let carries: String

        public init(id: AgentID, planet: String, orbit: Orbit, status: AgentStatus, carries: String) {
            self.id = id
            self.planet = planet
            self.orbit = orbit
            self.status = status
            self.carries = carries
        }
    }

    private let origin: String
    private let targets: [Target]
    private let selection: AgentID
    private let hint: String
    private let choose: (AgentID) -> Void

    public init(origin: String, targets: [Target], selection: AgentID, hint: String, choose: @escaping (AgentID) -> Void) {
        self.origin = origin
        self.targets = targets
        self.selection = selection
        self.hint = hint
        self.choose = choose
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HUDLabel("Ligar \(origin) a…")
                .padding(.horizontal, Tokens.Space.s12)
                .frame(height: Tokens.Size.flowLinkRow)
                .accessibilityAddTraits(.isHeader)
            ForEach(targets) { target in
                let isSelected = target.id == selection
                Button {
                    choose(target.id)
                } label: {
                    HStack(spacing: Tokens.Space.s10) {
                        PlanetSphere(orbit: target.orbit, status: target.status.withoutFlare, size: Tokens.Size.menuBarSphere)
                        Text(target.planet)
                            .font(Tokens.Fonts.body)
                            .foregroundStyle(Tokens.Colors.textPrimary)
                        Text("leva \(target.carries)")
                            .font(Tokens.Fonts.caption)
                            .foregroundStyle(Tokens.Colors.textMuted)
                            .lineLimit(1)
                        Spacer(minLength: Tokens.Space.s8)
                        if isSelected {
                            Text("↵").font(Tokens.Fonts.hudLabel).foregroundStyle(Tokens.Colors.accent)
                        }
                    }
                    .padding(.horizontal, Tokens.Space.s12)
                    .frame(height: Tokens.Size.flowLinkRow)
                    .background(isSelected ? Tokens.Colors.segmentActive : .clear)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Ligar \(origin) a \(target.planet), leva \(target.carries)")
                .accessibilityAddTraits(isSelected ? .isSelected : [])
            }
            HUDLabel(hint, tracking: Tokens.Tracking.planet)
                .padding(.horizontal, Tokens.Space.s12)
                .frame(height: Tokens.Size.flowLinkRow)
                .accessibilityHidden(true)
        }
        .frame(width: Tokens.Size.flowLinkMenu, alignment: .leading)
        .background(Tokens.Colors.hintBg, in: RoundedRectangle(cornerRadius: Tokens.Radius.control))
        .clipShape(RoundedRectangle(cornerRadius: Tokens.Radius.control))
        .overlay(RoundedRectangle(cornerRadius: Tokens.Radius.control).strokeBorder(Tokens.Colors.correctionBorder, lineWidth: Tokens.Stroke.hairline))
        .shadow(color: .black.opacity(Tokens.Glow.toast.opacity), radius: Tokens.Glow.toast.radius, y: Tokens.Glow.toast.y)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Ligar \(origin) a outro agente")
    }
}

// MARK: Barra do Fluxo

/// Botão da barra do Fluxo ("Auto-organizar", "Mostrar em eclipse"). Com `isOn`, alterna.
public struct FlowToolbarButton: View {
    private let title: String
    private let systemImage: String?
    private let isOn: Bool?
    private let action: () -> Void

    public init(_ title: String, systemImage: String? = nil, isOn: Bool? = nil, action: @escaping () -> Void) {
        self.title = title
        self.systemImage = systemImage
        self.isOn = isOn
        self.action = action
    }

    public var body: some View {
        let shape = RoundedRectangle(cornerRadius: Tokens.Radius.control)
        Button(action: action) {
            HStack(spacing: Tokens.Space.s6) {
                if let systemImage {
                    Image(systemName: systemImage).font(Tokens.Fonts.iconArrow)
                }
                Text(title).font(Tokens.Fonts.caption)
            }
            .foregroundStyle(Tokens.Colors.textSecondary)
            .padding(.horizontal, Tokens.Space.s12)
            .frame(height: Tokens.Size.buttonBar)
            .background(isOn == true ? Tokens.Colors.segmentActive : Tokens.Colors.surfaceRaised, in: shape)
            .overlay(shape.strokeBorder(Tokens.Colors.border, lineWidth: Tokens.Stroke.hairline))
            .contentShape(shape)
        }
        .buttonStyle(.plain)
        .accessibilityValue(isOn.map { $0 ? "ligado" : "desligado" } ?? "")
    }
}

/// "− 100% +".
public struct FlowZoomControl: View {
    private let percent: Int
    private let canZoomOut: Bool
    private let canZoomIn: Bool
    private let zoomOut: () -> Void
    private let zoomIn: () -> Void

    public init(percent: Int, canZoomOut: Bool = true, canZoomIn: Bool = true, zoomOut: @escaping () -> Void, zoomIn: @escaping () -> Void) {
        self.percent = percent
        self.canZoomOut = canZoomOut
        self.canZoomIn = canZoomIn
        self.zoomOut = zoomOut
        self.zoomIn = zoomIn
    }

    public var body: some View {
        HStack(spacing: 0) {
            step("−", label: "Diminuir zoom", isEnabled: canZoomOut, action: zoomOut)
            Text("\(percent)%")
                .font(Tokens.Fonts.mono11)
                .foregroundStyle(Tokens.Colors.textTertiary)
                .frame(minWidth: Tokens.Size.zoomValue)
                .accessibilityLabel("Zoom \(percent)%")
            step("+", label: "Aumentar zoom", isEnabled: canZoomIn, action: zoomIn)
        }
        .frame(height: Tokens.Size.buttonBar)
        .background(Tokens.Colors.surfaceRaised, in: RoundedRectangle(cornerRadius: Tokens.Radius.control))
        .overlay(RoundedRectangle(cornerRadius: Tokens.Radius.control).strokeBorder(Tokens.Colors.border, lineWidth: Tokens.Stroke.hairline))
    }

    private func step(_ symbol: String, label: String, isEnabled: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(symbol)
                .font(Tokens.Fonts.bodyLarge)
                .foregroundStyle(Tokens.Colors.textSecondary)
                .frame(width: Tokens.Size.zoomStep, height: Tokens.Size.zoomStep)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!isEnabled)
        .opacity(isEnabled ? 1 : Tokens.Opacity.disabled)
        .accessibilityLabel(label)
    }
}

// MARK: Inspetor da trajetória

/// Origem → destino com as esferas e a frase do que viaja.
public struct TrajectoryHeader: View {
    public enum End: Sendable {
        case source(SourceID)
        case agent(name: String, orbit: Orbit, status: AgentStatus)
    }

    private let origin: End
    private let destination: End
    private let sentence: String

    public init(origin: End, destination: End, sentence: String) {
        self.origin = origin
        self.destination = destination
        self.sentence = sentence
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: Tokens.Space.s10) {
            HUDLabel("Trajetória selecionada", color: Tokens.Colors.accent).accessibilityAddTraits(.isHeader)
            HStack(spacing: Tokens.Space.s10) {
                end(origin)
                DashedArrow()
                    .frame(width: Tokens.Size.flowArrow.width, height: Tokens.Size.flowArrow.height)
                end(destination)
            }
            .accessibilityElement(children: .combine)
            Text(sentence)
                .font(Tokens.Fonts.body)
                .foregroundStyle(Tokens.Colors.textTertiary)
                .lineSpacing(Tokens.Space.s4)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    @ViewBuilder
    private func end(_ end: End) -> some View {
        HStack(spacing: Tokens.Space.s10) {
            switch end {
            case .source(let source):
                SourceStar()
                    .fill(Tokens.Colors.sourceStar)
                    .frame(width: Tokens.Size.flowHeaderSphere, height: Tokens.Size.flowHeaderSphere)
                Text(source.displayName).font(Tokens.Fonts.title()).foregroundStyle(Tokens.Colors.textPrimary)
            case .agent(let name, let orbit, let status):
                PlanetSphere(orbit: orbit, status: status.withoutFlare, size: Tokens.Size.flowHeaderSphere)
                Text(name).font(Tokens.Fonts.title()).foregroundStyle(Tokens.Colors.textPrimary).lineLimit(1)
            }
        }
    }
}

/// Seta tracejada do cabeçalho (`M0 5h34`, ponta em 32–38).
struct DashedArrow: View {
    var body: some View {
        Canvas { context, size in
            var line = Path()
            line.move(to: CGPoint(x: 0, y: size.height / 2))
            line.addLine(to: CGPoint(x: size.width - 6, y: size.height / 2))
            context.stroke(line, with: .color(Tokens.Colors.accent), style: StrokeStyle(lineWidth: Tokens.Stroke.beam, dash: Tokens.Stroke.cardDash))
            var head = Path()
            head.move(to: CGPoint(x: size.width - 8, y: 1))
            head.addLine(to: CGPoint(x: size.width - 2, y: size.height / 2))
            head.addLine(to: CGPoint(x: size.width - 8, y: size.height - 1))
            context.stroke(head, with: .color(Tokens.Colors.accent), lineWidth: Tokens.Stroke.beam)
        }
        .accessibilityHidden(true)
    }
}

/// "CARGA · O QUE VIAJA": os campos dos tipos que a linha leva.
public struct PayloadSection: View {
    private let kinds: Set<PayloadKind>

    public init(kinds: Set<PayloadKind>) {
        self.kinds = kinds
    }

    public var body: some View {
        let ordered = PayloadKind.allCases.filter(kinds.contains)
        var seen = Set<String>()
        let fields = ordered.flatMap(\.payloadFields).filter { seen.insert($0).inserted }
        let extras = ordered.compactMap(\.payloadExtra)
        VStack(alignment: .leading, spacing: Tokens.Space.s8) {
            HUDLabel("Carga · o que viaja").accessibilityAddTraits(.isHeader)
            FlowLayout {
                ForEach(fields, id: \.self) { PayloadChip($0) }
                ForEach(extras, id: \.self) { PayloadChip($0, isExtra: true) }
            }
        }
        .accessibilityElement(children: .combine)
    }
}

private struct PayloadChip: View {
    let text: String
    let isExtra: Bool

    init(_ text: String, isExtra: Bool = false) {
        self.text = text
        self.isExtra = isExtra
    }

    var body: some View {
        Text(text)
            .font(Tokens.Fonts.caption)
            .foregroundStyle(isExtra ? Tokens.Colors.textMuted : Tokens.Colors.textSecondary)
            .lineLimit(1)
            .padding(.horizontal, Tokens.Space.s10)
            .frame(height: Tokens.Size.segmentCompact)
            .overlay(Capsule().strokeBorder(isExtra ? Tokens.Colors.border : Tokens.Colors.borderStrong, lineWidth: Tokens.Stroke.hairline))
    }
}

/// "CONDIÇÃO": sem condição, frases prontas do tipo ou uma escrita à mão (até 200 caracteres).
/// Com `onlyPresets`, só as frases prontas: a ligação da fonte Claude Code exige uma delas.
public struct ConditionPicker: View {
    private let presets: [String]
    private let condition: String?
    private let onlyPresets: Bool
    private let onChange: (String?) -> Void

    @State private var isWriting = false
    @State private var draft = ""
    @FocusState private var isFocused: Bool

    public static let limit = 200

    public init(presets: [String], condition: String?, onlyPresets: Bool = false, onChange: @escaping (String?) -> Void) {
        self.presets = presets
        self.condition = condition
        self.onlyPresets = onlyPresets
        self.onChange = onChange
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: Tokens.Space.s8) {
            HUDLabel("Condição").accessibilityAddTraits(.isHeader)
            if isWriting { editor } else { menu }
        }
    }

    private var menu: some View {
        let shape = RoundedRectangle(cornerRadius: Tokens.Radius.control)
        return Menu {
            if !onlyPresets {
                Button("Sem condição") { onChange(nil) }
                if !presets.isEmpty { Divider() }
            }
            ForEach(presets, id: \.self) { preset in
                Button(preset) { onChange(preset) }
            }
            if !onlyPresets {
                Divider()
                Button("Escrever condição…") {
                    draft = condition ?? ""
                    isWriting = true
                    isFocused = true
                }
            }
        } label: {
            HStack {
                Text(condition ?? "Sem condição")
                    .font(Tokens.Fonts.body)
                    .foregroundStyle(condition == nil ? Tokens.Colors.textMuted : Tokens.Colors.textPrimary)
                    .lineLimit(1)
                Spacer(minLength: Tokens.Space.s8)
                Image(systemName: "chevron.down")
                    .font(Tokens.Fonts.iconClose)
                    .foregroundStyle(Tokens.Colors.textMuted)
            }
            .padding(.horizontal, Tokens.Space.s12)
            .frame(height: Tokens.Size.flowField)
            .background(Tokens.Colors.surfaceRaised, in: shape)
            .overlay(shape.strokeBorder(Tokens.Colors.border, lineWidth: Tokens.Stroke.hairline))
            .contentShape(shape)
        }
        // Com `.borderlessButton` o macOS troca o rótulo por texto e seta; assim fica a caixa do design.
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .accessibilityLabel("Condição")
        .accessibilityValue(condition ?? "sem condição")
    }

    private var editor: some View {
        let shape = RoundedRectangle(cornerRadius: Tokens.Radius.control)
        return VStack(alignment: .trailing, spacing: Tokens.Space.s4) {
            TextField("Ex.: só quando falar de entrega", text: $draft)
                .textFieldStyle(.plain)
                .font(Tokens.Fonts.body)
                .foregroundStyle(Tokens.Colors.textPrimary)
                .focused($isFocused)
                .padding(.horizontal, Tokens.Space.s12)
                .frame(height: Tokens.Size.flowField)
                .background(Tokens.Colors.surfaceRaised, in: shape)
                .overlay(shape.strokeBorder(Tokens.Colors.accent, lineWidth: Tokens.Stroke.hairline))
                .onChange(of: draft) { _, text in
                    if text.count > Self.limit { draft = String(text.prefix(Self.limit)) }
                }
                .onSubmit(save)
                .onExitCommand { isWriting = false }
                .accessibilityLabel("Escrever condição")
            HStack(spacing: Tokens.Space.s8) {
                Text("\(draft.count)/\(Self.limit) · Enter grava · Esc cancela")
                    .font(Tokens.Fonts.hudLabel)
                    .foregroundStyle(Tokens.Colors.textMuted)
            }
        }
    }

    private func save() {
        let text = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        isWriting = false
        onChange(text.isEmpty ? nil : text)
    }
}

extension AgentStatus {
    /// A mesma esfera, sem o arco do "pede você" (Fluxo e listas, onde o arco não cabe).
    public var withoutFlare: AgentStatus {
        self == .waitingForYou ? .orbiting : self
    }
}

/// "ENTREGA": imediata ou agrupada a cada 15 min.
///
/// `control` recebe o controle segmentado para quem precisa pôr algo direto nele (o foco do
/// teclado só pega quando é aplicado no próprio controle, não no bloco com o título).
public struct DeliveryPicker<Control: View>: View {
    @Binding private var isBatched: Bool
    private let control: (SegmentedControl<Bool>) -> Control

    public init(isBatched: Binding<Bool>, @ViewBuilder control: @escaping (SegmentedControl<Bool>) -> Control) {
        self._isBatched = isBatched
        self.control = control
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: Tokens.Space.s8) {
            HUDLabel("Entrega").accessibilityAddTraits(.isHeader)
            control(SegmentedControl("Entrega", options: [.init(false, "Imediata"), .init(true, "Agrupar a cada 15 min")], selection: $isBatched))
        }
    }
}

extension DeliveryPicker where Control == SegmentedControl<Bool> {
    public init(isBatched: Binding<Bool>) {
        self.init(isBatched: isBatched) { $0 }
    }
}

/// "PASSOU POR AQUI HOJE": hora e resumo da decisão do destino; a fila agrupada em cima.
public struct PassageList: View {
    private let passages: [TrajectoryPassage]
    private let pending: String?
    private let timeZone: TimeZone

    public init(passages: [TrajectoryPassage], pending: String? = nil, timeZone: TimeZone = .current) {
        self.passages = passages
        self.pending = pending
        self.timeZone = timeZone
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: Tokens.Space.s8) {
            HUDLabel("Passou por aqui hoje").accessibilityAddTraits(.isHeader)
            if let pending {
                Text(pending)
                    .font(Tokens.Fonts.caption)
                    .foregroundStyle(Tokens.Colors.attention)
            }
            if passages.isEmpty {
                Text("Nada passou por aqui hoje.")
                    .font(Tokens.Fonts.caption)
                    .foregroundStyle(Tokens.Colors.textMuted)
            }
            ForEach(Array(passages.enumerated()), id: \.offset) { _, passage in
                HStack(alignment: .firstTextBaseline, spacing: Tokens.Space.s10) {
                    Text(time(passage.at))
                        .font(Tokens.Fonts.mono12)
                        .foregroundStyle(Tokens.Colors.textMuted)
                    Text(passage.text)
                        .font(Tokens.Fonts.caption)
                        .foregroundStyle(Tokens.Colors.textSecondary)
                        .lineLimit(2)
                }
                .accessibilityElement(children: .combine)
            }
        }
    }

    private func time(_ date: Date) -> String {
        let style = Date.FormatStyle(locale: Locale(identifier: "pt_BR"), timeZone: timeZone)
        return date.formatted(style.hour(.twoDigits(amPM: .omitted)).minute(.twoDigits))
    }
}

// MARK: Prévias

#if DEBUG
struct FlowComponents_Previews: PreviewProvider {
    private static let date = Date(timeIntervalSince1970: 1_796_212_800)

    private static func manifest(_ planet: String, role: String, orbit: Orbit, model: String = "claude-haiku-5-5") -> AgentManifest {
        AgentManifest(
            id: AgentID(planet: planet), planet: planet, planetMeaning: "", role: role, summary: "", orbit: orbit,
            trigger: .event(.message), model: ModelRef(provider: .anthropic, model: model), createdAt: date, updatedAt: date
        )
    }

    static var previews: some View {
        let proxima = manifest("Proxima", role: "Escuta WhatsApp", orbit: .comunicacao, model: "claude-sonnet-5-5")
        let kepler = manifest("Kepler", role: "Organizador", orbit: .projetos)
        let hypatia = manifest("Hypatia", role: "Resumo da Ana", orbit: .comunicacao)
        let curve = FlowGraphLayout.curve(from: CGPoint(x: 20, y: 20), to: CGPoint(x: 220, y: 90))
        let flat = FlowGraphLayout.curve(from: CGPoint(x: 20, y: 50), to: CGPoint(x: 220, y: 50))
        return Group {
            VStack(alignment: .leading, spacing: Tokens.Space.s12) {
                FlowAgentCard(manifest: proxima, status: .orbiting)
                FlowAgentCard(manifest: kepler, status: .waitingForYou)
                FlowAgentCard(manifest: hypatia, status: .eclipse)
                FlowAgentCard(manifest: proxima, status: .orbiting, isSelected: true)
                FlowAgentCard(manifest: kepler, status: .failing("Sem chave"))
                HStack(spacing: Tokens.Space.s12) {
                    FlowSourceNode(source: .whatsapp)
                    FlowOutputNode(output: .tasks, count: 12)
                    FlowOutputNode(output: .notes, isActive: false)
                }
                HStack(spacing: Tokens.Space.s12) {
                    FlowPort(.line(Tokens.Colors.orbitComunicacao))
                    FlowPort(.idle)
                    FlowPort(.lit)
                }
            }
            .padding()
            .previewDisplayName("Nós e portas")

            VStack(alignment: .leading, spacing: Tokens.Space.s12) {
                ZStack {
                    FlowLine(curve: curve, style: .beam(Tokens.Colors.orbitComunicacao))
                    FlowEdgeLabel("tarefa · 3", spoken: "tarefa").position(curve.point(at: 0.5))
                }
                .frame(width: 240, height: 110)
                ZStack {
                    FlowLine(curve: curve, style: .solid(Tokens.Colors.attention), isSelected: true)
                    FlowEdgeLabel("alerta · 2", spoken: "alerta", isSelected: true, action: {}).position(curve.point(at: 0.5))
                }
                .frame(width: 240, height: 110)
                ZStack {
                    FlowLine(curve: flat, style: .paused)
                    FlowEdgeLabel("mensagem", spoken: "mensagem").position(flat.point(at: 0.5))
                }
                .frame(width: 240, height: 100)
                FlowDropHint(title: "Solte numa entrada para conectar", detail: "Kepler aceita: tarefa")
                FlowDropHint(title: "Não dá para ligar", detail: "Kepler produz tarefa; Proxima só recebe mensagem.", isRefusal: true)
                FlowLinkMenu(
                    origin: "Draugr",
                    targets: [
                        .init(id: AgentID("galileo"), planet: "Galileo", orbit: .projetos, status: .orbiting, carries: "tarefa"),
                        .init(id: AgentID("vega"), planet: "Vega", orbit: .maquina, status: .eclipse, carries: "alerta e tarefa"),
                    ],
                    selection: AgentID("galileo"), hint: "↑ ↓ escolher · ↵ ligar · esc fechar"
                ) { _ in }
                HStack {
                    FlowToolbarButton("Auto-organizar", systemImage: "rectangle.3.group") {}
                    FlowToolbarButton("Mostrar em eclipse", isOn: true) {}
                    FlowZoomControl(percent: 100, zoomOut: {}, zoomIn: {})
                }
            }
            .padding()
            .environment(\.orbitaMotionDisabled, true)
            .previewDisplayName("Linhas, balão e barra")

            VStack(alignment: .leading, spacing: Tokens.Space.s18) {
                TrajectoryHeader(
                    origin: .agent(name: "Draugr", orbit: .comunicacao, status: .orbiting),
                    destination: .agent(name: "Kepler", orbit: .projetos, status: .waitingForYou),
                    sentence: "Cada tarefa de Draugr chega a Kepler."
                )
                PayloadSection(kinds: [.message, .task])
                ConditionPicker(presets: PayloadKind.task.conditionPresets, condition: "Só quando a urgência for URGENTE") { _ in }
                DeliveryPicker(isBatched: .constant(false))
                PassageList(
                    passages: [TrajectoryPassage(at: date, text: "Impressora 2 parou → tarefa em Loja")],
                    pending: "3 esperando a entrega das 16:30"
                )
                PassageList(passages: [])
            }
            .padding(Tokens.Space.s20)
            .frame(width: Tokens.Size.inspector)
            .previewDisplayName("Inspetor da trajetória")
        }
        .background(Tokens.Colors.bg)
    }
}
#endif
