import SwiftUI
import OrbitaCore

// Peças das ligações entre planetas no Sistema: o balão e o anel do arraste de ligar, e o
// inspetor da trajetória (`Fluxo.dc.html`, o painel da direita).

// MARK: Arraste de ligar

/// Balão que acompanha o arraste de um planeta até outro. Na recusa, mostra o motivo que as regras
/// de ligação (ou o runtime) deram.
public struct LinkHint: View {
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

/// Anel em volta de um planeta que aceita a ligação durante o arraste. O que está sob o cursor
/// fica mais grosso e brilha.
public struct LinkTargetRing: View {
    private let isHovered: Bool

    public init(isHovered: Bool = false) {
        self.isHovered = isHovered
    }

    public var body: some View {
        Circle()
            .strokeBorder(
                Tokens.Colors.accent.opacity(isHovered ? 1 : Tokens.Opacity.linkRing),
                lineWidth: isHovered ? Tokens.Stroke.linkRingHovered : Tokens.Stroke.linkRing
            )
            .frame(width: Tokens.Size.linkRing, height: Tokens.Size.linkRing)
            .shadow(color: isHovered ? Tokens.Colors.accent : .clear, radius: Tokens.Glow.linkRing)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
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
                    .frame(width: Tokens.Size.trajectoryArrow.width, height: Tokens.Size.trajectoryArrow.height)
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
                    .frame(width: Tokens.Size.trajectoryHeaderSphere, height: Tokens.Size.trajectoryHeaderSphere)
                Text(source.displayName).font(Tokens.Fonts.title()).foregroundStyle(Tokens.Colors.textPrimary)
            case .agent(let name, let orbit, let status):
                PlanetSphere(orbit: orbit, status: status.withoutFlare, size: Tokens.Size.trajectoryHeaderSphere)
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
        return OrbitaMenu {
            if !onlyPresets {
                OrbitaMenuEntry.item("Sem condição", isChecked: condition == nil) { onChange(nil) }
                if !presets.isEmpty { OrbitaMenuEntry.divider }
            }
            for preset in presets {
                OrbitaMenuEntry.item(preset, isChecked: condition == preset) { onChange(preset) }
            }
            if !onlyPresets {
                OrbitaMenuEntry.divider
                // Escrita à mão, a condição não é nenhuma das prontas: quem a marca é esta linha.
                OrbitaMenuEntry.item(
                    "Escrever condição…", isChecked: condition.map { !presets.contains($0) } ?? false
                ) {
                    draft = condition ?? ""
                    isWriting = true
                    isFocused = true
                }
            }
        } label: { isOpen in
            HStack {
                Text(condition ?? "Sem condição")
                    .font(Tokens.Fonts.body)
                    .foregroundStyle(condition == nil ? Tokens.Colors.textMuted : Tokens.Colors.textPrimary)
                    .lineLimit(1)
                Spacer(minLength: Tokens.Space.s8)
                Image(systemName: "chevron.down")
                    .font(Tokens.Fonts.iconClose)
                    .foregroundStyle(isOpen ? Tokens.Colors.accent : Tokens.Colors.textMuted)
            }
            .padding(.horizontal, Tokens.Space.s12)
            .frame(height: Tokens.Size.conditionField)
            .background(Tokens.Colors.surfaceRaised, in: shape)
            .overlay(shape.strokeBorder(isOpen ? Tokens.Colors.accent : Tokens.Colors.border, lineWidth: Tokens.Stroke.hairline))
            .contentShape(shape)
        }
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
                .frame(height: Tokens.Size.conditionField)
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
    /// A mesma esfera, sem o arco do "pede você" (listas e cabeçalhos, onde o arco não cabe).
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
struct TrajectoryComponents_Previews: PreviewProvider {
    private static let date = Date(timeIntervalSince1970: 1_796_212_800)

    static var previews: some View {
        Group {
            VStack(alignment: .leading, spacing: Tokens.Space.s12) {
                LinkHint(title: "Solte num planeta para ligar", detail: "Kepler aceita: tarefa")
                LinkHint(title: "Não dá para ligar", detail: "Kepler produz tarefa; Proxima só recebe mensagem.", isRefusal: true)
                HStack(spacing: Tokens.Space.s24) {
                    ZStack {
                        LinkTargetRing()
                        PlanetSphere(orbit: .projetos, status: .orbiting, size: Tokens.Size.planetGraph)
                    }
                    ZStack {
                        LinkTargetRing(isHovered: true)
                        PlanetSphere(orbit: .maquina, status: .orbiting, size: Tokens.Size.planetGraph)
                    }
                }
                .padding(Tokens.Space.s8)
            }
            .padding()
            .previewDisplayName("Arraste de ligar · balão, recusa e anéis")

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
