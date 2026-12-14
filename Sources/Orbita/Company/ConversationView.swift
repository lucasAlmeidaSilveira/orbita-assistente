import SwiftUI
import OrbitaCore
import OrbitaDesign

/// Uma conversa da empresa: as falas, os cartões de proposta e o campo de escrever. Serve à
/// conversa com o Lume, à direta com um agente e à de equipe; as mensagens ficam no Helper.
struct ConversationView: View {
    /// O que a conversa mostra antes da primeira mensagem.
    struct Opening {
        var title: String
        var text: String
        var suggestions: [String] = []
    }

    let model: CompanyModel
    /// `nil` enquanto o Helper não abriu a conversa, ou na conversa nova (`start`).
    let conversation: UUID?
    /// Quem responde aqui: o nome vai no campo e no "está escrevendo".
    let speaker: Speaker
    let opening: Opening
    /// Conversa de equipe: o campo ensina o "@", sugere quem chamar, e cada cartão diz quem propôs.
    var isTeam = false
    /// Um aviso em cima do campo ("o expediente está desligado…").
    var hint: String?
    @Binding var draft: String
    /// As imagens e os arquivos `.md` anexados e ainda não enviados.
    var attachments: Binding<DraftAttachments> = .constant(DraftAttachments())
    /// A proposta em que a tela deve parar ao abrir ("Responder", na faixa do agente e na tela
    /// Propostas). A conversa que tem o cartão para nele e esvazia o pedido.
    var spotlight: Binding<UUID?> = .constant(nil)
    /// Na conversa que ainda não existe (a direta de assunto, antes da primeira mensagem): manda a
    /// primeira mensagem, que cria a conversa. Devolve se foi aceita.
    var start: ((String, DraftAttachments) async -> Bool)?
    /// A primeira mensagem está a caminho (com `start`).
    var isStarting = false

    @FocusState private var isInputFocused: Bool
    /// Por que uma imagem ou um arquivo não entrou (não abre, não é .md, passou de quatro).
    @State private var attachProblem: String?
    @State private var isReadingImages = false
    @State private var isDropTarget = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var detail: ConversationDetail? { conversation.flatMap { model.conversations[$0] } }
    private var isThinking: Bool { detail?.isThinking ?? false }
    private var isSending: Bool { conversation.map(model.sending.contains) ?? isStarting }
    private var isStopping: Bool { conversation.map(model.stopping.contains) ?? false }
    private var scrollAnimation: Animation? { reduceMotion ? nil : .default }
    /// "o Lume" ou o nome do agente: de um nome de planeta o app não sabe o gênero.
    private var addressee: String { speaker == .lume ? "o Lume" : speaker.name }
    private var mentionNames: [String] { model.agents.map(\.planet) }

    /// Quem está num turno por esta conversa; sem a lista, quem responde nela.
    private func writing(_ detail: ConversationDetail) -> String {
        // Quem ainda espera a vez de rodar aparece como "na fila", não como quem escreve.
        let queued = detail.working.filter { model.activity(of: $0) == .queued }
        let running = detail.working.filter { !queued.contains($0) }
        let names = CompanyPresentation.writing(
            running.compactMap { model.agent($0)?.planet }, queued: queued.compactMap { model.agent($0)?.planet }
        )
        if let names { return names }
        if speaker == .lume { return "O Lume está escrevendo" }
        return isTeam ? "A equipe está escrevendo" : "\(speaker.name) está escrevendo"
    }

    /// Quem da equipe casa com o "@" que está sendo escrito.
    private var mentionCandidates: [String] {
        guard isTeam, let query = CompanyPresentation.mentionQuery(in: draft) else { return [] }
        return CompanyPresentation.mentionMatches(query, in: mentionNames)
    }

    var body: some View {
        VStack(spacing: 0) {
            if let detail, !detail.messages.isEmpty {
                messages(detail)
            } else {
                empty
            }
            composer
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onAppear { isInputFocused = true }
    }

    // MARK: Falas

    private func messages(_ detail: ConversationDetail) -> some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: Tokens.Space.s20) {
                    ForEach(detail.messages) { message in
                        row(message, in: detail).id(message.id)
                    }
                    if detail.isThinking {
                        let writing = writing(detail)
                        Shimmer {
                            Text("\(writing)…")
                                .font(Tokens.Fonts.mono11)
                                .foregroundStyle(Tokens.Colors.textTertiary)
                        }
                        .padding(.leading, Tokens.Size.lumeAvatar + Tokens.Space.s12)
                        .accessibilityLabel(writing)
                        .id(Self.thinkingID)
                    }
                }
                .frame(maxWidth: Tokens.Size.conversationColumn, alignment: .leading)
                .padding(.vertical, Tokens.Space.s20)
                .padding(.horizontal, Tokens.Space.s24)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .onAppear { land(proxy, on: detail, animated: false) }
            .onChange(of: detail.messages.count) { land(proxy, on: detail, animated: true) }
            .onChange(of: detail.isThinking) { scrollToEnd(proxy, of: detail, animated: true) }
            // Pedido com esta conversa já na tela: a proposta está na conversa direta aberta.
            .onChange(of: spotlight.wrappedValue) { if spotlight.wrappedValue != nil { land(proxy, on: detail, animated: true) } }
        }
    }

    /// Para na proposta pedida, se ela está nesta conversa; senão, no fim.
    private func land(_ proxy: ScrollViewProxy, on detail: ConversationDetail, animated: Bool) {
        guard let wanted = spotlight.wrappedValue, let target = detail.landing(for: wanted) else {
            return scrollToEnd(proxy, of: detail, animated: animated)
        }
        spotlight.wrappedValue = nil
        withAnimation(animated ? scrollAnimation : nil) { proxy.scrollTo(target, anchor: .top) }
    }

    private static let thinkingID = "escrevendo"

    private func scrollToEnd(_ proxy: ScrollViewProxy, of detail: ConversationDetail, animated: Bool) {
        withAnimation(animated ? scrollAnimation : nil) {
            if detail.isThinking {
                proxy.scrollTo(Self.thinkingID, anchor: .bottom)
            } else if let last = detail.messages.last?.id {
                proxy.scrollTo(last, anchor: .bottom)
            }
        }
    }

    @ViewBuilder
    private func row(_ message: ConversationMessage, in detail: ConversationDetail) -> some View {
        let time = CompanyPresentation.time(message.createdAt)
        if let proposal = detail.proposal(message.proposalID) {
            // A proposta vem logo depois da fala que a explica: só o cartão, na coluna do texto.
            ProposalCardView(
                proposal, author: isTeam ? self.speaker(of: proposal.author).name : nil,
                isBusy: model.answering.contains(proposal.id), name: { model.agent($0)?.planet }
            ) { answer in
                Task { await model.answer(proposal, with: answer) }
            }
            .padding(.leading, Tokens.Size.lumeAvatar + Tokens.Space.s12)
        } else if message.isError || message.author == .system {
            ConversationNotice(message.text, isError: message.isError)
        } else if !message.images.isEmpty || !message.files.isEmpty {
            ConversationRow(self.speaker(of: message.author), time: time, text: message.text, mentions: mentionNames) {
                if !message.images.isEmpty { MessageImages(ids: message.images, model: model) }
                if !message.files.isEmpty { MessageFiles(files: message.files) }
            }
        } else {
            ConversationRow(self.speaker(of: message.author), time: time, text: message.text, mentions: mentionNames)
        }
    }

    private func speaker(of author: Author) -> Speaker {
        switch author {
        case .user: .user
        case .lume, .system: .lume
        case .agent(let id):
            model.agent(id).map { .agent(name: $0.planet, color: $0.color) } ?? .agent(name: id.rawValue, color: .cyan)
        }
    }

    // MARK: Vazio

    private var empty: some View {
        VStack(spacing: Tokens.Space.s12) {
            Spacer(minLength: Tokens.Space.s20)
            SpeakerAvatar(speaker, size: Tokens.Size.planetConfig)
            Text(opening.title)
                .font(Tokens.Fonts.launchTitle)
                .accessibilityAddTraits(.isHeader)
            Text(opening.text)
                .font(Tokens.Fonts.body)
                .foregroundStyle(Tokens.Colors.textTertiary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: Tokens.Size.readingColumn)
            if !opening.suggestions.isEmpty {
                FlowLayout(spacing: Tokens.Space.s8) {
                    ForEach(opening.suggestions, id: \.self) { suggestion in
                        ReplyButton(suggestion) { send(suggestion) }
                    }
                }
                .frame(maxWidth: Tokens.Size.readingColumn)
                .padding(.top, Tokens.Space.s4)
                .disabled(!canWrite)
            }
            Spacer(minLength: Tokens.Space.s20)
        }
        .padding(.horizontal, Tokens.Space.s24)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: Campo

    private var canWrite: Bool { (conversation != nil || start != nil) && model.isConnected }
    private var hasDraft: Bool {
        !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !attachments.wrappedValue.isEmpty
    }
    private var canSend: Bool { hasDraft && !isSending && !isReadingImages }
    /// Alguém pensa ou escreve aqui: o Parar aparece, e o Esc no campo faz o mesmo.
    private var canStop: Bool { isThinking && conversation != nil }

    private var composer: some View {
        VStack(alignment: .leading, spacing: Tokens.Space.s8) {
            if let attachProblem {
                Text("✕ \(attachProblem)")
                    .font(Tokens.Fonts.caption)
                    .foregroundStyle(Tokens.Colors.danger)
                    .fixedSize(horizontal: false, vertical: true)
            } else if let notice = model.notice {
                Text("✕ \(notice)")
                    .font(Tokens.Fonts.caption)
                    .foregroundStyle(Tokens.Colors.danger)
                    .fixedSize(horizontal: false, vertical: true)
            } else if case .unavailable(let reason) = model.connection {
                Text("◐ \(reason)")
                    .font(Tokens.Fonts.caption)
                    .foregroundStyle(Tokens.Colors.attention)
                    .fixedSize(horizontal: false, vertical: true)
            } else if let hint {
                Text("◐ \(hint)")
                    .font(Tokens.Fonts.caption)
                    .foregroundStyle(Tokens.Colors.attention)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if !mentionCandidates.isEmpty {
                FlowLayout(spacing: Tokens.Space.s6) {
                    ForEach(mentionCandidates, id: \.self) { name in
                        ChoiceChip("@\(name)", isSelected: false) {
                            draft = CompanyPresentation.completingMention(in: draft, with: name)
                            isInputFocused = true
                        }
                        .accessibilityLabel("Chamar \(name)")
                    }
                }
            }
            VStack(alignment: .leading, spacing: 0) {
            if !attachments.wrappedValue.isEmpty {
                DraftAttachmentsStrip(attachments: attachments)
            }
            HStack(alignment: .bottom, spacing: Tokens.Space.s8) {
                TextField(
                    "", text: $draft,
                    prompt: Text(isTeam ? "Escreva… @ para chamar alguém" : "Escreva para \(addressee)").foregroundStyle(Tokens.Colors.textMuted),
                    axis: .vertical
                )
                .textFieldStyle(.plain)
                .font(Tokens.Fonts.bodyLarge)
                .lineLimit(1...6)
                .focused($isInputFocused)
                .onSubmit { send(draft) }
                // O Esc para quem está respondendo; sem ninguém respondendo, segue para quem o espera.
                .onKeyPress(.escape) {
                    guard canStop else { return .ignored }
                    stop()
                    return .handled
                }
                // O ⌘V com uma imagem copiada, ou com imagens e .md copiados no Finder, anexa; texto
                // continua colando como texto.
                .background(AttachmentPasteTarget(isActive: isInputFocused && canWrite && !isReadingImages) { add($0) })
                .padding(.vertical, Tokens.Space.s10)
                .accessibilityLabel(isTeam ? "Mensagem para a conversa, arroba chama alguém" : "Mensagem para \(addressee)")
                Button { chooseAttachments() } label: {
                    Image(systemName: "paperclip")
                        .font(Tokens.Fonts.iconBar)
                        .foregroundStyle(Tokens.Colors.textSecondary)
                        .frame(width: Tokens.Size.button, height: Tokens.Size.button)
                        .overlay(Circle().strokeBorder(Tokens.Colors.borderStrong, lineWidth: Tokens.Stroke.hairline))
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .disabled(!attachments.wrappedValue.hasRoom || isReadingImages)
                .padding(.bottom, Tokens.Space.s4)
                .orbitaTip(
                    "Anexar imagem ou arquivo .md: até \(OrbitaImage.perMessage) de cada por mensagem. Também dá para colar ou arrastar"
                )
                .accessibilityLabel("Anexar imagem ou arquivo .md")
                MicButton(text: $draft)
                    .padding(.bottom, Tokens.Space.s4)
                // Com alguém respondendo, o Parar toma o lugar do Enviar; com algo escrito, os dois
                // ficam: a mensagem nova não interrompe ninguém, entra na fila.
                if canStop {
                    Button { stop() } label: {
                        Image(systemName: "stop.fill")
                            .font(Tokens.Fonts.iconBar)
                            .foregroundStyle(Tokens.Colors.textPrimary)
                            .frame(width: Tokens.Size.buttonBar, height: Tokens.Size.buttonBar)
                            .overlay(
                                RoundedRectangle(cornerRadius: Tokens.Radius.control)
                                    .strokeBorder(Tokens.Colors.borderStrong, lineWidth: Tokens.Stroke.hairline)
                            )
                            .contentShape(RoundedRectangle(cornerRadius: Tokens.Radius.control))
                    }
                    .buttonStyle(.plain)
                    .disabled(isStopping)
                    .padding(.bottom, Tokens.Space.s4)
                    .orbitaTip("Parar a resposta", shortcut: "esc")
                    .accessibilityLabel("Parar a resposta")
                }
                if !canStop || hasDraft {
                    Button { send(draft) } label: {
                        Image(systemName: "arrow.up")
                            .font(Tokens.Fonts.iconBar.weight(.semibold))
                            .foregroundStyle(Tokens.Colors.onAccent)
                            .frame(width: Tokens.Size.buttonBar, height: Tokens.Size.buttonBar)
                            .background(Tokens.Colors.accent, in: RoundedRectangle(cornerRadius: Tokens.Radius.control))
                    }
                    .buttonStyle(.plain)
                    .disabled(!canSend)
                    .padding(.bottom, Tokens.Space.s4)
                    .orbitaTip("Enviar", shortcut: "↩")
                    .accessibilityLabel("Enviar")
                }
            }
            }
            .disabled(!canWrite)
            .padding(.leading, Tokens.Space.s14)
            .padding(.trailing, Tokens.Space.s6)
            .background(Tokens.Colors.surfaceRaised, in: RoundedRectangle(cornerRadius: Tokens.Radius.panel))
            .overlay(
                RoundedRectangle(cornerRadius: Tokens.Radius.panel)
                    .strokeBorder(isDropTarget ? Tokens.Colors.accent : Tokens.Colors.border, lineWidth: Tokens.Stroke.hairline)
            )
            // Arrastar uma imagem (do Finder, do navegador, de uma captura) ou um .md para o campo o anexa.
            .onDrop(of: DraftAttachments.pasteTypes, isTargeted: $isDropTarget) { providers in
                guard canWrite else { return false }
                attach(providers)
                return true
            }
        }
        .frame(maxWidth: Tokens.Size.conversationColumn, alignment: .leading)
        .padding(.top, Tokens.Space.s8)
        .padding(.horizontal, Tokens.Space.s24)
        .padding(.bottom, Tokens.Space.s16)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func send(_ text: String) {
        guard canWrite, !isSending, !isReadingImages else { return }
        // Enviou: o microfone desliga antes de o campo esvaziar.
        Dictation.shared.stop()
        let wasDraft = text == draft
        // As sugestões da conversa vazia vão sem o que está anexado no campo.
        let attached = wasDraft ? attachments.wrappedValue : DraftAttachments()
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !attached.isEmpty else { return }
        attachProblem = nil
        Task {
            let accepted = if let conversation {
                await model.send(text, attachments: attached, to: conversation)
            } else {
                await start?(text, attached) ?? false
            }
            if accepted, wasDraft {
                draft = ""
                attachments.wrappedValue.remove(attached)
            }
        }
    }

    private func stop() {
        guard canWrite, canStop, !isStopping, let conversation else { return }
        Task { await model.stopReply(in: conversation) }
    }

    // MARK: Anexos

    private func chooseAttachments() {
        guard canWrite, let picked = DraftAttachments.choose() else { return }
        add(picked)
    }

    private func attach(_ providers: [NSItemProvider]) {
        guard canWrite else { return }
        Task { add(await DraftAttachments.load(providers)) }
    }

    /// Anexa até `OrbitaFile.perMessage` arquivos e reduz e anexa até `OrbitaImage.perMessage`
    /// imagens. O que não entra diz por quê, em cima do campo.
    private func add(_ picked: DraftAttachments.Picked) {
        var problems = picked.problems
        let fileRoom = max(0, OrbitaFile.perMessage - attachments.wrappedValue.files.count)
        attachments.wrappedValue.files += picked.files.prefix(fileRoom).map { DraftFile(file: $0) }
        if picked.files.count > fileRoom {
            problems.append(Self.limitText(OrbitaFile.perMessage, "arquivos", left: picked.files.count - fileRoom, room: fileRoom))
        }
        let imageRoom = max(0, OrbitaImage.perMessage - attachments.wrappedValue.images.count)
        if picked.images.count > imageRoom {
            problems.append(Self.limitText(OrbitaImage.perMessage, "imagens", left: picked.images.count - imageRoom, room: imageRoom))
        }
        attachProblem = problems.isEmpty ? nil : problems.joined(separator: " ")
        let sources = Array(picked.images.prefix(imageRoom))
        guard !sources.isEmpty else {
            if !picked.files.isEmpty { isInputFocused = true }
            return
        }
        isReadingImages = true
        Task {
            let made = await DraftImage.make(from: sources)
            attachments.wrappedValue.images += made.images
            isReadingImages = false
            if let problem = made.problem { problems.append(problem) }
            attachProblem = problems.isEmpty ? nil : problems.joined(separator: " ")
            isInputFocused = true
        }
    }

    /// "Uma mensagem leva no máximo 4 imagens." ou, com algumas que entraram, quantas ficaram de fora.
    private static func limitText(_ limit: Int, _ what: String, left: Int, room: Int) -> String {
        room == 0 ? "Uma mensagem leva no máximo \(limit) \(what)." : "Uma mensagem leva no máximo \(limit) \(what): \(left) ficaram de fora."
    }
}
