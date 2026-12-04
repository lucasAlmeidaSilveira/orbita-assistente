import SwiftUI
import OrbitaCore
import OrbitaDesign

/// Modelos: os provedores de LLM e a chave de cada um, o acesso da Anthropic pela chave ou pelo
/// Claude Code (fase 8), o modelo e o esforço de cada agente (fase 5, decisão 16) e o consumo de
/// hoje com os limites (fase 6, etapa 2). Só a Anthropic tem adaptador.
struct ModelsScreen: View {
    @Bindable var model: ProvidersModel
    let system: SystemModel

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Tokens.Space.s24) {
                VStack(alignment: .leading, spacing: Tokens.Space.s8) {
                    Text("Modelos")
                        .font(Tokens.Fonts.display())
                        .accessibilityAddTraits(.isHeader)
                    Text("Os agentes chamam os modelos pelo Helper. A chave de API fica só no Keychain do seu Mac: depois de salva, nem esta tela consegue ler de volta.")
                        .font(Tokens.Fonts.body)
                        .lineSpacing(Tokens.Space.s3)
                        .foregroundStyle(Tokens.Colors.textTertiary)
                        .fixedSize(horizontal: false, vertical: true)
                }

                if model.providers.isEmpty {
                    Text(model.message ?? "Carregando os provedores…")
                        .font(Tokens.Fonts.body)
                        .foregroundStyle(model.failed ? Tokens.Colors.danger : Tokens.Colors.textMuted)
                }

                ForEach(model.providers) { provider in
                    ProviderCard(model: model, provider: model.shown(provider))
                }

                AgentModelSection(model: model, system: system)
            }
            .padding(Tokens.Space.s32)
            .frame(maxWidth: Tokens.Size.modelsColumn, alignment: .leading)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .background(Tokens.Colors.bg)
        .task { await model.load() }
        // Cada decisão gasta tokens: o consumo acompanha os avisos do Helper enquanto a tela está aberta.
        .task { await model.follow(system.hub.stream()) }
    }
}

private struct ProviderCard: View {
    @Bindable var model: ProvidersModel
    let provider: ProviderStatus

    var body: some View {
        VStack(alignment: .leading, spacing: Tokens.Space.s12) {
            HStack(alignment: .firstTextBaseline) {
                Text(provider.provider.screenName).font(Tokens.Fonts.title())
                Spacer()
                HUDLabel(provider.badge.text, color: provider.badge.tone.color, tracking: Tokens.Tracking.legend)
            }

            if provider.isAvailable {
                // Só a Anthropic chega pelo Claude Code; os outros, quando tiverem adaptador, pela chave.
                if provider.provider == .anthropic {
                    SegmentedControl(
                        "Acesso aos modelos da Anthropic",
                        options: [.init(AnthropicAccess.apiKey, AccessTexts.apiKey), .init(.claudeCode, AccessTexts.claudeCode)],
                        selection: Binding(
                            get: { model.shownAccess },
                            set: { access in Task { await model.setAccess(access) } }
                        ),
                        fillsWidth: false
                    )
                    .disabled(model.pendingAccess != nil)
                }
                if provider.access == .claudeCode {
                    ClaudeCodePanel(model: model, status: provider.claudeCode)
                } else {
                    keyRow
                }
                if let message = model.message {
                    Text(message)
                        .font(Tokens.Fonts.caption)
                        .foregroundStyle(model.failed ? Tokens.Colors.danger : Tokens.Colors.orbitMaquina)
                        .fixedSize(horizontal: false, vertical: true)
                }
            } else {
                Text("Chega numa próxima fase.")
                    .font(Tokens.Fonts.caption)
                    .foregroundStyle(Tokens.Colors.textMuted)
            }
        }
        .padding(Tokens.Space.s16)
        .background(Tokens.Colors.surface, in: RoundedRectangle(cornerRadius: Tokens.Radius.panel))
        .overlay(RoundedRectangle(cornerRadius: Tokens.Radius.panel).strokeBorder(Tokens.Colors.borderSubtle, lineWidth: Tokens.Stroke.hairline))
    }

    /// A chave de API: o campo, salvar e remover.
    private var keyRow: some View {
        HStack(spacing: Tokens.Space.s8) {
            SecureField("Chave de API", text: $model.draftKey, prompt: Text(provider.hasKey ? "Cole uma chave nova para trocar" : "Cole a chave de API"))
                .textFieldStyle(.plain)
                .font(Tokens.Fonts.body)
                .padding(.horizontal, Tokens.Space.s12)
                .frame(height: Tokens.Size.button)
                .background(Tokens.Colors.surfaceRaised, in: RoundedRectangle(cornerRadius: Tokens.Radius.control))
                .overlay(RoundedRectangle(cornerRadius: Tokens.Radius.control).strokeBorder(Tokens.Colors.border, lineWidth: Tokens.Stroke.hairline))
                .onSubmit { save() }
            Button("Salvar chave") { save() }
                .buttonStyle(.orbita(.primary))
                .disabled(!model.canSave)
            if provider.hasKey {
                Button("Remover") {
                    Task { await model.removeKey(for: provider.provider) }
                }
                .buttonStyle(.orbita(.danger))
                .disabled(model.isSaving)
            }
        }
    }

    private func save() {
        Task { await model.saveKey(for: provider.provider) }
    }
}

/// O Claude Code do Mac (fase 8): o estado em texto, a versão, o que fazer, o erro da última
/// chamada, os botões e o aviso de que a cota é a mesma do seu uso.
private struct ClaudeCodePanel: View {
    let model: ProvidersModel
    /// `nil` enquanto o Helper lê.
    let status: ClaudeCodeStatus?

    var body: some View {
        VStack(alignment: .leading, spacing: Tokens.Space.s10) {
            if let status {
                VStack(alignment: .leading, spacing: Tokens.Space.s2) {
                    Text(status.text)
                        .font(Tokens.Fonts.bodySemibold)
                        .foregroundStyle(Tokens.Colors.textPrimary)
                    if let line = status.versionLine() {
                        Text(line)
                            .font(Tokens.Fonts.caption)
                            .foregroundStyle(Tokens.Colors.textMuted)
                    }
                }
                .accessibilityElement(children: .combine)
                Text(status.detail)
                    .font(Tokens.Fonts.caption)
                    .foregroundStyle(Tokens.Colors.textTertiary)
                    .fixedSize(horizontal: false, vertical: true)
                if let lastError = status.lastError {
                    Text("✕ \(lastError)")
                        .font(Tokens.Fonts.caption)
                        .foregroundStyle(Tokens.Colors.danger)
                        .fixedSize(horizontal: false, vertical: true)
                }
            } else {
                Text("Lendo o Claude Code deste Mac…")
                    .font(Tokens.Fonts.body)
                    .foregroundStyle(Tokens.Colors.textMuted)
            }
            HStack(spacing: Tokens.Space.s8) {
                if status?.offersLogin == true {
                    Button("Entrar no Claude Code") { Task { await model.claudeCodeLogin() } }
                        .buttonStyle(.orbita(status?.state == .otherCredential ? .secondary : .primary))
                        .help("Abre o Terminal com claude auth login. O login acontece no próprio Claude Code.")
                }
                if status?.asksConfirmation == true {
                    Button("Usar assim mesmo") { Task { await model.confirmClaudeCodeAuth() } }
                        .buttonStyle(.orbita(.secondary))
                }
                Button(model.isReadingClaudeCode ? "Verificando…" : "Verificar de novo") {
                    Task { await model.refreshClaudeCode() }
                }
                .buttonStyle(.orbita(status?.state == .notInstalled ? .primary : .secondary))
                .disabled(model.isReadingClaudeCode)
            }
            Text(AccessTexts.sharedLimit)
                .font(Tokens.Fonts.caption)
                .foregroundStyle(Tokens.Colors.textMuted)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

private extension AccessTone {
    var color: Color {
        switch self {
        case .ready: Tokens.Colors.orbitMaquina
        case .attention: Tokens.Colors.attention
        case .muted: Tokens.Colors.textMuted
        }
    }
}

/// "Modelo de cada agente": o Lume e cada planeta, com o modelo, o esforço e o consumo de hoje.
private struct AgentModelSection: View {
    let model: ProvidersModel
    let system: SystemModel

    /// "Hoje: 95.100 tokens · ≈ US$ 0,62": a soma das contas. Sem custo se algum modelo não tem preço.
    private var total: String? {
        let lines = model.usage.lines
        guard !lines.isEmpty else { return nil }
        var parts = ["Hoje: \(UsagePresentation.number(lines.reduce(0) { $0 + $1.tokens })) tokens"]
        let costs = lines.compactMap(\.costUSD)
        if costs.count == lines.count, let cost = UsagePresentation.cost(costs.reduce(0, +)) { parts.append(cost) }
        return parts.joined(separator: " · ")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Tokens.Space.s12) {
            VStack(alignment: .leading, spacing: Tokens.Space.s4) {
                HStack(alignment: .firstTextBaseline) {
                    Text("Modelo de cada agente")
                        .font(Tokens.Fonts.title())
                        .accessibilityAddTraits(.isHeader)
                    Spacer()
                    if let total { HUDLabel(total, tracking: Tokens.Tracking.legend) }
                }
                Text("A troca de modelo ou de esforço vale a partir da próxima mensagem; o que já está rodando termina como começou. O consumo zera à meia-noite.")
                    .font(Tokens.Fonts.caption)
                    .foregroundStyle(Tokens.Colors.textTertiary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if system.connection != .connected {
                Text("Conectando ao Helper…")
                    .font(Tokens.Fonts.body)
                    .foregroundStyle(Tokens.Colors.textMuted)
            } else {
                VStack(spacing: 0) {
                    LumeModelRow(model: model, system: system)
                    ForEach(system.agents) { agent in
                        AgentModelRow(model: model, system: system, agent: agent)
                            .overlay(alignment: .top) { RowDivider() }
                    }
                    if system.agents.isEmpty {
                        Text("Nenhum agente em órbita ainda.")
                            .font(Tokens.Fonts.body)
                            .foregroundStyle(Tokens.Colors.textMuted)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.vertical, Tokens.Space.s12)
                            .overlay(alignment: .top) { RowDivider() }
                    }
                }
                .padding(.horizontal, Tokens.Space.s16)
                .background(Tokens.Colors.surface, in: RoundedRectangle(cornerRadius: Tokens.Radius.panel))
                .overlay(RoundedRectangle(cornerRadius: Tokens.Radius.panel).strokeBorder(Tokens.Colors.borderSubtle, lineWidth: Tokens.Stroke.hairline))
            }
            if let notice = system.notice {
                Text(notice)
                    .font(Tokens.Fonts.caption)
                    .foregroundStyle(Tokens.Colors.danger)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Text(AccessTexts.priceNote(access: model.anthropic?.access ?? .standard))
                .font(Tokens.Fonts.caption)
                .foregroundStyle(Tokens.Colors.textMuted)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

/// O Lume: modelo fixo (o mais capaz) e orçamento próprio, que paga a conversa, a busca de nomes
/// e o teste de um rascunho.
/// O Lume: o modelo da conversa na tela dele (escolhido aqui) e o limite do dia, que vale para a
/// conversa e para o Lançar. O Lançar fica sempre no modelo mais capaz.
private struct LumeModelRow: View {
    let model: ProvidersModel
    let system: SystemModel
    @State private var problem: String?

    private var current: ModelRef { system.snapshot.lumeModel }

    private var choices: [ModelCatalog.Entry] {
        ModelCatalog.entries.filter { system.isProviderAvailable($0.model.provider) }
    }

    private var warning: String? {
        model.providers.first { $0.provider == current.provider }?.accessWarning
    }

    var body: some View {
        let line = model.usage.line(for: .lume)
        VStack(alignment: .leading, spacing: Tokens.Space.s10) {
            HStack(spacing: Tokens.Space.s12) {
                LumeStar(size: Tokens.Size.flowSphere)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: Tokens.Space.s2) {
                    Text("Lume").font(Tokens.Fonts.bodySemibold).foregroundStyle(Tokens.Colors.textPrimary)
                    HUDLabel("Orquestrador · conversa, nomes e testes", color: Tokens.Colors.accent, tracking: Tokens.Tracking.planet)
                }
                Spacer(minLength: Tokens.Space.s12)
                modelMenu
            }
            Text("A conversa usa o modelo escolhido aqui. O Lançar usa sempre o \(ModelCatalog.lume.displayName).")
                .font(Tokens.Fonts.caption)
                .foregroundStyle(Tokens.Colors.textTertiary)
                .fixedSize(horizontal: false, vertical: true)
            if let problem {
                Text(problem).font(Tokens.Fonts.caption).foregroundStyle(Tokens.Colors.danger)
            }
            UsageLine(
                owner: "Lume", line: line, budget: line?.budget ?? .lume,
                // O Lume não é um planeta: quando o dia acaba, quem diz a hora da volta é o relatório.
                pause: line?.isExhausted == true ? BudgetPause(resumesAt: model.usage.resetsAt, missed: 0) : nil,
                isDisabled: line == nil,
                save: { await model.setLumeBudget($0) }
            )
        }
        .padding(.vertical, Tokens.Space.s12)
    }

    private var modelMenu: some View {
        Menu {
            if let warning {
                Text(warning)
                Divider()
            }
            ForEach(choices, id: \.model) { entry in
                Toggle(isOn: Binding(
                    get: { current.isSameModel(as: entry.model) },
                    set: { isOn in
                        guard isOn else { return }
                        Task { problem = await model.setLumeModel(entry.model) }
                    }
                )) {
                    Text("\(entry.model.displayName) · \(entry.note) · \(UsagePresentation.price(entry.price))")
                }
            }
        } label: {
            MenuLabel(title: "Conversa: \(current.displayName)")
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize()
        .disabled(system.connection != .connected)
        .help("O modelo da conversa com o Lume. Vale a partir da próxima mensagem.")
        .accessibilityLabel("Modelo da conversa com o Lume")
        .accessibilityValue(warning.map { "\(current.displayName), \($0.lowercased())" } ?? current.displayName)
    }
}

private struct AgentModelRow: View {
    let model: ProvidersModel
    let system: SystemModel
    let agent: AgentManifest

    /// Só os modelos do catálogo cujo provedor tem adaptador nesta versão.
    private var choices: [ModelCatalog.Entry] {
        ModelCatalog.entries.filter { system.isProviderAvailable($0.model.provider) }
    }

    /// "Falta a chave da Anthropic" ou "O Claude Code não está pronto": o acesso escolhido para o
    /// provedor do modelo atual não está pronto.
    private var warning: String? {
        model.providers.first { $0.provider == agent.model.provider }?.accessWarning
    }

    private var isLocked: Bool {
        system.busy.contains(agent.id) || system.connection != .connected
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Tokens.Space.s10) {
            HStack(spacing: Tokens.Space.s12) {
                PlanetSphere(orbit: agent.orbit, status: system.status(of: agent.id).withoutFlare, size: Tokens.Size.flowSphere)
                VStack(alignment: .leading, spacing: Tokens.Space.s2) {
                    Text(agent.planet).font(Tokens.Fonts.bodySemibold).foregroundStyle(Tokens.Colors.textPrimary).lineLimit(1)
                    // Função e estado em texto: a esfera sozinha só diria o estado pela cor.
                    // Uma função comprida é cortada aqui: os menus não saem do lugar.
                    StateLabel(manifest: agent, status: system.status(of: agent.id), truncates: true)
                        .help(agent.stateLine(system.status(of: agent.id)))
                }
                Spacer(minLength: Tokens.Space.s12)
                modelMenu
                effortMenu
            }
            UsageLine(
                owner: agent.planet, line: model.usage.line(for: agent.id), budget: agent.budget,
                pause: system.budgetPause(of: agent.id), isDisabled: isLocked,
                save: { budget in
                    guard await system.setBudget(agent.id, budget) else {
                        return system.notice ?? "Não foi possível gravar os limites."
                    }
                    await model.loadUsage()
                    return nil
                }
            )
        }
        .padding(.vertical, Tokens.Space.s12)
    }

    private var modelMenu: some View {
        Menu {
            if let warning {
                Text(warning)
                Divider()
            }
            ForEach(choices, id: \.model) { entry in
                Toggle(isOn: Binding(
                    get: { agent.model.isSameModel(as: entry.model) },
                    set: { isOn in if isOn { Task { await system.setModel(agent.id, entry.model) } } }
                )) {
                    Text("\(entry.model.displayName) · \(entry.note) · \(UsagePresentation.price(entry.price))")
                }
            }
        } label: {
            MenuLabel(title: agent.model.displayName)
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize()
        .disabled(isLocked)
        .accessibilityLabel("Modelo de \(agent.planet)")
        .accessibilityValue(warning.map { "\(agent.model.displayName), \($0.lowercased())" } ?? agent.model.displayName)
    }

    /// Quanto o modelo raciocina antes de responder: o que ele pensa é cobrado como saída.
    private var effortMenu: some View {
        Menu {
            Toggle(isOn: effort(nil)) {
                Text("Padrão deste agente (\(agent.defaultEffort.displayName.lowercased()))")
            }
            Divider()
            ForEach(Effort.allCases, id: \.self) { level in
                Toggle(isOn: effort(level)) { Text("\(level.displayName) · \(level.hint)") }
            }
        } label: {
            MenuLabel(title: "Esforço \(agent.effectiveEffort.displayName.lowercased())")
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize()
        .disabled(isLocked)
        .help("Quanto o modelo raciocina antes de decidir. O raciocínio é cobrado como saída.")
        .accessibilityLabel("Esforço de raciocínio de \(agent.planet)")
        .accessibilityValue(agent.model.effort == nil ? "\(agent.effectiveEffort.displayName), o padrão" : agent.effectiveEffort.displayName)
    }

    private func effort(_ level: Effort?) -> Binding<Bool> {
        Binding(
            get: { agent.model.effort == level },
            set: { isOn in if isOn { Task { await system.setEffort(agent.id, level) } } }
        )
    }
}

/// O consumo de hoje de uma conta: barra, números, o botão dos limites e, com o dia esgotado, quando volta.
private struct UsageLine: View {
    /// De quem é a conta, para o VoiceOver e o título do editor: "Proxima", "Lume".
    let owner: String
    let line: UsageReport.Line?
    /// O limite que vale agora. O do agente vem do manifesto, que chega antes do relatório.
    let budget: Budget
    let pause: BudgetPause?
    let isDisabled: Bool
    let save: (Budget) async -> String?
    @State private var isEditing = false

    private var shown: UsageReport.Line {
        UsageReport.Line(
            account: line?.account ?? .lume, tokens: line?.tokens ?? 0, calls: line?.calls ?? 0,
            costUSD: line.map(\.costUSD) ?? 0, budget: budget, isExhausted: pause != nil
        )
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Tokens.Space.s6) {
            HStack(spacing: Tokens.Space.s10) {
                UsageBar(fraction: UsagePresentation.fraction(shown), isExhausted: shown.isExhausted)
                    .frame(width: Tokens.Size.usageBar)
                Text(UsagePresentation.summary(shown))
                    .font(Tokens.Fonts.caption)
                    .foregroundStyle(Tokens.Colors.textTertiary)
                    .lineLimit(1)
                    .help(UsagePresentation.summary(shown))
                    .accessibilityLabel("Consumo de \(owner)")
                    .accessibilityValue(UsagePresentation.summary(shown))
                Spacer(minLength: Tokens.Space.s8)
                Button("Limites") { isEditing = true }
                    .buttonStyle(.orbita(.secondary, height: Tokens.Size.chip))
                    .disabled(isDisabled)
                    .accessibilityLabel("Limites de \(owner)")
                    .accessibilityHint("Tokens por dia e chamadas por minuto")
                    .popover(isPresented: $isEditing, arrowEdge: .bottom) {
                        BudgetEditor(owner: owner, budget: budget, save: save) { isEditing = false }
                    }
            }
            if let pause {
                Text("✕ Esgotado · \(UsagePresentation.pause(pause)). Para voltar antes, suba o limite.")
                    .font(Tokens.Fonts.caption)
                    .foregroundStyle(Tokens.Colors.danger)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityLabel("\(UsagePresentation.spokenPause(pause)). Para voltar antes, suba o limite.")
            }
        }
    }
}

/// Os dois limites de uma conta: tokens por dia e chamadas por minuto.
private struct BudgetEditor: View {
    let owner: String
    let budget: Budget
    let save: (Budget) async -> String?
    let close: () -> Void
    @State private var tokens: String
    @State private var calls: String
    @State private var failure: String?
    @State private var isSaving = false

    init(owner: String, budget: Budget, save: @escaping (Budget) async -> String?, close: @escaping () -> Void) {
        self.owner = owner
        self.budget = budget
        self.save = save
        self.close = close
        self._tokens = State(initialValue: UsagePresentation.number(budget.maxTokensPerDay))
        self._calls = State(initialValue: UsagePresentation.number(budget.maxCallsPerMinute))
    }

    private var draft: Budget? {
        guard let tokens = UsagePresentation.parseNumber(tokens), let calls = UsagePresentation.parseNumber(calls) else { return nil }
        return Budget(maxTokensPerDay: tokens, maxCallsPerMinute: calls)
    }

    /// O que impede de salvar, em palavras.
    private var problem: String? {
        guard let draft else { return "Use só números nos dois campos." }
        return draft.problem ?? failure
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Tokens.Space.s12) {
            HUDLabel("Limites · \(owner)").accessibilityAddTraits(.isHeader)
            LabeledField(label: "Tokens por dia", text: $tokens, prompt: UsagePresentation.number(Budget().maxTokensPerDay))
            LabeledField(label: "Chamadas por minuto", text: $calls, prompt: UsagePresentation.number(Budget().maxCallsPerMinute))
            Text(problem ?? "Gastou os tokens do dia, para até a meia-noite. No limite por minuto, a chamada espera a vez e nada se perde.")
                .font(Tokens.Fonts.caption)
                .foregroundStyle(problem == nil ? Tokens.Colors.textMuted : Tokens.Colors.danger)
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: Tokens.Space.s8) {
                Spacer()
                Button("Cancelar", action: close).buttonStyle(.orbita(.secondary, height: Tokens.Size.buttonBar))
                Button("Salvar") { submit() }
                    .buttonStyle(.orbita(.primary, height: Tokens.Size.buttonBar))
                    .disabled(draft == nil || draft?.problem != nil || draft == budget || isSaving)
            }
        }
        .padding(Tokens.Space.s16)
        .frame(width: Tokens.Size.popover)
        .onChange(of: tokens) { failure = nil }
        .onChange(of: calls) { failure = nil }
    }

    private func submit() {
        guard let draft, draft.problem == nil, !isSaving else { return }
        isSaving = true
        Task {
            failure = await save(draft)
            isSaving = false
            if failure == nil { close() }
        }
    }
}

#if DEBUG
struct ModelsScreen_Previews: PreviewProvider {
    @MainActor
    private static func screen(
        keys: Set<ProviderID>, exhausted: Bool = false, claudeCode: DemoSystem.ClaudeCodeSample? = nil
    ) -> some View {
        var sample = exhausted ? DemoSystem.budgetExhausted : DemoSystem.design
        sample.keys = keys
        if let claudeCode {
            sample.anthropicAccess = .claudeCode
            sample.claudeCode = DemoSystem.claudeCode(claudeCode)
        }
        let client = DemoRuntimeClient(sample: sample)
        let system = SystemModel(client: client)
        system.start()
        return ModelsScreen(model: ProvidersModel(client: client), system: system)
            .frame(width: Tokens.Size.modelsPreview.width, height: Tokens.Size.modelsPreview.height)
    }

    static var previews: some View {
        screen(keys: []).previewDisplayName("Modelos · sem chave")
        screen(keys: [.anthropic]).previewDisplayName("Modelos · chave salva")
        screen(keys: [.anthropic], exhausted: true).previewDisplayName("Modelos · orçamento esgotado")
        // O acesso pelo Claude Code (fase 8), um estado por prévia.
        ForEach(DemoSystem.ClaudeCodeSample.allCases, id: \.self) { state in
            screen(keys: [.anthropic], claudeCode: state).previewDisplayName("Modelos · Claude Code · \(state.rawValue)")
        }
        BudgetEditor(owner: "Proxima", budget: Budget(), save: { _ in "O Helper não respondeu." }, close: {})
            .background(Tokens.Colors.surface)
            .previewDisplayName("Modelos · editor de limites")
    }
}
#endif
