import SwiftUI
import OrbitaCore
import OrbitaDesign

/// Ajustes da empresa: o Claude Code deste Mac (por onde tudo sai), o WhatsApp (conexão, Nunca
/// ler, retenção e transcrição), o manual que todo agente lê e o consumo de hoje.
struct CompanySettingsView: View {
    let model: CompanyModel
    /// O manual em edição; `nil` sem edição (a tela mostra o do Helper).
    @Binding var manualDraft: String?

    @State private var isReadingClaudeCode = false
    @State private var loginOpened = false
    @State private var isSavingManual = false

    var body: some View {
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
                WhatsAppCard(model: model)
                manual
                usage
            }
            .frame(maxWidth: Tokens.Size.fichaColumn, alignment: .leading)
            .padding(Tokens.Space.s24)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        // Ler o consumo é ler o banco do Helper: nada chama o modelo por abrir a tela.
        .task(id: model.isConnected) { if model.isConnected { await model.loadUsage() } }
    }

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
