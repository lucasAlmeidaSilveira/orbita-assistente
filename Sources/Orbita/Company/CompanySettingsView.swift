import SwiftUI
import OrbitaCore
import OrbitaDesign

/// Ajustes da empresa: o Claude Code deste Mac (por onde tudo sai), os limites do plano, o WhatsApp (conexão, Nunca
/// ler, retenção e transcrição), as skills do skills.sh, as APIs, o manual que todo agente lê e o consumo de hoje.
struct CompanySettingsView: View {
    let model: CompanyModel
    /// Os limites do plano; `nil` numa prévia que não os mostra.
    var plan: PlanUsageModel?
    /// O manual em edição; `nil` sem edição (a tela mostra o do Helper).
    @Binding var manualDraft: String?

    @State private var isReadingClaudeCode = false
    @State private var loginOpened = false
    @State private var isSavingManual = false

    var body: some View {
        ScrollViewReader { proxy in
        ScrollView {
            VStack(alignment: .leading, spacing: Tokens.Space.s16) {
                Text("Ajustes").font(Tokens.Fonts.configName).accessibilityAddTraits(.isHeader)
                if let notice = model.notice {
                    Text("✕ \(notice)")
                        .font(Tokens.Fonts.caption)
                        .foregroundStyle(Tokens.Colors.danger)
                        .fixedSize(horizontal: false, vertical: true)
                }
                claudeCode
                if let plan { PlanLimitsCard(plan: plan).disabled(!model.isConnected) }
                WhatsAppCard(model: model)
                SkillsCard(model: model).id(Self.skillsID)
                ApisCard(model: model).id(Self.apisID)
                manual
                usage
                Color.clear.frame(height: 0).id(Self.endID)
            }
            .frame(maxWidth: Tokens.Size.fichaColumn, alignment: .leading)
            .padding(Tokens.Space.s24)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .task {
            // `--scroll=skills`, `--scroll=apis` e `--scroll=fim`: as capturas do que fica abaixo da dobra.
            guard let target = LaunchOptions.current.scroll else { return }
            try? await Task.sleep(for: .milliseconds(300))
            if target == "skills" { proxy.scrollTo(Self.skillsID, anchor: .top) }
            if target == "apis" { proxy.scrollTo(Self.apisID, anchor: .top) }
            if target == "fim" { proxy.scrollTo(Self.endID, anchor: .bottom) }
        }
        }
        // Ler o consumo é ler o banco do Helper: nada chama o modelo por abrir a tela.
        .task(id: model.isConnected) { if model.isConnected { await model.loadUsage() } }
        // Com os Ajustes à vista, a hora dos limites anda e a leitura velha é refeita.
        .background(WindowVisibility { isVisible in
            isVisible ? plan?.sourcesDidOpen() : plan?.sourcesDidClose()
        })
        .onDisappear { plan?.sourcesDidClose() }
    }

    private static let skillsID = "skills"
    private static let apisID = "apis"
    private static let endID = "fim"

    // MARK: Claude Code

    private var status: ClaudeCodeStatus? { model.claudeCode ?? nil }

    private var claudeCode: some View {
        FichaCard("Claude Code", caption: "O Lume e os agentes chamam o modelo só pelo Claude Code deste Mac, com o login do seu plano. Não há chave de API.") {
            if let status {
                VStack(alignment: .leading, spacing: Tokens.Space.s2) {
                    Text("\(status.isReady ? "●" : "◐") \(status.text)")
                        .font(Tokens.Fonts.bodySemibold)
                        .foregroundStyle(status.isReady ? Tokens.Colors.accent : Tokens.Colors.attention)
                    if let line = status.versionLine() {
                        Text(line).font(Tokens.Fonts.caption).foregroundStyle(Tokens.Colors.textMuted)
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
                Text(model.isConnected ? "Lendo o Claude Code deste Mac…" : "Sem o Helper, não dá para ler o Claude Code.")
                    .font(Tokens.Fonts.body)
                    .foregroundStyle(Tokens.Colors.textMuted)
            }
            if loginOpened {
                Text(AccessTexts.loginOpened)
                    .font(Tokens.Fonts.caption)
                    .foregroundStyle(Tokens.Colors.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            HStack(spacing: Tokens.Space.s8) {
                if status?.offersLogin == true {
                    Button("Entrar no Claude Code") {
                        Task { loginOpened = await model.loginToClaudeCode() }
                    }
                    .buttonStyle(.orbita(status?.state == .otherCredential ? .secondary : .primary))
                    .orbitaTip("Abre o Terminal com claude auth login. O login acontece no próprio Claude Code.")
                }
                if status?.asksConfirmation == true {
                    Button("Usar assim mesmo") { Task { await model.acceptClaudeCodeCredential() } }
                        .buttonStyle(.orbita(.secondary))
                }
                Button(isReadingClaudeCode ? "Verificando…" : "Verificar de novo") {
                    isReadingClaudeCode = true
                    Task {
                        await model.refreshClaudeCode()
                        isReadingClaudeCode = false
                        loginOpened = false
                    }
                }
                .buttonStyle(.orbita(status?.state == .notInstalled ? .primary : .secondary))
                .disabled(isReadingClaudeCode)
            }
            .disabled(!model.isConnected)
            Text(AccessTexts.sharedLimit)
                .font(Tokens.Fonts.caption)
                .foregroundStyle(Tokens.Colors.textMuted)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    // MARK: Manual

    private var manualText: Binding<String> {
        Binding(
            get: { manualDraft ?? model.manual.text },
            set: { manualDraft = $0 == model.manual.text ? nil : $0 }
        )
    }

    private var manual: some View {
        FichaCard(
            "Manual da empresa",
            caption: "O que vale para todo mundo: como a equipe trabalha, o tom, o que nunca fazer. Todo agente e o Lume leem inteiro em todo turno.",
            count: (manualText.wrappedValue.count, CompanyManual.maxText)
        ) {
            PromptEditor(text: manualText, label: "Manual da empresa")
                .frame(height: Tokens.Size.contextEditor)
            HStack(spacing: Tokens.Space.s8) {
                Text(manualDraft == nil ? "● Salvo" : "◐ Mudanças por salvar")
                    .font(Tokens.Fonts.caption)
                    .foregroundStyle(manualDraft == nil ? Tokens.Colors.textMuted : Tokens.Colors.attention)
                Spacer(minLength: Tokens.Space.s8)
                Button("Descartar") { manualDraft = nil }
                    .buttonStyle(.orbita(.secondary))
                    .disabled(manualDraft == nil || isSavingManual)
                Button(isSavingManual ? "Salvando…" : "Salvar manual") {
                    guard let text = manualDraft else { return }
                    isSavingManual = true
                    Task {
                        if await model.saveManual(text) { manualDraft = nil }
                        isSavingManual = false
                    }
                }
                .buttonStyle(.orbita(.primary))
                .disabled(manualDraft == nil || isSavingManual || !model.isConnected)
            }
        }
    }

    // MARK: Consumo

    private var usage: some View {
        FichaCard("Consumo de hoje", caption: "Quanto cada um chamou o modelo hoje. Pelo Claude Code não há custo por token: conta no limite do plano.") {
            if model.usage.lines.isEmpty {
                Text("Nenhuma chamada hoje.").font(Tokens.Fonts.body).foregroundStyle(Tokens.Colors.textMuted)
            } else {
                VStack(alignment: .leading, spacing: Tokens.Space.s8) {
                    ForEach(model.usage.lines) { line in
                        HStack(spacing: Tokens.Space.s10) {
                            if line.account == .lume {
                                LumeStar(size: Tokens.Size.lumeBar)
                            } else {
                                PlanetSphere(color: model.agent(line.account)?.color ?? .cyan, size: Tokens.Size.lumeBar)
                                    .frame(width: Tokens.Size.lumeBar, height: Tokens.Size.lumeBar)
                            }
                            Text(name(of: line.account)).font(Tokens.Fonts.bodyMedium)
                            Spacer(minLength: Tokens.Space.s8)
                            Text("\(UsagePresentation.consumption(tokens: line.tokens)) · \(UsagePresentation.calls(line.calls))")
                                .font(Tokens.Fonts.mono11)
                                .foregroundStyle(Tokens.Colors.textTertiary)
                        }
                        .accessibilityElement(children: .combine)
                    }
                }
            }
        }
    }

    private func name(of account: AgentID) -> String {
        account == .lume ? "Lume" : model.agent(account)?.planet ?? "\(account.rawValue) (saiu da equipe)"
    }
}

/// Os limites do plano do Claude Code nos Ajustes: conectar, a leitura (as mesmas linhas do painel
/// da barra de menus), as preferências do anel e desconectar.
struct PlanLimitsCard: View {
    let plan: PlanUsageModel

    var body: some View {
        let state = plan.state
        FichaCard(
            "Limites do plano",
            caption: state.isConnected ? PlanUsagePresentation.connectedText : PlanUsagePresentation.disconnectedText
        ) {
            if state.isConnected {
                PlanUsageReadout(state: state, now: plan.now, isRequesting: plan.isRequesting) {
                    Task { await plan.refreshNow() }
                }
                VStack(spacing: 0) {
                    SettingRow(title: "Atualizar a cada", detail: "Ler os limites não chama nenhum modelo") {
                        SegmentedControl(
                            "Atualizar a cada",
                            options: PlanUsagePreferences.refreshChoices.map { .init($0, PlanUsagePresentation.interval($0)) },
                            selection: binding(\.refreshSeconds), fillsWidth: false
                        )
                    }
                    SettingRow(title: "O anel da barra de menus segue", detail: PlanUsagePresentation.ringHint) {
                        SegmentedControl(
                            "O anel da barra de menus segue",
                            options: PlanRingMetric.allCases.map { .init($0, PlanUsagePresentation.ringMetric($0)) },
                            selection: binding(\.ringMetric), fillsWidth: false
                        )
                    }
                    SettingRow(title: "Porcentagem na barra de menus", detail: "O número ao lado do anel") {
                        OrbitaToggle(isOn: binding(\.showsPercent), label: "Porcentagem na barra de menus")
                    }
                }
            }
            if let notice = plan.notice {
                Text("✕ \(notice)")
                    .font(Tokens.Fonts.caption)
                    .foregroundStyle(Tokens.Colors.danger)
                    .fixedSize(horizontal: false, vertical: true)
            }
            HStack(spacing: Tokens.Space.s12) {
                if state.isConnected {
                    Button("Desconectar") { Task { await plan.disconnect() } }
                        .buttonStyle(.orbita(.secondary))
                        .orbitaTip("Para de ler os limites e esquece a última leitura. A equipe segue trabalhando.")
                } else {
                    Button("Conectar os limites") { Task { await plan.connect() } }
                        .buttonStyle(.orbita(.primary))
                }
                Text(PlanUsagePresentation.privacyText)
                    .font(Tokens.Fonts.caption)
                    .foregroundStyle(Tokens.Colors.textMuted)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .disabled(plan.isRequesting)
        }
    }

    /// Cada mudança vai inteira ao Helper; a tela muda quando ele responde.
    private func binding<Value>(_ key: WritableKeyPath<PlanUsagePreferences, Value>) -> Binding<Value> {
        Binding(
            get: { plan.state.preferences[keyPath: key] },
            set: { value in
                var preferences = plan.state.preferences
                preferences[keyPath: key] = value
                Task { await plan.setPreferences(preferences) }
            }
        )
    }
}
