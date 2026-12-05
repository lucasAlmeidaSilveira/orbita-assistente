import SwiftUI
import OrbitaCore

/// Label de seção em mono e CAIXA ALTA: "ESCUTANDO", "AUTONOMIA".
public struct HUDLabel: View {
    private let text: String
    private let color: Color
    private let tracking: CGFloat

    public init(_ text: String, color: Color = Tokens.Colors.textMuted, tracking: CGFloat = Tokens.Tracking.section) {
        self.text = text
        self.color = color
        self.tracking = tracking
    }

    public var body: some View {
        Text(text.uppercased())
            .font(Tokens.Fonts.hudLabel)
            .tracking(tracking)
            .foregroundStyle(color)
    }
}

/// Estado de um agente em texto: símbolo, função e detalhe ("● ESCUTA WHATSAPP · CLAUDE").
/// É o que garante que o estado nunca dependa só da cor.
public struct StateLabel: View {
    private let text: String
    private let color: Color
    private var truncates = false

    /// - Parameters:
    ///   - isNew: recém-lançado, sem decisão ainda: "● RADAR DE URGÊNCIAS · NOVO".
    ///   - truncates: numa linha de lista, corta com reticências em vez de empurrar os vizinhos.
    public init(manifest: AgentManifest, status: AgentStatus, isNew: Bool = false, truncates: Bool = false) {
        self.text = Self.text(manifest: manifest, status: status, isNew: isNew)
        self.color = isNew && status == .orbiting ? Tokens.Colors.accent : status.color(in: manifest.orbit)
        self.truncates = truncates
    }

    /// Só o estado, sem a função: "○ ECLIPSE".
    public init(status: AgentStatus, orbit: Orbit) {
        self.text = Self.text(status)
        self.color = status.color(in: orbit)
    }

    nonisolated static func text(manifest: AgentManifest, status: AgentStatus, isNew: Bool) -> String {
        isNew && status == .orbiting ? "\(status.symbol) \(manifest.role.uppercased()) · NOVO" : manifest.stateLine(status)
    }

    nonisolated static func text(_ status: AgentStatus) -> String {
        "\(status.symbol) \(status.label)"
    }

    /// A linha embaixo do nome de um planeta no Órbitas: nenhuma em órbita, o normal que a legenda
    /// explica (o planeta mostra só o nome); nos outros estados, só o estado ("◐ PEDE VOCÊ"). A
    /// função e o modelo ficam no inspetor, no balão e no rótulo falado.
    public nonisolated static func orbitsText(_ status: AgentStatus) -> String? {
        status == .orbiting ? nil : text(status)
    }

    public var body: some View {
        Text(text)
            .font(Tokens.Fonts.hudLabel)
            .tracking(Tokens.Tracking.planet)
            .foregroundStyle(color)
            .lineLimit(1)
            .fixedSize(horizontal: !truncates, vertical: !truncates)
    }
}

/// Interruptor do inspetor: ligado é "em órbita", desligado é "eclipse".
public struct OrbitaToggle: View {
    @Binding private var isOn: Bool
    private let label: String

    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    public init(isOn: Binding<Bool>, label: String) {
        self._isOn = isOn
        self.label = label
    }

    public var body: some View {
        Button {
            isOn.toggle()
        } label: {
            Capsule()
                .fill(isOn ? Tokens.Colors.accent : Tokens.Colors.borderStrong)
                .frame(width: Tokens.Size.toggle.width, height: Tokens.Size.toggle.height)
                .overlay(alignment: isOn ? .trailing : .leading) {
                    Circle()
                        .fill(isOn ? Tokens.Colors.bg : Tokens.Colors.textTertiary)
                        .frame(width: Tokens.Size.toggleKnob, height: Tokens.Size.toggleKnob)
                        .padding(Tokens.Space.s3)
                }
                .animation(reduceMotion ? nil : .easeOut(duration: Tokens.Motion.toggle), value: isOn)
                .opacity(isEnabled ? 1 : Tokens.Opacity.disabled)
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
        .accessibilityValue(isOn ? "ligado" : "desligado")
        .accessibilityAddTraits(.isToggle)
    }
}

/// O interruptor pequeno (28 × 16) das linhas de menu, como "Abrir ao iniciar sessão": só mostra
/// o estado; quem liga e desliga é a linha inteira, que também diz o estado ao VoiceOver.
public struct MiniToggle: View {
    private let isOn: Bool

    public init(isOn: Bool) {
        self.isOn = isOn
    }

    public var body: some View {
        Capsule()
            .fill(isOn ? Tokens.Colors.accent : Tokens.Colors.borderStrong)
            .frame(width: Tokens.Size.miniToggle.width, height: Tokens.Size.miniToggle.height)
            .overlay(alignment: isOn ? .trailing : .leading) {
                Circle()
                    .fill(isOn ? Tokens.Colors.bg : Tokens.Colors.textTertiary)
                    .frame(width: Tokens.Size.miniToggleKnob, height: Tokens.Size.miniToggleKnob)
                    .padding(Tokens.Space.s2)
            }
            .accessibilityHidden(true)
    }
}

/// Campo de texto sem moldura, com o exemplo em cinza. No macOS o exemplo de um `TextField`
/// simples herda a cor do texto e fica tão forte quanto o que foi digitado; aqui ele é desenhado à parte.
public struct PromptField: View {
    private let label: String
    @Binding private var text: String
    private let prompt: String
    private let font: Font
    private let lines: ClosedRange<Int>?

    /// `lines`: o campo cresce para baixo entre esses limites de linhas; sem ele, uma linha só.
    public init(_ label: String, text: Binding<String>, prompt: String, font: Font = Tokens.Fonts.body, lines: ClosedRange<Int>? = nil) {
        self.label = label
        self._text = text
        self.prompt = prompt
        self.font = font
        self.lines = lines
    }

    public var body: some View {
        ZStack(alignment: .topLeading) {
            if text.isEmpty {
                Text(prompt)
                    .foregroundStyle(Tokens.Colors.textMuted)
                    .lineLimit(lines == nil ? 1 : nil)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
            if let lines {
                TextField("", text: $text, axis: .vertical)
                    .lineLimit(lines)
                    .textFieldStyle(.plain)
                    .foregroundStyle(Tokens.Colors.textPrimary)
                    .accessibilityLabel(label)
            } else {
                TextField("", text: $text)
                    .textFieldStyle(.plain)
                    .foregroundStyle(Tokens.Colors.textPrimary)
                    .accessibilityLabel(label)
            }
        }
        .font(font)
    }
}

/// Controle segmentado do design: trilho escuro, segmento ativo mais claro.
///
/// Pelo teclado é uma parada só de foco, e não depende de "Navegação por teclado" nos Ajustes
/// do macOS: ← → andam com o anel de foco pelos segmentos, Espaço ou Enter escolhem o que está
/// sob o anel. A seta não muda o valor sozinha: autonomia e entrega não mudam por engano.
public struct SegmentedControl<Value: Hashable>: View {
    public struct Option: Identifiable {
        public let value: Value
        public let title: String
        public let isEnabled: Bool
        public var id: Value { value }

        public init(_ value: Value, _ title: String, isEnabled: Bool = true) {
            self.value = value
            self.title = title
            self.isEnabled = isEnabled
        }
    }

    private let options: [Option]
    @Binding private var selection: Value
    private let fillsWidth: Bool
    private let label: String

    @Environment(\.isEnabled) private var isEnabled
    @FocusState private var isFocused: Bool
    /// O segmento sob o anel de foco; `nil` é o selecionado.
    @State private var cursor: Value?

    /// - Parameter fillsWidth: segmentos de largura igual ocupando o espaço (inspetor) ou compactos (barra).
    public init(_ label: String, options: [Option], selection: Binding<Value>, fillsWidth: Bool = true) {
        self.label = label
        self.options = options
        self._selection = selection
        self.fillsWidth = fillsWidth
    }

    public var body: some View {
        HStack(spacing: Tokens.Space.s2) {
            ForEach(options) { option in
                let isSelected = option.value == selection
                Button {
                    selection = option.value
                } label: {
                    Text(option.title)
                        .font(isSelected && fillsWidth ? Tokens.Fonts.captionSemibold : Tokens.Fonts.captionMedium)
                        .foregroundStyle(isSelected ? Tokens.Colors.textPrimary : Tokens.Colors.textMuted)
                        .lineLimit(1)
                        // Largura igual: o título fica centrado e pode usar o segmento quase inteiro.
                        .padding(.horizontal, fillsWidth ? Tokens.Space.s4 : Tokens.Space.s12)
                        .frame(maxWidth: fillsWidth ? .infinity : nil)
                        .frame(height: fillsWidth ? Tokens.Size.segment : Tokens.Size.segmentCompact)
                        .background(
                            isSelected ? Tokens.Colors.segmentActive : .clear,
                            in: RoundedRectangle(cornerRadius: Tokens.Radius.small)
                        )
                        .contentShape(RoundedRectangle(cornerRadius: Tokens.Radius.small))
                }
                .buttonStyle(.plain)
                .disabled(!option.isEnabled)
                .opacity(option.isEnabled ? 1 : Tokens.Opacity.disabled)
                // O foco é do controle inteiro: os segmentos não são paradas à parte.
                .focusable(false)
                .overlay {
                    if isFocused, option.value == Self.marked(cursor: cursor, selection: selection) {
                        RoundedRectangle(cornerRadius: Tokens.Radius.small)
                            .strokeBorder(Tokens.Colors.accent, lineWidth: Tokens.Stroke.focus)
                            .allowsHitTesting(false)
                    }
                }
                .accessibilityAddTraits(isSelected ? .isSelected : [])
            }
        }
        .padding(Tokens.Space.s3)
        .background(Tokens.Colors.surfaceRaised, in: RoundedRectangle(cornerRadius: Tokens.Radius.control))
        .overlay(RoundedRectangle(cornerRadius: Tokens.Radius.control).strokeBorder(Tokens.Colors.border, lineWidth: Tokens.Stroke.hairline))
        // Compacto, o controle não cede largura ao vizinho: os títulos não podem ser cortados.
        .fixedSize(horizontal: !fillsWidth, vertical: false)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(label)
        // As teclas vêm depois do `focusable`: só quem está por fora dele as recebe.
        .focusable(isEnabled, interactions: .edit)
        .focused($isFocused)
        .focusEffectDisabled()
        .onKeyPress(keys: [.leftArrow, .rightArrow]) { press in
            cursor = Self.step(from: Self.marked(cursor: cursor, selection: selection), by: press.key == .rightArrow ? 1 : -1, in: options)
            return .handled
        }
        .onKeyPress(keys: [.space, .return]) { _ in
            if let cursor, cursor != selection { selection = cursor }
            cursor = nil
            return .handled
        }
        .onChange(of: isFocused) { if !isFocused { cursor = nil } }
    }

    static func marked(cursor: Value?, selection: Value) -> Value { cursor ?? selection }

    /// O segmento a `delta` passos do marcado, pulando os desligados; para nas pontas.
    static func step(from marked: Value, by delta: Int, in options: [Option]) -> Value {
        let enabled = options.filter(\.isEnabled).map(\.value)
        guard let index = enabled.firstIndex(of: marked) else { return enabled.first ?? marked }
        return enabled[min(max(index + delta, 0), enabled.count - 1)]
    }
}

/// Pílula de contato, fonte ou filtro.
public struct Chip: View {
    private let text: String
    private let isAction: Bool

    /// - Parameter isAction: pílula tracejada de ação ("+ Adicionar").
    public init(_ text: String, isAction: Bool = false) {
        self.text = text
        self.isAction = isAction
    }

    public var body: some View {
        Text(text)
            .font(Tokens.Fonts.caption)
            .foregroundStyle(isAction ? Tokens.Colors.accent : Tokens.Colors.textSecondary)
            .lineLimit(1)
            .padding(.horizontal, Tokens.Space.s10)
            .frame(height: Tokens.Size.chip)
            .overlay(
                Capsule().strokeBorder(
                    isAction ? Tokens.Colors.borderDashed : Tokens.Colors.borderStrong,
                    style: StrokeStyle(lineWidth: Tokens.Stroke.hairline, dash: isAction ? [3, 3] : [])
                )
            )
    }
}

/// Cartão pequeno de leitura: label em mono e valor ("MODELO / Claude Sonnet").
public struct FieldCard: View {
    private let label: String
    private let value: String
    private let detail: String?
    private let showsMenuIndicator: Bool
    private let fillsHeight: Bool
    private let isOpen: Bool

    /// - Parameters:
    ///   - detail: uma linha a mais, menor ("Esforço médio").
    ///   - showsMenuIndicator: o cartão abre um menu: a seta fica à direita do label.
    ///   - fillsHeight: ocupa a altura que sobrar, para dois cartões lado a lado terem a mesma
    ///     altura (com `fixedSize` vertical na linha), como na grade do design.
    ///   - isOpen: o menu do cartão está aberto: a borda e a seta acendem em ciano.
    public init(_ label: String, value: String, detail: String? = nil, showsMenuIndicator: Bool = false, fillsHeight: Bool = false, isOpen: Bool = false) {
        self.label = label
        self.value = value
        self.detail = detail
        self.showsMenuIndicator = showsMenuIndicator
        self.fillsHeight = fillsHeight
        self.isOpen = isOpen
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: Tokens.Space.s4) {
            HStack(spacing: Tokens.Space.s6) {
                HUDLabel(label, tracking: Tokens.Tracking.legend)
                if showsMenuIndicator {
                    Spacer(minLength: 0)
                    Image(systemName: "chevron.down")
                        .font(Tokens.Fonts.iconClose)
                        .foregroundStyle(isOpen ? Tokens.Colors.accent : Tokens.Colors.textTertiary)
                        .accessibilityHidden(true)
                }
            }
            Text(value)
                .font(Tokens.Fonts.body)
                .foregroundStyle(Tokens.Colors.textPrimary)
                .lineLimit(1)
            if let detail {
                Text(detail)
                    .font(Tokens.Fonts.caption)
                    .foregroundStyle(Tokens.Colors.textTertiary)
                    .lineLimit(1)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: fillsHeight ? .infinity : nil, alignment: .topLeading)
        .padding(.horizontal, Tokens.Space.s12)
        .padding(.vertical, Tokens.Space.s10)
        .background(Tokens.Colors.surfaceRaised, in: RoundedRectangle(cornerRadius: Tokens.Radius.card))
        .overlay(RoundedRectangle(cornerRadius: Tokens.Radius.card).strokeBorder(isOpen ? Tokens.Colors.accent : Tokens.Colors.borderSubtle, lineWidth: Tokens.Stroke.hairline))
        .contentShape(RoundedRectangle(cornerRadius: Tokens.Radius.card))
        .accessibilityElement(children: .combine)
    }
}

/// Estilos de botão do design.
public struct OrbitaButtonStyle: ButtonStyle {
    public enum Kind: Sendable { case primary, secondary, attention, danger }

    private let kind: Kind
    private let height: CGFloat
    private let fillsWidth: Bool
    private let isCompact: Bool

    /// - Parameter isCompact: texto de 12 pt e 12 pt de margem, para botão dentro de cartão.
    public init(_ kind: Kind, height: CGFloat = Tokens.Size.button, fillsWidth: Bool = false, isCompact: Bool = false) {
        self.kind = kind
        self.height = height
        self.fillsWidth = fillsWidth
        self.isCompact = isCompact
    }

    public func makeBody(configuration: Configuration) -> some View {
        Face(kind: kind, height: height, fillsWidth: fillsWidth, isCompact: isCompact, configuration: configuration)
    }

    private struct Face: View {
        let kind: Kind
        let height: CGFloat
        let fillsWidth: Bool
        let isCompact: Bool
        let configuration: Configuration
        @Environment(\.isEnabled) private var isEnabled

        var body: some View {
            let shape = RoundedRectangle(cornerRadius: Tokens.Radius.control)
            configuration.label
                .font(isCompact ? Tokens.Fonts.captionSemibold : kind == .secondary || kind == .danger ? Tokens.Fonts.bodyMedium : Tokens.Fonts.button)
                .foregroundStyle(foreground)
                .padding(.horizontal, isCompact ? Tokens.Space.s12 : Tokens.Space.s14)
                .frame(maxWidth: fillsWidth ? .infinity : nil)
                .frame(height: height)
                .background(background, in: shape)
                .overlay(shape.strokeBorder(border, lineWidth: Tokens.Stroke.hairline))
                .contentShape(shape)
                .opacity(isEnabled ? (configuration.isPressed ? 0.8 : 1) : 0.5)
        }

        private var foreground: Color {
            switch kind {
            case .primary: Tokens.Colors.onAccent
            case .secondary: Tokens.Colors.textPrimary
            case .attention: Tokens.Colors.onAttention
            case .danger: Tokens.Colors.danger
            }
        }

        private var background: Color {
            switch kind {
            case .primary: Tokens.Colors.accent
            case .attention: Tokens.Colors.attention
            case .secondary, .danger: .clear
            }
        }

        private var border: Color {
            switch kind {
            case .primary, .attention: .clear
            case .secondary: Tokens.Colors.borderStrong
            case .danger: Tokens.Colors.dangerBorder
            }
        }
    }
}

extension ButtonStyle where Self == OrbitaButtonStyle {
    public static func orbita(
        _ kind: OrbitaButtonStyle.Kind, height: CGFloat = Tokens.Size.button, fillsWidth: Bool = false, isCompact: Bool = false
    ) -> OrbitaButtonStyle {
        OrbitaButtonStyle(kind, height: height, fillsWidth: fillsWidth, isCompact: isCompact)
    }
}

/// Distribui os filhos em linhas, quebrando quando não cabem (pílulas do inspetor).
public struct FlowLayout: Layout {
    private let spacing: CGFloat

    public init(spacing: CGFloat = Tokens.Space.s6) {
        self.spacing = spacing
    }

    public func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let rows = arrange(subviews, width: proposal.width ?? .infinity)
        return CGSize(width: proposal.width ?? rows.width, height: rows.height)
    }

    public func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let rows = arrange(subviews, width: bounds.width)
        for (subview, origin) in zip(subviews, rows.origins) {
            subview.place(at: CGPoint(x: bounds.minX + origin.x, y: bounds.minY + origin.y), proposal: .unspecified)
        }
    }

    private func arrange(_ subviews: Subviews, width: CGFloat) -> (origins: [CGPoint], width: CGFloat, height: CGFloat) {
        var origins: [CGPoint] = []
        var cursor = CGPoint.zero
        var rowHeight: CGFloat = 0
        var widest: CGFloat = 0
        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            if cursor.x > 0, cursor.x + size.width > width {
                cursor = CGPoint(x: 0, y: cursor.y + rowHeight + spacing)
                rowHeight = 0
            }
            origins.append(cursor)
            cursor.x += size.width + spacing
            rowHeight = max(rowHeight, size.height)
            widest = max(widest, cursor.x - spacing)
        }
        return (origins, widest, cursor.y + rowHeight)
    }
}

#if DEBUG
private struct ControlsPreview: View {
    @State private var isOn = true
    @State private var autonomy = Autonomy.suggest

    var body: some View {
        VStack(alignment: .leading, spacing: Tokens.Space.s18) {
            HUDLabel("Autonomia")
            SegmentedControl(
                "Autonomia", options: Autonomy.allCases.map { .init($0, $0.displayName) }, selection: $autonomy
            )
            HStack {
                OrbitaToggle(isOn: $isOn, label: "Agente em órbita")
                OrbitaToggle(isOn: .constant(false), label: "Agente em eclipse")
                OrbitaToggle(isOn: .constant(true), label: "Desabilitado").disabled(true)
                MiniToggle(isOn: true)
                MiniToggle(isOn: false)
            }
            FlowLayout {
                Chip("Grupo · Produção")
                Chip("Ana")
                Chip("Projeto · Loja")
                Chip("+ Adicionar", isAction: true)
            }
            HStack(spacing: Tokens.Space.s10) {
                FieldCard("Modelo", value: "Claude Sonnet")
                FieldCard("Gatilho", value: "Nova mensagem")
            }
            // O do inspetor (fase 9): abre o menu de modelo e esforço; os dois com a mesma altura.
            HStack(spacing: Tokens.Space.s10) {
                FieldCard("Modelo", value: "Claude Sonnet", detail: "Esforço médio", showsMenuIndicator: true, fillsHeight: true)
                FieldCard("Gatilho", value: "Nova mensagem", fillsHeight: true)
            }
            .fixedSize(horizontal: false, vertical: true)
            VStack(alignment: .leading, spacing: Tokens.Space.s4) {
                StateLabel(status: .orbiting, orbit: .comunicacao)
                StateLabel(status: .waitingForYou, orbit: .projetos)
                StateLabel(status: .eclipse, orbit: .comunicacao)
                StateLabel(status: .failing("Sem chave"), orbit: .maquina)
            }
            HStack {
                Button("Lançar agente") {}.buttonStyle(.orbita(.primary, height: Tokens.Size.buttonBar))
                Button("Editar manifesto") {}.buttonStyle(.orbita(.secondary))
                Button("Aprovar") {}.buttonStyle(.orbita(.attention, height: Tokens.Size.buttonBar))
                Button("Remover") {}.buttonStyle(.orbita(.danger)).disabled(true)
            }
        }
        .padding(Tokens.Space.s20)
        .frame(width: Tokens.Size.inspector)
        .background(Tokens.Colors.bgChrome)
    }
}

struct Controls_Previews: PreviewProvider {
    static var previews: some View {
        ControlsPreview().previewDisplayName("Controles")
    }
}
#endif
