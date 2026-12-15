import SwiftUI
import OrbitaCore
import OrbitaDesign

// MARK: Ajustes

/// Os conectores nos Ajustes: os cadastrados (com as ferramentas, quem usa, entrar, atualizar,
/// editar e remover) e o formulário para cadastrar. O login acontece no navegador e fica no Helper,
/// que o guarda no Keychain: a tela nunca o recebe. Nada aqui chama o modelo.
struct ConnectorsCard: View {
    let model: CompanyModel

    /// O conector no formulário; `nil` com o formulário fechado.
    @State private var form: ConnectorForm?
    @State private var isBusy = false
    @State private var problem: String?
    @State private var removing: Connector?
    /// Os conectores com as ferramentas abertas.
    @State private var showing: Set<String> = []
    @Environment(\.openURL) private var openURL

    private var connectors: [Connector] { model.connectors.connectors }

    var body: some View {
        FichaCard("Conectores", caption: CompanyPresentation.connectorsCaption) {
            if connectors.isEmpty, form == nil {
                note("Nenhum conector cadastrado.")
            }
            ForEach(connectors) { connector in
                row(connector)
            }
            if form != nil {
                ConnectorFormView(
                    form: Binding(get: { form ?? ConnectorForm() }, set: { form = $0 }),
                    isBusy: isBusy,
                    taken: connectors.map(\.name),
                    onCancel: { form = nil; problem = nil },
                    onSave: save
                )
            } else {
                HStack(spacing: Tokens.Space.s8) {
                    Button("Conectar Supabase…") { open(ConnectorForm(kind: .supabase, taken: connectors.map(\.name))) }
                        .orbitaTip("O banco, os registros e as funções de um projeto seu no Supabase.")
                    Button("Outro conector…") { open(ConnectorForm(kind: .other)) }
                        .orbitaTip("Qualquer servidor MCP com endereço na internet.")
                }
                .buttonStyle(.orbita(.secondary, isCompact: true))
                .disabled(!model.isConnected || connectors.count >= Connector.maxConnectors || isBusy)
            }
            if let problem {
                Text("✕ \(problem)")
                    .font(Tokens.Fonts.caption)
                    .foregroundStyle(Tokens.Colors.danger)
                    .fixedSize(horizontal: false, vertical: true)
            }
            note(CompanyPresentation.connectorsPrivacy)
        }
        .alert("Remover \(removing?.name ?? "")?", isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } })) {
            Button("Remover", role: .destructive) {
                guard let connector = removing else { return }
                run { await model.removeConnector(connector.name) }
            }
            Button("Cancelar", role: .cancel) {}
        } message: {
            Text(removalMessage)
        }
    }

    private var removalMessage: String {
        guard let connector = removing else { return "" }
        let users = users(of: connector)
        let base = "O conector e o login saem deste Mac"
        return users.isEmpty ? "\(base). Dá para conectar de novo depois." : "\(base), e ele sai da ficha de \(users.joined(separator: ", "))."
    }

    private func users(of connector: Connector) -> [String] {
        model.agents.filter { $0.connectors.contains { $0.name == connector.name } }.map(\.planet)
    }

    private func open(_ fresh: ConnectorForm) {
        form = fresh
        problem = nil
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

    /// Grava e, quando é com a conta do usuário e ainda falta entrar, já abre o navegador.
    private func save() {
        guard let draft = form?.draft else { return }
        run {
            if let problem = await model.saveConnector(draft) { return problem }
            self.form = nil
            let name = draft.normalized.name
            guard draft.auth == .login, model.connectors.connector(name)?.isConnected == false else { return nil }
            return await signIn(name)
        }
    }

    private func signIn(_ name: String) async -> String? {
        let result = await model.connectConnector(name)
        if let page = result.page { openURL(page) }
        return result.problem
    }

    // MARK: Cadastrados

    private func row(_ connector: Connector) -> some View {
        let isShowing = showing.contains(connector.name)
        let isWaiting = model.connectors.waiting.contains(connector.name)
        return VStack(alignment: .leading, spacing: Tokens.Space.s6) {
            VStack(alignment: .leading, spacing: Tokens.Space.s2) {
                Text(connector.name).font(Tokens.Fonts.mono12).foregroundStyle(Tokens.Colors.textPrimary)
                Text(connector.url)
                    .font(Tokens.Fonts.small)
                    .foregroundStyle(Tokens.Colors.textMuted)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Text(CompanyPresentation.connectorDetail(connector, isWaiting: isWaiting))
                    .font(Tokens.Fonts.small)
                    .foregroundStyle(Tokens.Colors.textMuted)
                Text(CompanyPresentation.connectorUsers(users(of: connector)))
                    .font(Tokens.Fonts.small)
                    .foregroundStyle(Tokens.Colors.textMuted)
            }
            .accessibilityElement(children: .combine)
            if let problem = connector.problem, !isWaiting {
                Text("✕ \(problem)")
                    .font(Tokens.Fonts.caption)
                    .foregroundStyle(Tokens.Colors.danger)
                    .fixedSize(horizontal: false, vertical: true)
            }
            actions(connector, isShowing: isShowing, isWaiting: isWaiting)
            if isShowing { tools(connector) }
        }
        .padding(.vertical, Tokens.Space.s8)
        .padding(.horizontal, Tokens.Space.s12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .overlay(RoundedRectangle(cornerRadius: Tokens.Radius.control).strokeBorder(Tokens.Colors.borderStrong, lineWidth: Tokens.Stroke.hairline))
    }

    private func actions(_ connector: Connector, isShowing: Bool, isWaiting: Bool) -> some View {
        FlowLayout(spacing: Tokens.Space.s8) {
            if isWaiting {
                Button("Desistir do login") { run { await model.cancelConnectorLogin(connector.name) } }
                    .accessibilityLabel("Desistir do login de \(connector.name)")
            } else if connector.auth == .login, !connector.isConnected {
                Button("Entrar") { run { await signIn(connector.name) } }
                    .orbitaTip("Abre a página do serviço no navegador. O login volta para o Órbita.")
                    .accessibilityLabel("Entrar em \(connector.name)")
            } else {
                Button(connector.isConnected ? "Atualizar" : "Tentar de novo") { run { await model.refreshConnector(connector.name) } }
                    .orbitaTip("Lê de novo as ferramentas que o serviço oferece.")
                    .accessibilityLabel("Atualizar as ferramentas de \(connector.name)")
            }
            if !connector.tools.isEmpty {
                Button(isShowing ? "Fechar" : "Ferramentas") {
                    if isShowing { showing.remove(connector.name) } else { showing.insert(connector.name) }
                }
                .accessibilityLabel("\(isShowing ? "Fechar" : "Ver") as ferramentas de \(connector.name)")
            }
            Button("Editar") { open(ConnectorForm(connector)) }
                .accessibilityLabel("Editar o conector \(connector.name)")
                .disabled(form != nil || isWaiting)
            Button("Remover") { removing = connector }
                .accessibilityLabel("Remover o conector \(connector.name)")
        }
        .buttonStyle(.orbita(.secondary, isCompact: true))
        .disabled(!model.isConnected || isBusy)
    }

    private func tools(_ connector: Connector) -> some View {
        VStack(alignment: .leading, spacing: Tokens.Space.s4) {
            ForEach(connector.tools) { tool in
                HStack(alignment: .firstTextBaseline, spacing: Tokens.Space.s8) {
                    Text(tool.name).font(Tokens.Fonts.mono11).foregroundStyle(Tokens.Colors.textSecondary)
                    Text(tool.isRead ? "só lê" : "pode mudar")
                        .font(Tokens.Fonts.small)
                        .foregroundStyle(tool.isRead ? Tokens.Colors.textMuted : Tokens.Colors.accent)
                    Text(tool.summary)
                        .font(Tokens.Fonts.small)
                        .foregroundStyle(Tokens.Colors.textMuted)
                        .lineLimit(1)
                }
                .accessibilityElement(children: .combine)
            }
        }
        .padding(.top, Tokens.Space.s4)
    }

    private func note(_ text: String) -> some View {
        Text(text)
            .font(Tokens.Fonts.caption)
            .foregroundStyle(Tokens.Colors.textMuted)
            .fixedSize(horizontal: false, vertical: true)
    }
}

/// O conector no formulário. O Supabase pede só o projeto e o só leitura; o resto, o endereço. A
/// chave começa vazia: ao editar, vazia mantém a guardada.
struct ConnectorForm: Equatable {
    enum Kind: Equatable { case supabase, other }

    var kind = Kind.supabase
    var name = ""
    var project = ""
    var readOnly = true
    var url = ""
    var auth = ConnectorAuth.login
    var key = ""
    var notes = ""
    var isNew = true
    /// Há uma chave guardada (ao editar).
    var hasKey = false

    /// `taken`: os nomes em uso. O segundo do Supabase já vem com outro nome.
    init(kind: Kind = .supabase, taken: [String] = []) {
        self.kind = kind
        guard kind == .supabase else { return }
        name = (["supabase"] + (2...Connector.maxConnectors + 1).map { "supabase-\($0)" }).first { !taken.contains($0) } ?? ""
    }

    init(_ connector: Connector) {
        name = connector.name
        url = connector.url
        auth = connector.auth
        notes = connector.notes
        hasKey = connector.auth == .key
        isNew = false
        kind = .other
        // O do Supabase volta às escolhas do formulário, se o endereço só tem elas.
        let items = URLComponents(string: connector.url)?.queryItems ?? []
        let project = items.first { $0.name == "project_ref" }?.value ?? ""
        let readOnly = items.contains { $0.name == "read_only" && $0.value == "true" }
        if SupabaseConnector.address(project: project, readOnly: readOnly) == connector.url {
            kind = .supabase
            self.project = project
            self.readOnly = readOnly
        }
    }

    var address: String {
        kind == .supabase ? SupabaseConnector.address(project: project, readOnly: readOnly) : url
    }

    /// Por que o formulário ainda não serve, no que só ele sabe; o resto o Helper confere. Para o
    /// Helper, gravar um nome que já existe é editar: aqui, um conector novo não toma o lugar de outro.
    func problem(taken: [String]) -> String? {
        if isNew, taken.contains(draft.normalized.name) { return "Já existe um conector com esse nome. Escolha outro, ou edite o que existe." }
        let project = project.trimmingCharacters(in: .whitespacesAndNewlines)
        guard kind == .supabase, !project.isEmpty, !SupabaseConnector.isProject(project) else { return nil }
        return "O código do projeto só tem letras minúsculas e dígitos."
    }

    func isComplete(taken: [String]) -> Bool {
        !name.trimmingCharacters(in: .whitespaces).isEmpty && !address.trimmingCharacters(in: .whitespaces).isEmpty && problem(taken: taken) == nil
            && (auth != .key || hasKey || !key.trimmingCharacters(in: .whitespaces).isEmpty)
    }

    var draft: ConnectorDraft {
        ConnectorDraft(name: name, url: address, auth: auth, key: key, notes: notes)
    }
}

/// O formulário de cadastrar ou editar um conector.
private struct ConnectorFormView: View {
    @Binding var form: ConnectorForm
    let isBusy: Bool
    /// Os nomes em uso.
    let taken: [String]
    let onCancel: () -> Void
    let onSave: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: Tokens.Space.s8) {
            HStack(alignment: .top, spacing: Tokens.Space.s12) {
                FichaField("NOME") {
                    if form.isNew {
                        PromptField("Nome do conector", text: $form.name, prompt: "nome-curto")
                    } else {
                        Text(form.name).font(Tokens.Fonts.mono12).foregroundStyle(Tokens.Colors.textSecondary)
                    }
                }
                .frame(width: Tokens.Size.fichaColumn / 4)
                if form.kind == .supabase {
                    FichaField("PROJETO") {
                        PromptField("Código do projeto no Supabase", text: $form.project, prompt: "Vazio: todos os da conta")
                    }
                } else {
                    FichaField("ENDEREÇO") {
                        PromptField("Endereço do servidor MCP", text: $form.url, prompt: "https://mcp.exemplo.com/mcp")
                    }
                }
            }
            if form.kind == .supabase {
                ChoiceChip("Só leitura", isSelected: form.readOnly, showsCheck: true) { form.readOnly.toggle() }
                hint(CompanyPresentation.supabaseHint(project: form.project, readOnly: form.readOnly))
            }
            if let problem = form.problem(taken: taken) {
                Text("✕ \(problem)")
                    .font(Tokens.Fonts.caption)
                    .foregroundStyle(Tokens.Colors.danger)
                    .fixedSize(horizontal: false, vertical: true)
            }
            FlowLayout(spacing: Tokens.Space.s8) {
                auth("Entrar com a conta", .login)
                auth("Chave de acesso", .key)
                if form.kind == .other { auth("Sem login", .none) }
            }
            if form.auth == .key {
                FichaField("CHAVE") {
                    SecretField(
                        "Chave de acesso", text: $form.key,
                        prompt: form.hasKey ? "Guardada no Keychain. Escreva só para trocar." : "Cole a chave"
                    )
                }
            }
            VStack(alignment: .leading, spacing: Tokens.Space.s4) {
                Text("NOTAS PARA OS AGENTES")
                    .font(Tokens.Fonts.mono11)
                    .tracking(1)
                    .foregroundStyle(Tokens.Colors.textMuted)
                PromptEditor(text: $form.notes, label: "Notas para os agentes sobre o conector")
                    .frame(height: 72)
                hint(CompanyPresentation.connectorNotesHint)
            }
            HStack(spacing: Tokens.Space.s8) {
                Spacer(minLength: Tokens.Space.s8)
                Button("Cancelar", action: onCancel)
                    .buttonStyle(.orbita(.secondary))
                    .disabled(isBusy)
                Button(form.isNew ? (form.auth == .login ? "Entrar no navegador" : "Conectar") : "Salvar", action: onSave)
                    .buttonStyle(.orbita(.primary))
                    .disabled(isBusy || !form.isComplete(taken: taken))
            }
        }
        .padding(Tokens.Space.s12)
        .overlay(RoundedRectangle(cornerRadius: Tokens.Radius.control).strokeBorder(Tokens.Colors.borderStrong, lineWidth: Tokens.Stroke.hairline))
    }

    private func auth(_ title: String, _ value: ConnectorAuth) -> some View {
        ChoiceChip(title, isSelected: form.auth == value, showsCheck: true) { form.auth = value }
    }

    private func hint(_ text: String) -> some View {
        Text(text)
            .font(Tokens.Fonts.caption)
            .foregroundStyle(Tokens.Colors.textMuted)
            .fixedSize(horizontal: false, vertical: true)
    }
}

// MARK: Ficha

/// Os conectores da ficha (só com a habilidade Conectores): uma marca por conector cadastrado e, nos
/// marcados, se o agente só consulta ou também muda dados. Vale ao Salvar.
struct ConnectorsFichaCard: View {
    let model: CompanyModel
    let planet: String
    @Binding var connectors: [AgentConnector]

    var body: some View {
        FichaCard("Conectores", caption: CompanyPresentation.connectorsFichaCaption(planet: planet)) {
            if model.connectors.connectors.isEmpty {
                Text("Nenhum conector cadastrado. Conecte em Ajustes, no cartão Conectores.")
                    .font(Tokens.Fonts.caption)
                    .foregroundStyle(Tokens.Colors.textMuted)
                    .fixedSize(horizontal: false, vertical: true)
            }
            ForEach(model.connectors.connectors) { connector in
                row(connector)
            }
        }
    }

    private func row(_ connector: Connector) -> some View {
        let index = connectors.firstIndex { $0.name == connector.name }
        return HStack(spacing: Tokens.Space.s8) {
            ChoiceChip(connector.name, isSelected: index != nil, showsCheck: true) {
                if let index {
                    connectors.remove(at: index)
                } else {
                    connectors.append(AgentConnector(name: connector.name))
                    connectors.sort { $0.name < $1.name }
                }
            }
            .orbitaTip(connector.notes.isEmpty ? CompanyPresentation.connectorDetail(connector) : connector.notes)
            .accessibilityLabel("Conector \(connector.name)\(index != nil ? ", marcado" : "")")
            if let index {
                access("Só consulta", of: index, canChange: false)
                access("Consulta e muda", of: index, canChange: true)
            }
            Spacer(minLength: 0)
            if !connector.isConnected {
                Text("não conectado").font(Tokens.Fonts.small).foregroundStyle(Tokens.Colors.danger)
            }
        }
    }

    private func access(_ title: String, of index: Int, canChange: Bool) -> some View {
        ChoiceChip(title, isSelected: connectors[index].canChange == canChange) { connectors[index].canChange = canChange }
            .accessibilityLabel("\(title) em \(connectors[index].name)")
    }
}

// MARK: Prévias

struct ConnectorViews_Previews: PreviewProvider {
    static var previews: some View {
        let model = CompanyModel(client: DemoCompanyClient())
        Group {
            ConnectorsCard(model: model).previewDisplayName("Ajustes · Conectores")
            ConnectorsFichaCard(model: model, planet: "Io", connectors: .constant([AgentConnector(name: "supabase")]))
                .previewDisplayName("Ficha · conectores")
        }
        .padding(Tokens.Space.s24)
        .frame(width: Tokens.Size.fichaColumn)
        .background(Tokens.Colors.bg)
        .task { model.start() }
    }
}
