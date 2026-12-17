import SwiftUI
import OrbitaCore
import OrbitaDesign

/// Claude ou Kaggle: quem responde nos próximos turnos. Sem o endereço e o token, o Kaggle leva aos
/// Ajustes em vez de ligar.
struct EngineSelector: View {
    let model: CompanyModel
    let kaggle: KaggleStatus
    var fillsWidth = true
    /// Abre os Ajustes, onde fica o cartão Kaggle.
    var setUp: () -> Void = {}

    private var usesKaggle: Binding<Bool> {
        Binding(
            get: { kaggle.isSelected },
            set: { wanted in
                guard wanted != kaggle.isSelected else { return }
                guard !wanted || kaggle.isConfigured else { return setUp() }
                Task { await model.selectEngine(usesKaggle: wanted) }
            }
        )
    }

    var body: some View {
        SegmentedControl(
            "Quem responde", options: [.init(false, "Claude"), .init(true, "Kaggle")], selection: usesKaggle, fillsWidth: fillsWidth
        )
        .disabled(!model.isConnected || model.isSwitchingEngine)
        .orbitaTip(kaggle.isConfigured ? KaggleTexts.selectorTip : KaggleTexts.setupTip)
    }
}

/// O seletor no pé da barra lateral, com quem responde de verdade embaixo quando é o Kaggle.
struct EngineSidebarSection: View {
    let model: CompanyModel
    let setUp: () -> Void

    var body: some View {
        if let kaggle = model.kaggle {
            VStack(alignment: .leading, spacing: Tokens.Space.s6) {
                HUDLabel("Quem responde").accessibilityAddTraits(.isHeader)
                EngineSelector(model: model, kaggle: kaggle, setUp: setUp)
                if let line = kaggle.selectorLine {
                    Text(line.text)
                        .font(Tokens.Fonts.caption)
                        .foregroundStyle(line.tone.color)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .orbitaTip(kaggle.stateLine().text)
                }
            }
            .padding(.horizontal, Tokens.Space.s12)
            .padding(.vertical, Tokens.Space.s8)
        }
    }
}

extension KaggleStatus.Tone {
    var color: Color {
        switch self {
        case .ready: Tokens.Colors.accent
        case .attention: Tokens.Colors.attention
        case .refused: Tokens.Colors.danger
        case .quiet: Tokens.Colors.textMuted
        }
    }
}

/// O notebook do Kaggle nos Ajustes: quem responde, o endereço do túnel, o token e o modelo.
struct KaggleCard: View {
    let model: CompanyModel
    /// O endereço e o modelo em edição; `nil` mostra o guardado.
    @State private var address: String?
    @State private var name: String?
    @State private var token = ""
    @State private var work: Work?
    @State private var asksToForget = false

    private enum Work { case saving, checking }

    private var kaggle: KaggleStatus { model.kaggle ?? KaggleStatus() }

    private var draft: KaggleDraft {
        let typed = token.trimmingCharacters(in: .whitespacesAndNewlines)
        return KaggleDraft(address: address ?? kaggle.address, model: name ?? kaggle.model, token: typed.isEmpty ? nil : typed)
    }

    private var hasChanges: Bool {
        (address.map { $0 != kaggle.address } ?? false) || (name.map { $0 != kaggle.model } ?? false) || !token.isEmpty
    }

    var body: some View {
        FichaCard("Kaggle", caption: KaggleTexts.caption) {
            SettingRow(title: "Quem responde", detail: "Também na barra lateral, na barra de menus e no ⌥Espaço.") {
                EngineSelector(model: model, kaggle: kaggle, fillsWidth: false)
                    .disabled(!kaggle.isConfigured)
            }
            FichaField("ENDEREÇO DO TÚNEL") {
                PromptField(
                    "Endereço do túnel", text: Binding(get: { address ?? kaggle.address }, set: { address = $0 }),
                    prompt: "https://nome.trycloudflare.com"
                )
                .onSubmit(save)
            }
            HStack(alignment: .top, spacing: Tokens.Space.s12) {
                FichaField("TOKEN") {
                    SecretField(
                        "Token do notebook", text: $token,
                        prompt: kaggle.hasToken ? "Guardado no Keychain. Escreva só para trocar." : "Cole o valor da secret OLLAMA_TOKEN"
                    )
                    .onSubmit(save)
                }
                FichaField("MODELO") {
                    PromptField(
                        "Modelo no Ollama", text: Binding(get: { name ?? kaggle.model }, set: { name = $0 }), prompt: KaggleStatus.defaultModel
                    )
                    .onSubmit(save)
                }
                .frame(width: Tokens.Size.fichaColumn / 3)
            }
            let line = kaggle.stateLine()
            Text(line.text)
                .font(Tokens.Fonts.caption)
                .foregroundStyle(line.tone.color)
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: Tokens.Space.s8) {
                if hasChanges || !kaggle.isConfigured {
                    Button(work == .saving ? "Testando…" : "Salvar e testar", action: save)
                        .buttonStyle(.orbita(.primary))
                        .disabled(work != nil || draft.address.trimmingCharacters(in: .whitespaces).isEmpty)
                } else {
                    Button(work == .checking ? "Testando…" : "Testar conexão") { run(.checking) { await model.checkKaggle() } }
                        .buttonStyle(.orbita(.secondary))
                        .disabled(work != nil)
                }
                Spacer(minLength: Tokens.Space.s8)
                if !kaggle.address.isEmpty || kaggle.hasToken {
                    if asksToForget {
                        Button("Esquecer mesmo") {
                            asksToForget = false
                            run(.saving) { if await model.removeKaggle() { clear() } }
                        }
                        .buttonStyle(.orbita(.secondary))
                        Button("Manter") { asksToForget = false }.buttonStyle(.orbita(.secondary))
                    } else {
                        Button("Esquecer") { asksToForget = true }
                            .buttonStyle(.orbita(.secondary))
                            .orbitaTip("Apaga o endereço e tira o token do Keychain. Os turnos voltam para o Claude.")
                            .disabled(work != nil)
                    }
                }
            }
            note(KaggleTexts.note)
            note(KaggleTexts.limits)
        }
        .disabled(!model.isConnected)
    }

    private func note(_ text: String) -> some View {
        Text(text)
            .font(Tokens.Fonts.caption)
            .foregroundStyle(Tokens.Colors.textMuted)
            .fixedSize(horizontal: false, vertical: true)
    }

    private func save() {
        guard work == nil, hasChanges || !kaggle.isConfigured else { return }
        let draft = draft
        run(.saving) {
            // O que o Helper recusou fica no campo, para corrigir; o token aceito sai da tela.
            if await model.saveKaggle(draft) { clear() }
        }
    }

    private func clear() {
        address = nil
        name = nil
        token = ""
    }

    private func run(_ kind: Work, _ action: @escaping @MainActor () async -> Void) {
        work = kind
        Task {
            await action()
            work = nil
        }
    }
}

// MARK: Prévias

struct KaggleViews_Previews: PreviewProvider {
    static var previews: some View {
        ForEach(DemoCompany.KaggleSample.allCases, id: \.self) { sample in
            KagglePreview(sample: sample).previewDisplayName("Kaggle · \(sample.rawValue)")
        }
    }
}

private struct KagglePreview: View {
    let sample: DemoCompany.KaggleSample
    @State private var model: CompanyModel

    init(sample: DemoCompany.KaggleSample) {
        self.sample = sample
        _model = State(initialValue: CompanyModel(client: DemoCompanyClient(kaggle: DemoCompany.kaggle(sample))))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Tokens.Space.s16) {
            EngineSidebarSection(model: model) {}.frame(width: Tokens.Size.sidebar)
            KaggleCard(model: model)
        }
        .padding(Tokens.Space.s24)
        .frame(width: Tokens.Size.fichaColumn)
        .background(Tokens.Colors.bg)
        .preferredColorScheme(.dark)
        .task { model.start() }
    }
}
