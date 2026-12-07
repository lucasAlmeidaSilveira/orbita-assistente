import SwiftUI
import OrbitaCore
import OrbitaDesign

// MARK: Ajustes

/// As APIs nos Ajustes: as cadastradas (com as notas, quem chama, editar e remover) e o formulário
/// para cadastrar. A chave vai ao Helper, que a guarda no Keychain: a tela nunca a recebe de volta.
/// Nada aqui chama o modelo nem a API.
struct ApisCard: View {
    let model: CompanyModel

    /// A API no formulário; `nil` com o formulário fechado.
    @State private var form: ApiForm?
    @State private var isBusy = false
    @State private var problem: String?
    @State private var removing: ApiService?
    /// As APIs com as notas abertas.
    @State private var showing: Set<String> = []

    private var services: [ApiService] { model.apis.services }

    var body: some View {
        FichaCard("APIs", caption: CompanyPresentation.apisCaption) {
            if services.isEmpty, form == nil {
                note("Nenhuma API cadastrada.")
            }
            ForEach(services) { service in
                row(service)
            }
            if form != nil {
                ApiFormView(
                    form: Binding(get: { form ?? ApiForm() }, set: { form = $0 }),
                    isBusy: isBusy,
                    onCancel: { form = nil; problem = nil },
                    onSave: save
                )
            } else {
                Button("Cadastrar API…") {
                    form = ApiForm()
                    problem = nil
                }
                .buttonStyle(.orbita(.secondary, isCompact: true))
                .disabled(!model.isConnected || services.count >= ApiService.maxServices || isBusy)
                .orbitaTip("O endereço da API, a chave e as notas para os agentes.")
            }
            if let problem {
                Text("✕ \(problem)")
                    .font(Tokens.Fonts.caption)
                    .foregroundStyle(Tokens.Colors.danger)
                    .fixedSize(horizontal: false, vertical: true)
            }
            note(CompanyPresentation.apisPrivacy)
        }
        .alert("Remover \(removing?.name ?? "")?", isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } })) {
            Button("Remover", role: .destructive) {
                guard let service = removing else { return }
                run { await model.removeApi(service.name) }
            }
            Button("Cancelar", role: .cancel) {}
        } message: {
            Text(removalMessage)
        }
    }

    private var removalMessage: String {
        guard let service = removing else { return "" }
        let users = users(of: service)
        let base = "A API e a chave saem deste Mac"
        return users.isEmpty ? "\(base). Dá para cadastrar de novo depois." : "\(base), e ela sai da ficha de \(users.joined(separator: ", "))."
    }

    private func users(of service: ApiService) -> [String] {
        model.agents.filter { $0.apis.contains(service.name) }.map(\.planet)
    }

    /// Um pedido de cada vez.
    private func run(_ work: @escaping @MainActor () async -> String?) {
        guard !isBusy else { return }
        isBusy = true
        problem = nil
        Task {
            problem = await work()
            isBusy = false
        }
    }

    private func save() {
        guard let draft = form?.draft else { return }
        run {
            let problem = await model.saveApi(draft)
            if problem == nil { self.form = nil }
            return problem
        }
    }

    // MARK: Cadastradas

    private func row(_ service: ApiService) -> some View {
        let isShowing = showing.contains(service.name)
        return VStack(alignment: .leading, spacing: Tokens.Space.s6) {
            HStack(alignment: .top, spacing: Tokens.Space.s12) {
                VStack(alignment: .leading, spacing: Tokens.Space.s2) {
                    Text(service.name).font(Tokens.Fonts.mono12).foregroundStyle(Tokens.Colors.textPrimary)
                    Text(service.url)
                        .font(Tokens.Fonts.small)
                        .foregroundStyle(Tokens.Colors.textMuted)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Text(CompanyPresentation.apiDetail(service))
                        .font(Tokens.Fonts.small)
                        .foregroundStyle(Tokens.Colors.textMuted)
                    Text(CompanyPresentation.apiUsers(users(of: service)))
                        .font(Tokens.Fonts.small)
                        .foregroundStyle(Tokens.Colors.textMuted)
                }
                .accessibilityElement(children: .combine)
                Spacer(minLength: Tokens.Space.s8)
                if !service.notes.isEmpty {
                    Button(isShowing ? "Fechar" : "Notas") {
                        if isShowing { showing.remove(service.name) } else { showing.insert(service.name) }
                    }
                    .buttonStyle(.orbita(.secondary, isCompact: true))
                    .accessibilityLabel("\(isShowing ? "Fechar" : "Ver") as notas de \(service.name)")
                }
                Button("Editar") {
                    form = ApiForm(service)
                    problem = nil
                }
                .buttonStyle(.orbita(.secondary, isCompact: true))
                .accessibilityLabel("Editar a API \(service.name)")
                .disabled(!model.isConnected || isBusy || form != nil)
                Button("Remover") { removing = service }
                    .buttonStyle(.orbita(.secondary, isCompact: true))
                    .accessibilityLabel("Remover a API \(service.name)")
                    .disabled(!model.isConnected || isBusy)
            }
            if isShowing, !service.notes.isEmpty {
                Text(service.notes)
                    .font(Tokens.Fonts.caption)
                    .foregroundStyle(Tokens.Colors.textSecondary)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.top, Tokens.Space.s4)
            }
        }
        .padding(.vertical, Tokens.Space.s8)
        .padding(.horizontal, Tokens.Space.s12)
        .overlay(RoundedRectangle(cornerRadius: Tokens.Radius.control).strokeBorder(Tokens.Colors.borderStrong, lineWidth: Tokens.Stroke.hairline))
    }

    private func note(_ text: String) -> some View {
        Text(text)
            .font(Tokens.Fonts.caption)
            .foregroundStyle(Tokens.Colors.textMuted)
            .fixedSize(horizontal: false, vertical: true)
    }
}

/// A API no formulário. A chave começa vazia: ao editar, vazia mantém a guardada.
struct ApiForm: Equatable {
    var name = ""
    var url = ""
    var keyHeader = ApiService.defaultKeyHeader
    var keyPrefix = ApiService.defaultKeyPrefix
    var key = ""
    var notes = ""
    /// Ao editar: tira a chave guardada.
    var removesKey = false
    /// Há uma chave guardada (ao editar).
    var hasKey = false
    var isNew = true

    init() {}

    init(_ service: ApiService) {
        name = service.name
        url = service.url
        keyHeader = service.keyHeader
        keyPrefix = service.keyPrefix
        notes = service.notes
        hasKey = service.hasKey
        isNew = false
    }

    /// O que vai ao Helper. Ao editar, a chave vazia não muda a guardada.
    var draft: ApiServiceDraft {
        let typed = key.trimmingCharacters(in: .whitespacesAndNewlines)
        let newKey: String? = removesKey ? "" : typed.isEmpty ? (isNew ? "" : nil) : typed
        return ApiServiceDraft(name: name, url: url, keyHeader: keyHeader, keyPrefix: keyPrefix, key: newKey, notes: notes)
    }
}

/// O formulário de cadastrar ou editar uma API.
private struct ApiFormView: View {
    @Binding var form: ApiForm
    let isBusy: Bool
    let onCancel: () -> Void
    let onSave: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: Tokens.Space.s8) {
            HStack(alignment: .top, spacing: Tokens.Space.s12) {
                FichaField("NOME") {
                    if form.isNew {
                        PromptField("Nome da API", text: $form.name, prompt: "nome-curto")
                    } else {
                        Text(form.name).font(Tokens.Fonts.mono12).foregroundStyle(Tokens.Colors.textSecondary)
                    }
                }
                .frame(width: Tokens.Size.fichaColumn / 4)
                FichaField("ENDEREÇO") {
                    PromptField("Endereço da API", text: $form.url, prompt: "https://painel.exemplo.com")
                }
            }
            HStack(alignment: .top, spacing: Tokens.Space.s12) {
                FichaField("CABEÇALHO DA CHAVE") {
                    PromptField("Cabeçalho da chave", text: $form.keyHeader, prompt: "Authorization")
                }
                .frame(width: Tokens.Size.fichaColumn / 4)
                FichaField("ANTES DA CHAVE") {
                    PromptField("O que vem antes da chave", text: $form.keyPrefix, prompt: "Bearer ")
                }
                .frame(width: Tokens.Size.fichaColumn / 5)
                FichaField("CHAVE") {
                    SecretField(
                        "Chave da API", text: $form.key,
                        prompt: form.hasKey && !form.removesKey ? "Guardada no Keychain. Escreva só para trocar." : "Cole a chave"
                    )
                    .disabled(form.removesKey)
                }
            }
            VStack(alignment: .leading, spacing: Tokens.Space.s4) {
                Text("NOTAS PARA OS AGENTES")
                    .font(Tokens.Fonts.mono11)
                    .tracking(1)
                    .foregroundStyle(Tokens.Colors.textMuted)
                PromptEditor(text: $form.notes, label: "Notas para os agentes sobre a API")
                    .frame(height: 132)
                Text(CompanyPresentation.apiNotesHint)
                    .font(Tokens.Fonts.caption)
                    .foregroundStyle(Tokens.Colors.textMuted)
                    .fixedSize(horizontal: false, vertical: true)
            }
            HStack(spacing: Tokens.Space.s8) {
                if form.hasKey {
                    ChoiceChip("Tirar a chave guardada", isSelected: form.removesKey, showsCheck: true) {
                        form.removesKey.toggle()
                        if form.removesKey { form.key = "" }
                    }
                    .orbitaTip("A API passa a ser chamada sem chave, e a guardada sai do Keychain.")
                }
                Spacer(minLength: Tokens.Space.s8)
                Button("Cancelar", action: onCancel)
                    .buttonStyle(.orbita(.secondary))
                    .disabled(isBusy)
                Button(form.isNew ? "Cadastrar" : "Salvar", action: onSave)
                    .buttonStyle(.orbita(.primary))
                    .disabled(
                        isBusy || form.name.trimmingCharacters(in: .whitespaces).isEmpty || form.url.trimmingCharacters(in: .whitespaces).isEmpty
                    )
            }
        }
        .padding(Tokens.Space.s12)
        .overlay(RoundedRectangle(cornerRadius: Tokens.Radius.control).strokeBorder(Tokens.Colors.borderStrong, lineWidth: Tokens.Stroke.hairline))
    }
}

/// Um campo de uma linha que não mostra o que foi escrito.
private struct SecretField: View {
    private let label: String
    @Binding private var text: String
    private let prompt: String

    init(_ label: String, text: Binding<String>, prompt: String) {
        self.label = label
        self._text = text
        self.prompt = prompt
    }

    var body: some View {
        ZStack(alignment: .topLeading) {
            if text.isEmpty {
                Text(prompt)
                    .foregroundStyle(Tokens.Colors.textMuted)
                    .lineLimit(1)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
            SecureField("", text: $text)
                .textFieldStyle(.plain)
                .foregroundStyle(Tokens.Colors.textPrimary)
                .accessibilityLabel(label)
        }
        .font(Tokens.Fonts.body)
    }
}

// MARK: Ficha

/// As APIs da ficha (só com a habilidade Rotas de API): uma marca por API cadastrada. O agente
/// chama qualquer rota das marcadas. Vale ao Salvar.
struct ApisFichaCard: View {
    let model: CompanyModel
    let planet: String
    @Binding var apis: [String]

    private var services: [ApiService] { model.apis.services }

    var body: some View {
        FichaCard("Rotas de API", caption: CompanyPresentation.apisFichaCaption(planet: planet)) {
            if services.isEmpty {
                note("Nenhuma API cadastrada. Cadastre em Ajustes, no cartão APIs.")
            } else {
                FlowLayout(spacing: Tokens.Space.s8) {
                    ForEach(services) { service in
                        let isOn = apis.contains(service.name)
                        ChoiceChip("\(service.name) · \(CompanyPresentation.apiHost(service))", isSelected: isOn, showsCheck: true) {
                            if isOn {
                                apis.removeAll { $0 == service.name }
                            } else {
                                apis.append(service.name)
                                apis.sort()
                            }
                        }
                        .orbitaTip(service.notes.isEmpty ? "Qualquer rota de \(service.url)." : service.notes)
                        .accessibilityLabel("API \(service.name), \(service.url)\(isOn ? ", marcada" : "")")
                    }
                }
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

// MARK: Prévias

struct ApiViews_Previews: PreviewProvider {
    static var previews: some View {
        let model = CompanyModel(client: DemoCompanyClient())
        Group {
            ApisCard(model: model).previewDisplayName("Ajustes · APIs")
            ApisFichaCard(model: model, planet: "Io", apis: .constant(["painel"]))
                .previewDisplayName("Ficha · rotas de API")
        }
        .padding(Tokens.Space.s24)
        .frame(width: Tokens.Size.fichaColumn)
        .background(Tokens.Colors.bg)
        .task { model.start() }
    }
}
