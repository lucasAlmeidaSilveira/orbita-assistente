import SwiftUI
import OrbitaCore
import OrbitaDesign

/// Lançar agente (`Lancar1.dc.html` e `Lancar2.dc.html`): a conversa com o Lume à esquerda e o
/// manifesto em formação à direita. Esc cancela; ⌘↩ lança quando o rascunho está testado.
struct LaunchScreen: View {
    let model: LaunchModel
    var onCancel: () -> Void = {}
    var onLaunched: (AgentManifest) -> Void = { _ in }

    @State private var input = ""
    @State private var editing: ManifestField?
    @State private var isShowingJSON = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// A conversa desliza até a última fala; com Reduzir Movimento, pula direto.
    private var scrollAnimation: Animation? { reduceMotion ? nil : .default }

    var body: some View {
        HStack(spacing: 0) {
            conversation
            Hairline(axis: .vertical)
            aside.frame(width: Tokens.Size.launchAside)
        }
        .sheet(isPresented: $isShowingJSON) {
            JSONSheet(model: model, isPresented: $isShowingJSON)
        }
    }

    // MARK: Conversa

    private var conversation: some View {
        VStack(spacing: 0) {
            HStack(spacing: Tokens.Space.s24) {
                Text("Lançar agente").font(Tokens.Fonts.launchTitle).accessibilityAddTraits(.isHeader)
                LaunchStepper(current: model.step)
                Spacer(minLength: Tokens.Space.s16)
                Button {
                    model.cancel()
                    onCancel()
                } label: {
                    HStack(spacing: Tokens.Space.s6) {
                        Text("Cancelar")
                        Text("esc").font(Tokens.Fonts.mono11).foregroundStyle(Tokens.Colors.textMuted)
                    }
                }
                .buttonStyle(.orbita(.secondary))
                .keyboardShortcut(.cancelAction)
            }
            .padding(.horizontal, Tokens.Space.s32)
            .frame(height: Tokens.Size.launchHeader)
            .overlay(alignment: .bottom) { Hairline(axis: .horizontal) }

            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: Tokens.Space.s24) {
                        ForEach(model.entries) { entry in
                            row(entry).id(entry.id)
                        }
                        if model.isThinking {
                            LumeMessageView("") {
                                Shimmer {
                                    Text("◌ pensando…").font(Tokens.Fonts.caption).foregroundStyle(Tokens.Colors.textTertiary)
                                }
                            }
                            .id("pensando")
                        }
                        if model.isLost { lostBanner }
                    }
                    .padding(.vertical, Tokens.Space.s24 + Tokens.Space.s4)
                    .padding(.horizontal, Tokens.Space.s32 + Tokens.Space.s16)
                }
                .onChange(of: model.entries.count) {
                    withAnimation(scrollAnimation) {
                        if model.isThinking {
                            proxy.scrollTo("pensando", anchor: .bottom)
                        } else if let last = model.entries.last?.id {
                            proxy.scrollTo(last, anchor: .bottom)
                        }
                    }
                }
                .onChange(of: model.isThinking) {
                    if model.isThinking { withAnimation(scrollAnimation) { proxy.scrollTo("pensando", anchor: .bottom) } }
                }
            }

            inputBar
        }
        .background(alignment: .topLeading) {
            GeometryReader { proxy in
                EllipticalGradient(
                    colors: [Tokens.Colors.lumeGlow.opacity(Tokens.Opacity.lumeWash), Tokens.Colors.lumeGlow.opacity(0)],
                    center: UnitPoint(x: 0.2, y: 0), startRadiusFraction: 0, endRadiusFraction: 0.4
                )
                .frame(width: proxy.size.width, height: proxy.size.height)
            }
            .accessibilityHidden(true)
        }
        .background(Tokens.Colors.bg)
    }

    @ViewBuilder
    private func row(_ entry: LaunchModel.Entry) -> some View {
        switch entry {
        case .user(_, let text):
            UserBubble(text)
        case .lume(let message):
            LumeMessageView(message.text, emphasis: emphasis, isError: message.error != nil) {
                accessory(for: message)
            }
        }
    }

    /// Nomes em negrito no texto do Lume: o planeta, os agentes e os modelos.
    private var emphasis: [String] {
        var words = model.agents.map(\.planet) + ModelCatalog.entries.map(\.model.displayName)
        if let planet = model.draft?.planet { words.append(planet) }
        return words
    }

    /// Ainda sem resposta sua depois dela: opções e respostas rápidas continuam valendo.
    private func isLatest(_ message: LumeMessage) -> Bool {
        guard let index = model.entries.firstIndex(where: { $0.id == message.id }) else { return false }
        return !model.entries[(index + 1)...].contains { if case .user = $0 { true } else { false } }
    }

    @ViewBuilder
    private func accessory(for message: LumeMessage) -> some View {
        let open = message.questions.filter { question in model.questions.contains(question) }
        if isLatest(message) || !open.isEmpty {
            if !open.isEmpty {
                ForEach(open, id: \.question) { question in
                    QuestionCard(question.question, options: question.options, selection: model.answers[question.question]) { choice in
                        model.answers[question.question] = choice
                    }
                }
                HStack(spacing: Tokens.Space.s10) {
                    Button("Confirmar respostas") { Task { await model.confirmAnswers() } }
                        .buttonStyle(.orbita(.primary))
                        .disabled(!model.hasAllAnswers || model.isThinking)
                    Text("ou responda com suas palavras").font(Tokens.Fonts.caption).foregroundStyle(Tokens.Colors.textMuted)
                }
            }
            if !message.nameOptions.isEmpty {
                VStack(spacing: Tokens.Space.s8) {
                    ForEach(message.nameOptions, id: \.self) { option in
                        NameOptionButton(
                            name: option.name, meaning: option.meaning, source: option.source,
                            isSelected: model.draft?.planet == option.name
                        ) {
                            Task { await model.choose(option) }
                        }
                    }
                }
            }
            if !message.replies.isEmpty {
                FlowLayout(spacing: Tokens.Space.s8) {
                    ForEach(message.replies, id: \.self) { reply in
                        ReplyButton(reply) { Task { await model.send(reply) } }
                            .disabled(model.isThinking)
                    }
                }
            }
        }
        ForEach(message.connections) { connection in
            connectionChoice(connection)
        }
    }

    private func connectionChoice(_ connection: Trajectory) -> some View {
        let other = connection.from == .agent(model.draft?.id ?? AgentID("")) ? connection.to : {
            if case .agent(let id) = connection.from { return id }
            return connection.to
        }()
        let name = model.agents.first { $0.id == other }?.planet ?? other.rawValue.capitalized
        return HStack(spacing: Tokens.Space.s8) {
            ChoiceChip("Conectar ao \(name)", isSelected: model.accepted.contains(connection.id), showsCheck: true, height: Tokens.Size.answerChip) {
                model.accept(connection)
            }
            ChoiceChip("Manter separado", isSelected: model.declined.contains(connection.id), showsCheck: true, height: Tokens.Size.answerChip) {
                model.decline(connection)
            }
        }
    }

    private var lostBanner: some View {
        HStack(spacing: Tokens.Space.s12) {
            Text("A conversa com o Lume foi perdida.").font(Tokens.Fonts.body).foregroundStyle(Tokens.Colors.attention)
            Button("Começar de novo com este rascunho") { Task { await model.restart() } }
                .buttonStyle(.orbita(.secondary, height: Tokens.Size.reply))
        }
        .padding(Tokens.Space.s12)
        .background(Tokens.Colors.attentionBg, in: RoundedRectangle(cornerRadius: Tokens.Radius.card))
        .overlay(RoundedRectangle(cornerRadius: Tokens.Radius.card).strokeBorder(Tokens.Colors.attentionBorder, lineWidth: Tokens.Stroke.hairline))
    }

    private var inputBar: some View {
        VStack(alignment: .leading, spacing: Tokens.Space.s8) {
            if let notice = model.notice {
                Text(notice).font(Tokens.Fonts.caption).foregroundStyle(Tokens.Colors.danger)
            }
            HStack(spacing: Tokens.Space.s12) {
                TextField(
                    "",
                    text: $input,
                    prompt: Text(model.step == .adjust ? "Peça um ajuste ao Lume…" : model.entries.isEmpty ? "Descreva o agente que você quer…" : "Responda ou ajuste algo…")
                        .foregroundStyle(Tokens.Colors.textMuted)
                )
                .textFieldStyle(.plain)
                .font(Tokens.Fonts.bodyLarge)
                .onSubmit(submit)
                .accessibilityLabel("Mensagem para Lume")
                Image(systemName: "mic")
                    .font(Tokens.Fonts.iconBar)
                    .foregroundStyle(Tokens.Colors.textSecondary)
                    .frame(width: Tokens.Size.button, height: Tokens.Size.button)
                    .overlay(Circle().strokeBorder(Tokens.Colors.borderStrong, lineWidth: Tokens.Stroke.hairline))
                    .opacity(Tokens.Opacity.disabled)
                    .help("A voz chega numa próxima fase")
                    .accessibilityHidden(true)
                Button(action: submit) {
                    Image(systemName: "arrow.up")
                        .font(Tokens.Fonts.iconBar.weight(.semibold))
                        .foregroundStyle(Tokens.Colors.onAccent)
                        .frame(width: Tokens.Size.button, height: Tokens.Size.button)
                        .background(Tokens.Colors.accent, in: Circle())
                }
                .buttonStyle(.plain)
                .disabled(input.trimmingCharacters(in: .whitespaces).isEmpty || model.isThinking)
                .accessibilityLabel("Enviar")
            }
            .padding(.leading, Tokens.Space.s16)
            .padding(.trailing, Tokens.Space.s8)
            .frame(height: Tokens.Size.commandBar)
            .background(Tokens.Colors.surfaceRaised, in: RoundedRectangle(cornerRadius: Tokens.Radius.panel))
            .overlay(RoundedRectangle(cornerRadius: Tokens.Radius.panel).strokeBorder(Tokens.Colors.border, lineWidth: Tokens.Stroke.hairline))
        }
        .padding(.top, Tokens.Space.s16)
        .padding(.horizontal, Tokens.Space.s32)
        .padding(.bottom, Tokens.Space.s24)
    }

    private func submit() {
        let text = input
        input = ""
        Task { await model.send(text) }
    }

    // MARK: Painel

    @ViewBuilder
    private var aside: some View {
        VStack(spacing: 0) {
            ScrollView {
                if model.step == .adjust, let draft = model.draft {
                    adjustPanel(draft)
                } else {
                    describePanel
                }
            }
            footer
        }
        .background(Tokens.Colors.bgChrome)
    }

    private var describePanel: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: Tokens.Space.s4) {
                HUDLabel("MANIFESTO EM FORMAÇÃO").accessibilityAddTraits(.isHeader)
                Text("Tudo o que o Lume entendeu aparece aqui. Clique em qualquer campo para corrigir.")
                    .font(Tokens.Fonts.body)
                    .foregroundStyle(Tokens.Colors.textTertiary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding([.horizontal, .top], Tokens.Space.s20)
            Protoplanet(name: model.draft?.planet, defined: model.definedCount)
                .frame(maxWidth: .infinity)
                .padding(.top, Tokens.Space.s8)
                .padding(.bottom, Tokens.Space.s4)
            fieldCard(ManifestField.allCases)
                .padding(.horizontal, Tokens.Space.s20)
                .padding(.bottom, Tokens.Space.s20)
        }
    }

    private func adjustPanel(_ draft: AgentManifest) -> some View {
        VStack(alignment: .leading, spacing: Tokens.Space.s14) {
            LaunchPlanetHeader(role: draft.role, name: draft.planet, isReady: model.isReadyToLaunch)
                .padding([.horizontal, .top], Tokens.Space.s20)
            fieldCard([.source, .trigger, .model, .output])
                .padding(.horizontal, Tokens.Space.s20)
            HUDLabel("INTERFACE GERADA").accessibilityAddTraits(.isHeader).padding(.horizontal, Tokens.Space.s20)
            WidgetRenderer(
                model.presentation.testWidget(draft, items: model.testResult ?? [], days: LaunchModel.testDays),
                emptyText: model.presentation.emptyTestText(draft, days: LaunchModel.testDays)
            ) {
                NewPlanetSphere(size: Tokens.Size.statusDot)
            }
            .padding(.horizontal, Tokens.Space.s20)
            VStack(alignment: .leading, spacing: Tokens.Space.s8) {
                PermissionList(allowed: model.presentation.allowed(draft), denied: LaunchPresentation.denied)
                if let how = LaunchPresentation.howItWorks(draft) {
                    Text("Como ele trabalha: \(how)")
                        .font(Tokens.Fonts.caption)
                        .foregroundStyle(Tokens.Colors.textTertiary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Button("Ver manifesto em JSON") { isShowingJSON = true }
                    .buttonStyle(.plain)
                    .font(Tokens.Fonts.caption)
                    .foregroundStyle(Tokens.Colors.accent)
                    .padding(.top, Tokens.Space.s4)
            }
            .padding(.horizontal, Tokens.Space.s20)
            .padding(.bottom, Tokens.Space.s20)
        }
    }

    private func fieldCard(_ fields: [ManifestField]) -> some View {
        ManifestCard {
            ForEach(fields, id: \.self) { field in
                ManifestFieldRow(
                    field.label, value: model.value(of: field),
                    isPending: model.draft.map { model.presentation.isPending(field, in: $0) } ?? true,
                    state: model.state(of: field), showsDivider: field != fields.last,
                    action: model.draft == nil || model.isThinking ? nil : { editing = field }
                )
                .popover(isPresented: Binding(get: { editing == field }, set: { if !$0 { editing = nil } }), arrowEdge: .leading) {
                    if let draft = model.draft {
                        FieldEditor(field: field, draft: draft, chats: model.chats) { updated in
                            editing = nil
                            Task { await model.update(updated) }
                        }
                    }
                }
            }
        }
    }

    private var footer: some View {
        HStack(spacing: Tokens.Space.s12) {
            if model.step == .adjust {
                Button("Testar de novo") { Task { await model.test() } }
                    .buttonStyle(.orbita(.secondary, height: Tokens.Size.buttonFinal))
                    .disabled(model.isTesting)
            } else {
                Button("Ver manifesto em JSON") { isShowingJSON = true }
                    .buttonStyle(.plain)
                    .font(Tokens.Fonts.caption)
                    .foregroundStyle(Tokens.Colors.accent)
                    .disabled(model.draft == nil)
                if canTest {
                    Button(model.isTesting ? "Testando…" : "Testar no histórico") { Task { await model.test() } }
                        .buttonStyle(.orbita(.secondary))
                        .disabled(model.isTesting)
                }
            }
            Spacer(minLength: 0)
            Button {
                Task {
                    if let launched = await model.launch() { onLaunched(launched) }
                }
            } label: {
                HStack(spacing: Tokens.Space.s8) {
                    Text("Lançar em órbita")
                    if model.isReadyToLaunch { Text("⌘↵").font(Tokens.Fonts.mono11) }
                }
            }
            .buttonStyle(.orbita(model.isReadyToLaunch ? .primary : .secondary, height: model.isReadyToLaunch ? Tokens.Size.buttonFinal : Tokens.Size.button))
            .disabled(!model.isReadyToLaunch || model.isLaunching)
            .keyboardShortcut(.return, modifiers: .command)
            .help(model.isReadyToLaunch ? "Lançar em órbita" : "Responda as perguntas e teste no histórico antes de lançar")
        }
        .padding(.vertical, Tokens.Space.s16)
        .padding(.horizontal, Tokens.Space.s20)
        .overlay(alignment: .top) { Hairline(axis: .horizontal) }
    }

    /// Rascunho válido, sem perguntas, ainda sem teste deste comportamento.
    private var canTest: Bool {
        model.draft != nil && model.issues.isEmpty && model.questions.isEmpty && !model.isTested && !model.isThinking
    }
}

// MARK: Edição de um campo

/// Edita uma linha do manifesto no lugar: texto para nome e função, escolhas para o resto.
private struct FieldEditor: View {
    let field: ManifestField
    let draft: AgentManifest
    let chats: [ChatSummary]
    let apply: (AgentManifest) -> Void

    @State private var text = ""
    @State private var listened: Set<ContactID> = []
    @State private var outputs: Set<PayloadKind> = []
    @State private var keywords = ""

    private static let triggers: [Trigger] = [.event(.message), .event(.task), .manual]
    private static let outputChoices: [(PayloadKind, Permission, String)] = [
        (.alert, .notify, "Notificação"), (.task, .createTasks, "Tarefa"),
        (.summary, .createNotes, "Resumo"), (.codePrompt, .createCodePrompt, "Prompt de código"),
    ]

    var body: some View {
        VStack(alignment: .leading, spacing: Tokens.Space.s12) {
            HUDLabel(field.label)
            content
        }
        .padding(Tokens.Space.s16)
        .frame(width: Tokens.Size.fieldEditor)
        .onAppear(perform: load)
    }

    @ViewBuilder
    private var content: some View {
        switch field {
        case .name, .role:
            PromptField(field == .name ? "Nome do planeta" : "Função", text: $text, prompt: field == .name ? "Draugr" : "Radar de urgências")
            Button("Aplicar") {
                var updated = draft
                if field == .name {
                    updated.planet = text.trimmingCharacters(in: .whitespaces)
                    // Nome digitado é decisão sua: a fonte da pesquisa não vale para ele.
                    updated.planetSource = nil
                } else {
                    updated.role = text.trimmingCharacters(in: .whitespaces)
                }
                apply(updated)
            }
            .buttonStyle(.orbita(.primary))
        case .orbit:
            choices(Orbit.allCases.map { ($0.displayName, $0 == draft.orbit, { var m = draft; m.orbit = $0; return m }($0)) })
        case .trigger:
            choices(Self.triggers.map { trigger in
                let title = trigger == .event(.message) ? "Cada nova mensagem" : trigger.displayName
                return (title, trigger == draft.trigger, { var m = draft; m.trigger = trigger; return m }())
            })
        case .model:
            choices(ModelCatalog.entries.map { entry in
                ("\(entry.model.displayName) · \(entry.note)", entry.model.isSameModel(as: draft.model), { var m = draft; m.model = entry.model; return m }())
            })
        case .autonomy:
            choices(Autonomy.allCases.map { autonomy in
                (LaunchPresentation.autonomyText(autonomy), autonomy == draft.autonomy, { var m = draft; m.autonomy = autonomy; return m }())
            })
        case .output:
            ForEach(Self.outputChoices, id: \.0) { kind, _, title in
                Toggle(title, isOn: Binding(
                    get: { outputs.contains(kind) },
                    set: { if $0 { outputs.insert(kind) } else { outputs.remove(kind) } }
                ))
            }
            Button("Aplicar") {
                var updated = draft
                for (kind, permission, _) in Self.outputChoices {
                    if outputs.contains(kind) {
                        updated.outputs.insert(kind)
                        updated.permissions.insert(permission)
                    } else {
                        updated.outputs.remove(kind)
                        updated.permissions.remove(permission)
                    }
                }
                apply(updated)
            }
            .buttonStyle(.orbita(.primary))
        case .source:
            if chats.isEmpty {
                Text("O WhatsApp não está conectado: peça ao Lume pelo nome da conversa.")
                    .font(Tokens.Fonts.caption).foregroundStyle(Tokens.Colors.textTertiary)
            }
            ScrollView {
                VStack(alignment: .leading, spacing: Tokens.Space.s6) {
                    ForEach(chats, id: \.id) { chat in
                        Toggle(chat.isGroup ? "Grupo \(chat.name)" : chat.name, isOn: Binding(
                            get: { listened.contains(chat.id) },
                            set: { if $0 { listened.insert(chat.id) } else { listened.remove(chat.id) } }
                        ))
                    }
                }
            }
            .frame(maxHeight: Tokens.Size.popoverList)
            Button("Aplicar") {
                var updated = draft
                let kept = draft.filters.filter { if case .chat = $0 { false } else { true } }
                updated.filters = chats.map(\.id).filter(listened.contains).map(Filter.chat) + kept
                if !updated.sources.contains(where: { $0.source == .whatsapp }) { updated.sources.append(SourceRef(source: .whatsapp)) }
                updated.permissions.insert(.readMessages)
                apply(updated)
            }
            .buttonStyle(.orbita(.primary))
        case .filter:
            choices(Sensitivity.allCases.map { sensitivity in
                ("\(sensitivity.displayName) · \(sensitivity.hint)", sensitivity == draft.sensitivity, { var m = draft; m.sensitivity = sensitivity; return m }())
            })
            PromptField("Palavras-chave (separe com vírgula)", text: $keywords, prompt: "atraso, urgente")
            Button("Aplicar palavras") {
                var updated = draft
                let words = keywords.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
                updated.filters = draft.filters.filter { if case .keyword = $0 { false } else { true } } + words.map(Filter.keyword)
                apply(updated)
            }
            .buttonStyle(.orbita(.secondary))
        }
    }

    private func choices(_ items: [(String, Bool, AgentManifest)]) -> some View {
        VStack(alignment: .leading, spacing: Tokens.Space.s6) {
            ForEach(Array(items.enumerated()), id: \.offset) { _, item in
                ChoiceChip(item.0, isSelected: item.1, showsCheck: true) { apply(item.2) }
            }
        }
    }

    private func load() {
        text = field == .name ? draft.planet : draft.role
        listened = Set(draft.filters.compactMap { if case .chat(let id) = $0 { id } else { nil } })
        outputs = draft.outputs
        keywords = draft.filters.compactMap { if case .keyword(let word) = $0 { word } else { nil } }.joined(separator: ", ")
    }
}

// MARK: JSON

/// "Ver manifesto em JSON": o rascunho no formato do Lume, editável. Valida enquanto você digita.
private struct JSONSheet: View {
    let model: LaunchModel
    @Binding var isPresented: Bool
    @State private var text = ""
    @State private var isApplying = false
    /// O que o Helper recusou ao aplicar (ex.: a fonte não confirma o nome).
    @State private var refused: [String] = []

    var body: some View {
        let problems = model.problems(inJSON: text) + refused
        VStack(alignment: .leading, spacing: Tokens.Space.s12) {
            HUDLabel("MANIFESTO EM JSON").accessibilityAddTraits(.isHeader)
            TextEditor(text: $text)
                .font(Tokens.Fonts.mono12)
                .scrollContentBackground(.hidden)
                .padding(Tokens.Space.s8)
                .background(Tokens.Colors.promptBg, in: RoundedRectangle(cornerRadius: Tokens.Radius.card))
                .overlay(RoundedRectangle(cornerRadius: Tokens.Radius.card).strokeBorder(Tokens.Colors.promptBorder, lineWidth: Tokens.Stroke.hairline))
                .accessibilityLabel("Manifesto em JSON")
                .onChange(of: text) { refused = [] }
            if problems.isEmpty {
                Text("Sem problemas.").font(Tokens.Fonts.caption).foregroundStyle(Tokens.Colors.success)
            } else {
                ForEach(problems, id: \.self) { problem in
                    Text(problem).font(Tokens.Fonts.caption).foregroundStyle(Tokens.Colors.danger)
                }
            }
            HStack {
                Spacer()
                Button("Cancelar") { isPresented = false }
                    .buttonStyle(.orbita(.secondary))
                    .keyboardShortcut(.cancelAction)
                Button("Aplicar") {
                    isApplying = true
                    Task {
                        if await model.applyJSON(text) {
                            isPresented = false
                        } else {
                            refused = model.issues.map(\.message) + [model.notice].compactMap { $0 }
                        }
                        isApplying = false
                    }
                }
                .buttonStyle(.orbita(.primary))
                // No editor o Tab escreve tabulação (é JSON): a saída pelo teclado é Esc ou ⌘↩.
                .keyboardShortcut(.return, modifiers: .command)
                .disabled(!problems.isEmpty || isApplying)
            }
        }
        .padding(Tokens.Space.s20)
        .frame(width: Tokens.Size.jsonSheet.width, height: Tokens.Size.jsonSheet.height)
        .background(Tokens.Colors.bgChrome)
        .onAppear { text = model.json }
    }
}

#if DEBUG
struct LaunchScreen_Previews: PreviewProvider {
    static var previews: some View {
        let client = DemoRuntimeClient(lumeDelay: .zero)
        let empty = LaunchModel(client: client)
        LaunchScreen(model: empty)
            .frame(width: Tokens.Size.windowDefault.width - Tokens.Size.sidebar, height: Tokens.Size.windowDefault.height - Tokens.Size.header)
            .previewDisplayName("Começo da conversa")
        let described = LaunchModel(client: client)
        LaunchScreen(model: described)
            .task { described.start(script: ["Quero um agente que fique de olho no grupo Produção e me avise de atrasos."]) }
            .frame(width: Tokens.Size.windowDefault.width - Tokens.Size.sidebar, height: Tokens.Size.windowDefault.height - Tokens.Size.header)
            .previewDisplayName("1 · Descrever")
        let adjusted = LaunchModel(client: client)
        LaunchScreen(model: adjusted)
            .task { adjusted.start(script: ["Quero um radar de atrasos do grupo Produção.", "Só o grupo Produção · Notificação + tarefa · Só urgências claras"]) }
            .frame(width: Tokens.Size.windowDefault.width - Tokens.Size.sidebar, height: Tokens.Size.windowDefault.height - Tokens.Size.header)
            .previewDisplayName("2 · Ajustar")
        let lost = LaunchModel(client: client)
        LaunchScreen(model: lost)
            .task {
                lost.start(script: ["Quero um radar de atrasos do grupo Produção."])
                try? await Task.sleep(for: .milliseconds(200))
                lost.helperRestarted()
            }
            .frame(width: Tokens.Size.windowDefault.width - Tokens.Size.sidebar, height: Tokens.Size.windowDefault.height - Tokens.Size.header)
            .previewDisplayName("Conversa perdida")
        let offline = LaunchModel(client: DeadPreviewClient())
        LaunchScreen(model: offline)
            .task { await offline.send("Quero um radar de atrasos.") }
            .frame(width: Tokens.Size.windowDefault.width - Tokens.Size.sidebar, height: Tokens.Size.windowDefault.height - Tokens.Size.header)
            .previewDisplayName("Sem Helper: aviso no envio")
        FieldEditor(field: .model, draft: DemoLume.draugr(answered: true), chats: []) { _ in }
            .previewDisplayName("Editar campo · modelo")
        FieldEditor(field: .source, draft: DemoLume.draugr(answered: true), chats: [
            ChatSummary(id: DemoLume.producao, name: "Grupo Produção", isGroup: true),
            ChatSummary(id: "5511900000001@s.whatsapp.net", name: "Ana", isGroup: false),
        ]) { _ in }
            .previewDisplayName("Editar campo · fonte")
        FieldEditor(field: .name, draft: DemoLume.draugr(answered: true), chats: []) { _ in }
            .previewDisplayName("Editar campo · nome")
        let sheet = LaunchModel(client: client)
        JSONSheet(model: sheet, isPresented: .constant(true))
            .task { sheet.start(script: ["Radar de atrasos.", "Só o grupo Produção · Notificação + tarefa · Só urgências claras"]) }
            .previewDisplayName("Manifesto em JSON")
    }
}

/// Helper fora do ar, para a prévia do aviso.
private struct DeadPreviewClient: RuntimeClient {
    func send(_ request: RuntimeRequest) async throws -> RuntimeResponse { throw RuntimeClientError.unavailable }
    func subscribe() async throws -> AsyncStream<RuntimeUpdate> { throw RuntimeClientError.unavailable }
}
#endif
