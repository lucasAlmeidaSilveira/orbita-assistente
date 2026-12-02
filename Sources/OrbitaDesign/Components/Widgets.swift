import Charts
import SwiftUI
import OrbitaCore

// Widgets declarativos (CONTRACTS 6): o agente descreve, o app desenha. O catálogo é fechado.

/// Uma tarefa que o widget `.task` mostra. Quem chama busca a tarefa e o nome do projeto.
public struct WidgetTask: Sendable, Hashable {
    public let item: TaskItem
    public let project: String?

    public init(item: TaskItem, project: String? = nil) {
        self.item = item
        self.project = project
    }
}

/// Textos e contas dos widgets. Puros, para teste.
public enum WidgetText {
    /// "Draugr · Grupo Produção · TESTE · 7 DIAS" vira o título e a etiqueta da direita: os trechos
    /// do fim todos em caixa alta vão para a etiqueta.
    public static func titleParts(_ title: String) -> (title: String, badge: String?) {
        var segments = title.components(separatedBy: " · ")
        var badge: [String] = []
        while segments.count > 1, let last = segments.last, isBadge(last) {
            badge.insert(last, at: 0)
            segments.removeLast()
        }
        return (segments.joined(separator: " · "), badge.isEmpty ? nil : badge.joined(separator: " · "))
    }

    private static func isBadge(_ segment: String) -> Bool {
        segment.contains(where: \.isLetter) && segment == segment.uppercased()
    }

    /// Quanto do limite o valor ocupa, de 0 a 1. Sem limite (ou limite zero), `nil`.
    public static func fraction(value: Double, limit: Double?) -> Double? {
        guard let limit, limit > 0, value.isFinite, limit.isFinite else { return nil }
        return min(max(value / limit, 0), 1)
    }

    /// Chegou ou passou do limite.
    public static func isOverLimit(value: Double, limit: Double?) -> Bool {
        guard let limit, limit > 0 else { return false }
        return value >= limit
    }

    /// "72%", "3,5 GB", "12": até uma casa decimal, em português.
    public static func number(_ value: Double, unit: String) -> String {
        let text = value.formatted(.number.precision(.fractionLength(0...1)).locale(Locale(identifier: "pt_BR")))
        switch unit {
        case "": return text
        case "%": return text + unit
        default: return "\(text) \(unit)"
        }
    }

    /// Etiqueta conhecida ("URGENTE", "tarefa") vira a do log; as outras ficam neutras com o próprio texto.
    public static func tagStyle(_ tag: String) -> VerdictTag.Style? {
        let upper = tag.uppercased()
        return VerdictTag.Style.allCases.first { $0.title == upper }
    }

    /// Linha que não virou nada fica apagada, como no log.
    public static func isMuted(tag: String?) -> Bool {
        guard let tag, let style = tagStyle(tag) else { return false }
        return style == .ignored || style == .failed
    }

    /// "Loja · amanhã".
    public static func taskMeta(_ task: WidgetTask, now: Date, calendar: Calendar = .current) -> String {
        var parts: [String] = []
        if let project = task.project { parts.append(project) }
        if let due = task.item.due { parts.append(DayLabel.text(for: due, relativeTo: now, calendar: calendar, withTime: true)) }
        if task.item.status == .done { parts.append("feita") }
        return parts.isEmpty ? "Caixa geral" : parts.joined(separator: " · ")
    }
}

/// Desenha um `WidgetSpec`. Cada folha é um cartão; a pilha só empilha.
/// - `emptyText`: o que uma lista sem itens diz.
/// - `task`: busca a tarefa do caso `.task` (a tela que chama tem a lista).
/// - `marker`: o que vem antes do título de cada cartão (no Lançar, a esfera do planeta novo).
public struct WidgetRenderer<Marker: View>: View {
    private let spec: WidgetSpec
    private let emptyText: String?
    private let task: (TaskItem.ID) -> WidgetTask?
    private let now: Date
    private let marker: Marker

    public init(
        _ spec: WidgetSpec, emptyText: String? = nil, now: Date = Date(),
        task: @escaping (TaskItem.ID) -> WidgetTask? = { _ in nil },
        @ViewBuilder marker: () -> Marker
    ) {
        self.spec = spec
        self.emptyText = emptyText
        self.now = now
        self.task = task
        self.marker = marker()
    }

    public var body: some View {
        switch spec {
        case .metric(let title, let value, let unit, let limit):
            MetricWidget(title: title, value: value, unit: unit, limit: limit, marker: marker)
        case .line(let title, let points):
            LineWidget(title: title, points: points, marker: marker)
        case .list(let title, let items):
            ListWidget(title: title, items: items, emptyText: emptyText, marker: marker)
        case .task(let id):
            TaskWidget(task: task(id), now: now)
        case .stack(let children):
            VStack(alignment: .leading, spacing: Tokens.Space.s10) {
                ForEach(Array(children.enumerated()), id: \.offset) { _, child in
                    // A pilha se contém: o tipo apagado corta a recursão do `some View`.
                    AnyView(WidgetRenderer(child, emptyText: emptyText, now: now, task: task) { marker })
                }
            }
        }
    }
}

extension WidgetRenderer where Marker == EmptyView {
    public init(
        _ spec: WidgetSpec, emptyText: String? = nil, now: Date = Date(),
        task: @escaping (TaskItem.ID) -> WidgetTask? = { _ in nil }
    ) {
        self.init(spec, emptyText: emptyText, now: now, task: task) { EmptyView() }
    }
}

// MARK: Peças

/// Moldura de todo cartão de widget: a mesma do resultado do teste no Lançar.
private struct WidgetCard<Content: View>: View {
    var bottom: CGFloat = Tokens.Space.s14
    @ViewBuilder let content: Content

    var body: some View {
        content
            .padding(.top, Tokens.Space.s14)
            .padding(.horizontal, Tokens.Space.s16)
            .padding(.bottom, bottom)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Tokens.Colors.correctionBg, in: RoundedRectangle(cornerRadius: Tokens.Radius.panel))
            .overlay(RoundedRectangle(cornerRadius: Tokens.Radius.panel).strokeBorder(Tokens.Colors.promptBorder, lineWidth: Tokens.Stroke.hairline))
    }
}

/// Título à esquerda (com o marcador) e a etiqueta em caixa alta à direita.
private struct WidgetHeader<Marker: View>: View {
    let title: String
    let marker: Marker
    var trailing: String?

    var body: some View {
        let parts = WidgetText.titleParts(title)
        HStack(spacing: Tokens.Space.s8) {
            marker
            Text(parts.title).font(Tokens.Fonts.bodySemibold).foregroundStyle(Tokens.Colors.textPrimary).lineLimit(1)
            Spacer(minLength: Tokens.Space.s8)
            if let badge = trailing ?? parts.badge { HUDLabel(badge) }
        }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isHeader)
    }
}

private struct MetricWidget<Marker: View>: View {
    let title: String
    let value: Double
    let unit: String
    let limit: Double?
    let marker: Marker

    var body: some View {
        let fraction = WidgetText.fraction(value: value, limit: limit)
        let isOver = WidgetText.isOverLimit(value: value, limit: limit)
        let tint = isOver ? Tokens.Colors.attention : Tokens.Colors.accent
        WidgetCard {
            VStack(alignment: .leading, spacing: Tokens.Space.s8) {
                WidgetHeader(title: title, marker: marker, trailing: limit.map { "LIMITE \(WidgetText.number($0, unit: unit))" })
                Text(WidgetText.number(value, unit: unit))
                    .font(Tokens.Fonts.widgetValue)
                    .foregroundStyle(isOver ? Tokens.Colors.attention : Tokens.Colors.textPrimary)
                if let fraction {
                    GeometryReader { proxy in
                        ZStack(alignment: .leading) {
                            Capsule().fill(Tokens.Colors.border)
                            Capsule().fill(tint).frame(width: proxy.size.width * fraction)
                        }
                    }
                    .frame(height: Tokens.Size.widgetBar)
                }
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(title)
        .accessibilityValue(spoken)
    }

    private var spoken: String {
        var text = WidgetText.number(value, unit: unit)
        if let limit { text += ", limite \(WidgetText.number(limit, unit: unit))" }
        if WidgetText.isOverLimit(value: value, limit: limit) { text += ", acima do limite" }
        return text
    }
}

private struct LineWidget<Marker: View>: View {
    let title: String
    let points: [DataPoint]
    let marker: Marker

    var body: some View {
        let sorted = points.sorted { $0.at < $1.at }
        WidgetCard {
            VStack(alignment: .leading, spacing: Tokens.Space.s10) {
                WidgetHeader(title: title, marker: marker, trailing: sorted.last.map { WidgetText.number($0.value, unit: "") })
                if sorted.count < 2 {
                    Text("Sem pontos suficientes ainda.")
                        .font(Tokens.Fonts.caption)
                        .foregroundStyle(Tokens.Colors.textTertiary)
                } else {
                    Chart(sorted, id: \.at) { point in
                        LineMark(x: .value("Hora", point.at), y: .value(title, point.value))
                            .interpolationMethod(.monotone)
                            .foregroundStyle(Tokens.Colors.accent)
                            .lineStyle(StrokeStyle(lineWidth: Tokens.Stroke.beam, lineCap: .round))
                    }
                    .chartXAxis(.hidden)
                    .chartYAxis {
                        AxisMarks(position: .trailing, values: .automatic(desiredCount: 3)) { _ in
                            AxisGridLine().foregroundStyle(Tokens.Colors.rowDivider)
                            AxisValueLabel().font(Tokens.Fonts.hudLabel).foregroundStyle(Tokens.Colors.textMuted)
                        }
                    }
                    .frame(height: Tokens.Size.widgetChart)
                    .accessibilityLabel(title)
                }
            }
        }
    }
}

private struct ListWidget<Marker: View>: View {
    let title: String
    let items: [ListItem]
    let emptyText: String?
    let marker: Marker

    var body: some View {
        WidgetCard(bottom: Tokens.Space.s6) {
            VStack(alignment: .leading, spacing: 0) {
                WidgetHeader(title: title, marker: marker)
                    .padding(.bottom, Tokens.Space.s8)
                if items.isEmpty {
                    Text(emptyText ?? "Nada por aqui ainda.")
                        .font(Tokens.Fonts.caption)
                        .foregroundStyle(Tokens.Colors.textTertiary)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.vertical, Tokens.Space.s10)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .overlay(alignment: .top) { divider }
                }
                ForEach(Array(items.enumerated()), id: \.offset) { _, item in
                    row(item)
                        .padding(.vertical, Tokens.Space.s10)
                        .overlay(alignment: .top) { divider }
                }
            }
        }
    }

    private func row(_ item: ListItem) -> some View {
        HStack(alignment: .top, spacing: Tokens.Space.s10) {
            if let tag = item.tag {
                VerdictTag(WidgetText.tagStyle(tag) ?? .neutral, title: WidgetText.tagStyle(tag)?.title ?? tag.uppercased(), fixedWidth: false)
            }
            VStack(alignment: .leading, spacing: Tokens.Space.s2) {
                Text(item.title)
                    .font(Tokens.Fonts.body)
                    .foregroundStyle(WidgetText.isMuted(tag: item.tag) ? Tokens.Colors.textMuted : Tokens.Colors.textPrimary)
                    .fixedSize(horizontal: false, vertical: true)
                if let detail = item.detail {
                    Text(detail).font(Tokens.Fonts.small).foregroundStyle(Tokens.Colors.textMuted)
                }
            }
            Spacer(minLength: 0)
        }
        .accessibilityElement(children: .combine)
    }

    private var divider: some View {
        Rectangle().fill(Tokens.Colors.rowDivider).frame(height: Tokens.Stroke.hairline)
    }
}

private struct TaskWidget: View {
    let task: WidgetTask?
    let now: Date

    var body: some View {
        WidgetCard {
            if let task {
                HStack(alignment: .top, spacing: Tokens.Space.s10) {
                    Image(systemName: task.item.status == .done ? "checkmark.circle.fill" : "circle")
                        .font(Tokens.Fonts.bodyLarge)
                        .foregroundStyle(task.item.status == .done ? Tokens.Colors.accent : Tokens.Colors.textMuted)
                    VStack(alignment: .leading, spacing: Tokens.Space.s2) {
                        Text(task.item.title)
                            .font(Tokens.Fonts.bodyMedium)
                            .foregroundStyle(task.item.status == .done ? Tokens.Colors.textMuted : Tokens.Colors.textPrimary)
                            .strikethrough(task.item.status == .done)
                            .fixedSize(horizontal: false, vertical: true)
                        Text(WidgetText.taskMeta(task, now: now)).font(Tokens.Fonts.small).foregroundStyle(Tokens.Colors.textMuted)
                    }
                    Spacer(minLength: 0)
                    if task.item.urgency == .urgent { VerdictTag(.urgent, fixedWidth: false) }
                }
                .accessibilityElement(children: .combine)
            } else {
                Text("Essa tarefa não existe mais.")
                    .font(Tokens.Fonts.caption)
                    .foregroundStyle(Tokens.Colors.textTertiary)
            }
        }
    }
}

#if DEBUG
struct Widgets_Previews: PreviewProvider {
    private static let now = Date()

    private static let task = TaskItem(title: "Verificar entrega do pedido 1043", due: now, urgency: .urgent, createdAt: now)

    static var previews: some View {
        VStack(alignment: .leading, spacing: Tokens.Space.s12) {
            WidgetRenderer(.metric(title: "RAM", value: 72, unit: "%", limit: 90))
            WidgetRenderer(.metric(title: "RAM", value: 93.4, unit: "%", limit: 90))
            WidgetRenderer(.metric(title: "Mensagens hoje", value: 128, unit: "", limit: nil))
        }
        .padding(Tokens.Space.s20)
        .frame(width: Tokens.Size.inspector)
        .background(Tokens.Colors.bg)
        .previewDisplayName("Métrica · abaixo, acima e sem limite")

        VStack(alignment: .leading, spacing: Tokens.Space.s12) {
            WidgetRenderer(.line(title: "RAM · ÚLTIMA HORA", points: (0..<12).map {
                DataPoint(at: now.addingTimeInterval(Double($0) * 300), value: 60 + Double(($0 * 7) % 25))
            }))
            WidgetRenderer(.line(title: "RAM", points: []))
        }
        .padding(Tokens.Space.s20)
        .frame(width: Tokens.Size.inspector)
        .background(Tokens.Colors.bg)
        .previewDisplayName("Linha · com pontos e vazia")

        VStack(alignment: .leading, spacing: Tokens.Space.s12) {
            WidgetRenderer(.stack([.list(title: "Draugr · Grupo Produção · TESTE · 7 DIAS", items: [
                ListItem(title: "“A impressora 2 parou de novo, vamos atrasar o lote.”", detail: "Thiago · ter 15:12 · virou aviso", tag: "URGENTE"),
                ListItem(title: "“Cliente cobrando o pedido 1043.”", detail: "Ana · qui 10:40 · virou tarefa", tag: "ATENÇÃO"),
                ListItem(title: "“Atrasei 5 min pro almoço kkk”", detail: "Bruno · sex 12:05 · não é urgência", tag: "IGNORADA"),
                ListItem(title: "Etiqueta que o app não conhece", tag: "lote 7"),
            ])])) {
                NewPlanetSphere(size: Tokens.Size.statusDot)
            }
            WidgetRenderer(.list(title: "Draugr · Grupo Produção · TESTE · 7 DIAS", items: []), emptyText: "Nenhuma mensagem nos últimos 7 dias em Grupo Produção.")
        }
        .padding(Tokens.Space.s20)
        .frame(width: Tokens.Size.inspector)
        .background(Tokens.Colors.bg)
        .previewDisplayName("Lista · teste do Lançar e vazia")

        VStack(alignment: .leading, spacing: Tokens.Space.s12) {
            WidgetRenderer(.task(task.id)) { id in id == task.id ? WidgetTask(item: task, project: "Loja") : nil }
            WidgetRenderer(.task(UUID()))
            WidgetRenderer(.stack([.metric(title: "RAM", value: 72, unit: "%", limit: 90), .task(task.id)])) { _ in
                WidgetTask(item: task, project: "Loja")
            }
        }
        .padding(Tokens.Space.s20)
        .frame(width: Tokens.Size.inspector)
        .background(Tokens.Colors.bg)
        .previewDisplayName("Tarefa e pilha")
    }
}
#endif
