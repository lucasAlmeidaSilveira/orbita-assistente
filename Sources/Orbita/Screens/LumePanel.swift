import SwiftUI
import OrbitaCore
import OrbitaDesign

/// A conversa com o Lume num painel por cima da tela em que se está, aberto pela estrela, pela
/// barra do Lume e pelo ⌘K. O Lume responde sobre o sistema, cria agentes na própria conversa e
/// propõe mudanças em cartões, que só valem com o clique em Confirmar. Esc, ✕ ou clicar fora fecham
/// sem perder a conversa; "Nova conversa" começa outra.
struct LumePanel: View {
    let model: LaunchModel
    /// O modelo da conversa, o escolhido em Modelos.
    var modelName: String
    var onClose: () -> Void = {}
    /// Um cartão "Abrir" foi clicado: a casca navega.
    var onOpen: (LumeDestination) -> Void = { _ in }
    var onLaunched: (AgentManifest) -> Void = { _ in }

    @State private var input = ""
    @FocusState private var isInputFocused: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    static let suggestions = [
        "Como está o sistema hoje?",
        "Quanto gastei hoje?",
        "Quero um agente novo",
    ]

    private var scrollAnimation: Animation? { reduceMotion ? nil : .default }

    var body: some View {
        VStack(spacing: 0) {
            header
            if model.entries.isEmpty, !model.isThinking {
                welcome
            } else {
                conversation
            }
            inputBar
        }
        .background(alignment: .top) {
            GeometryReader { proxy in
                EllipticalGradient(
                    colors: [Tokens.Colors.lumeGlow.opacity(Tokens.Opacity.lumeWash), Tokens.Colors.lumeGlow.opacity(0)],
                    center: UnitPoint(x: 0.5, y: 0), startRadiusFraction: 0, endRadiusFraction: 0.45
                )
                .frame(width: proxy.size.width, height: proxy.size.height)
            }
            .accessibilityHidden(true)
        }
        .background(Tokens.Colors.bg)
        .clipShape(RoundedRectangle(cornerRadius: Tokens.Radius.panel))
        .overlay(RoundedRectangle(cornerRadius: Tokens.Radius.panel).strokeBorder(Tokens.Colors.borderStrong, lineWidth: Tokens.Stroke.hairline))
        .frame(width: Tokens.Size.lumePanel.width)
        .frame(maxHeight: Tokens.Size.lumePanel.height)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Conversa com o Lume")
        .onAppear { isInputFocused = true }
    }

    // MARK: Cabeçalho

    private var header: some View {
        HStack(spacing: Tokens.Space.s10) {
            HStack(spacing: Tokens.Space.s10) {
                LumeStar(size: Tokens.Size.lumeBar)
                Text("Lume").font(Tokens.Fonts.bodySemibold)
                Text(modelName).font(Tokens.Fonts.caption).foregroundStyle(Tokens.Colors.textMuted)
            }
            .accessibilityElement(children: .combine)
            .accessibilityLabel("Lume, conversa no \(modelName)")
            .accessibilityAddTraits(.isHeader)
            Spacer(minLength: Tokens.Space.s12)
            Button("Nova conversa") { model.reset() }
                .buttonStyle(.orbita(.secondary, height: Tokens.Size.reply))
                .disabled(model.entries.isEmpty && !model.isThinking)
                .orbitaTip("Começa outra conversa. Esta se perde, e o que já foi confirmado continua feito.")
            Button(action: onClose) {
                Image(systemName: "xmark")
                    .font(Tokens.Fonts.iconClose)
                    .foregroundStyle(Tokens.Colors.textSecondary)
                    .frame(width: Tokens.Size.reply, height: Tokens.Size.reply)
                    .overlay(RoundedRectangle(cornerRadius: Tokens.Radius.control).strokeBorder(Tokens.Colors.border, lineWidth: Tokens.Stroke.hairline))
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .keyboardShortcut(.cancelAction)
            .orbitaTip("Fechar. A conversa continua aqui na próxima vez.", shortcut: "esc")
            .accessibilityLabel("Fechar a conversa com o Lume")
        }
        .padding(.leading, Tokens.Space.s20)
        .padding(.trailing, Tokens.Space.s12)
        .frame(height: Tokens.Size.commandBar)
        .overlay(alignment: .bottom) { Hairline(axis: .horizontal) }
    }

    // MARK: Começo

    private var welcome: some View {
        VStack(spacing: Tokens.Space.s16) {
            Spacer(minLength: Tokens.Space.s20)
            LumeStar()
            Text("O que você quer saber ou mudar?")
                .font(Tokens.Fonts.launchTitle)
                .accessibilityAddTraits(.isHeader)
            Text("Pergunte sobre os agentes, as tarefas e o consumo, peça um agente novo ou uma mudança. O Lume propõe; nada muda sem o seu clique em Confirmar.")
                .font(Tokens.Fonts.body)
                .foregroundStyle(Tokens.Colors.textTertiary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
            FlowLayout(spacing: Tokens.Space.s8) {
                ForEach(Self.suggestions, id: \.self) { suggestion in
                    ReplyButton(suggestion) { Task { await model.send(suggestion) } }
                }
            }
            .padding(.top, Tokens.Space.s4)
            if model.isLost { lostBanner }
            Spacer(minLength: Tokens.Space.s20)
        }
        .padding(.horizontal, Tokens.Space.s24)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: Conversa

    private var conversation: some View {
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
                .padding(.vertical, Tokens.Space.s20)
                .padding(.horizontal, Tokens.Space.s20)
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
        case .note(_, let text):
            LumeNote(text)
        }
    }

    /// Nomes em negrito no texto do Lume: os planetas e os modelos.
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

    /// A última fala do Lume com rascunho: é embaixo dela que o rascunho aparece.
    private func carriesDraft(_ message: LumeMessage) -> Bool {
        guard model.draft != nil else { return false }
        let last = model.entries.last { entry in
            if case .lume(let other) = entry { other.manifestDraft != nil } else { false }
        }
        return last?.id == message.id
    }

    @ViewBuilder
    private func accessory(for message: LumeMessage) -> some View {
        ForEach(message.actions) { card in
            LumeActionCardView(model.current(card), isBusy: model.resolving.contains(card.id)) { approve in
                Task {
                    if let destination = await model.resolve(card, approve: approve) { onOpen(destination) }
                }
            }
        }
        if carriesDraft(message), let draft = model.draft {
            draftCard(draft)
        }
        let open = message.questions.filter { model.questions.contains($0) }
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
        if model.draft != nil {
            ForEach(message.connections) { connection in
                connectionChoice(connection)
            }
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

    // MARK: Agente novo

    /// O rascunho do agente novo, na conversa: os campos, o teste e o lançar. Para mudar um campo,
    /// pede-se ao Lume; o Lançar continua sendo o lugar de corrigir à mão.
    private func draftCard(_ draft: AgentManifest) -> some View {
        VStack(alignment: .leading, spacing: Tokens.Space.s12) {
            HStack(spacing: Tokens.Space.s8) {
                HUDLabel("AGENTE NOVO · RASCUNHO", color: Tokens.Colors.accent, tracking: Tokens.Tracking.legend)
                Spacer(minLength: Tokens.Space.s8)
                HUDLabel(draftState, color: model.isReadyToLaunch ? Tokens.Colors.success : Tokens.Colors.attention, tracking: Tokens.Tracking.legend)
            }
            ManifestCard {
                ForEach(ManifestField.allCases, id: \.self) { field in
                    ManifestFieldRow(
                        field.label, value: model.value(of: field),
                        isPending: model.presentation.isPending(field, in: draft),
                        state: model.state(of: field), showsDivider: field != ManifestField.allCases.last
                    )
                }
            }
            ForEach(model.issues, id: \.self) { issue in
                Text(issue.message).font(Tokens.Fonts.caption).foregroundStyle(Tokens.Colors.danger)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let items = model.testResult, model.isTested {
                WidgetRenderer(
                    model.presentation.testWidget(draft, items: items, days: LaunchModel.testDays),
                    emptyText: model.presentation.emptyTestText(draft, days: LaunchModel.testDays)
                ) {
                    NewPlanetSphere(size: Tokens.Size.statusDot)
                }
            }
            HStack(spacing: Tokens.Space.s10) {
                if canTest {
                    Button(model.isTesting ? "Testando…" : "Testar no histórico") { Task { await model.test() } }
                        .buttonStyle(.orbita(.secondary))
                        .disabled(model.isTesting)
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
                .buttonStyle(.orbita(model.isReadyToLaunch ? .primary : .secondary))
                .disabled(!model.isReadyToLaunch || model.isLaunching)
                .keyboardShortcut(.return, modifiers: .command)
                .orbitaTip(model.isReadyToLaunch ? "Lançar em órbita" : "Responda as perguntas e teste no histórico antes de lançar")
            }
            Text("Para mudar um campo, peça ao Lume.")
                .font(Tokens.Fonts.caption)
                .foregroundStyle(Tokens.Colors.textMuted)
        }
        .padding(Tokens.Space.s16)
        .background(Tokens.Colors.surface, in: RoundedRectangle(cornerRadius: Tokens.Radius.panel))
        .overlay(RoundedRectangle(cornerRadius: Tokens.Radius.panel).strokeBorder(Tokens.Colors.cardBorder, lineWidth: Tokens.Stroke.hairline))
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Rascunho do agente \(draft.planet), \(draftState.lowercased())")
    }

    private var draftState: String {
        if !model.questions.isEmpty { return "FALTA RESPONDER" }
        if !model.issues.isEmpty { return "FALTA CORRIGIR" }
        if !model.isTested { return "FALTA TESTAR" }
        return "PRONTO PARA LANÇAR"
    }

    /// Rascunho válido, sem perguntas, ainda sem teste deste comportamento.
    private var canTest: Bool {
        model.draft != nil && model.issues.isEmpty && model.questions.isEmpty && !model.isTested && !model.isThinking
    }

    private var lostBanner: some View {
        HStack(spacing: Tokens.Space.s12) {
            Text("A conversa com o Lume foi perdida.").font(Tokens.Fonts.body).foregroundStyle(Tokens.Colors.attention)
            Button(model.draft == nil ? "Começar outra conversa" : "Começar de novo com este rascunho") {
                Task { await model.restart() }
            }
            .buttonStyle(.orbita(.secondary, height: Tokens.Size.reply))
        }
        .padding(Tokens.Space.s12)
        .background(Tokens.Colors.attentionBg, in: RoundedRectangle(cornerRadius: Tokens.Radius.card))
        .overlay(RoundedRectangle(cornerRadius: Tokens.Radius.card).strokeBorder(Tokens.Colors.attentionBorder, lineWidth: Tokens.Stroke.hairline))
    }

    // MARK: Campo

    private var inputBar: some View {
        VStack(alignment: .leading, spacing: Tokens.Space.s8) {
            if let notice = model.notice {
                Text(notice).font(Tokens.Fonts.caption).foregroundStyle(Tokens.Colors.danger)
            }
            HStack(spacing: Tokens.Space.s12) {
                TextField(
                    "", text: $input,
                    prompt: Text("Pergunte ou peça qualquer coisa").foregroundStyle(Tokens.Colors.textMuted)
                )
                .textFieldStyle(.plain)
                .font(Tokens.Fonts.bodyLarge)
                .focused($isInputFocused)
                .onSubmit(submit)
                .accessibilityLabel("Mensagem para Lume")
                MicButton(text: $input)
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
        .padding(.top, Tokens.Space.s12)
        .padding(.horizontal, Tokens.Space.s16)
        .padding(.bottom, Tokens.Space.s16)
    }

    private func submit() {
        // Enviou: o microfone desliga antes de o campo esvaziar.
        Dictation.shared.stop()
        let text = input
        input = ""
        Task { await model.send(text) }
    }
}

#if DEBUG
struct LumePanel_Previews: PreviewProvider {
    static func conversation(_ script: [String]) -> some View {
        let model = LaunchModel(client: DemoRuntimeClient(lumeDelay: .zero), kind: .assistant)
        return LumePanel(model: model, modelName: "Claude Sonnet")
            .task { model.start(script: script) }
            .padding(Tokens.Space.s24)
            .background(Tokens.Colors.bg)
    }

    static var previews: some View {
        conversation([]).previewDisplayName("Começo")
        conversation(["Como está o sistema hoje?"]).previewDisplayName("Pergunta")
        conversation(["Pause o Draugr"]).previewDisplayName("Cartão esperando o clique")
        conversation(["Exclua o Draugr"]).previewDisplayName("Cartão de excluir")
        conversation(["Quero um radar de atrasos do grupo Produção."]).previewDisplayName("Criar agente na conversa")
        let lost = LaunchModel(client: DemoRuntimeClient(lumeDelay: .zero), kind: .assistant)
        LumePanel(model: lost, modelName: "Claude Sonnet")
            .task {
                lost.start(script: ["Como está o sistema hoje?"])
                try? await Task.sleep(for: .milliseconds(200))
                lost.helperRestarted()
            }
            .padding(Tokens.Space.s24)
            .background(Tokens.Colors.bg)
            .previewDisplayName("Conversa perdida")
    }
}
#endif
