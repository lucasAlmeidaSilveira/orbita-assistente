import SwiftUI
import OrbitaCore
import OrbitaDesign

/// O editor de um planeta (fase 9), predefinido ou lançado pelo Lume. À esquerda as seções do
/// manifesto: Planeta, as do WhatsApp com a fonte ligada (`docs/design/proxima.png`), Função
/// (instruções e regras), Privacidade e Apagar. À direita a prévia ao vivo (com o WhatsApp) ou o
/// que muda ao salvar, com Salvar e Descartar.
struct AgentConfigScreen: View {
    @Bindable var model: AgentConfigModel
    var status: AgentStatus = .orbiting
    /// A tela de onde o editor abriu: é para onde o voltar leva.
    var origin: Route = .sistema
    var onBack: () -> Void = {}
    var onLog: () -> Void = {}
    /// O chat do planeta, por cima do editor.
    var onChat: () -> Void = {}
    /// Apagar, depois da confirmação. A casca fecha o editor quando o planeta sai.
    var onDelete: (AgentID) -> Void = { _ in }

    enum Anchor: String, CaseIterable {
        case planeta, ferramentas, conexao, quem, projetos, funcao, privacidade

        var title: String {
            switch self {
            case .planeta: "Planeta"
            case .ferramentas: "Ferramentas"
            case .conexao: "Conexão"
            case .quem: "Quem escutar"
            case .projetos: "Projetos"
            case .funcao: "Função"
            case .privacidade: "Privacidade"
            }
        }

        /// As abas do editor (fase 9, decisão 8): as do WhatsApp só com a fonte ligada no rascunho.
        static func visible(hasWhatsApp: Bool) -> [Anchor] {
            hasWhatsApp ? allCases : [.planeta, .ferramentas, .funcao]
        }

        /// O nome de `--scroll=`; "regras", o de antes da fase 9, leva à Função.
        init?(launchName: String) {
            if launchName == "regras" { self = .funcao } else { self.init(rawValue: launchName) }
        }
    }

    @State private var anchor = Anchor.planeta
    /// O fim da página, o cartão Apagar: `--scroll=fim` rola até ele.
    private static let end = "fim"
    /// O planeta da confirmação de apagar aberta.
    @State private var deleting: AgentManifest?

    var body: some View {
        HStack(spacing: 0) {
            ScrollViewReader { proxy in
                VStack(spacing: 0) {
                    header(proxy)
                    ScrollView {
                        VStack(spacing: Tokens.Space.s16) {
                            PlanetSection(model: model).id(Anchor.planeta)
                            AgentToolsSection(model: model).id(Anchor.ferramentas)
                            if model.hasWhatsApp {
                                ConnectionSection(model: model).id(Anchor.conexao)
                                ListenSection(model: model).id(Anchor.quem)
                                ProjectsSection(model: model).id(Anchor.projetos)
                            }
                            InstructionsSection(model: model).id(Anchor.funcao)
                            RulesSection(model: model)
                            if model.hasWhatsApp {
                                PrivacySection(model: model).id(Anchor.privacidade)
                            }
                            DeleteSection(agent: model.saved, isBusy: model.isSaving) { deleting = model.saved }
                                .id(Self.end)
                        }
                        .padding(.horizontal, Tokens.Space.s32)
                        .padding(.vertical, Tokens.Space.s24)
                    }
                }
                .task {
                    // `--scroll=funcao` ou `--scroll=fim`: capturar as seções de baixo sem clicar.
                    guard let name = LaunchOptions.current.scroll else { return }
                    try? await Task.sleep(for: .milliseconds(300))
                    if name == Self.end {
                        proxy.scrollTo(Self.end, anchor: .bottom)
                    } else if let target = Anchor(launchName: name) {
                        anchor = target
                        proxy.scrollTo(target, anchor: .top)
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)

            Group {
                if model.hasWhatsApp {
                    PreviewAside(model: model)
                } else {
                    ChangesAside(model: model)
                }
            }
            .frame(width: Tokens.Size.previewAside)
            .background(Tokens.Colors.bgChrome)
            .overlay(alignment: .leading) { Hairline(axis: .vertical) }
        }
        .background(Tokens.Colors.bg)
        .task { model.start() }
        .onDisappear { model.stop() }
        .confirmsPlanetDeletion($deleting) { onDelete($0.id) }
    }

    private func header(_ proxy: ScrollViewProxy) -> some View {
        let agent = model.saved
        return VStack(alignment: .leading, spacing: Tokens.Space.s16) {
            Button(action: onBack) {
                HStack(spacing: Tokens.Space.s6) {
                    Image(systemName: "chevron.left").font(Tokens.Fonts.iconArrow)
                    Text(origin.title).font(Tokens.Fonts.caption)
                }
                .foregroundStyle(Tokens.Colors.textTertiary)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(origin.backLabel)

            HStack(spacing: Tokens.Space.s16) {
                PlanetSphere(orbit: agent.orbit, status: model.isEnabled ? .orbiting : .eclipse, size: Tokens.Size.planetConfig)
                VStack(alignment: .leading, spacing: Tokens.Space.s4) {
                    HStack(alignment: .firstTextBaseline, spacing: Tokens.Space.s10) {
                        Text(agent.planet)
                            .font(Tokens.Fonts.configName)
                            .accessibilityAddTraits(.isHeader)
                        if agent.isNative { HUDLabel("Predefinido", tracking: Tokens.Tracking.legend) }
                    }
                    Text("\(agent.role) · Órbita \(agent.orbit.displayName) · \(agent.model.displayName)".uppercased())
                        .font(Tokens.Fonts.mono11)
                        .tracking(Tokens.Tracking.status)
                        .foregroundStyle(Tokens.Colors.accent)
                        .lineLimit(1)
                }
                Spacer(minLength: Tokens.Space.s16)
                Button("Conversar", action: onChat)
                    .buttonStyle(.orbita(.secondary, height: Tokens.Size.buttonBar))
                    .orbitaTip("Conversar com \(agent.planet): o que está gravado vale, não o rascunho")
                    .accessibilityLabel("Conversar com \(agent.planet)")
                Text(model.isEnabled ? "Em órbita" : "Em eclipse")
                    .font(Tokens.Fonts.body)
                    .foregroundStyle(Tokens.Colors.textTertiary)
                OrbitaToggle(
                    isOn: Binding(get: { model.isEnabled }, set: { value in Task { await model.setEnabled(value) } }),
                    label: model.isEnabled ? "\(agent.planet) em órbita (ativo)" : "\(agent.planet) em eclipse (pausado)"
                )
            }

            // Com as abas do WhatsApp, a linha pode não caber: rola de lado. As abas se identificam
            // pelo nome, não pelo `Anchor`: com o mesmo id, o `scrollTo` acharia a aba nesta linha
            // e rolaria ela em vez das seções.
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: Tokens.Space.s24) {
                    ForEach(Anchor.visible(hasWhatsApp: model.hasWhatsApp), id: \.rawValue) { item in
                        SectionTab(title: item.title, isSelected: anchor == item) {
                            anchor = item
                            proxy.scrollTo(item, anchor: .top)
                        }
                    }
                    SectionTab(title: "Log de decisões", isSelected: false, action: onLog)
                }
            }
        }
        .padding(.horizontal, Tokens.Space.s32)
        .padding(.top, Tokens.Space.s20)
        .overlay(alignment: .bottom) { Hairline(axis: .horizontal) }
    }
}

private struct SectionTab: View {
    let title: String
    let isSelected: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(isSelected ? Tokens.Fonts.bodyMedium : Tokens.Fonts.body)
                .foregroundStyle(isSelected ? Tokens.Colors.textPrimary : Tokens.Colors.textTertiary)
                .frame(height: Tokens.Size.sectionTab)
                .overlay(alignment: .bottom) {
                    Rectangle()
                        .fill(isSelected ? Tokens.Colors.accent : .clear)
                        .frame(height: Tokens.Size.tabUnderline)
                }
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

/// Cartão de seção: título, explicação e o conteúdo.
struct ConfigSection<Content: View>: View {
    let title: String
    var subtitle: String?
    @ViewBuilder var content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: Tokens.Space.s14) {
            VStack(alignment: .leading, spacing: Tokens.Space.s4) {
                Text(title).font(Tokens.Fonts.sectionTitle).accessibilityAddTraits(.isHeader)
                if let subtitle {
                    Text(subtitle)
                        .font(Tokens.Fonts.body)
                        .foregroundStyle(Tokens.Colors.textTertiary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            content
        }
        .padding(Tokens.Space.s20)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Tokens.Colors.surface, in: RoundedRectangle(cornerRadius: Tokens.Radius.section))
        .overlay(RoundedRectangle(cornerRadius: Tokens.Radius.section).strokeBorder(Tokens.Colors.borderSubtle, lineWidth: Tokens.Stroke.hairline))
    }
}

// MARK: Planeta

/// Quem o planeta é, quando age, o que recebe e lê, o que produz, a autonomia e o modelo, e as
/// ligações gravadas (fase 9). Tudo vai para o rascunho e vale ao salvar.
private struct PlanetSection: View {
    @Bindable var model: AgentConfigModel

    var body: some View {
        ConfigSection(title: "Planeta", subtitle: "Quem ele é, quando age, o que recebe e o que produz. Tudo vale ao salvar.") {
            VStack(alignment: .leading, spacing: Tokens.Space.s12) {
                HStack(alignment: .top, spacing: Tokens.Space.s12) {
                    LabeledField(label: "Nome", text: $model.planet, prompt: "Ex.: Vesta")
                    LabeledField(label: "Função", text: $model.role, prompt: "Ex.: organizador")
                }
                LabeledField(label: "Resumo", text: $model.summary, prompt: "O que ele faz, em uma frase")
                LabeledField(label: "Sentido do nome", text: $model.planetMeaning, prompt: "De onde vem o nome")
                Text("Renomear não muda o histórico: o log, as tarefas e as ligações seguem o planeta.")
                    .font(Tokens.Fonts.caption)
                    .foregroundStyle(Tokens.Colors.textMuted)
                    .fixedSize(horizontal: false, vertical: true)
            }

            group("Órbita") {
                SegmentedControl(
                    "Órbita", options: Orbit.allCases.map { .init($0, $0.displayName) },
                    selection: $model.orbit, fillsWidth: false
                )
            }
            group("Quando age") { TriggerEditor(model: model) }
            group("Recebe de") { sources }
            group("Produz") { outputs }
            group("Pode ler") { reads }
            HStack(alignment: .top, spacing: Tokens.Space.s16) {
                group("Autonomia") {
                    SegmentedControl("Autonomia", options: Autonomy.allCases.map { .init($0, $0.displayName) }, selection: $model.autonomy)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                modelMenu
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.top, Tokens.Space.s6)
            }
            group("Ligações") { links }
        }
    }

    private func group<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: Tokens.Space.s8) {
            HUDLabel(title).accessibilityAddTraits(.isHeader)
            content()
        }
        .padding(.top, Tokens.Space.s6)
    }

    private var sources: some View {
        VStack(alignment: .leading, spacing: 0) {
            OptionRow(
                title: "WhatsApp",
                detail: "As mensagens das conversas que você escolher. Traz as seções Conexão, Quem escutar, Projetos e Privacidade.",
                isOn: model.hasSource(.whatsapp)
            ) { model.setSource(.whatsapp, !model.hasSource(.whatsapp)) }
            OptionRow(
                title: "Claude Code",
                detail: "O consumo do plano quando passa de um limite. Com ele, o gatilho fica em Nova métrica.",
                isOn: model.hasSource(.claudeCode)
            ) { model.setSource(.claudeCode, !model.hasSource(.claudeCode)) }
        }
    }

    private var outputs: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(AgentConfigModel.offeredOutputs, id: \.self) { kind in
                OptionRow(
                    title: kind.choiceName,
                    detail: kind.requiredPermission.map { "Liga junto a permissão “\($0.displayName)”." } ?? "",
                    isOn: model.hasOutput(kind)
                ) { model.setOutput(kind, !model.hasOutput(kind)) }
            }
            let others = model.draft.outputs.subtracting(AgentConfigModel.offeredOutputs)
            if !others.isEmpty {
                Text("Também produz \(TrajectoryRules.list(others)), que o editor não muda.")
                    .font(Tokens.Fonts.caption)
                    .foregroundStyle(Tokens.Colors.textMuted)
                    .padding(.top, Tokens.Space.s6)
            }
        }
    }

    private var reads: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(AgentConfigModel.readPermissions, id: \.self) { permission in
                OptionRow(
                    title: permission.displayName,
                    detail: Self.readDetail(permission, isLocked: model.isLocked(permission)),
                    isOn: model.hasPermission(permission),
                    isLocked: model.isLocked(permission)
                ) { model.setPermission(permission, !model.hasPermission(permission)) }
            }
        }
    }

    /// O que cada leitura põe no prompt, como o runtime confere.
    static func readDetail(_ permission: Permission, isLocked: Bool) -> String {
        switch permission {
        case .readMessages where isLocked: "Presa enquanto a fonte WhatsApp estiver ligada."
        case .readMessages: "A mensagem de onde vem o evento entra no prompt, fora as conversas em Nunca ler."
        case .readRepository: "Num prompt de código, a pasta do projeto e o CLAUDE.md entram no contexto."
        default: ""
        }
    }

    /// O cartão Modelo (decisão 10): o mesmo menu do inspetor, mas no rascunho, valendo ao salvar.
    private var modelMenu: some View {
        let agent = model.draft
        let warning = model.accessWarning
        return OrbitaMenu {
            ModelChoices.entries(current: agent.model, choices: model.modelChoices, warning: warning, header: "Modelo") { model.setModel($0) }
            OrbitaMenuEntry.header("Esforço")
            EffortChoices.entries(agent: agent) { model.setEffort($0) }
        } label: { isOpen in
            FieldCard("Modelo", value: agent.model.displayName, detail: agent.effortLine, showsMenuIndicator: true, isOpen: isOpen)
        }
        .orbitaTip("Modelo e esforço de raciocínio. Vale ao salvar.")
        .accessibilityLabel("Modelo de \(agent.planet)")
        .accessibilityValue(
            [agent.model.displayName, "esforço \(agent.spokenEffort.lowercased())", warning?.lowercased()]
                .compactMap { $0 }.joined(separator: ", ")
        )
    }

    private var links: some View {
        VStack(alignment: .leading, spacing: Tokens.Space.s6) {
            if model.currentLinks.isEmpty {
                Text("Nenhuma ligação.").font(Tokens.Fonts.body).foregroundStyle(Tokens.Colors.textTertiary)
            }
            ForEach(Array(model.currentLinks.enumerated()), id: \.offset) { _, line in
                Text(line).font(Tokens.Fonts.body).foregroundStyle(Tokens.Colors.textSecondary)
            }
            Text("As ligações mudam no Sistema: arraste um planeta até outro para ligar, ou clique numa ligação para mudar ou remover. Ao salvar, a que não valer mais com o manifesto novo sai, e o aviso vem antes, junto do Salvar.")
                .font(Tokens.Fonts.caption)
                .foregroundStyle(Tokens.Colors.textMuted)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

/// "Quando age" (fase 9, decisão 6): Evento, Agenda, Intervalo ou Manual.
private struct TriggerEditor: View {
    @Bindable var model: AgentConfigModel

    var body: some View {
        VStack(alignment: .leading, spacing: Tokens.Space.s10) {
            SegmentedControl(
                "Quando age",
                options: [.init(.event, "Evento"), .init(.schedule, "Agenda"), .init(.interval, "Intervalo"), .init(.manual, "Manual")],
                selection: $model.triggerKind, fillsWidth: false
            )
            .disabled(model.isTriggerLocked)

            switch model.triggerKind {
            case .event:
                FlowLayout {
                    ForEach(AgentConfigModel.eventKinds, id: \.self) { kind in
                        ChoiceChip(Trigger.event(kind).displayName, isSelected: model.draft.trigger == .event(kind), showsCheck: true) {
                            model.setTrigger(.event(kind))
                        }
                        .disabled(model.isTriggerLocked)
                    }
                }
            case .schedule:
                HStack(alignment: .bottom, spacing: Tokens.Space.s12) {
                    LabeledField(label: "Cron", text: $model.cron, prompt: "0 18 * * 5")
                        .frame(width: Tokens.Size.cronField)
                    Text(model.draft.trigger.displayName)
                        .font(Tokens.Fonts.body)
                        .foregroundStyle(Tokens.Colors.textSecondary)
                        .frame(height: Tokens.Size.buttonBar)
                }
                note("Cinco campos: minuto, hora, dia do mês, mês e dia da semana. “0 18 * * 5” é sexta às 18:00.")
            case .interval:
                HStack(spacing: Tokens.Space.s8) {
                    Text("A cada").font(Tokens.Fonts.body).foregroundStyle(Tokens.Colors.textTertiary)
                    TextField("Segundos", value: $model.intervalSeconds, format: .number)
                        .textFieldStyle(.plain)
                        .font(Tokens.Fonts.body)
                        .multilineTextAlignment(.trailing)
                        .padding(.horizontal, Tokens.Space.s10)
                        .frame(width: Tokens.Size.secondsField, height: Tokens.Size.buttonBar)
                        .background(Tokens.Colors.surfaceRaised, in: RoundedRectangle(cornerRadius: Tokens.Radius.small))
                        .overlay(RoundedRectangle(cornerRadius: Tokens.Radius.small).strokeBorder(Tokens.Colors.border, lineWidth: Tokens.Stroke.hairline))
                        .accessibilityLabel("Intervalo em segundos")
                    Text("segundos · \(model.draft.trigger.displayName)").font(Tokens.Fonts.body).foregroundStyle(Tokens.Colors.textTertiary)
                }
                note("No mínimo 10 segundos.")
            case .manual:
                note("Nada dispara este planeta sozinho.")
            }
            if model.isTriggerLocked {
                note("A fonte Claude Code só entrega métricas: o gatilho fica em Nova métrica.")
            }
        }
    }

    private func note(_ text: String) -> some View {
        Text(text)
            .font(Tokens.Fonts.caption)
            .foregroundStyle(Tokens.Colors.textMuted)
            .fixedSize(horizontal: false, vertical: true)
    }
}

/// Uma opção do editor do planeta: a caixa, o nome e o que ela faz. Presa, não muda e diz por quê.
struct OptionRow: View {
    let title: String
    let detail: String
    let isOn: Bool
    var isLocked = false
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(alignment: .top, spacing: Tokens.Space.s10) {
                Checkbox(isOn: isOn).padding(.top, Tokens.Space.s2)
                VStack(alignment: .leading, spacing: Tokens.Space.s2) {
                    Text(title).font(Tokens.Fonts.body).foregroundStyle(Tokens.Colors.textPrimary)
                    if !detail.isEmpty {
                        Text(detail)
                            .font(Tokens.Fonts.caption)
                            .foregroundStyle(Tokens.Colors.textMuted)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                Spacer(minLength: 0)
            }
            .padding(.vertical, Tokens.Space.s6)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(isLocked)
        .opacity(isLocked ? Tokens.Opacity.disabled : 1)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(title)
        .accessibilityValue(isOn ? "ligado" : "desligado")
        .accessibilityHint(detail)
        .accessibilityAddTraits(isOn ? [.isButton, .isSelected] : .isButton)
    }
}

// MARK: Conexão

private struct ConnectionSection: View {
    let model: AgentConfigModel

    var body: some View {
        ConfigSection(title: "Conexão", subtitle: "Como o \(model.saved.planet) lê o seu WhatsApp.") {
            HStack(alignment: .center, spacing: Tokens.Space.s14) {
                if model.status.state == .waitingForQR, let code = model.status.qrCode {
                    QRCodeView(code)
                } else {
                    Circle()
                        .fill(dotColor)
                        .frame(width: Tokens.Size.statusDot, height: Tokens.Size.statusDot)
                        .shadow(
                            color: dotColor.opacity(model.status.state == .connected ? Tokens.Glow.planet.opacity : 0),
                            radius: Tokens.Space.s4
                        )
                        .accessibilityHidden(true)
                }
                VStack(alignment: .leading, spacing: Tokens.Space.s2) {
                    Text(title).font(Tokens.Fonts.bodyLargeMedium)
                    Text(detail)
                        .font(Tokens.Fonts.caption)
                        .foregroundStyle(Tokens.Colors.textMuted)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .accessibilityElement(children: .combine)
                buttons
            }
            .padding(.horizontal, Tokens.Space.s16)
            .padding(.vertical, Tokens.Space.s14)
            .background(Tokens.Colors.surfaceRaised, in: RoundedRectangle(cornerRadius: Tokens.Radius.panel))
            .overlay(RoundedRectangle(cornerRadius: Tokens.Radius.panel).strokeBorder(Tokens.Colors.cardBorder, lineWidth: Tokens.Stroke.hairline))

            if let message = model.connectionMessage {
                Text(message)
                    .font(Tokens.Fonts.caption)
                    .foregroundStyle(Tokens.Colors.danger)
                    .fixedSize(horizontal: false, vertical: true)
            }

            HStack(alignment: .firstTextBaseline, spacing: Tokens.Space.s8) {
                Image(systemName: "exclamationmark.triangle").font(Tokens.Fonts.caption)
                Text("Conexão não oficial. \(model.saved.planet) nunca envia mensagens, mas o WhatsApp pode restringir números que usam clientes de terceiros.")
                    .font(Tokens.Fonts.caption)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .foregroundStyle(Tokens.Colors.warningText)
        }
    }

    @ViewBuilder private var buttons: some View {
        switch model.status.state {
        case .connected:
            Button("Reconectar") { Task { await model.connect() } }
                .buttonStyle(.orbita(.secondary, height: Tokens.Size.buttonBar))
            Button("Desconectar") { Task { await model.disconnect() } }
                .buttonStyle(.orbita(.secondary, height: Tokens.Size.buttonBar))
                .orbitaTip("Desvincula o dispositivo e apaga a sessão e as mensagens lidas")
        case .waitingForQR, .connecting:
            // Reconectando uma sessão que já existe, o botão diz o que faz: desconectar apaga tudo.
            Button(model.status.me == nil ? "Cancelar" : "Desconectar") { Task { await model.disconnect() } }
                .buttonStyle(.orbita(.secondary, height: Tokens.Size.buttonBar))
                .orbitaTip("Desvincula o dispositivo e apaga a sessão e as mensagens lidas")
        case .disconnected:
            Button(model.isConnecting ? "Conectando…" : "Conectar") { Task { await model.connect() } }
                .buttonStyle(.orbita(.primary, height: Tokens.Size.buttonBar))
                .disabled(model.isConnecting)
        }
    }

    private var dotColor: Color {
        switch model.status.state {
        case .connected: Tokens.Colors.success
        case .connecting, .waitingForQR: Tokens.Colors.attention
        case .disconnected: Tokens.Colors.textMuted
        }
    }

    private var title: String {
        switch model.status.state {
        case .connected: "Conectado como dispositivo vinculado"
        case .connecting: "Conectando…"
        case .waitingForQR: "Aponte o WhatsApp do celular para o código"
        case .disconnected: "Desconectado"
        }
    }

    private var detail: String {
        switch model.status.state {
        case .connected:
            var parts: [String] = []
            if let number = model.maskedNumber { parts.append(number) }
            parts.append("somente leitura")
            if let sync = model.status.lastSyncAt {
                parts.append("sincronizado \(AgentConfigModel.elapsed(since: sync))")
            }
            return parts.joined(separator: " · ")
        case .connecting:
            return "Abrindo a sessão guardada neste Mac."
        case .waitingForQR:
            return "No celular: WhatsApp → Dispositivos conectados → Conectar dispositivo. O código se renova sozinho."
        case .disconnected:
            return "Conecte para o \(model.saved.planet) ler as conversas que você escolher. Ele entra como dispositivo vinculado, somente leitura."
        }
    }
}

// MARK: Quem escutar

private struct ListenSection: View {
    @Bindable var model: AgentConfigModel

    var body: some View {
        ConfigSection(
            title: "Quem escutar",
            subtitle: "Só as conversas ligadas aqui são analisadas. Em grupos, escolha se ouve todos ou só algumas pessoas."
        ) {
            HStack(spacing: Tokens.Space.s12) {
                SegmentedControl(
                    "Filtrar lista",
                    options: [
                        .init(AgentConfigModel.ListTab.listening, "Escutando · \(model.listeningCount)"),
                        .init(.people, "Pessoas"), .init(.groups, "Grupos"), .init(.blocked, "Bloqueados"),
                    ],
                    selection: $model.tab, fillsWidth: false
                )
                SearchField(text: $model.search, prompt: "Buscar contato ou grupo", height: Tokens.Size.field)
            }

            let contacts = model.contacts
            VStack(spacing: 0) {
                if contacts.isEmpty {
                    Text(emptyText)
                        .font(Tokens.Fonts.caption)
                        .foregroundStyle(Tokens.Colors.textMuted)
                        .frame(maxWidth: .infinity, minHeight: Tokens.Size.contactRow, alignment: .leading)
                        .overlay(alignment: .top) { RowDivider() }
                }
                ForEach(contacts) { contact in
                    ContactRow(model: model, contact: contact)
                }
            }

            if let suggestion = model.suggestion {
                ListenSuggestionCard(suggestion: suggestion, accept: model.acceptSuggestion, dismiss: model.dismissSuggestion)
            }
        }
    }

    private var emptyText: String {
        if model.status.state != .connected, model.tab == .people || model.tab == .groups {
            return "Conecte o WhatsApp para listar as conversas."
        }
        if !model.search.isEmpty { return "Nada encontrado para “\(model.search)”." }
        switch model.tab {
        case .listening: return "Nenhuma conversa ligada ainda. Escolha em Pessoas ou Grupos."
        case .people: return "Nenhuma conversa com pessoas."
        case .groups: return "Nenhum grupo."
        case .blocked: return "Ninguém bloqueado."
        }
    }
}

/// "Lume sugere: escutar Fulano", no fim de "Quem escutar". Quem decide é você: "Escutar" liga
/// a conversa como o toggle da lista, e "Agora não" guarda a sugestão por 7 dias.
struct ListenSuggestionCard: View {
    let suggestion: ListenSuggestion
    let accept: () -> Void
    let dismiss: () -> Void

    var body: some View {
        HStack(spacing: Tokens.Space.s12) {
            LumeStar(size: Tokens.Size.suggestionStar).accessibilityHidden(true)
            (Text("Lume sugere: ").font(Tokens.Fonts.bodySemibold).foregroundStyle(Tokens.Colors.lumeTitle)
                + Text(suggestion.text).font(Tokens.Fonts.body).foregroundStyle(Tokens.Colors.textPrimary))
                .lineSpacing(Tokens.Space.s2)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
            Button("Escutar \(suggestion.shortName)", action: accept)
                .buttonStyle(OrbitaButtonStyle(.attention, height: Tokens.Size.suggestionButton, isCompact: true))
                .accessibilityLabel("Escutar \(suggestion.name)")
            Button(action: dismiss) {
                Text("Agora não")
                    .font(Tokens.Fonts.caption)
                    .foregroundStyle(Tokens.Colors.textTertiary)
                    .padding(.horizontal, Tokens.Space.s10)
                    .frame(height: Tokens.Size.suggestionButton)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityHint("Guarda a sugestão por 7 dias")
        }
        .padding(.horizontal, Tokens.Space.s14)
        .padding(.vertical, Tokens.Space.s12)
        .background(Tokens.Colors.attentionCard, in: RoundedRectangle(cornerRadius: Tokens.Radius.panel))
        .overlay(
            RoundedRectangle(cornerRadius: Tokens.Radius.panel)
                .strokeBorder(Tokens.Colors.attentionBorder, style: StrokeStyle(lineWidth: Tokens.Stroke.hairline, dash: Tokens.Stroke.cardDash))
        )
    }
}

struct ListenSuggestionCard_Previews: PreviewProvider {
    static var previews: some View {
        VStack(spacing: Tokens.Space.s12) {
            ListenSuggestionCard(
                suggestion: ListenSuggestion(contact: "5511900000004@s.whatsapp.net", name: "Carlos (fornecedor)", project: "Loja"),
                accept: {}, dismiss: {}
            )
            ListenSuggestionCard(
                suggestion: ListenSuggestion(
                    contact: "5511900000009@s.whatsapp.net", name: "Maria Clara de Albuquerque Souza",
                    project: "Reforma do escritório da Avenida Paulista"
                ),
                accept: {}, dismiss: {}
            )
        }
        .padding(Tokens.Space.s24)
        .frame(width: Tokens.Size.windowDefault.width - Tokens.Size.sidebar - Tokens.Size.fieldEditor)
        .background(Tokens.Colors.bg)
        .preferredColorScheme(.dark)
        .previewDisplayName("Lume sugere · nome curto e nome longo")
    }
}

struct RowDivider: View {
    var body: some View {
        Rectangle().fill(Tokens.Colors.rowDivider).frame(height: Tokens.Stroke.hairline).accessibilityHidden(true)
    }
}

struct SearchField: View {
    @Binding var text: String
    let prompt: String
    var height: CGFloat = Tokens.Size.buttonBar
    var font = Tokens.Fonts.body

    var body: some View {
        HStack(spacing: Tokens.Space.s8) {
            Image(systemName: "magnifyingglass").font(Tokens.Fonts.iconSearch).foregroundStyle(Tokens.Colors.textMuted)
            PromptField(prompt, text: $text, prompt: prompt, font: font)
        }
        .padding(.horizontal, Tokens.Space.s12)
        .frame(height: height)
        .background(Tokens.Colors.surfaceRaised, in: RoundedRectangle(cornerRadius: Tokens.Radius.control))
        .overlay(RoundedRectangle(cornerRadius: Tokens.Radius.control).strokeBorder(Tokens.Colors.border, lineWidth: Tokens.Stroke.hairline))
    }
}

/// Botão pequeno de menu: "Tudo ⌄", "7 dias ⌄".
/// O gatilho pequeno de um `OrbitaMenu`: o valor e a seta; aberto, a borda e a seta acendem em ciano.
struct MenuLabel: View {
    let title: String
    var isOpen = false

    var body: some View {
        HStack(spacing: Tokens.Space.s6) {
            Text(title).font(Tokens.Fonts.caption).lineLimit(1)
            Image(systemName: "chevron.down")
                .font(Tokens.Fonts.iconClose)
                .foregroundStyle(isOpen ? Tokens.Colors.accent : Tokens.Colors.textSecondary)
        }
        .foregroundStyle(Tokens.Colors.textSecondary)
        .padding(.horizontal, Tokens.Space.s10)
        .frame(height: Tokens.Size.chip)
        .background(Tokens.Colors.surfaceRaised, in: RoundedRectangle(cornerRadius: Tokens.Radius.small))
        .overlay(RoundedRectangle(cornerRadius: Tokens.Radius.small).strokeBorder(isOpen ? Tokens.Colors.accent : Tokens.Colors.border, lineWidth: Tokens.Stroke.hairline))
        .contentShape(RoundedRectangle(cornerRadius: Tokens.Radius.small))
    }
}

private struct ContactRow: View {
    let model: AgentConfigModel
    let contact: AgentConfigModel.Contact

    var body: some View {
        let isBlocked = model.isBlocked(contact.id)
        let isListening = model.isListening(contact.id)
        HStack(spacing: Tokens.Space.s12) {
            ContactAvatar(name: contact.name, isGroup: contact.isGroup, seed: contact.id, isMuted: isBlocked)
            VStack(alignment: .leading, spacing: Tokens.Space.s2) {
                Text(contact.name)
                    .font(Tokens.Fonts.bodyLargeMedium)
                    .foregroundStyle(isBlocked ? Tokens.Colors.textTertiary : Tokens.Colors.textPrimary)
                    .lineLimit(1)
                Text(subtitle(isBlocked: isBlocked, isListening: isListening))
                    .font(Tokens.Fonts.caption)
                    .foregroundStyle(Tokens.Colors.textMuted)
                    .lineLimit(1)
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            HStack(spacing: Tokens.Space.s10) {
                if isBlocked {
                    Label("Nunca ler", systemImage: "nosign")
                        .font(Tokens.Fonts.caption)
                        .foregroundStyle(Tokens.Colors.textMuted)
                    Button("Desbloquear") { model.setBlocked(contact.id, false) }
                        .buttonStyle(.orbita(.secondary, height: Tokens.Size.chip))
                } else {
                    if contact.isGroup, isListening {
                        OrbitaMenu {
                            SendersPicker.entries(model: model, group: contact)
                        } label: { isOpen in
                            MenuLabel(title: model.sendersLabel(of: contact.id), isOpen: isOpen)
                        }
                        .fixedSize()
                        .accessibilityLabel("Quem ouvir em \(contact.name): \(model.sendersLabel(of: contact.id))")
                    }
                    if let project = model.project(of: contact.id) { ProjectPill(project.name) }
                    OrbitaToggle(
                        isOn: Binding(get: { isListening }, set: { model.setListening(contact.id, $0) }),
                        label: "Escutar \(contact.name)"
                    )
                }
            }
        }
        .padding(.horizontal, Tokens.Space.s4)
        .frame(minHeight: Tokens.Size.contactRow)
        .overlay(alignment: .top) { RowDivider() }
        .contextMenu {
            if isBlocked {
                Button("Desbloquear") { model.setBlocked(contact.id, false) }
            } else {
                Button("Nunca ler esta conversa") { model.setBlocked(contact.id, true) }
            }
        }
    }

    private func subtitle(isBlocked: Bool, isListening: Bool) -> String {
        let kind = contact.isGroup ? "Grupo" : "Pessoa"
        if isBlocked { return "\(kind) · bloqueado por você" }
        if contact.isGroup {
            var parts = [kind]
            if let count = contact.participantCount { parts.append("\(count) pessoas") }
            if isListening { parts.append("ouvir:") }
            return parts.joined(separator: " · ")
        }
        if let last = contact.lastMessageAt {
            return "\(kind) · última mensagem \(DayLabel.text(for: last, relativeTo: Date()) == "hoje" ? DayLabel.time(last) : DayLabel.text(for: last, relativeTo: Date()))"
        }
        return kind
    }
}

/// Escolha de quem ouvir dentro de um grupo: todos, ou só as pessoas marcadas. O menu fica
/// aberto enquanto se marca: cada clique liga ou desliga uma pessoa.
enum SendersPicker {
    @MainActor
    static func entries(model: AgentConfigModel, group: AgentConfigModel.Contact) -> [OrbitaMenuEntry] {
        let chosen = Set(model.senders(of: group.id) ?? [])
        var entries: [OrbitaMenuEntry] = [
            .header("Ouvir em \(group.name)"),
            .item("Tudo", detail: "Toda mensagem do grupo", isChecked: chosen.isEmpty, keepsOpen: true) {
                model.setSenders(of: group.id, nil)
            },
            .divider,
            .header("Ou só estas pessoas"),
        ]
        let people = model.candidates(for: group.id)
        if people.isEmpty {
            entries.append(.note("Nenhuma conversa direta conhecida ainda."))
        }
        entries += people.map { person in
            .item(person.name, isChecked: chosen.contains(person.id), keepsOpen: true) {
                model.toggleSender(person.id, in: group.id)
            }
        }
        return entries
    }
}

struct CheckRow: View {
    let title: String
    let isOn: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: Tokens.Space.s10) {
                Checkbox(isOn: isOn)
                Text(title).font(Tokens.Fonts.body).foregroundStyle(Tokens.Colors.textPrimary).lineLimit(1)
                Spacer(minLength: 0)
            }
            .frame(height: Tokens.Size.buttonBar)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isOn ? .isSelected : [])
    }
}

struct Checkbox: View {
    let isOn: Bool

    var body: some View {
        RoundedRectangle(cornerRadius: Tokens.Radius.checkbox)
            .fill(isOn ? Tokens.Colors.accent : .clear)
            .overlay(
                RoundedRectangle(cornerRadius: Tokens.Radius.checkbox)
                    .strokeBorder(isOn ? Tokens.Colors.accent : Tokens.Colors.borderDashed, lineWidth: Tokens.Stroke.checkbox)
            )
            .overlay {
                if isOn { Image(systemName: "checkmark").font(Tokens.Fonts.iconClose).foregroundStyle(Tokens.Colors.onAccent) }
            }
            .frame(width: Tokens.Size.checkbox, height: Tokens.Size.checkbox)
            .accessibilityHidden(true)
    }
}

// MARK: Projetos

private struct ProjectsSection: View {
    let model: AgentConfigModel
    /// O projeto aberto no editor: um dos gravados ou um novo, ainda fora da lista.
    @State private var editing: Project?

    private let columns = Array(repeating: GridItem(.flexible(), spacing: Tokens.Space.s12, alignment: .top), count: 3)

    var body: some View {
        ConfigSection(
            title: "Projetos",
            subtitle: "\(model.saved.planet) classifica cada tarefa no projeto certo pelas pessoas e pelos sinais da conversa."
        ) {
            LazyVGrid(columns: columns, spacing: Tokens.Space.s12) {
                ForEach(model.projects) { project in
                    Button { editing = project } label: { ProjectCard(project: project, people: project.people.map { model.name(of: $0) }) }
                        .buttonStyle(.plain)
                        .accessibilityHint("Editar projeto")
                }
                Button { editing = Project(name: "") } label: {
                    VStack(spacing: Tokens.Space.s6) {
                        Image(systemName: "plus").font(Tokens.Fonts.iconBar)
                        Text("Novo projeto").font(Tokens.Fonts.bodyMedium)
                    }
                    .foregroundStyle(Tokens.Colors.accent)
                    .frame(maxWidth: .infinity, minHeight: Tokens.Size.projectCard)
                    .overlay(
                        RoundedRectangle(cornerRadius: Tokens.Radius.panel)
                            .strokeBorder(Tokens.Colors.borderDashed, style: StrokeStyle(lineWidth: Tokens.Stroke.hairline, dash: Tokens.Stroke.cardDash))
                    )
                    .contentShape(RoundedRectangle(cornerRadius: Tokens.Radius.panel))
                }
                .buttonStyle(.plain)
            }
            Text("Mensagens que não combinam com nenhum projeto viram tarefa na \(Text("Caixa geral").fontWeight(.medium).foregroundStyle(Tokens.Colors.textSecondary)).")
                .font(Tokens.Fonts.caption)
                .foregroundStyle(Tokens.Colors.textMuted)
        }
        // Folha, não popover: o popover fecha no clique do painel de "Escolher pasta…" e leva
        // junto o nome e a pasta digitados.
        .sheet(item: $editing) { project in
            ProjectEditor(model: model, project: project) { editing = nil }
        }
    }
}

private struct ProjectCard: View {
    let project: Project
    let people: [String]

    var body: some View {
        VStack(alignment: .leading, spacing: Tokens.Space.s10) {
            HStack(spacing: Tokens.Space.s8) {
                Circle().fill(Tokens.Colors.orbitProjetos).frame(width: Tokens.Size.statusDot, height: Tokens.Size.statusDot)
                Text(project.name).font(Tokens.Fonts.bodyLargeSemibold).lineLimit(1)
            }
            field("Pessoas", people.isEmpty ? "ninguém ainda" : people.joined(separator: ", "))
            field("Sinais", project.signals.isEmpty ? "nenhum ainda" : project.signals.joined(separator: ", "))
        }
        .padding(Tokens.Space.s14)
        .frame(maxWidth: .infinity, minHeight: Tokens.Size.projectCard, alignment: .topLeading)
        .background(Tokens.Colors.projectBg, in: RoundedRectangle(cornerRadius: Tokens.Radius.panel))
        .overlay(RoundedRectangle(cornerRadius: Tokens.Radius.panel).strokeBorder(Tokens.Colors.projectBorder, lineWidth: Tokens.Stroke.hairline))
        .contentShape(RoundedRectangle(cornerRadius: Tokens.Radius.panel))
        .accessibilityElement(children: .combine)
    }

    private func field(_ label: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: Tokens.Space.s4) {
            HUDLabel(label)
            Text(value)
                .font(Tokens.Fonts.caption)
                .foregroundStyle(Tokens.Colors.textSecondary)
                .lineLimit(1)
                .orbitaTip(value)
        }
    }
}

private struct ProjectEditor: View {
    let model: AgentConfigModel
    let close: () -> Void
    @State private var draft: Project
    @State private var signals: String
    @State private var path: String
    @State private var stack: String
    private let isNew: Bool

    init(model: AgentConfigModel, project: Project, close: @escaping () -> Void) {
        self.model = model
        self.close = close
        self._draft = State(initialValue: project)
        self._signals = State(initialValue: project.signals.joined(separator: ", "))
        self._path = State(initialValue: project.repositoryPath ?? "")
        self._stack = State(initialValue: project.stack ?? "")
        self.isNew = !model.projects.contains { $0.id == project.id }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Tokens.Space.s12) {
            HUDLabel(isNew ? "Novo projeto" : "Editar projeto").accessibilityAddTraits(.isHeader)
            LabeledField(label: "Nome", text: $draft.name, prompt: "Ex.: Loja")
            LabeledField(label: "Sinais (separados por vírgula)", text: $signals, prompt: "pedido, orçamento, entrega")
            RepositoryFields(path: $path, stack: $stack)
            Text("Pessoas e grupos do projeto").font(Tokens.Fonts.small).foregroundStyle(Tokens.Colors.textMuted)
            let candidates = model.projectCandidates
            if candidates.isEmpty {
                Text("Ligue alguma conversa em “Quem escutar” primeiro.")
                    .font(Tokens.Fonts.caption)
                    .foregroundStyle(Tokens.Colors.textMuted)
            }
            ScrollView {
                VStack(alignment: .leading, spacing: Tokens.Space.s2) {
                    ForEach(candidates) { contact in
                        CheckRow(title: contact.name, isOn: draft.people.contains(contact.id)) {
                            if let index = draft.people.firstIndex(of: contact.id) {
                                draft.people.remove(at: index)
                            } else {
                                draft.people.append(contact.id)
                            }
                        }
                    }
                }
            }
            .frame(maxHeight: Tokens.Size.popoverList / 2)
            HStack(spacing: Tokens.Space.s8) {
                if !isNew {
                    Button("Remover") {
                        model.removeProject(draft.id)
                        close()
                    }
                    .buttonStyle(.orbita(.danger, height: Tokens.Size.buttonBar))
                }
                Spacer()
                Button("Cancelar", action: close).buttonStyle(.orbita(.secondary, height: Tokens.Size.buttonBar))
                Button("Pronto") {
                    draft.name = draft.name.trimmingCharacters(in: .whitespacesAndNewlines)
                    draft.signals = signals.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
                    let folder = path.trimmingCharacters(in: .whitespacesAndNewlines)
                    let typed = stack.trimmingCharacters(in: .whitespacesAndNewlines)
                    // Pasta trocada: a stack antiga não vale mais; em branco, o Helper detecta de novo.
                    draft.stack = typed.isEmpty || (folder != (draft.repositoryPath ?? "") && typed == (draft.stack ?? "")) ? nil : typed
                    draft.repositoryPath = folder.isEmpty ? nil : folder
                    model.saveProject(draft)
                    close()
                }
                .buttonStyle(.orbita(.primary, height: Tokens.Size.buttonBar))
                .disabled(draft.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        // As medidas da folha "Configurar projeto" de Tarefas.
        .padding(Tokens.Space.s20)
        .frame(width: Tokens.Size.banner, alignment: .leading)
        .background(Tokens.Colors.bgChrome)
        .preferredColorScheme(.dark)
    }
}

struct LabeledField: View {
    let label: String
    @Binding var text: String
    var prompt = ""

    var body: some View {
        VStack(alignment: .leading, spacing: Tokens.Space.s4) {
            Text(label).font(Tokens.Fonts.small).foregroundStyle(Tokens.Colors.textMuted)
            PromptField(label, text: $text, prompt: prompt, font: Tokens.Fonts.caption)
                .padding(.horizontal, Tokens.Space.s10)
                .frame(height: Tokens.Size.buttonBar)
                .background(Tokens.Colors.surfaceRaised, in: RoundedRectangle(cornerRadius: Tokens.Radius.small))
                .overlay(RoundedRectangle(cornerRadius: Tokens.Radius.small).strokeBorder(Tokens.Colors.border, lineWidth: Tokens.Stroke.hairline))
        }
    }
}

// MARK: Função

/// As instruções do planeta (fase 9): as próprias ou o original, com "Restaurar original" e as
/// regras que o código aplica pela forma do manifesto (decisão 13).
private struct InstructionsSection: View {
    let model: AgentConfigModel

    var body: some View {
        ConfigSection(
            title: "Instruções",
            subtitle: "O que \(model.draft.planet) faz e como decide. Vão no prompt dele depois da base comum do Órbita, que não muda."
        ) {
            HStack(spacing: Tokens.Space.s10) {
                HUDLabel(
                    model.hasOwnInstructions ? "Suas instruções" : "Original",
                    color: model.hasOwnInstructions ? Tokens.Colors.attention : Tokens.Colors.textMuted
                )
                Text(model.instructionsCount)
                    .font(Tokens.Fonts.caption)
                    .foregroundStyle(isOverLimit ? Tokens.Colors.danger : Tokens.Colors.textMuted)
                Spacer(minLength: Tokens.Space.s8)
                Button("Restaurar original") { model.restoreInstructions() }
                    .buttonStyle(.orbita(.secondary, height: Tokens.Size.buttonBar))
                    .disabled(!model.hasOwnInstructions)
                    .orbitaTip("Volta ao texto do Órbita para este planeta. Vale ao salvar.")
            }
            if model.canEditInstructions {
                PromptEditor(
                    text: Binding(get: { model.instructionsText }, set: { model.setInstructions($0) }),
                    label: "Instruções de \(model.draft.planet)"
                )
                .frame(height: Tokens.Size.instructionsEditor)
            } else {
                Text(model.originalProblem.map { "O original não chegou. \($0)" } ?? "Carregando o original…")
                    .font(Tokens.Fonts.caption)
                    .foregroundStyle(model.originalProblem == nil ? Tokens.Colors.textMuted : Tokens.Colors.danger)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, minHeight: Tokens.Size.ruleRow, alignment: .leading)
            }
            ForEach(model.instructionNotes, id: \.self) { note in
                HStack(alignment: .firstTextBaseline, spacing: Tokens.Space.s8) {
                    Image(systemName: "chevron.left.forwardslash.chevron.right")
                        .font(Tokens.Fonts.caption)
                        .accessibilityHidden(true)
                    Text(note).font(Tokens.Fonts.caption).fixedSize(horizontal: false, vertical: true)
                }
                .foregroundStyle(Tokens.Colors.textTertiary)
                .accessibilityElement(children: .combine)
            }
        }
    }

    private var isOverLimit: Bool {
        model.instructionsText.count > ManifestValidator.limits.instructions
    }
}

// MARK: Regras

private struct RulesSection: View {
    @Bindable var model: AgentConfigModel
    @State private var newRule = ""
    @State private var newKind = Rule.Kind.create

    /// Quem cria tarefa de mensagem (o Proxima) vê "O que vira tarefa"; os outros, "Regras".
    private var createsTasks: Bool { model.createsTasksFromMessages }

    var body: some View {
        ConfigSection(
            title: createsTasks ? "O que vira tarefa" : "Regras",
            subtitle: createsTasks
                ? "Regras em linguagem natural. Você pode corrigir a qualquer momento, aqui ou pelo log de decisões."
                : "Regras em linguagem natural, que valem em toda decisão. Você pode corrigir a qualquer momento, aqui ou pelo log de decisões."
        ) {
            HStack(alignment: .top, spacing: Tokens.Space.s16) {
                column(createsTasks ? "Criar tarefa quando" : "Fazer quando", kinds: [.create, .condition], color: Tokens.Colors.accent, text: Tokens.Colors.textPrimary)
                column("Ignorar quando", kinds: [.ignore], color: Tokens.Colors.textMuted, text: Tokens.Colors.textTertiary)
            }

            HStack(spacing: Tokens.Space.s12) {
                PromptField(
                    "Nova regra", text: $newRule,
                    prompt: createsTasks
                        ? "Nova regra em linguagem natural, ex.: “áudios do Thiago sempre viram tarefa”"
                        : "Nova regra em linguagem natural"
                )
                .onSubmit(add)
                SegmentedControl(
                    "Tipo da regra", options: [.init(Rule.Kind.create, createsTasks ? "Criar" : "Fazer"), .init(.ignore, "Ignorar")],
                    selection: $newKind, fillsWidth: false
                )
                Button("Adicionar", action: add)
                    .buttonStyle(.orbita(.secondary, height: Tokens.Size.fieldSmall))
                    .disabled(newRule.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
            .padding(.leading, Tokens.Space.s14)
            .padding(.trailing, Tokens.Space.s8)
            .frame(height: Tokens.Size.ruleField)
            .background(Tokens.Colors.surfaceRaised, in: RoundedRectangle(cornerRadius: Tokens.Radius.card))
            .overlay(RoundedRectangle(cornerRadius: Tokens.Radius.card).strokeBorder(Tokens.Colors.border, lineWidth: Tokens.Stroke.hairline))

            HStack(spacing: Tokens.Space.s16) {
                HUDLabel("Sensibilidade").accessibilityAddTraits(.isHeader)
                SegmentedControl(
                    "Sensibilidade", options: Sensitivity.allCases.map { .init($0, $0.displayName) },
                    selection: $model.sensitivity, fillsWidth: false
                )
                Text(createsTasks ? model.sensitivity.hint : model.sensitivity.actionHint)
                    .font(Tokens.Fonts.caption)
                    .foregroundStyle(Tokens.Colors.textMuted)
            }
        }
    }

    private func add() {
        model.addRule(newRule, kind: newKind)
        newRule = ""
    }

    private func column(_ title: String, kinds: [Rule.Kind], color: Color, text: Color) -> some View {
        let rules = kinds.flatMap { model.rules($0) }
        return VStack(alignment: .leading, spacing: Tokens.Space.s8) {
            HUDLabel(title, color: color).accessibilityAddTraits(.isHeader)
            if rules.isEmpty {
                Text("Nenhuma regra.")
                    .font(Tokens.Fonts.caption)
                    .foregroundStyle(Tokens.Colors.textMuted)
                    .frame(minHeight: Tokens.Size.ruleRow)
            }
            ForEach(rules) { rule in
                RuleRow(model: model, rule: rule, textColor: text)
            }
        }
        .frame(maxWidth: .infinity, alignment: .topLeading)
    }
}

private struct RuleRow: View {
    let model: AgentConfigModel
    let rule: Rule
    let textColor: Color
    @State private var isEditing = false
    @State private var text = ""
    @FocusState private var isFocused: Bool

    var body: some View {
        HStack(spacing: Tokens.Space.s10) {
            if isEditing {
                TextField("Regra", text: $text)
                    .textFieldStyle(.plain)
                    .font(Tokens.Fonts.body)
                    .focused($isFocused)
                    .onSubmit(commit)
                iconButton("checkmark", label: "Guardar regra", action: commit)
                iconButton("trash", label: "Remover regra") { model.removeRule(rule.id) }
            } else {
                VStack(alignment: .leading, spacing: Tokens.Space.s2) {
                    Text(rule.kind == .condition ? "Pedir confirmação: \(rule.text)" : rule.text)
                        .font(Tokens.Fonts.body)
                        .foregroundStyle(textColor)
                        .fixedSize(horizontal: false, vertical: true)
                    if case .correction = rule.origin {
                        Text("veio de uma correção sua").font(Tokens.Fonts.small).foregroundStyle(Tokens.Colors.projectChipText)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                iconButton("pencil", label: "Editar regra") {
                    text = rule.text
                    isEditing = true
                    isFocused = true
                }
            }
        }
        .padding(.horizontal, Tokens.Space.s12)
        .padding(.vertical, Tokens.Space.s6)
        .frame(minHeight: Tokens.Size.ruleRow)
        .background(Tokens.Colors.surfaceRaised, in: RoundedRectangle(cornerRadius: Tokens.Radius.control))
    }

    private func commit() {
        model.updateRule(rule.id, text: text)
        isEditing = false
    }

    private func iconButton(_ symbol: String, label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(Tokens.Fonts.caption)
                .foregroundStyle(Tokens.Colors.textMuted)
                .frame(width: Tokens.Size.iconButton, height: Tokens.Size.iconButton)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
    }
}

// MARK: Privacidade

private struct PrivacySection: View {
    @Bindable var model: AgentConfigModel

    var body: some View {
        ConfigSection(title: "Privacidade") {
            VStack(spacing: 0) {
                SettingRow(title: "Pré-filtrar no Mac", detail: "Mensagens de quem você não escuta nunca saem do seu computador") {
                    // Não é uma opção: o filtro roda sempre no Mac, antes de gravar ou chamar um modelo.
                    OrbitaToggle(isOn: .constant(true), label: "Pré-filtrar no Mac (sempre ligado)")
                        .allowsHitTesting(false)
                        .orbitaTip("Sempre ligado: o filtro roda no Mac antes de qualquer gravação ou chamada a modelo")
                }
                SettingRow(title: "Guardar mensagens lidas", detail: "Usado para contexto e para o log de decisões") {
                    OrbitaMenu {
                        for days in PrivacySettings.retentionChoices {
                            OrbitaMenuEntry.item(Self.label(days), isChecked: model.retentionDays == days) { model.retentionDays = days }
                        }
                    } label: { isOpen in
                        MenuLabel(title: Self.label(model.retentionDays), isOpen: isOpen)
                    }
                    .fixedSize()
                    .accessibilityLabel("Guardar mensagens lidas por \(Self.label(model.retentionDays))")
                }
                SettingRow(title: "Transcrever áudios", detail: model.transcriptionDetail) {
                    OrbitaToggle(isOn: $model.transcribeAudio, label: "Transcrever áudios")
                        .disabled(!model.canToggleTranscription)
                        .orbitaTip("A transcrição roda no próprio Mac: o áudio não é enviado a nenhum servidor")
                }
            }
        }
    }

    static func label(_ days: Int) -> String {
        days == 1 ? "1 dia" : "\(days) dias"
    }
}

struct SettingRow<Control: View>: View {
    let title: String
    let detail: String
    @ViewBuilder var control: Control

    var body: some View {
        HStack(spacing: Tokens.Space.s14) {
            VStack(alignment: .leading, spacing: Tokens.Space.s2) {
                Text(title).font(Tokens.Fonts.bodyLarge)
                Text(detail).font(Tokens.Fonts.caption).foregroundStyle(Tokens.Colors.textMuted)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            control
        }
        .frame(minHeight: Tokens.Size.settingRow)
        .overlay(alignment: .top) { RowDivider() }
    }
}

// MARK: Apagar

/// O fim do editor (fase 9, decisão 11): apagar o planeta de vez, com a confirmação do sistema.
private struct DeleteSection: View {
    let agent: AgentManifest
    let isBusy: Bool
    let onDelete: () -> Void

    var body: some View {
        HStack(alignment: .center, spacing: Tokens.Space.s16) {
            VStack(alignment: .leading, spacing: Tokens.Space.s4) {
                Text("Apagar \(agent.planet)").font(Tokens.Fonts.sectionTitle).accessibilityAddTraits(.isHeader)
                Text(PlanetDeletion.message(agent))
                    .font(Tokens.Fonts.caption)
                    .foregroundStyle(Tokens.Colors.textMuted)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            Button(PlanetDeletion.button(agent), action: onDelete)
                .buttonStyle(.orbita(.danger, height: Tokens.Size.buttonBar))
                .disabled(isBusy)
                .orbitaTip("Apagar \(agent.planet) de vez, depois de confirmar")
        }
        .padding(Tokens.Space.s20)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Tokens.Colors.surface, in: RoundedRectangle(cornerRadius: Tokens.Radius.section))
        .overlay(RoundedRectangle(cornerRadius: Tokens.Radius.section).strokeBorder(Tokens.Colors.dangerBorder, lineWidth: Tokens.Stroke.hairline))
    }
}

// MARK: Prévia ao vivo

private struct PreviewAside: View {
    let model: AgentConfigModel

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: Tokens.Space.s4) {
                HStack(spacing: Tokens.Space.s8) {
                    HUDLabel("Prévia ao vivo", color: Tokens.Colors.accent)
                    if model.previewState == .loading {
                        HUDLabel("◌ atualizando")
                    }
                }
                Text("Mensagens de hoje com as regras atuais").font(Tokens.Fonts.sectionTitle).accessibilityAddTraits(.isHeader)
                Text("Mude as regras ao lado e atualize para ver a decisão mudar aqui.")
                    .font(Tokens.Fonts.caption)
                    .foregroundStyle(Tokens.Colors.textMuted)
                    .fixedSize(horizontal: false, vertical: true)
                if let pending = model.previewPendingText {
                    PreviewRefreshRow(text: pending, isLoading: model.previewState == .loading) {
                        Task { await model.refreshPreview() }
                    }
                    .padding(.top, Tokens.Space.s8)
                }
            }
            .padding(.horizontal, Tokens.Space.s20)
            .padding(.top, Tokens.Space.s20)
            .padding(.bottom, Tokens.Space.s12)

            ScrollView {
                VStack(alignment: .leading, spacing: Tokens.Space.s10) {
                    if case .failed(let message) = model.previewState {
                        Text(message)
                            .font(Tokens.Fonts.caption)
                            .foregroundStyle(Tokens.Colors.danger)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    if model.preview.isEmpty, model.previewState == .idle, model.previewPending == 0 {
                        Text(model.status.state == .connected
                            ? "Nenhuma mensagem hoje nas conversas escutadas."
                            : "Conecte o WhatsApp e ligue alguma conversa para ver a prévia.")
                            .font(Tokens.Fonts.caption)
                            .foregroundStyle(Tokens.Colors.textMuted)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    ForEach(model.preview, id: \.self) { PreviewCard(item: $0) }
                }
                .padding(.horizontal, Tokens.Space.s20)
                .padding(.bottom, Tokens.Space.s16)
                .frame(maxWidth: .infinity, alignment: .leading)
            }

            VStack(spacing: Tokens.Space.s12) {
                HStack {
                    Text("Hoje").foregroundStyle(Tokens.Colors.textTertiary)
                    Spacer()
                    // Sem nenhuma prévia, "0 tarefas" diria o que não se sabe: fica só o que falta.
                    if !model.preview.isEmpty || model.previewPending == 0 {
                        Text("\(Text(Self.count(model.previewTasks, "tarefa", "tarefas")).fontWeight(.semibold).foregroundStyle(Tokens.Colors.accent)) \(Text("· \(Self.count(model.previewIgnored, "ignorada", "ignoradas"))").foregroundStyle(Tokens.Colors.textMuted))")
                    }
                    if model.previewPending > 0 {
                        Text("\(model.preview.isEmpty ? "" : "· ")\(model.previewPending) sem prévia").foregroundStyle(Tokens.Colors.attention)
                    }
                }
                .font(Tokens.Fonts.body)

                SaveControls(model: model, showsDetails: true)
            }
            .padding(.horizontal, Tokens.Space.s20)
            .padding(.vertical, Tokens.Space.s16)
            .overlay(alignment: .top) { Hairline(axis: .horizontal) }
        }
    }

    static func count(_ value: Int, _ one: String, _ many: String) -> String {
        AgentConfigModel.count(value, one, many)
    }
}

// MARK: O que muda ao salvar

/// O lado direito sem a fonte WhatsApp (fase 9, decisão 9): uma linha por campo mudado, as
/// ligações que entram e saem e o que impede o Salvar.
private struct ChangesAside: View {
    let model: AgentConfigModel

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: Tokens.Space.s4) {
                HUDLabel("Antes de salvar", color: Tokens.Colors.accent)
                Text("O que muda ao salvar").font(Tokens.Fonts.sectionTitle).accessibilityAddTraits(.isHeader)
                Text("Nada vale até o Salvar; o Descartar volta ao que está gravado.")
                    .font(Tokens.Fonts.caption)
                    .foregroundStyle(Tokens.Colors.textMuted)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.horizontal, Tokens.Space.s20)
            .padding(.top, Tokens.Space.s20)
            .padding(.bottom, Tokens.Space.s12)

            ScrollView {
                VStack(alignment: .leading, spacing: Tokens.Space.s20) {
                    if model.changeLines.isEmpty {
                        Text("Nada mudou ainda. O que você mudar ao lado aparece aqui, com as ligações que acompanham.")
                            .font(Tokens.Fonts.caption)
                            .foregroundStyle(Tokens.Colors.textMuted)
                            .fixedSize(horizontal: false, vertical: true)
                    } else {
                        ChangeList(title: "Campos", lines: model.changeLines, color: Tokens.Colors.textSecondary)
                    }
                    if !model.linkLines.isEmpty {
                        ChangeList(title: "Ligações", lines: model.linkLines, color: Tokens.Colors.attention)
                    }
                    if !model.problems.isEmpty {
                        ChangeList(title: "Antes de salvar, resolva", lines: model.problems, color: Tokens.Colors.danger)
                    }
                }
                .padding(.horizontal, Tokens.Space.s20)
                .padding(.bottom, Tokens.Space.s16)
                .frame(maxWidth: .infinity, alignment: .leading)
            }

            SaveControls(model: model, showsDetails: false)
                .padding(.horizontal, Tokens.Space.s20)
                .padding(.vertical, Tokens.Space.s16)
                .overlay(alignment: .top) { Hairline(axis: .horizontal) }
        }
    }
}

/// Um grupo do que muda: o título em HUD e uma linha por item, com o ponto da cor.
private struct ChangeList: View {
    let title: String
    let lines: [String]
    let color: Color

    var body: some View {
        VStack(alignment: .leading, spacing: Tokens.Space.s6) {
            HUDLabel(title, color: color).accessibilityAddTraits(.isHeader)
            ForEach(Array(lines.enumerated()), id: \.offset) { _, line in
                HStack(alignment: .top, spacing: Tokens.Space.s8) {
                    Circle()
                        .fill(color)
                        .frame(width: Tokens.Size.changeDot, height: Tokens.Size.changeDot)
                        .padding(.top, Tokens.Space.s6)
                        .accessibilityHidden(true)
                    Text(line)
                        .font(Tokens.Fonts.caption)
                        .foregroundStyle(color)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// Descartar e Salvar com as alterações (decisão 9). Com a prévia ao lado, as ligações que mudam e
/// os problemas vêm aqui também; sem ela, o lado direito já os lista.
private struct SaveControls: View {
    let model: AgentConfigModel
    let showsDetails: Bool

    var body: some View {
        VStack(spacing: Tokens.Space.s12) {
            if showsDetails {
                if !model.linkLines.isEmpty {
                    ChangeList(title: "Ligações", lines: model.linkLines, color: Tokens.Colors.attention)
                }
                if !model.problems.isEmpty {
                    ChangeList(title: "Antes de salvar, resolva", lines: model.problems, color: Tokens.Colors.danger)
                }
            }

            if let notice = model.notice {
                Text(notice)
                    .font(Tokens.Fonts.caption)
                    .foregroundStyle(Tokens.Colors.danger)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .fixedSize(horizontal: false, vertical: true)
            }

            HStack(spacing: Tokens.Space.s10) {
                if model.hasChanges {
                    HStack(spacing: Tokens.Space.s6) {
                        Circle().fill(Tokens.Colors.attention).frame(width: Tokens.Size.changeDot, height: Tokens.Size.changeDot)
                        Text(AgentConfigModel.count(model.changeCount, "alteração", "alterações"))
                    }
                    .font(Tokens.Fonts.caption)
                    .foregroundStyle(Tokens.Colors.attention)
                    .accessibilityElement(children: .combine)
                } else {
                    Text("Tudo salvo").font(Tokens.Fonts.caption).foregroundStyle(Tokens.Colors.textMuted)
                }
                Spacer()
                Button("Descartar") { model.discard() }
                    .buttonStyle(.orbita(.secondary))
                    .disabled(!model.hasChanges || model.isSaving)
                Button(model.isSaving ? "Salvando…" : "Salvar") { Task { await model.save() } }
                    .buttonStyle(.orbita(.primary))
                    .disabled(!model.canSave)
                    .orbitaTip(model.problems.isEmpty ? "Gravar as alterações" : "Antes de salvar, resolva: \(model.problems.joined(separator: " "))")
            }
        }
    }
}

/// "◌ 12 de 20 mensagens sem prévia" e o botão que chama o modelo para elas. A prévia não roda
/// sozinha: editar uma regra só deixa as mensagens sem prévia, e quem decide gastar é o usuário.
struct PreviewRefreshRow: View {
    let text: String
    let isLoading: Bool
    let refresh: () -> Void

    var body: some View {
        HStack(spacing: Tokens.Space.s10) {
            Text("◌ \(text)")
                .font(Tokens.Fonts.caption)
                .foregroundStyle(Tokens.Colors.attention)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: Tokens.Space.s6)
            Button(isLoading ? "Atualizando…" : "Atualizar prévia", action: refresh)
                .buttonStyle(.orbita(.secondary))
                .disabled(isLoading)
                .orbitaTip("Chama o modelo para as mensagens sem prévia. Conta no consumo do agente.")
        }
        .accessibilityElement(children: .contain)
    }
}

struct PreviewCard: View {
    let item: PreviewItem

    var body: some View {
        let isQuiet = item.verdict == .ignored
        VStack(alignment: .leading, spacing: Tokens.Space.s8) {
            // A prévia desta tela é sempre de mensagem; a tarefa só aparece no teste de quem recebe tarefas.
            if let message = item.message {
                HStack(spacing: Tokens.Space.s6) {
                    Text(message.senderName).fontWeight(.medium).foregroundStyle(Tokens.Colors.textSecondary)
                    if message.isGroup { Text("· \(message.chatName)") }
                    Spacer(minLength: Tokens.Space.s6)
                    Text(DayLabel.time(message.sentAt)).font(Tokens.Fonts.mono11)
                }
                .font(Tokens.Fonts.small)
                .foregroundStyle(Tokens.Colors.textMuted)
                .lineLimit(1)
            }

            Text("“\(item.task?.title ?? item.message?.text ?? "")”")
                .font(Tokens.Fonts.body)
                .lineSpacing(Tokens.Space.s3)
                .foregroundStyle(isQuiet ? Tokens.Colors.textTertiary : Tokens.Colors.textPrimary)
                .lineLimit(4)
                .fixedSize(horizontal: false, vertical: true)

            HStack(alignment: .firstTextBaseline, spacing: Tokens.Space.s8) {
                VerdictTag(item.verdict.tagStyle(), fixedWidth: false)
                Text(item.detail)
                    .font(Tokens.Fonts.caption)
                    .foregroundStyle(item.verdict == .failed ? Tokens.Colors.danger : Tokens.Colors.textTertiary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.horizontal, Tokens.Space.s14)
        .padding(.vertical, Tokens.Space.s12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Tokens.Colors.surfaceRaised, in: RoundedRectangle(cornerRadius: Tokens.Radius.panel))
        .overlay(RoundedRectangle(cornerRadius: Tokens.Radius.panel).strokeBorder(Tokens.Colors.borderSubtle, lineWidth: Tokens.Stroke.hairline))
        .accessibilityElement(children: .combine)
    }
}

#if DEBUG
/// Os estados da transcrição que o Helper pode responder, para as prévias.
private enum LocalTranscriberSample {
    static let needsPermission = TranscriptionStatus(
        state: .needsPermission, reason: "O macOS ainda não perguntou se o Órbita pode usar o reconhecimento de fala."
    )
    static let denied = TranscriptionStatus(
        state: .denied,
        reason: "Permita o reconhecimento de fala para o Órbita em Ajustes do Sistema › Privacidade e Segurança › Reconhecimento de Fala."
    )
    static let unavailable = TranscriptionStatus(
        state: .unavailable,
        reason: "Este Mac não tem reconhecimento de fala local em português. Baixe o idioma em Ajustes do Sistema › Teclado › Ditado."
    )
}

struct AgentConfigScreen_Previews: PreviewProvider {
    @MainActor
    private static func screen(_ change: (inout DemoSystem) -> Void = { _ in }) -> some View {
        var sample = DemoSystem.design
        change(&sample)
        let model = AgentConfigModel(
            agent: sample.agents[0], client: DemoRuntimeClient(sample: sample), dismissals: .inMemory()
        )
        return AgentConfigScreen(model: model)
            .frame(width: Tokens.Size.windowDefault.width - Tokens.Size.sidebar, height: Tokens.Size.windowDefault.height)
            .foregroundStyle(Tokens.Colors.textPrimary)
            .preferredColorScheme(.dark)
    }

    /// O editor de outro planeta, com o rascunho já mexido por `edit` (fase 9).
    @MainActor
    private static func editor(_ id: String, edit: (AgentConfigModel) -> Void = { _ in }) -> some View {
        let sample = DemoSystem.design
        let agent = sample.agents.first { $0.id == AgentID(id) } ?? sample.agents[0]
        let model = AgentConfigModel(agent: agent, client: DemoRuntimeClient(sample: sample), dismissals: .inMemory())
        edit(model)
        return AgentConfigScreen(model: model, origin: .planetas)
            .frame(width: Tokens.Size.windowDefault.width - Tokens.Size.sidebar, height: Tokens.Size.windowDefault.height)
            .foregroundStyle(Tokens.Colors.textPrimary)
            .preferredColorScheme(.dark)
    }

    /// A folha de projeto do Proxima: nova, ou de um projeto que já está na lista.
    @MainActor
    private static func projectEditor(_ project: Project) -> some View {
        let sample = DemoSystem.design
        let model = AgentConfigModel(agent: sample.agents[0], client: DemoRuntimeClient(sample: sample), dismissals: .inMemory())
        sample.projects.forEach(model.saveProject)
        return ProjectEditor(model: model, project: project) {}
    }

    static var previews: some View {
        editor("kepler").previewDisplayName("Kepler · predefinido, sem WhatsApp")
        editor("kepler") { $0.setInstructions("Você é o Kepler. Coloque cada tarefa no projeto do cliente que a pediu.") }
            .previewDisplayName("Kepler · instruções editadas")
        editor("kepler") { model in
            model.planet = "K"
            model.role = ""
        }
        .previewDisplayName("Kepler · problemas do validador")
        editor("kepler") { $0.setOutput(.task, false) }
            .previewDisplayName("Kepler · sai a ligação para o Galileo")
        editor("kepler") { $0.setSource(.claudeCode, true) }
            .previewDisplayName("Kepler · fonte Claude Code, gatilho preso")
        editor("galileo").previewDisplayName("Galileo · escreve prompt de código")
        editor("hypatia").previewDisplayName("Hypatia · WhatsApp e agenda")
        screen().previewDisplayName("Proxima · conectado")
        screen { $0.whatsapp = WhatsAppStatus(state: .waitingForQR, qrCode: "2@codigo-de-exemplo,chave,identidade") }
            .previewDisplayName("Proxima · esperando o QR")
        screen { $0.whatsapp = WhatsAppStatus(state: .connecting) }
            .previewDisplayName("Proxima · conectando")
        screen {
            $0.whatsapp = WhatsAppStatus(state: .disconnected)
            $0.projects = []
            $0.agents[0].rules = []
            $0.agents[0].filters = []
        }
        .previewDisplayName("Proxima · desconectado e vazio")
        screen { $0.previewCached = false }
            .previewDisplayName("Proxima · regra mudou, prévia por atualizar")
        screen { $0.privacy.transcribeAudio = true }
            .previewDisplayName("Proxima · transcrição ligada")
        screen { $0.transcription = LocalTranscriberSample.needsPermission }
            .previewDisplayName("Proxima · transcrição ainda sem permissão")
        screen { $0.transcription = LocalTranscriberSample.denied }
            .previewDisplayName("Proxima · permissão de fala negada")
        screen {
            $0.privacy.transcribeAudio = true
            $0.transcription = LocalTranscriberSample.unavailable
        }
        .previewDisplayName("Proxima · transcrição ligada, mas parada")
        projectEditor(Project(name: "")).previewDisplayName("Folha · novo projeto")
        projectEditor(DemoSystem.design.projects[0]).previewDisplayName("Folha · editar projeto")
        VStack(alignment: .leading, spacing: Tokens.Space.s12) {
            PreviewRefreshRow(text: "12 de 20 mensagens sem prévia", isLoading: false) {}
            PreviewRefreshRow(text: "12 de 20 mensagens sem prévia", isLoading: true) {}
            PreviewRefreshRow(text: "1 mensagem sem prévia", isLoading: false) {}
        }
        .padding(Tokens.Space.s20)
        .frame(width: Tokens.Size.previewAside)
        .background(Tokens.Colors.bgChrome)
        .foregroundStyle(Tokens.Colors.textPrimary)
        .previewDisplayName("Prévia por atualizar · parada, atualizando e uma mensagem")
        VStack(spacing: Tokens.Space.s10) {
            ForEach(DemoSystem.design.preview.map(\.item), id: \.self) { PreviewCard(item: $0) }
            PreviewCard(item: PreviewItem(
                message: DemoSystem.design.preview[0].item.message, verdict: .failed,
                detail: "O modelo não respondeu a tempo."
            ))
        }
        .padding(Tokens.Space.s20)
        .frame(width: Tokens.Size.previewAside)
        .background(Tokens.Colors.bgChrome)
        .foregroundStyle(Tokens.Colors.textPrimary)
        .previewDisplayName("Cartões da prévia · tarefa, ignorada e falha")
    }
}
#endif
