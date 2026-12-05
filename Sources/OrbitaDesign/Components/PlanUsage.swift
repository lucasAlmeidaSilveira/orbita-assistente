import SwiftUI
import OrbitaCore

// Os limites do Claude Code (fase 7): a barra segmentada, a linha de cada limite e a seção do
// painel da barra de menus (`docs/design/limites.png`). Nada anima: tudo muda por leitura.

extension PlanLimit.Severity {
    /// A cor da barra e do número: destaque, âmbar a partir de 70% e `danger` a partir de 90%.
    /// Sempre junto do texto da severidade.
    public var tint: Color {
        switch self {
        case .normal: Tokens.Colors.accent
        case .elevated: Tokens.Colors.attention
        case .critical: Tokens.Colors.danger
        }
    }
}

/// A barra de 40 segmentos de um limite: acesos até a fração usada (o último, só em parte, mais
/// fraco) e o marcador de quanto da janela já passou. Uma view só, desenhada num `Canvas`.
public struct PlanMeter: View {
    public static let segments = 40

    private let fraction: Double
    private let pace: Double?
    private let tint: Color
    private let isPlaceholder: Bool

    public init(fraction: Double, pace: Double?, tint: Color, isPlaceholder: Bool = false) {
        self.fraction = fraction
        self.pace = pace
        self.tint = tint
        self.isPlaceholder = isPlaceholder
    }

    public var body: some View {
        Canvas { context, size in
            let gap = Tokens.Space.s2
            let count = Self.segments
            let width = max((size.width - gap * CGFloat(count - 1)) / CGFloat(count), 0)
            let top = (size.height - Tokens.Size.planSegment) / 2
            let filled = isPlaceholder ? 0 : min(max(fraction, 0), 1) * Double(count)
            func segment(_ index: Int) -> Path {
                let rect = CGRect(x: CGFloat(index) * (width + gap), y: top, width: width, height: Tokens.Size.planSegment)
                return Path(roundedRect: rect, cornerRadius: Tokens.Radius.planSegment)
            }
            for index in 0..<count where filled - Double(index) <= 0 {
                context.fill(segment(index), with: .color(Tokens.Colors.border))
            }
            context.drawLayer { lit in
                lit.addFilter(.shadow(color: tint.opacity(Tokens.Glow.planSegment.opacity), radius: Tokens.Glow.planSegment.radius))
                for index in 0..<count {
                    let level = min(filled - Double(index), 1)
                    guard level > 0 else { break }
                    let floor = Tokens.Opacity.planSegmentFloor
                    lit.fill(segment(index), with: .color(tint.opacity(floor + (1 - floor) * level)))
                }
            }
            if let pace, !isPlaceholder {
                let markWidth = Tokens.Size.planPace
                let x = min(max(size.width * pace - markWidth / 2, 0), size.width - markWidth)
                let mark = CGRect(x: x, y: 0, width: markWidth, height: size.height)
                context.fill(Path(roundedRect: mark, cornerRadius: Tokens.Radius.planPace), with: .color(Tokens.Colors.textSecondary))
            }
        }
        .frame(height: Tokens.Size.planMeter)
        .accessibilityHidden(true)
    }
}

/// "42%": o número em Space Grotesk e o sinal menor, na mesma linha de base.
struct PlanPercent: View {
    let text: String
    let color: Color

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: Tokens.Space.s1) {
            Text(text).font(Tokens.Fonts.planPercent).foregroundStyle(color)
            Text("%").font(Tokens.Fonts.captionMedium).foregroundStyle(Tokens.Colors.textMuted)
        }
        .fixedSize()
    }
}

/// Uma linha de limite: nome e severidade, detalhe, porcentagem, barra, tempo até reiniciar e a hora.
public struct PlanLimitRow: View {
    private let row: PlanLimitPresentation
    private let isPadded: Bool

    /// - Parameter isPadded: a margem de cima e de baixo que separa as linhas do painel. Nas
    ///   colunas de Fontes quem dá o respiro é a faixa.
    public init(_ row: PlanLimitPresentation, isPadded: Bool = true) {
        self.row = row
        self.isPadded = isPadded
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .bottom, spacing: Tokens.Space.s8) {
                VStack(alignment: .leading, spacing: Tokens.Space.s2) {
                    HStack(spacing: Tokens.Space.s8) {
                        HUDLabel(row.title, color: Tokens.Colors.textSecondary)
                        if let label = row.severityLabel {
                            HUDLabel(label, color: row.severity.tint, tracking: Tokens.Tracking.legend)
                        }
                    }
                    Text(row.detail)
                        .font(Tokens.Fonts.caption)
                        .foregroundStyle(Tokens.Colors.textTertiary)
                        .lineLimit(1)
                }
                Spacer(minLength: Tokens.Space.s8)
                PlanPercent(text: "\(row.percent)", color: row.severity == .normal ? Tokens.Colors.textPrimary : row.severity.tint)
            }
            PlanMeter(fraction: row.fraction, pace: row.pace, tint: row.severity.tint)
                .padding(.top, Tokens.Space.s8)
                .padding(.bottom, Tokens.Space.s6)
            HStack(spacing: Tokens.Space.s8) {
                Text(row.countdown).foregroundStyle(Tokens.Colors.textTertiary)
                Spacer(minLength: 0)
                if let time = row.resetTime { Text(time).foregroundStyle(Tokens.Colors.textMuted) }
            }
            .font(Tokens.Fonts.mono11)
            .lineLimit(1)
        }
        .padding(.vertical, isPadded ? Tokens.Space.s10 : 0)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(row.spoken)
    }
}

/// A linha enquanto a primeira leitura não chega: a mesma altura da de verdade, sem brilho correndo.
struct PlanLimitPlaceholder: View {
    let kind: PlanLimit.Kind
    var isPadded = true

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .bottom, spacing: Tokens.Space.s8) {
                VStack(alignment: .leading, spacing: Tokens.Space.s2) {
                    HUDLabel(PlanUsagePresentation.title(of: kind), color: Tokens.Colors.textSecondary)
                    Text(PlanUsagePresentation.detail(of: kind))
                        .font(Tokens.Fonts.caption)
                        .foregroundStyle(Tokens.Colors.textTertiary)
                }
                Spacer(minLength: Tokens.Space.s8)
                PlanPercent(text: "—", color: Tokens.Colors.textMuted)
            }
            PlanMeter(fraction: 0, pace: nil, tint: Tokens.Colors.accent, isPlaceholder: true)
                .padding(.top, Tokens.Space.s8)
                .padding(.bottom, Tokens.Space.s6)
            Text("Lendo o uso…")
                .font(Tokens.Fonts.mono11)
                .foregroundStyle(Tokens.Colors.textMuted)
        }
        .padding(.vertical, isPadded ? Tokens.Space.s10 : 0)
        .accessibilityHidden(true)
    }
}

/// O que a fonte Claude Code leu: o cabeçalho com o plano e o botão de atualizar, uma linha por
/// limite e a hora da leitura (ou o erro). Desconectada, não mostra nada: quem a usa põe a linha
/// que leva a Fontes (`PlanUsageDisconnectedRow`).
public struct PlanUsageReadout: View {
    private let state: PlanUsageState
    private let now: Date
    private let calendar: Calendar
    private let isRequesting: Bool
    private let refresh: () -> Void

    /// - Parameters:
    ///   - isRequesting: o app pediu uma leitura e espera a resposta.
    ///   - refresh: lê de novo agora. Só lê: não chama modelo nenhum.
    public init(
        state: PlanUsageState, now: Date, calendar: Calendar = .current, isRequesting: Bool = false,
        refresh: @escaping () -> Void = {}
    ) {
        self.state = state
        self.now = now
        self.calendar = calendar
        self.isRequesting = isRequesting
        self.refresh = refresh
    }

    private var isBusy: Bool { isRequesting || state.isRefreshing }

    public var body: some View {
        let content = PlanUsagePresentation.content(of: state, isRequesting: isRequesting)
        VStack(alignment: .leading, spacing: 0) {
            switch content {
            case .disconnected:
                EmptyView()
            case .loading:
                header(plan: nil)
                PlanLimitPlaceholder(kind: .session)
                hairline
                PlanLimitPlaceholder(kind: .weekly)
            case .reading(let usage, let error):
                header(plan: PlanUsagePresentation.planTag(usage.plan))
                if usage.limits.isEmpty {
                    PlanUsageNote(title: PlanUsagePresentation.noLimitsTitle, message: PlanUsagePresentation.noLimitsMessage)
                        .padding(.bottom, Tokens.Space.s10)
                }
                ForEach(Array(usage.limits.enumerated()), id: \.element.id) { index, limit in
                    if index > 0 { hairline }
                    PlanLimitRow(PlanLimitPresentation(limit: limit, now: now, calendar: calendar))
                }
                if let error {
                    footer {
                        VStack(alignment: .leading, spacing: Tokens.Space.s2) {
                            Text(PlanUsagePresentation.errorTitle(error))
                                .font(Tokens.Fonts.captionMedium)
                                .foregroundStyle(Tokens.Colors.danger)
                            Text(PlanUsagePresentation.staleDetail(error, fetchedAt: usage.fetchedAt, now: now, calendar: calendar))
                                .font(Tokens.Fonts.small)
                                .foregroundStyle(Tokens.Colors.textMuted)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        .accessibilityElement(children: .combine)
                    }
                } else {
                    footer {
                        HStack(spacing: Tokens.Space.s6) {
                            Circle().fill(Tokens.Colors.accent).frame(width: Tokens.Size.planDot, height: Tokens.Size.planDot)
                            Text(isBusy ? "Atualizando…" : PlanUsagePresentation.updated(usage.fetchedAt, now: now))
                                .font(Tokens.Fonts.small)
                                .foregroundStyle(Tokens.Colors.textMuted)
                        }
                        .accessibilityElement(children: .combine)
                    }
                }
            case .failure(let error):
                header(plan: nil)
                VStack(alignment: .leading, spacing: 0) {
                    PlanUsageNote(title: error.title, message: error.message, symbol: "✕")
                    Button("Tentar de novo", action: refresh)
                        .buttonStyle(OrbitaButtonStyle(.secondary, height: Tokens.Size.fieldSmall, isCompact: true))
                        .disabled(isBusy)
                        .padding(.top, Tokens.Space.s10)
                }
                .padding(.top, Tokens.Space.s4)
                .padding(.bottom, Tokens.Space.s2)
            }
        }
    }

    private func header(plan: String?) -> some View {
        HStack(spacing: Tokens.Space.s8) {
            HUDLabel("Claude Code")
                .accessibilityAddTraits(.isHeader)
            if let plan { PlanTag(plan) }
            Spacer(minLength: 0)
            RefreshButton(isBusy: isBusy, action: refresh)
        }
        .frame(height: Tokens.Size.planHeader)
        .padding(.bottom, Tokens.Space.s6)
    }

    private func footer<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        content()
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.top, Tokens.Space.s8)
            .overlay(alignment: .top) { hairline }
    }

    private var hairline: some View {
        Rectangle()
            .fill(Tokens.Colors.borderSubtle)
            .frame(height: Tokens.Stroke.hairline)
            .accessibilityHidden(true)
    }
}

/// O plano da conta numa etiqueta: "MAX".
struct PlanTag: View {
    let plan: String

    init(_ plan: String) {
        self.plan = plan
    }

    var body: some View {
        Text(plan)
            .font(Tokens.Fonts.hudLabel)
            .tracking(Tokens.Tracking.tag)
            .foregroundStyle(Tokens.Colors.codeTagText)
            .padding(.horizontal, Tokens.Space.s6)
            .frame(height: Tokens.Size.codeTag)
            .overlay(RoundedRectangle(cornerRadius: Tokens.Radius.tag).strokeBorder(Tokens.Colors.codeTagBorder, lineWidth: Tokens.Stroke.hairline))
            .accessibilityLabel("Plano \(plan.capitalized)")
    }
}

/// Título e texto de um aviso: "✕ Sessão do Claude Code expirada" e o que fazer.
struct PlanUsageNote: View {
    let title: String
    let message: String
    var symbol: String?

    var body: some View {
        VStack(alignment: .leading, spacing: Tokens.Space.s4) {
            HStack(alignment: .firstTextBaseline, spacing: Tokens.Space.s6) {
                if let symbol { Text(symbol).font(Tokens.Fonts.mono11).foregroundStyle(Tokens.Colors.danger) }
                Text(title).font(Tokens.Fonts.bodySemibold).foregroundStyle(Tokens.Colors.textPrimary)
            }
            Text(message)
                .font(Tokens.Fonts.caption)
                .foregroundStyle(Tokens.Colors.textTertiary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .accessibilityElement(children: .combine)
    }
}

/// O botão de atualizar do cabeçalho: só lê de novo. Apagado enquanto a leitura não volta.
private struct RefreshButton: View {
    let isBusy: Bool
    let action: () -> Void
    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            Image(systemName: "arrow.clockwise")
                .font(Tokens.Fonts.iconSearch)
                .foregroundStyle(isHovered && !isBusy ? Tokens.Colors.textPrimary : Tokens.Colors.textMuted)
                .frame(width: Tokens.Size.planRefresh, height: Tokens.Size.planRefresh)
                .background(isHovered && !isBusy ? Tokens.Colors.surfaceSelected : .clear, in: RoundedRectangle(cornerRadius: Tokens.Radius.small))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(isBusy)
        .opacity(isBusy ? Tokens.Opacity.disabled : 1)
        .onHover { isHovered = $0 }
        .orbitaTip("Atualizar agora")
        .accessibilityLabel("Atualizar os limites do Claude Code")
    }
}

/// A fonte desligada: uma linha só, que leva à tela onde ela é conectada.
public struct PlanUsageDisconnectedRow: View {
    private let destination: String
    private let open: () -> Void
    @State private var isHovered = false

    /// - Parameter destination: o nome da tela que conecta ("Ajustes").
    public init(destination: String = "Fontes", open: @escaping () -> Void) {
        self.destination = destination
        self.open = open
    }

    public var body: some View {
        Button(action: open) {
            HStack(spacing: Tokens.Space.s8) {
                HUDLabel("Claude Code")
                HUDLabel("○ Desconectado", tracking: Tokens.Tracking.legend)
                Spacer(minLength: Tokens.Space.s8)
                Text("\(destination) ›")
                    .font(Tokens.Fonts.caption)
                    .foregroundStyle(isHovered ? Tokens.Colors.textPrimary : Tokens.Colors.accent)
            }
            .lineLimit(1)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
        .orbitaTip("Conectar o Claude Code em \(destination)")
        .accessibilityLabel("Claude Code desconectado. Abrir \(destination)")
    }
}

#if DEBUG
struct PlanUsage_Previews: PreviewProvider {
    private static let now = Date(timeIntervalSince1970: 1_796_000_000)

    private static func reading(_ session: Double, _ weekly: Double, _ fable: Double) -> PlanUsage {
        let week = now.addingTimeInterval(2 * 86_400 + 10 * 3600 + 34 * 60)
        return PlanUsage(limits: [
            PlanLimit(id: "session", kind: .session, usedPercent: session, resetsAt: now.addingTimeInterval(2 * 3600 + 14 * 60)),
            PlanLimit(id: "weekly", kind: .weekly, usedPercent: weekly, resetsAt: week),
            PlanLimit(id: "weekly:fable", kind: .weeklyModel("Fable"), usedPercent: fable, resetsAt: week),
        ], plan: "max", fetchedAt: now.addingTimeInterval(-60))
    }

    private static func card(_ state: PlanUsageState, isRequesting: Bool = false) -> some View {
        PlanUsageReadout(state: state, now: now, isRequesting: isRequesting)
            .padding(.horizontal, Tokens.Space.s14)
            .padding(.vertical, Tokens.Space.s12)
            .frame(width: Tokens.Size.menuBarPanel)
            .background(Tokens.Colors.bgChrome)
            .foregroundStyle(Tokens.Colors.textPrimary)
    }

    static var previews: some View {
        card(PlanUsageState(isConnected: true, usage: reading(42, 25, 46))).previewDisplayName("Claude Code · normal")
        card(PlanUsageState(isConnected: true, usage: reading(74, 25, 46))).previewDisplayName("Claude Code · elevado")
        card(PlanUsageState(isConnected: true, usage: reading(93, 71, 46))).previewDisplayName("Claude Code · crítico")
        card(PlanUsageState(isConnected: true, usage: reading(42, 25, 46), error: .network)).previewDisplayName("Claude Code · erro com números")
        card(PlanUsageState(isConnected: true, error: .sessionExpired)).previewDisplayName("Claude Code · erro sem números")
        card(PlanUsageState(isConnected: true, isRefreshing: true)).previewDisplayName("Claude Code · carregando")
        card(PlanUsageState(isConnected: true, usage: reading(42, 25, 46)), isRequesting: true)
            .previewDisplayName("Claude Code · atualizando com números")
        card(PlanUsageState(isConnected: true, usage: PlanUsage(limits: [], plan: "max", fetchedAt: now.addingTimeInterval(-60))))
            .previewDisplayName("Claude Code · sem limites")
        PlanUsageDisconnectedRow {}
            .padding(Tokens.Space.s14)
            .frame(width: Tokens.Size.menuBarPanel)
            .background(Tokens.Colors.bgChrome)
            .previewDisplayName("Claude Code · desconectado")
    }
}
#endif
