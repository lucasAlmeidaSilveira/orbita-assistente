import SwiftUI
import OrbitaCore

// Componentes do Lançar (`Lancar1/2/3.dc.html`).

// MARK: Etapas

/// "○ Descrever —— ○ Ajustar —— ○ Lançar": a atual com anel de destaque, as feitas preenchidas.
public struct LaunchStepper: View {
    public enum Step: Int, CaseIterable, Comparable, Sendable {
        case describe, adjust, launch

        public var title: String {
            switch self {
            case .describe: "Descrever"
            case .adjust: "Ajustar"
            case .launch: "Lançar"
            }
        }

        public static func < (lhs: Step, rhs: Step) -> Bool { lhs.rawValue < rhs.rawValue }
    }

    private let current: Step

    public init(current: Step) {
        self.current = current
    }

    public var body: some View {
        HStack(spacing: Tokens.Space.s10) {
            ForEach(Step.allCases, id: \.self) { step in
                HStack(spacing: Tokens.Space.s8) {
                    dot(for: step)
                    Text(step.title)
                        .font(Tokens.Fonts.caption)
                        .foregroundStyle(step <= current ? Tokens.Colors.textPrimary : Tokens.Colors.textMuted)
                }
                if step != Step.allCases.last {
                    Rectangle().fill(Tokens.Colors.borderStrong).frame(width: Tokens.Size.stepLink, height: Tokens.Stroke.hairline)
                }
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Etapa \(current.rawValue + 1) de 3: \(current.title)")
    }

    @ViewBuilder
    private func dot(for step: Step) -> some View {
        let size = Tokens.Size.stepDot
        if step == current {
            Circle()
                .fill(Tokens.Colors.bg)
                .overlay(Circle().strokeBorder(Tokens.Colors.accent, lineWidth: Tokens.Stroke.stepCurrent))
                .frame(width: size, height: size)
                .shadow(color: Tokens.Colors.accent.opacity(Tokens.Glow.step.opacity), radius: Tokens.Glow.step.radius)
        } else if step < current {
            Circle().fill(Tokens.Colors.accent).frame(width: size, height: size)
        } else {
            Circle().strokeBorder(Tokens.Colors.borderDashed, lineWidth: Tokens.Stroke.hairline).frame(width: size, height: size)
        }
    }
}

// MARK: Manifesto em formação

/// Uma linha do manifesto: label mono, valor e o estado do campo. Clique corrige.
public struct ManifestFieldRow: View {
    public enum State: Sendable, Hashable {
        /// Há uma pergunta aberta sobre o campo.
        case answer
        /// O Lume deduziu sem você dizer.
        case inferred
        /// O Lume está respondendo e o campo ainda não tem valor.
        case inferring
        case defined
        /// O validador recusou o campo; o texto diz por quê.
        case problem(String)

        var spoken: String {
            switch self {
            case .answer: "espera sua resposta"
            case .inferred: "deduzido"
            case .inferring: "deduzindo"
            case .defined: "definido"
            case .problem(let message): "problema: \(message)"
            }
        }
    }

    private let label: String
    private let value: String
    private let isPending: Bool
    private let state: State
    private let showsDivider: Bool
    private let action: (() -> Void)?

    /// - Parameter isPending: o valor ainda é parcial ("WhatsApp · ?") e aparece apagado.
    public init(_ label: String, value: String, isPending: Bool = false, state: State, showsDivider: Bool = true, action: (() -> Void)? = nil) {
        self.label = label
        self.value = value
        self.isPending = isPending
        self.state = state
        self.showsDivider = showsDivider
        self.action = action
    }

    public var body: some View {
        Button { action?() } label: {
            VStack(alignment: .leading, spacing: Tokens.Space.s4) {
                HStack(spacing: Tokens.Space.s12) {
                    HUDLabel(label)
                        .frame(width: Tokens.Size.manifestLabel, alignment: .leading)
                    valueView
                        .frame(maxWidth: .infinity, alignment: .leading)
                    trailing
                }
                if case .problem(let message) = state {
                    Text(message)
                        .font(Tokens.Fonts.small)
                        .foregroundStyle(Tokens.Colors.danger)
                        .padding(.leading, Tokens.Size.manifestLabel + Tokens.Space.s12)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .padding(.horizontal, Tokens.Space.s14)
            .padding(.vertical, Tokens.Space.s8)
            .frame(minHeight: Tokens.Size.manifestRow)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(action == nil)
        .overlay(alignment: .bottom) {
            if showsDivider { Rectangle().fill(Tokens.Colors.rowDivider).frame(height: Tokens.Stroke.hairline) }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(label.capitalized): \(value.isEmpty ? "sem valor" : value), \(state.spoken)")
        .accessibilityHint(action == nil ? "" : "Corrigir o campo")
        .accessibilityAddTraits(.isButton)
    }

    @ViewBuilder
    private var valueView: some View {
        if state == .inferring, value.isEmpty {
            Shimmer {
                RoundedRectangle(cornerRadius: Tokens.Size.skeleton.height / 2)
                    .fill(Tokens.Colors.border)
                    .frame(width: Tokens.Size.skeleton.width, height: Tokens.Size.skeleton.height)
            }
        } else {
            Text(value)
                .font(Tokens.Fonts.body)
                .foregroundStyle(isPending ? Tokens.Colors.textMuted : Tokens.Colors.textPrimary)
                .lineLimit(2)
        }
    }

    @ViewBuilder
    private var trailing: some View {
        switch state {
        case .answer:
            HStack(spacing: Tokens.Space.s6) {
                Circle().fill(Tokens.Colors.attention).frame(width: Tokens.Size.changeDot, height: Tokens.Size.changeDot)
                Text("sua resposta").font(Tokens.Fonts.small).foregroundStyle(Tokens.Colors.attention)
            }
        case .inferred:
            Text("deduzido")
                .font(Tokens.Fonts.small)
                .foregroundStyle(Tokens.Colors.projectChipText)
                .padding(.horizontal, Tokens.Space.s8)
                .frame(height: Tokens.Size.verdictTag.height)
                .overlay(Capsule().strokeBorder(Tokens.Colors.inferredBorder, lineWidth: Tokens.Stroke.hairline))
        case .inferring:
            Text("deduzindo…").font(Tokens.Fonts.small).foregroundStyle(Tokens.Colors.textMuted)
        case .defined:
            Image(systemName: "checkmark")
                .font(Tokens.Fonts.iconArrow)
                .foregroundStyle(Tokens.Colors.accent)
                .frame(width: Tokens.Size.checkIcon, height: Tokens.Size.checkIcon)
        case .problem:
            HStack(spacing: Tokens.Space.s6) {
                Circle().fill(Tokens.Colors.danger).frame(width: Tokens.Size.changeDot, height: Tokens.Size.changeDot)
                Text("revise").font(Tokens.Fonts.small).foregroundStyle(Tokens.Colors.danger)
            }
        }
    }
}

/// O cartão que agrupa as linhas do manifesto.
public struct ManifestCard<Content: View>: View {
    private let content: Content

    public init(@ViewBuilder content: () -> Content) {
        self.content = content()
    }

    public var body: some View {
        VStack(spacing: 0) { content }
            .background(Tokens.Colors.surface, in: RoundedRectangle(cornerRadius: Tokens.Radius.panel))
            .clipShape(RoundedRectangle(cornerRadius: Tokens.Radius.panel))
            .overlay(RoundedRectangle(cornerRadius: Tokens.Radius.panel).strokeBorder(Tokens.Colors.borderSubtle, lineWidth: Tokens.Stroke.hairline))
    }
}

/// Protoplaneta: o disco de poeira girando em volta do núcleo enquanto o manifesto se forma.
/// O giro é uma camada do Core Animation, parada com Reduzir movimento.
public struct Protoplanet: View {
    private let name: String?
    private let defined: Int
    private let total: Int

    public init(name: String?, defined: Int, total: Int = ManifestField.allCases.count) {
        self.name = name
        self.defined = defined
        self.total = total
    }

    public var body: some View {
        VStack(spacing: Tokens.Space.s6) {
            ZStack {
                SkyLayer(animation: .disk)
                Circle().fill(Tokens.Colors.accent.opacity(Tokens.Opacity.protoplanetHalo))
                    .frame(width: Tokens.Size.protoplanetHalo, height: Tokens.Size.protoplanetHalo)
                Circle().fill(Tokens.Colors.accent.opacity(Tokens.Opacity.protoplanetCore))
                    .frame(width: Tokens.Size.protoplanetCore, height: Tokens.Size.protoplanetCore)
            }
            .frame(width: Tokens.Size.protoplanet.width, height: Tokens.Size.protoplanet.height)
            .accessibilityHidden(true)
            HUDLabel(caption)
        }
        .accessibilityElement(children: .combine)
    }

    private var caption: String {
        let title = name.map { "PROTOPLANETA \($0.uppercased())" } ?? "PROTOPLANETA"
        return "\(title) · \(defined) DE \(total) DEFINIDOS"
    }
}

/// Esfera âmbar do agente recém-criado (protoplaneta pronto, estado "NOVO").
public struct NewPlanetSphere: View {
    private let size: CGFloat
    private let glows: Bool

    public init(size: CGFloat, glows: Bool = false) {
        self.size = size
        self.glows = glows
    }

    public var body: some View {
        let colors = Tokens.Spheres.amber
        Circle()
            .fill(RadialGradient(
                stops: [.init(color: colors[0], location: 0), .init(color: colors[1], location: 0.45), .init(color: colors[2], location: 1)],
                center: UnitPoint(x: 0.35, y: 0.30), startRadius: 0, endRadius: size * 0.955
            ))
            .frame(width: size, height: size)
            .shadow(color: Tokens.Colors.attention.opacity(glows ? Tokens.Glow.planetSelected.opacity : 0), radius: Tokens.Glow.planetSelected.radius)
            .accessibilityHidden(true)
    }
}

/// Cabeçalho do painel na etapa 2: esfera, "RADAR DE URGÊNCIAS · PRONTO PARA LANÇAR" e o nome.
public struct LaunchPlanetHeader: View {
    private let role: String
    private let name: String
    private let isReady: Bool

    public init(role: String, name: String, isReady: Bool) {
        self.role = role
        self.name = name
        self.isReady = isReady
    }

    public var body: some View {
        HStack(spacing: Tokens.Space.s14) {
            NewPlanetSphere(size: Tokens.Size.launchPlanet)
            VStack(alignment: .leading, spacing: Tokens.Space.s2) {
                HUDLabel(
                    "\(role.uppercased()) · \(isReady ? "PRONTO PARA LANÇAR" : "FALTA TESTAR")",
                    color: isReady ? Tokens.Colors.accent : Tokens.Colors.attention
                )
                Text(name).font(Tokens.Fonts.launchPlanetName).foregroundStyle(Tokens.Colors.textPrimary)
            }
        }
        .accessibilityElement(children: .combine)
    }
}

// MARK: Conversa

/// Balão do que você escreveu: à direita, com a ponta embaixo.
public struct UserBubble: View {
    private let text: String

    public init(_ text: String) {
        self.text = text
    }

    public var body: some View {
        let shape = UnevenRoundedRectangle(
            topLeadingRadius: Tokens.Radius.bubble, bottomLeadingRadius: Tokens.Radius.bubble,
            bottomTrailingRadius: Tokens.Radius.bubbleTail, topTrailingRadius: Tokens.Radius.bubble
        )
        Text(text)
            .font(Tokens.Fonts.bodyLarge)
            .lineSpacing(Tokens.chatLineSpacing)
            .foregroundStyle(Tokens.Colors.textPrimary)
            .textSelection(.enabled)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.vertical, Tokens.Space.s12)
            .padding(.horizontal, Tokens.Space.s16)
            .background(Tokens.Colors.contextHighlight, in: shape)
            .overlay(shape.strokeBorder(Tokens.Colors.correctionBorder, lineWidth: Tokens.Stroke.hairline))
            .frame(maxWidth: Tokens.Size.bubble, alignment: .trailing)
            .frame(maxWidth: .infinity, alignment: .trailing)
            .accessibilityLabel("Você: \(text)")
    }
}

/// Mensagem do Lume: avatar estrela, "LUME" e o texto. Os nomes em `emphasis` saem em negrito.
public struct LumeMessageView<Accessory: View>: View {
    private let text: String
    private let emphasis: [String]
    private let isError: Bool
    private let accessory: Accessory

    public init(_ text: String, emphasis: [String] = [], isError: Bool = false, @ViewBuilder accessory: () -> Accessory) {
        self.text = text
        self.emphasis = emphasis
        self.isError = isError
        self.accessory = accessory()
    }

    public var body: some View {
        HStack(alignment: .top, spacing: Tokens.Space.s12) {
            LumeStar(size: Tokens.Size.lumeAvatar)
            VStack(alignment: .leading, spacing: Tokens.Space.s12) {
                HUDLabel("LUME", color: Tokens.Colors.lumeTitle)
                Text(attributed)
                    .font(Tokens.Fonts.bodyLarge)
                    .lineSpacing(Tokens.chatLineSpacing)
                    .foregroundStyle(isError ? Tokens.Colors.danger : Tokens.Colors.textSecondary)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
                accessory
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private var attributed: AttributedString {
        var result = AttributedString(text)
        for word in emphasis where !word.isEmpty {
            var searchStart = result.startIndex
            while searchStart < result.endIndex, let range = result[searchStart...].range(of: word) {
                result[range].inlinePresentationIntent = .stronglyEmphasized
                result[range].foregroundColor = Tokens.Colors.textPrimary
                searchStart = range.upperBound
            }
        }
        return result
    }
}

extension LumeMessageView where Accessory == EmptyView {
    public init(_ text: String, emphasis: [String] = [], isError: Bool = false) {
        self.init(text, emphasis: emphasis, isError: isError) { EmptyView() }
    }
}

/// Pergunta do Lume com as opções em pílulas.
public struct QuestionCard: View {
    private let question: String
    private let options: [String]
    private let selection: String?
    private let select: (String) -> Void

    public init(_ question: String, options: [String], selection: String?, select: @escaping (String) -> Void) {
        self.question = question
        self.options = options
        self.selection = selection
        self.select = select
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: Tokens.Space.s10) {
            Text(question).font(Tokens.Fonts.bodyMedium).foregroundStyle(Tokens.Colors.textPrimary)
            FlowLayout(spacing: Tokens.Space.s8) {
                ForEach(options, id: \.self) { option in
                    ChoiceChip(option, isSelected: option == selection, showsCheck: true, height: Tokens.Size.answerChip) {
                        select(option)
                    }
                }
            }
        }
        .padding(.vertical, Tokens.Space.s14)
        .padding(.horizontal, Tokens.Space.s16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Tokens.Colors.surfaceRaised, in: RoundedRectangle(cornerRadius: Tokens.Radius.panel))
        .overlay(RoundedRectangle(cornerRadius: Tokens.Radius.panel).strokeBorder(Tokens.Colors.cardBorder, lineWidth: Tokens.Stroke.hairline))
        .accessibilityElement(children: .contain)
        .accessibilityLabel(question)
    }
}

/// Resposta pronta que o Lume oferece ("Trocar modelo").
public struct ReplyButton: View {
    private let title: String
    private let action: () -> Void

    public init(_ title: String, action: @escaping () -> Void) {
        self.title = title
        self.action = action
    }

    public var body: some View {
        Button(title, action: action).buttonStyle(.orbita(.secondary, height: Tokens.Size.reply))
    }
}

/// Um nome de planeta pesquisado: nome, sentido e de onde veio. Clicar aplica no rascunho.
public struct NameOptionButton: View {
    private let name: String
    private let meaning: String
    private let source: URL
    private let isSelected: Bool
    private let action: () -> Void

    public init(name: String, meaning: String, source: URL, isSelected: Bool, action: @escaping () -> Void) {
        self.name = name
        self.meaning = meaning
        self.source = source
        self.isSelected = isSelected
        self.action = action
    }

    public var body: some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: Tokens.Space.s4) {
                HStack(spacing: Tokens.Space.s6) {
                    if isSelected {
                        Image(systemName: "checkmark").font(Tokens.Fonts.iconClose).foregroundStyle(Tokens.Colors.accent)
                    }
                    Text(name).font(Tokens.Fonts.bodySemibold).foregroundStyle(Tokens.Colors.textPrimary)
                }
                Text(meaning).font(Tokens.Fonts.caption).foregroundStyle(Tokens.Colors.textTertiary).fixedSize(horizontal: false, vertical: true)
                Text(source.host() ?? source.absoluteString).font(Tokens.Fonts.mono11).foregroundStyle(Tokens.Colors.textMuted)
            }
            .padding(Tokens.Space.s12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(isSelected ? Tokens.Colors.accent.opacity(Tokens.Opacity.selectedFill) : Tokens.Colors.surfaceRaised, in: RoundedRectangle(cornerRadius: Tokens.Radius.card))
            .overlay(RoundedRectangle(cornerRadius: Tokens.Radius.card).strokeBorder(isSelected ? Tokens.Colors.accent : Tokens.Colors.cardBorder, lineWidth: Tokens.Stroke.hairline))
            .contentShape(RoundedRectangle(cornerRadius: Tokens.Radius.card))
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(name): \(meaning). Fonte: \(source.host() ?? "")")
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

// MARK: Teste e permissões

/// "Interface gerada": o que o agente teria feito nos últimos dias.
public struct TestResultCard: View {
    public struct Row: Identifiable, Hashable, Sendable {
        public let id: Int
        public let style: VerdictTag.Style
        public let quote: String
        public let meta: String
        public let isMuted: Bool

        public init(id: Int, style: VerdictTag.Style, quote: String, meta: String, isMuted: Bool = false) {
            self.id = id
            self.style = style
            self.quote = quote
            self.meta = meta
            self.isMuted = isMuted
        }
    }

    private let title: String
    private let days: Int
    private let rows: [Row]
    private let emptyText: String

    public init(title: String, days: Int, rows: [Row], emptyText: String) {
        self.title = title
        self.days = days
        self.rows = rows
        self.emptyText = emptyText
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: Tokens.Space.s8) {
                NewPlanetSphere(size: Tokens.Size.statusDot)
                Text(title).font(Tokens.Fonts.bodySemibold).foregroundStyle(Tokens.Colors.textPrimary).lineLimit(1)
                Spacer(minLength: Tokens.Space.s8)
                HUDLabel("TESTE · \(days) DIAS")
            }
            .padding(.bottom, Tokens.Space.s8)
            if rows.isEmpty {
                Text(emptyText)
                    .font(Tokens.Fonts.caption)
                    .foregroundStyle(Tokens.Colors.textTertiary)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.vertical, Tokens.Space.s10)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .overlay(alignment: .top) { divider }
            }
            ForEach(rows) { row in
                HStack(alignment: .top, spacing: Tokens.Space.s10) {
                    VerdictTag(row.style, fixedWidth: false)
                    VStack(alignment: .leading, spacing: Tokens.Space.s2) {
                        Text("“\(row.quote)”")
                            .font(Tokens.Fonts.body)
                            .foregroundStyle(row.isMuted ? Tokens.Colors.textMuted : Tokens.Colors.textPrimary)
                            .fixedSize(horizontal: false, vertical: true)
                        Text(row.meta).font(Tokens.Fonts.small).foregroundStyle(Tokens.Colors.textMuted)
                    }
                    Spacer(minLength: 0)
                }
                .padding(.vertical, Tokens.Space.s10)
                .overlay(alignment: .top) { divider }
                .accessibilityElement(children: .combine)
            }
        }
        .padding(.top, Tokens.Space.s14)
        .padding(.horizontal, Tokens.Space.s16)
        .padding(.bottom, Tokens.Space.s6)
        .background(Tokens.Colors.correctionBg, in: RoundedRectangle(cornerRadius: Tokens.Radius.panel))
        .overlay(RoundedRectangle(cornerRadius: Tokens.Radius.panel).strokeBorder(Tokens.Colors.promptBorder, lineWidth: Tokens.Stroke.hairline))
    }

    private var divider: some View {
        Rectangle().fill(Tokens.Colors.rowDivider).frame(height: Tokens.Stroke.hairline)
    }
}

/// O que o agente pode e não pode fazer, em texto, com ✓ e ✕.
public struct PermissionList: View {
    private let allowed: [String]
    private let denied: [String]

    public init(allowed: [String], denied: [String]) {
        self.allowed = allowed
        self.denied = denied
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: Tokens.Space.s8) {
            HUDLabel("PERMISSÕES")
            ForEach(allowed, id: \.self) { line in
                row(line, icon: "checkmark", iconColor: Tokens.Colors.accent, textColor: Tokens.Colors.textSecondary, spoken: "Pode")
            }
            ForEach(denied, id: \.self) { line in
                row(line, icon: "xmark", iconColor: Tokens.Colors.textMuted, textColor: Tokens.Colors.textTertiary, spoken: "Não pode")
            }
        }
    }

    private func row(_ text: String, icon: String, iconColor: Color, textColor: Color, spoken: String) -> some View {
        HStack(spacing: Tokens.Space.s8) {
            Image(systemName: icon)
                .font(Tokens.Fonts.iconArrow)
                .foregroundStyle(iconColor)
                .frame(width: Tokens.Size.checkIcon, height: Tokens.Size.checkIcon)
            Text(text).font(Tokens.Fonts.body).foregroundStyle(textColor).fixedSize(horizontal: false, vertical: true)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(spoken): \(text)")
    }
}

// MARK: Em órbita

/// "Draugr entrou em órbita · escutando Grupo Produção  [Desfazer]".
public struct UndoToast: View {
    private let name: String
    private let detail: String
    private let undo: () -> Void

    public init(name: String, detail: String, undo: @escaping () -> Void) {
        self.name = name
        self.detail = detail
        self.undo = undo
    }

    public var body: some View {
        HStack(spacing: Tokens.Space.s14) {
            NewPlanetSphere(size: Tokens.Size.statusDot)
            (Text(name).fontWeight(.semibold) + Text(" \(detail)"))
                .font(Tokens.Fonts.body)
                .foregroundStyle(Tokens.Colors.textPrimary)
                .lineLimit(1)
            Button("Desfazer", action: undo)
                .buttonStyle(.orbita(.secondary, height: Tokens.Size.fieldSmall))
        }
        .padding(.vertical, Tokens.Space.s10)
        .padding(.leading, Tokens.Space.s16)
        .padding(.trailing, Tokens.Space.s10)
        .background(Tokens.Colors.correctionBg.opacity(Tokens.Opacity.toast), in: RoundedRectangle(cornerRadius: Tokens.Radius.panel))
        .overlay(RoundedRectangle(cornerRadius: Tokens.Radius.panel).strokeBorder(Tokens.Colors.promptBorder, lineWidth: Tokens.Stroke.hairline))
        .shadow(color: .black.opacity(Tokens.Glow.toast.opacity), radius: Tokens.Glow.toast.radius, y: Tokens.Glow.toast.y)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("\(name) \(detail)")
    }
}

#if DEBUG
struct LaunchComponents_Previews: PreviewProvider {
    static var previews: some View {
        VStack(alignment: .leading, spacing: Tokens.Space.s24) {
            LaunchStepper(current: .describe)
            LaunchStepper(current: .adjust)
            Protoplanet(name: "Draugr", defined: 5)
            ManifestCard {
                ManifestFieldRow("NOME", value: "Draugr", state: .inferred) {}
                ManifestFieldRow("FUNÇÃO", value: "Radar de urgências", state: .defined) {}
                ManifestFieldRow("FONTE", value: "WhatsApp · ?", isPending: true, state: .answer) {}
                ManifestFieldRow("MODELO", value: "", state: .inferring)
                ManifestFieldRow("FUNÇÃO", value: "", state: .problem("Diga a função do agente."), showsDivider: false) {}
            }
            .frame(width: 400)
        }
        .padding(Tokens.Space.s24)
        .background(Tokens.Colors.bgChrome)
        .previewDisplayName("Manifesto em formação")

        VStack(alignment: .leading, spacing: Tokens.Space.s24) {
            UserBubble("Quero um agente que fique de olho no grupo Produção e me avise na hora se alguém falar de atraso.")
            LumeMessageView("Entendi. Vou chamá-lo de Draugr, um planeta que orbita um pulsar.", emphasis: ["Draugr"]) {
                QuestionCard("Onde ele deve escutar?", options: ["Só o grupo Produção", "Produção + conversas diretas"], selection: "Só o grupo Produção") { _ in }
                HStack { ReplyButton("Trocar modelo") {}; ReplyButton("Ajustar o que é urgente") {} }
                NameOptionButton(name: "Arion", meaning: "Poeta e músico grego", source: URL(string: "https://pt.wikipedia.org/wiki/Arion")!, isSelected: false) {}
            }
            LumeMessageView("O Lume não respondeu: sem conexão.", isError: true)
        }
        .frame(width: 760)
        .padding(Tokens.Space.s32)
        .background(Tokens.Colors.bg)
        .previewDisplayName("Conversa")

        VStack(alignment: .leading, spacing: Tokens.Space.s16) {
            LaunchPlanetHeader(role: "Radar de urgências", name: "Draugr", isReady: true)
            TestResultCard(title: "Draugr · Grupo Produção", days: 7, rows: [
                .init(id: 0, style: .urgent, quote: "A impressora 2 parou de novo, vamos atrasar o lote.", meta: "Thiago · ter 15:12 · virou tarefa"),
                .init(id: 1, style: .attention, quote: "Cliente cobrando o pedido 1043.", meta: "Ana · qui 10:40 · virou tarefa"),
                .init(id: 2, style: .ignored, quote: "Atrasei 5 min pro almoço kkk", meta: "Bruno · sex 12:05 · não é urgência", isMuted: true),
            ], emptyText: "")
            TestResultCard(title: "Draugr · Grupo Produção", days: 7, rows: [], emptyText: "Nenhuma mensagem nos últimos 7 dias em Grupo Produção.")
            PermissionList(allowed: ["Ler mensagens do grupo Produção", "Criar tarefas e notificações"], denied: ["Enviar mensagens ou ler outras conversas"])
            UndoToast(name: "Draugr", detail: "entrou em órbita · escutando Grupo Produção") {}
        }
        .frame(width: 400)
        .padding(Tokens.Space.s20)
        .background(Tokens.Colors.bgChrome)
        .previewDisplayName("Ajustar e em órbita")
    }
}
#endif
