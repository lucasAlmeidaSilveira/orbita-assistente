import SwiftUI
import OrbitaCore
import OrbitaDesign

/// A ficha em edição: o que o Helper tem (`base`) e o que está na tela (`agent`). Fica na casca,
/// para a edição não se perder ao trocar de aba ou de agente.
struct FichaDraft: Equatable {
    var base: Agent
    var agent: Agent
    var issues: [AgentIssue] = []

    init(_ agent: Agent) {
        base = agent
        self.agent = agent
    }

    var isDirty: Bool { agent != base }

    /// O Helper mandou a ficha de novo. Sem edição, a tela segue o Helper. Com edição, só a memória
    /// que o próprio agente reescreveu entra (se você não mexeu nela): o resto espera o Salvar,
    /// que o Helper recusa se a ficha mudou por outro caminho.
    mutating func follow(_ saved: Agent) {
        guard saved != base else { return }
        if !isDirty {
            self = FichaDraft(saved)
        } else if saved.version == base.version, agent.memory == base.memory {
            agent.memory = saved.memory
            base = saved
        }
    }

    /// A ficha mudou no Helper por outro caminho enquanto você editava.
    /// O nome curto de um repositório novo: o da pasta, com um número se já houver um igual.
    static func repositoryName(for path: String, among repositories: [AgentRepository]) -> String {
        let base = (path as NSString).lastPathComponent
        var name = base
        var number = 2
        while repositories.contains(where: { $0.name == name }) {
            name = "\(base)-\(number)"
            number += 1
        }
        return name
    }

    func isStale(against saved: Agent) -> Bool {
        isDirty && saved.version != base.version
    }
}

/// A ficha do agente: o contexto, que é o que o define, as habilidades, a memória, as skills do skills.sh, os repositórios,
/// os bancos de dados, as rotas de API, os conectores e a escuta (só com a habilidade), a rotina, o nome, o cargo, o modelo, o esforço e a cor. Editar é direto e vale ao Salvar; criar é só pelo Lume.
struct AgentFichaView: View {
    let model: CompanyModel
    /// A ficha como o Helper a tem agora.
    let saved: Agent
    @Binding var draft: FichaDraft
    /// Chamado depois de apagar.
    var onDeleted: () -> Void = {}

    @State private var isSaving = false
    @State private var confirmsDeletion = false

    private var agent: Agent { draft.agent }

    var body: some View {
        VStack(spacing: 0) {
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(alignment: .leading, spacing: Tokens.Space.s16) {
                        context
                        HStack(alignment: .top, spacing: Tokens.Space.s16) {
                            skills
                            memory
                        }
                        PacksCard(model: model, planet: saved.planet, packs: $draft.agent.packs)
                        if agent.skills.contains(.code) { repositories }
                        if agent.skills.contains(.database) {
                            DatabaseCard(planet: saved.planet, databases: $draft.agent.databases)
                        }
                        if agent.skills.contains(.api) {
                            ApisFichaCard(model: model, planet: saved.planet, apis: $draft.agent.apis)
                        }
                        if agent.skills.contains(.connectors) {
                            ConnectorsFichaCard(model: model, planet: saved.planet, connectors: $draft.agent.connectors)
                        }
                        if agent.skills.contains(.readWhatsApp) {
                            ListenCard(
                                model: model, planet: saved.planet, listen: $draft.agent.listen,
                                triageModel: $draft.agent.triageModel, fichaModel: agent.model.model
                            )
                        }
                        RoutineCard(planet: saved.planet, routine: $draft.agent.routine)
                        identity
                        Color.clear.frame(height: 0).id(Self.endID)
                    }
                    .frame(maxWidth: Tokens.Size.fichaColumn, alignment: .leading)
                    .padding(Tokens.Space.s24)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .task {
                    // `--scroll=fim`: a captura do fim da ficha.
                    guard LaunchOptions.current.scroll == "fim" else { return }
                    try? await Task.sleep(for: .milliseconds(300))
                    proxy.scrollTo(Self.endID, anchor: .bottom)
                }
            }
            Hairline(axis: .horizontal)
            footer
        }
        .onChange(of: saved, initial: true) { draft.follow(saved) }
        .alert("Apagar \(saved.planet)?", isPresented: $confirmsDeletion) {
            Button("Apagar", role: .destructive) {
                Task { if await model.delete(saved.id) { onDeleted() } }
            }
            Button("Cancelar", role: .cancel) {}
        } message: {
            Text("A ficha, a memória e a conversa direta saem junto. Não dá para desfazer.")
        }
    }

    private static let endID = "fim"

    // MARK: Contexto

    private var context: some View {
        FichaCard(
            "Contexto",
            caption: "O texto que define \(saved.planet). Vai inteiro em todo turno, junto do manual da empresa e da memória.",
            count: (agent.context.count, Agent.maxContext)
        ) {
            PromptEditor(text: $draft.agent.context, label: "Contexto de \(saved.planet)")
                .frame(height: Tokens.Size.contextEditor)
        }
    }

    // MARK: Habilidades

    private var skills: some View {
        FichaCard("Habilidades", caption: nil) {
            FlowLayout(spacing: Tokens.Space.s8) {
                Chip("Conversar · sempre")
                    .orbitaTip("Todo agente conversa com você e, com o expediente ligado, com a equipe.")
                ForEach(Skill.allCases, id: \.self) { skill in
                    ChoiceChip(skill.label, isSelected: agent.skills.contains(skill), showsCheck: true) {
                        if agent.skills.contains(skill) {
                            draft.agent.skills.remove(skill)
                            // A habilidade que sai leva junto o que só ela usa.
                            if skill == .code { draft.agent.repositories = [] }
                            if skill == .database { draft.agent.databases = [] }
                            if skill == .api { draft.agent.apis = [] }
                            if skill == .connectors { draft.agent.connectors = [] }
                            if skill == .readWhatsApp {
                                draft.agent.listen = []
                                draft.agent.triageModel = nil
                            }
                        } else {
                            draft.agent.skills.insert(skill)
                        }
                    }
                    .orbitaTip(skill.note.prefix(1).uppercased() + skill.note.dropFirst() + ".")
                    .accessibilityLabel("\(skill.label): \(skill.note)")
                }
            }
            Text(CompanyPresentation.skillsNote)
                .font(Tokens.Fonts.caption)
                .foregroundStyle(Tokens.Colors.textMuted)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    // MARK: Repositórios

    private var repositories: some View {
        FichaCard(
            "Repositórios",
            caption: "As pastas que \(saved.planet) lê. Mudar o código de uma delas sempre passa por proposta: aprovada, \(saved.planet) trabalha numa cópia ao lado, numa branch só dessa demanda, e abre o PR. O merge é seu."
        ) {
            if agent.repositories.isEmpty {
                Text("Nenhuma pasta ainda. Sem repositório, a habilidade Código não tem o que ler.")
                    .font(Tokens.Fonts.caption)
                    .foregroundStyle(Tokens.Colors.textMuted)
            }
            ForEach(agent.repositories, id: \.self) { repository in
                HStack(alignment: .center, spacing: Tokens.Space.s12) {
                    VStack(alignment: .leading, spacing: Tokens.Space.s2) {
                        Text(repository.name).font(Tokens.Fonts.mono12).foregroundStyle(Tokens.Colors.textPrimary)
                        Text((repository.path as NSString).abbreviatingWithTildeInPath)
                            .font(Tokens.Fonts.small)
                            .foregroundStyle(Tokens.Colors.textMuted)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                    Spacer(minLength: Tokens.Space.s8)
                    Button("Tirar") { draft.agent.repositories.removeAll { $0 == repository } }
                        .buttonStyle(.orbita(.secondary, isCompact: true))
                        .orbitaTip("\(saved.planet) deixa de ler essa pasta. A pasta não é apagada.")
                        .accessibilityLabel("Tirar o repositório \(repository.name)")
                }
                .padding(.vertical, Tokens.Space.s6)
                .padding(.horizontal, Tokens.Space.s12)
                .overlay(RoundedRectangle(cornerRadius: Tokens.Radius.control).strokeBorder(Tokens.Colors.borderStrong, lineWidth: Tokens.Stroke.hairline))
                .accessibilityElement(children: .contain)
            }
            Button("Adicionar pasta…") { addRepository() }
                .buttonStyle(.orbita(.secondary, isCompact: true))
                .orbitaTip("Escolha a pasta raiz de um repositório git. O nome dela é como \(saved.planet) vai chamá-lo.")
        }
    }

    /// A pasta escolhida entra com o nome dela; uma segunda com o mesmo nome ganha um número.
    private func addRepository() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.prompt = "Usar esta pasta"
        panel.message = "Escolha a pasta raiz do repositório que \(saved.planet) vai ler."
        guard panel.runModal() == .OK, let url = panel.url else { return }
        let path = url.standardizedFileURL.path
        guard !agent.repositories.contains(where: { $0.path == path }) else { return }
        draft.agent.repositories.append(AgentRepository(name: FichaDraft.repositoryName(for: path, among: agent.repositories), path: path))
    }

    // MARK: Memória

    private var memory: some View {
        FichaCard(
            "Memória",
            caption: "\(saved.planet) reescreve ao fim de um turno. Você pode editar.",
            count: (agent.memory.count, Agent.maxMemory)
        ) {
            PromptEditor(text: $draft.agent.memory, label: "Memória de \(saved.planet)")
                .frame(height: Tokens.Size.memoryEditor)
        }
    }

    // MARK: Identidade

    private var identity: some View {
        FichaCard("Identidade", caption: nil) {
            HStack(alignment: .top, spacing: Tokens.Space.s12) {
                FichaField("NOME") {
                    PromptField("Nome do agente", text: $draft.agent.planet, prompt: "Nome de um planeta ou lua")
                }
                .frame(width: Tokens.Size.fichaColumn / 4)
                FichaField("CARGO") {
                    PromptField("Cargo", text: $draft.agent.role, prompt: "O que faz na empresa, em poucas palavras")
                }
            }
            HStack(alignment: .top, spacing: Tokens.Space.s12) {
                OrbitaMenu {
                    ModelCatalog.entries.map { entry in
                        .item(entry.label, detail: entry.note, isChecked: agent.model.isSameModel(as: entry.model)) {
                            // Trocar o modelo mantém o esforço escolhido.
                            draft.agent.model = ModelRef(
                                provider: entry.model.provider, model: entry.model.model, effort: agent.model.effort
                            )
                        }
                    }
                } label: { isOpen in
                    FieldCard(
                        "Modelo", value: ModelCatalog.label(of: agent.model.model) ?? agent.model.model,
                        detail: "Pelo Claude Code deste Mac", showsMenuIndicator: true, isOpen: isOpen
                    )
                }
                .accessibilityLabel("Modelo: \(ModelCatalog.label(of: agent.model.model) ?? agent.model.model)")
                .frame(width: Tokens.Size.fichaColumn / 4)
                OrbitaMenu {
                    [.item("Padrão", detail: "o do Claude Code deste Mac", isChecked: agent.model.effort == nil) {
                        draft.agent.model.effort = nil
                    }]
                    + Effort.allCases.map { effort in
                        .item(effort.displayName, detail: effort.hint, isChecked: agent.model.effort == effort) {
                            draft.agent.model.effort = effort
                        }
                    }
                } label: { isOpen in
                    FieldCard(
                        "Esforço", value: agent.model.effort?.displayName ?? "Padrão",
                        detail: agent.model.effort.map { "--effort \($0.rawValue)" } ?? "Sem --effort",
                        showsMenuIndicator: true, isOpen: isOpen
                    )
                }
                .accessibilityLabel("Esforço: \(agent.model.effort?.displayName ?? "Padrão")")
                .frame(width: Tokens.Size.fichaColumn / 4)
                VStack(alignment: .leading, spacing: Tokens.Space.s8) {
                    HUDLabel("Cor", tracking: Tokens.Tracking.legend)
                    HStack(spacing: Tokens.Space.s10) {
                        ForEach(PlanetColor.allCases, id: \.self) { color in
                            Button { draft.agent.color = color } label: {
                                PlanetSphere(color: color, size: Tokens.Size.colorSwatch, isSelected: agent.color == color)
                                    .frame(width: Tokens.Size.colorSwatch, height: Tokens.Size.colorSwatch)
                                    .padding(Tokens.Space.s3)
                                    .overlay(Circle().strokeBorder(agent.color == color ? Tokens.Colors.textPrimary : .clear, lineWidth: Tokens.Stroke.hairline))
                                    .contentShape(Circle())
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel("Cor \(color.label)")
                            .accessibilityAddTraits(agent.color == color ? .isSelected : [])
                        }
                        Text(agent.color.label).font(Tokens.Fonts.caption).foregroundStyle(Tokens.Colors.textTertiary)
                    }
                }
                .padding(.vertical, Tokens.Space.s10)
                .padding(.horizontal, Tokens.Space.s12)
            }
        }
    }

    // MARK: Rodapé

    private var footer: some View {
        HStack(alignment: .center, spacing: Tokens.Space.s12) {
            Button("Apagar \(saved.planet)…") { confirmsDeletion = true }
                .buttonStyle(.orbita(.danger))
                .orbitaTip("Tira \(saved.planet) da equipe, com a memória e a conversa direta. Pede confirmação.")
            VStack(alignment: .leading, spacing: Tokens.Space.s2) {
                if draft.isStale(against: saved) {
                    Text("◐ A ficha mudou por outro caminho enquanto você editava. Descarte para ver a de agora.")
                        .foregroundStyle(Tokens.Colors.attention)
                }
                ForEach(draft.issues, id: \.self) { issue in
                    Text("✕ \(issue.message)").foregroundStyle(Tokens.Colors.danger)
                }
                if let notice = model.notice {
                    Text("✕ \(notice)").foregroundStyle(Tokens.Colors.danger)
                }
            }
            .font(Tokens.Fonts.caption)
            .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: Tokens.Space.s12)
            Text(draft.isDirty ? "◐ Mudanças por salvar" : "● Salva")
                .font(Tokens.Fonts.caption)
                .foregroundStyle(draft.isDirty ? Tokens.Colors.attention : Tokens.Colors.textMuted)
            Button("Descartar") { draft = FichaDraft(saved) }
                .buttonStyle(.orbita(.secondary))
                .disabled(!draft.isDirty || isSaving)
            Button(isSaving ? "Salvando…" : "Salvar") { save() }
                .buttonStyle(.orbita(.primary))
                .keyboardShortcut("s", modifiers: .command)
                .disabled(!draft.isDirty || isSaving || !model.isConnected)
                .orbitaTip("Vale a partir do próximo turno", shortcut: "⌘S")
        }
        .padding(.horizontal, Tokens.Space.s24)
        .padding(.vertical, Tokens.Space.s12)
        .background(Tokens.Colors.bgChrome)
    }

    private func save() {
        guard !isSaving else { return }
        isSaving = true
        let edited = draft.agent
        Task {
            let result = await model.update(edited)
            isSaving = false
            if result.saved, let fresh = model.agent(edited.id) {
                draft = FichaDraft(fresh)
            } else {
                draft.issues = result.issues
            }
        }
    }
}

/// Um bloco da ficha e dos Ajustes: título, uma linha do que é e o conteúdo.
struct FichaCard<Content: View>: View {
    private let title: String
    private let caption: String?
    private let count: (used: Int, limit: Int)?
    private let content: Content

    init(_ title: String, caption: String?, count: (Int, Int)? = nil, @ViewBuilder content: () -> Content) {
        self.title = title
        self.caption = caption
        self.count = count.map { (used: $0.0, limit: $0.1) }
        self.content = content()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Tokens.Space.s10) {
            HStack(alignment: .firstTextBaseline) {
                Text(title).font(Tokens.Fonts.bodyLargeSemibold).accessibilityAddTraits(.isHeader)
                Spacer(minLength: Tokens.Space.s8)
                if let count {
                    Text("\(UsagePresentation.number(count.used)) de \(UsagePresentation.number(count.limit))")
                        .font(Tokens.Fonts.mono11)
                        .foregroundStyle(count.used > count.limit ? Tokens.Colors.danger : Tokens.Colors.textMuted)
                        .accessibilityLabel("\(count.used) de \(count.limit) caracteres\(count.used > count.limit ? ", passou do limite" : "")")
                }
            }
            if let caption {
                Text(caption)
                    .font(Tokens.Fonts.caption)
                    .foregroundStyle(Tokens.Colors.textTertiary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            content
        }
        .padding(Tokens.Space.s16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Tokens.Colors.surfaceRaised, in: RoundedRectangle(cornerRadius: Tokens.Radius.panel))
        .overlay(RoundedRectangle(cornerRadius: Tokens.Radius.panel).strokeBorder(Tokens.Colors.cardBorder, lineWidth: Tokens.Stroke.hairline))
    }
}

/// Um campo de uma linha com o rótulo em cima, na caixa dos cartões de leitura.
struct FichaField<Content: View>: View {
    private let label: String
    private let content: Content

    init(_ label: String, @ViewBuilder content: () -> Content) {
        self.label = label
        self.content = content()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Tokens.Space.s4) {
            HUDLabel(label, tracking: Tokens.Tracking.legend)
            content
        }
        .padding(.vertical, Tokens.Space.s10)
        .padding(.horizontal, Tokens.Space.s12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .overlay(RoundedRectangle(cornerRadius: Tokens.Radius.control).strokeBorder(Tokens.Colors.borderStrong, lineWidth: Tokens.Stroke.hairline))
    }
}
