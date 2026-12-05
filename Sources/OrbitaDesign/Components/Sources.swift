import SwiftUI
import OrbitaCore

/// A estrela de uma fonte no título do cartão de Fontes: o disco e o anel fraco; desconectada, os
/// dois mais apagados (`docs/design/fontes.png`).
public struct SourceGlyph: View {
    private let isActive: Bool

    public init(isActive: Bool) {
        self.isActive = isActive
    }

    public var body: some View {
        ZStack {
            Circle()
                .stroke(
                    Tokens.Colors.sourceStar.opacity(isActive ? Tokens.Opacity.sourceGlyphRing : Tokens.Opacity.sourceGlyphRingOff),
                    lineWidth: Tokens.Stroke.hairline
                )
                .frame(width: Tokens.Size.sourceGlyphRing, height: Tokens.Size.sourceGlyphRing)
            Circle()
                .fill(Tokens.Colors.sourceStar.opacity(isActive ? 1 : Tokens.Opacity.sourceGlyphDiscOff))
                .frame(width: Tokens.Size.sourceGlyphDisc, height: Tokens.Size.sourceGlyphDisc)
        }
        .frame(width: Tokens.Size.sourceStar, height: Tokens.Size.sourceStar)
        .accessibilityHidden(true)
    }
}

extension SourcesPresentation.Status.Tone {
    var color: Color {
        switch self {
        case .success: Tokens.Colors.success
        case .attention: Tokens.Colors.attention
        case .danger: Tokens.Colors.danger
        case .muted: Tokens.Colors.textMuted
        }
    }
}

/// O cartão de uma fonte: a estrela, o nome (e o plano), o estado e o botão do canto; embaixo, o resto.
struct SourceCard<Accessory: View, Content: View>: View {
    let title: String
    let isActive: Bool
    var tag: String?
    let status: SourcesPresentation.Status?
    @ViewBuilder let accessory: Accessory
    @ViewBuilder let content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: Tokens.Space.s10) {
                SourceGlyph(isActive: isActive)
                Text(title)
                    .font(Tokens.Fonts.title())
                    .accessibilityAddTraits(.isHeader)
                if let tag { PlanTag(tag) }
                Spacer(minLength: Tokens.Space.s12)
                HStack(spacing: Tokens.Space.s12) {
                    if let status {
                        HUDLabel(status.text, color: status.tone.color, tracking: Tokens.Tracking.legend)
                            .accessibilityLabel(status.text.trimmingCharacters(in: .symbols.union(.whitespaces)))
                    }
                    accessory
                }
            }
            content
        }
        .padding(Tokens.Space.s16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Tokens.Colors.surface, in: RoundedRectangle(cornerRadius: Tokens.Radius.panel))
        .overlay(RoundedRectangle(cornerRadius: Tokens.Radius.panel).strokeBorder(Tokens.Colors.borderSubtle, lineWidth: Tokens.Stroke.hairline))
        .accessibilityElement(children: .contain)
    }
}

/// A linha fina entre as partes de um cartão.
private struct SourceHairline: View {
    var body: some View {
        Rectangle()
            .fill(Tokens.Colors.borderSubtle)
            .frame(height: Tokens.Stroke.hairline)
            .accessibilityHidden(true)
    }
}

/// O texto de um cartão, logo abaixo do título.
private struct SourceText: View {
    let text: String

    var body: some View {
        Text(text)
            .font(Tokens.Fonts.caption)
            .lineSpacing(Tokens.Space.s3)
            .foregroundStyle(Tokens.Colors.textTertiary)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.top, Tokens.Space.s6)
    }
}

/// "🔒 Só leitura. O token vai só para api.anthropic.com e nunca sai da memória do Helper."
private struct SourcePrivacyLine: View {
    var body: some View {
        HStack(spacing: Tokens.Space.s6) {
            Image(systemName: "lock.fill")
                .font(Tokens.Fonts.iconLock)
                .foregroundStyle(Tokens.Colors.textTertiary)
            Text(SourcesPresentation.privacy)
                .font(Tokens.Fonts.caption)
                .foregroundStyle(Tokens.Colors.textTertiary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.top, Tokens.Space.s8)
        .accessibilityElement(children: .combine)
    }
}

/// Uma preferência da fonte: o nome (e a dica) à esquerda e o controle à direita.
private struct SourcePreferenceRow<Control: View>: View {
    let title: String
    var hint: String?
    var showsDivider = true
    @ViewBuilder let control: Control

    var body: some View {
        HStack(spacing: Tokens.Space.s12) {
            VStack(alignment: .leading, spacing: Tokens.Space.s2) {
                Text(title).font(Tokens.Fonts.body)
                if let hint {
                    Text(hint)
                        .font(Tokens.Fonts.small)
                        .foregroundStyle(Tokens.Colors.textMuted)
                }
            }
            Spacer(minLength: Tokens.Space.s12)
            control
        }
        .frame(minHeight: Tokens.Size.sourcePreference)
        .overlay(alignment: .bottom) {
            if showsDivider { SourceHairline() }
        }
    }
}

/// O cartão do Claude Code em Fontes: conectar e desconectar, os limites nas mesmas linhas do
/// painel da barra, "Atualizar agora", as preferências, quem recebe os limites e a frase de
/// privacidade. Só desenha: cada ação é de quem usa, que fala com o Helper.
public struct ClaudeCodeSourceCard: View {
    public struct Actions {
        public var connect: () -> Void
        public var disconnect: () -> Void
        public var refresh: () -> Void
        public var preferences: (PlanUsagePreferences) -> Void
        /// Abre o Sistema, onde as ligações desta fonte aparecem e mudam.
        public var openSystem: () -> Void

        public init(
            connect: @escaping () -> Void = {}, disconnect: @escaping () -> Void = {}, refresh: @escaping () -> Void = {},
            preferences: @escaping (PlanUsagePreferences) -> Void = { _ in }, openSystem: @escaping () -> Void = {}
        ) {
            self.connect = connect
            self.disconnect = disconnect
            self.refresh = refresh
            self.preferences = preferences
            self.openSystem = openSystem
        }
    }

    private let state: PlanUsageState
    private let now: Date
    private let calendar: Calendar
    private let isRequesting: Bool
    private let notice: String?
    private let routes: String
    private let actions: Actions

    /// - Parameters:
    ///   - isRequesting: o app pediu algo ao Helper e espera a resposta.
    ///   - notice: o motivo de um pedido recusado.
    ///   - routes: quem recebe os limites (`SourcesPresentation.routes`).
    public init(
        state: PlanUsageState, now: Date, calendar: Calendar = .current, isRequesting: Bool = false,
        notice: String? = nil, routes: String, actions: Actions = Actions()
    ) {
        self.state = state
        self.now = now
        self.calendar = calendar
        self.isRequesting = isRequesting
        self.notice = notice
        self.routes = routes
        self.actions = actions
    }

    private var isBusy: Bool { isRequesting || state.isRefreshing }

    public var body: some View {
        let content = PlanUsagePresentation.content(of: state, isRequesting: isRequesting)
        SourceCard(
            title: "Claude Code", isActive: state.isConnected, tag: tag(of: content),
            status: SourcesPresentation.claudeCodeStatus(state)
        ) {
            if state.isConnected {
                Button("Desconectar", action: actions.disconnect)
                    .buttonStyle(OrbitaButtonStyle(.danger, height: Tokens.Size.fieldSmall, isCompact: true))
                    .disabled(isRequesting)
                    .orbitaTip("Para de ler e esquece a última leitura")
            } else {
                Button("Conectar ao Claude Code", action: actions.connect)
                    .buttonStyle(OrbitaButtonStyle(.primary, height: Tokens.Size.fieldSmall, isCompact: true))
                    .disabled(isRequesting)
            }
        } content: {
            switch content {
            case .disconnected:
                SourceText(text: SourcesPresentation.claudeCodeDisconnected)
                SourcePrivacyLine()
            case .failure(let error):
                PlanUsageNote(title: error.title, message: error.message, symbol: "✕")
                    .padding(.top, Tokens.Space.s14)
                Button("Tentar de novo", action: actions.refresh)
                    .buttonStyle(OrbitaButtonStyle(.secondary, height: Tokens.Size.fieldSmall, isCompact: true))
                    .disabled(isBusy)
                    .padding(.top, Tokens.Space.s10)
            case .loading:
                SourceText(text: SourcesPresentation.claudeCodeConnected)
                band {
                    PlanLimitPlaceholder(kind: .session, isPadded: false)
                    PlanLimitPlaceholder(kind: .weekly, isPadded: false)
                }
                freshRow {
                    Text("Lendo o uso…")
                        .font(Tokens.Fonts.caption)
                        .foregroundStyle(Tokens.Colors.textMuted)
                }
                connectedFooter
            case .reading(let usage, let error):
                SourceText(text: SourcesPresentation.claudeCodeConnected)
                if usage.limits.isEmpty {
                    PlanUsageNote(title: PlanUsagePresentation.noLimitsTitle, message: PlanUsagePresentation.noLimitsMessage)
                        .padding(.top, Tokens.Space.s16)
                } else {
                    band {
                        ForEach(usage.limits) { limit in
                            PlanLimitRow(PlanLimitPresentation(limit: limit, now: now, calendar: calendar), isPadded: false)
                        }
                    }
                }
                freshRow {
                    if let error {
                        // Com números, o motivo vai no lugar de "Atualizado há".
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
                    } else {
                        HStack(spacing: Tokens.Space.s6) {
                            Circle().fill(Tokens.Colors.accent).frame(width: Tokens.Size.planDot, height: Tokens.Size.planDot)
                            Text(isBusy ? "Atualizando…" : SourcesPresentation.freshness(state, now: now, calendar: calendar) ?? "")
                                .font(Tokens.Fonts.caption)
                                .foregroundStyle(Tokens.Colors.textMuted)
                        }
                        .accessibilityElement(children: .combine)
                    }
                }
                connectedFooter
            }
            if let notice {
                Text(notice)
                    .font(Tokens.Fonts.caption)
                    .foregroundStyle(Tokens.Colors.danger)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.top, Tokens.Space.s8)
            }
        }
    }

    private func tag(of content: PlanUsagePresentation.Content) -> String? {
        if case .reading(let usage, _) = content { return PlanUsagePresentation.planTag(usage.plan) }
        return nil
    }

    /// Os limites em colunas de três, entre duas linhas finas.
    private func band<Rows: View>(@ViewBuilder _ rows: () -> Rows) -> some View {
        LazyVGrid(
            columns: Array(repeating: GridItem(.flexible(), spacing: Tokens.Space.s24, alignment: .top), count: 3),
            alignment: .leading, spacing: Tokens.Space.s14
        ) {
            rows()
        }
        .padding(.vertical, Tokens.Space.s14)
        .overlay(alignment: .top) { SourceHairline() }
        .overlay(alignment: .bottom) { SourceHairline() }
        .padding(.top, Tokens.Space.s16)
    }

    /// "Atualizado há 1 min · a próxima leitura é às 14:28" (ou o motivo do erro) e "Atualizar agora".
    private func freshRow<Status: View>(@ViewBuilder _ status: () -> Status) -> some View {
        HStack(spacing: Tokens.Space.s8) {
            status()
            Spacer(minLength: Tokens.Space.s12)
            Button("Atualizar agora", action: actions.refresh)
                .buttonStyle(OrbitaButtonStyle(.secondary, height: Tokens.Size.fieldSmall, isCompact: true))
                .disabled(isBusy)
                .orbitaTip("Lê os limites de novo. Não chama nenhum modelo.")
        }
        .padding(.top, Tokens.Space.s12)
    }

    /// As preferências, quem recebe os limites e a frase de privacidade.
    private var connectedFooter: some View {
        VStack(alignment: .leading, spacing: 0) {
            SourcePreferenceRow(title: "Atualizar a cada") {
                SegmentedControl(
                    "Atualizar a cada",
                    options: PlanUsagePreferences.refreshChoices.map { .init($0, SourcesPresentation.interval($0)) },
                    selection: binding(\.refreshSeconds), fillsWidth: false
                )
            }
            SourcePreferenceRow(title: "O anel da barra segue", hint: SourcesPresentation.ringHint) {
                SegmentedControl(
                    "O anel da barra segue",
                    options: PlanRingMetric.allCases.map { .init($0, SourcesPresentation.ringMetric($0)) },
                    selection: binding(\.ringMetric), fillsWidth: false
                )
            }
            SourcePreferenceRow(title: "Porcentagem na barra de menus", showsDivider: false) {
                OrbitaToggle(isOn: binding(\.showsPercent), label: "Porcentagem na barra de menus")
            }
            HStack(spacing: Tokens.Space.s8) {
                Text(routes)
                    .font(Tokens.Fonts.caption)
                    .lineSpacing(Tokens.Space.s3)
                    .foregroundStyle(Tokens.Colors.textTertiary)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: Tokens.Space.s12)
                Button("Abrir o Sistema ›", action: actions.openSystem)
                    .buttonStyle(.plain)
                    .font(Tokens.Fonts.caption)
                    .foregroundStyle(Tokens.Colors.accent)
                    .fixedSize()
                    .orbitaTip("As ligações desta fonte aparecem no Sistema; clique numa para mudar o limite")
                    .accessibilityLabel("Abrir o Sistema")
            }
            .padding(.top, Tokens.Space.s12)
            SourcePrivacyLine()
        }
        .padding(.top, Tokens.Space.s4)
        .disabled(isRequesting)
    }

    /// Cada mudança vai inteira ao Helper; a tela muda quando ele responde.
    private func binding<Value>(_ key: WritableKeyPath<PlanUsagePreferences, Value>) -> Binding<Value> {
        Binding(
            get: { state.preferences[keyPath: key] },
            set: { value in
                var preferences = state.preferences
                preferences[keyPath: key] = value
                actions.preferences(preferences)
            }
        )
    }
}

/// O cartão do WhatsApp em Fontes: só o estado, e o botão que abre a conexão na configuração do
/// agente que escuta. A conexão continua lá.
public struct WhatsAppSourceCard: View {
    private let status: WhatsAppStatus?
    private let listener: String?
    private let openConnection: () -> Void

    /// - Parameters:
    ///   - status: `nil` enquanto o estado não chegou.
    ///   - listener: o planeta do agente que escuta o WhatsApp; sem ele, não há botão.
    public init(status: WhatsAppStatus?, listener: String?, openConnection: @escaping () -> Void = {}) {
        self.status = status
        self.listener = listener
        self.openConnection = openConnection
    }

    public var body: some View {
        SourceCard(
            title: "WhatsApp", isActive: status?.state == .connected, status: SourcesPresentation.whatsappStatus(status)
        ) {
            if let listener {
                Button(SourcesPresentation.whatsappButton(listener: listener), action: openConnection)
                    .buttonStyle(OrbitaButtonStyle(.secondary, height: Tokens.Size.fieldSmall, isCompact: true))
            }
        } content: {
            SourceText(text: SourcesPresentation.whatsappDetail(listener: listener))
        }
    }
}

#if DEBUG
struct Sources_Previews: PreviewProvider {
    static let now = Date()

    static func reading(session: Double, weekly: Double, fable: Double, age: TimeInterval = 60) -> PlanUsage {
        PlanUsage(limits: [
            PlanLimit(id: "session", kind: .session, usedPercent: session, resetsAt: now.addingTimeInterval(2 * 3600 + 14 * 60)),
            PlanLimit(id: "weekly", kind: .weekly, usedPercent: weekly, resetsAt: now.addingTimeInterval(2 * 86_400 + 10 * 3600)),
            PlanLimit(id: "weekly:fable", kind: .weeklyModel("Fable"), usedPercent: fable, resetsAt: now.addingTimeInterval(2 * 86_400 + 10 * 3600)),
        ], plan: "max", fetchedAt: now.addingTimeInterval(-age))
    }

    static let routes = SourcesPresentation.routes([])

    static func card(
        _ state: PlanUsageState, isRequesting: Bool = false, notice: String? = nil, routes: String = routes
    ) -> some View {
        ClaudeCodeSourceCard(state: state, now: now, isRequesting: isRequesting, notice: notice, routes: routes)
            .frame(width: Tokens.Size.modelsColumn - 2 * Tokens.Space.s32)
            .padding(Tokens.Space.s32)
            .background(Tokens.Colors.bg)
            .preferredColorScheme(.dark)
    }

    static func whatsapp(_ state: WhatsAppStatus.State, listener: String? = "Proxima") -> some View {
        WhatsAppSourceCard(status: WhatsAppStatus(state: state), listener: listener)
            .frame(width: Tokens.Size.modelsColumn - 2 * Tokens.Space.s32)
            .padding(Tokens.Space.s32)
            .background(Tokens.Colors.bg)
            .preferredColorScheme(.dark)
    }

    static var previews: some View {
        card(PlanUsageState(isConnected: true, usage: reading(session: 74, weekly: 25, fable: 46), nextReadAt: now.addingTimeInterval(60)))
            .previewDisplayName("Fontes · Claude Code conectado")
        card(.disconnected)
            .previewDisplayName("Fontes · Claude Code desconectado")
        card(PlanUsageState(isConnected: true, usage: reading(session: 93, weekly: 71, fable: 46, age: 24 * 60), error: .network))
            .previewDisplayName("Fontes · Claude Code com erro e números")
        card(PlanUsageState(isConnected: true, error: .credentialsNotFound))
            .previewDisplayName("Fontes · Claude Code sem leitura")
        card(PlanUsageState(isConnected: true, isRefreshing: true))
            .previewDisplayName("Fontes · Claude Code lendo")
        card(PlanUsageState(isConnected: true, usage: reading(session: 74, weekly: 25, fable: 46)), isRequesting: true)
            .previewDisplayName("Fontes · Claude Code atualizando")
        card(PlanUsageState(isConnected: true, usage: PlanUsage(limits: [], plan: "max", fetchedAt: now.addingTimeInterval(-60))))
            .previewDisplayName("Fontes · Claude Code sem limites")
        card(PlanUsageState(isConnected: true, usage: reading(session: 74, weekly: 25, fable: 46)), notice: "O Helper do Órbita não respondeu.")
            .previewDisplayName("Fontes · Claude Code com pedido recusado")
        card(
            PlanUsageState(isConnected: true, usage: reading(session: 74, weekly: 25, fable: 46)),
            routes: SourcesPresentation.routes([.init(planet: "Vigia", threshold: .above90), .init(planet: "Sentinela", threshold: .above70)])
        )
        .previewDisplayName("Fontes · Claude Code ligado a agentes")
        whatsapp(.connected).previewDisplayName("Fontes · WhatsApp conectado")
        whatsapp(.connecting).previewDisplayName("Fontes · WhatsApp conectando")
        whatsapp(.waitingForQR).previewDisplayName("Fontes · WhatsApp esperando o QR")
        whatsapp(.disconnected, listener: nil).previewDisplayName("Fontes · WhatsApp sem agente que escuta")
    }
}
#endif
