import SwiftUI
import OrbitaCore

// MARK: Conversa

/// Quem fala numa conversa da empresa, para o avatar e a cor do nome.
public enum Speaker: Hashable, Sendable {
    case user
    case lume
    case agent(name: String, color: PlanetColor)

    public var name: String {
        switch self {
        case .user: "Você"
        case .lume: "Lume"
        case .agent(let name, _): name
        }
    }

    var tint: Color {
        switch self {
        case .user: Tokens.Colors.textPrimary
        case .lume: Tokens.Colors.lumeTitle
        case .agent(_, let color): color.tint
        }
    }
}

/// O avatar de quem fala: a estrela do Lume, a esfera do planeta ou o disco do usuário.
public struct SpeakerAvatar: View {
    private let speaker: Speaker
    private let size: CGFloat

    public init(_ speaker: Speaker, size: CGFloat = Tokens.Size.lumeAvatar) {
        self.speaker = speaker
        self.size = size
    }

    public var body: some View {
        Group {
            switch speaker {
            case .lume:
                LumeStar(size: size)
            case .agent(_, let color):
                PlanetSphere(color: color, size: size)
            case .user:
                Circle()
                    .fill(Tokens.Colors.surfaceRaised)
                    .overlay(Circle().strokeBorder(Tokens.Colors.borderStrong, lineWidth: Tokens.Stroke.hairline))
                    .overlay(Image(systemName: "person.fill").font(Tokens.Fonts.small).foregroundStyle(Tokens.Colors.textTertiary))
            }
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }
}

/// Uma fala: o avatar, o nome na cor de quem fala, a hora e o texto, com os desenhos em SVG que
/// vieram nele no lugar do código. Embaixo vem o que a fala carrega (o cartão de uma proposta).
public struct ConversationRow<Accessory: View>: View {
    private let speaker: Speaker
    private let time: String
    private let text: String
    private let mentions: [String]
    private let accessory: Accessory

    /// `mentions`: os nomes da equipe, para o "@Nome" sair na cor de destaque.
    public init(_ speaker: Speaker, time: String, text: String, mentions: [String] = [], @ViewBuilder accessory: () -> Accessory) {
        self.speaker = speaker
        self.time = time
        self.text = text
        self.mentions = mentions
        self.accessory = accessory()
    }

    public var body: some View {
        HStack(alignment: .top, spacing: Tokens.Space.s12) {
            SpeakerAvatar(speaker)
            VStack(alignment: .leading, spacing: Tokens.Space.s6) {
                HStack(alignment: .firstTextBaseline, spacing: Tokens.Space.s8) {
                    Text(speaker.name).font(Tokens.Fonts.bodySemibold).foregroundStyle(speaker.tint)
                    Text(time).font(Tokens.Fonts.mono11).foregroundStyle(Tokens.Colors.textMuted)
                }
                .accessibilityHidden(true)
                if !text.isEmpty {
                    let parts = MessagePart.split(text)
                    ForEach(Array(parts.enumerated()), id: \.offset) { index, part in
                        switch part {
                        case .text(let text):
                            Text(CompanyPresentation.rich(text, mentions: mentions))
                                .font(Tokens.Fonts.bodyLarge)
                                .lineSpacing(Tokens.chatLineSpacing)
                                .foregroundStyle(Tokens.Colors.textSecondary)
                                .textSelection(.enabled)
                                .fixedSize(horizontal: false, vertical: true)
                                .accessibilityLabel(index == 0 ? "\(speaker.name), \(time): \(text)" : text)
                        case .drawing(let drawing):
                            MessageDrawing(drawing)
                                .padding(.top, Tokens.Space.s6)
                                .padding(.bottom, Tokens.Space.s12)
                        }
                    }
                }
                accessory
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

extension ConversationRow where Accessory == EmptyView {
    public init(_ speaker: Speaker, time: String, text: String, mentions: [String] = []) {
        self.init(speaker, time: time, text: text, mentions: mentions) { EmptyView() }
    }
}

/// O que o Órbita escreve na conversa (uma falha, um aviso): alinhado com o texto das falas.
public struct ConversationNotice: View {
    private let text: String
    private let isError: Bool

    public init(_ text: String, isError: Bool = false) {
        self.text = text
        self.isError = isError
    }

    public var body: some View {
        Text(isError ? "✕ \(text)" : text)
            .font(Tokens.Fonts.caption)
            .foregroundStyle(isError ? Tokens.Colors.danger : Tokens.Colors.textTertiary)
            .fixedSize(horizontal: false, vertical: true)
            .textSelection(.enabled)
            .padding(.leading, Tokens.Size.lumeAvatar + Tokens.Space.s12)
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}

// MARK: Proposta

/// O cartão de uma proposta: o que muda, escrito em código, com Aprovar, Recusar e Comentar. Nada
/// muda antes do Aprovar. O texto inteiro (o contexto do agente, o manual) abre no próprio cartão;
/// a proposta de contexto mostra a diferença, com o que sai riscado. A de código traz uma parte por
/// repositório, cada uma com quem a faz, e o Aprovar vale para todas.
public struct ProposalCardView: View {
    private let proposal: Proposal
    private let author: String?
    private let isBusy: Bool
    private let name: (AgentID) -> String?
    private let answer: (ProposalAnswer) -> Void
    @State private var showsText = false
    @State private var isCommenting = false
    @State private var comment = ""
    @FocusState private var commentIsFocused: Bool

    /// `author`: quem propôs, quando não é óbvio pela conversa ("IO"). `name`: o nome de um agente,
    /// para dizer quem faz cada parte da proposta de código.
    public init(
        _ proposal: Proposal, author: String? = nil, isBusy: Bool = false, name: @escaping (AgentID) -> String? = { _ in nil },
        answer: @escaping (ProposalAnswer) -> Void
    ) {
        self.proposal = proposal
        self.author = author
        self.isBusy = isBusy
        self.name = name
        self.answer = answer
    }

    private func planet(_ id: AgentID) -> String { name(id) ?? id.rawValue.capitalized }

    private var isPending: Bool { proposal.state == .pending }

    private var borderColor: Color {
        switch proposal.state {
        case .pending: Tokens.Colors.attentionBorder
        case .failed: Tokens.Colors.dangerBorder
        default: Tokens.Colors.borderSubtle
        }
    }

    private var isDecision: Bool {
        if case .decision = proposal.kind { return true }
        return false
    }

    /// O antes e o depois, quando a proposta troca um texto que já existia.
    private var difference: (before: String, after: String)? {
        if case .editContext(_, let before, let after) = proposal.kind { return (before, after) }
        return nil
    }

    private var code: CodeChange? {
        if case .code(let change) = proposal.kind { return change }
        return nil
    }

    private var trimmedComment: String { comment.trimmingCharacters(in: .whitespacesAndNewlines) }

    /// As linhas da alteração de código, uma grade por parte (o rótulo à esquerda e o texto à
    /// direita), separadas por um fio.
    private func codeGrid(_ change: CodeChange) -> some View {
        let places = CompanyPresentation.codePlaces(proposal)
        return VStack(alignment: .leading, spacing: Tokens.Space.s10) {
            ForEach(Array(change.parts.enumerated()), id: \.offset) { index, part in
                if index > 0 {
                    Rectangle().fill(Tokens.Colors.borderSubtle).frame(height: Tokens.Stroke.hairline)
                }
                Grid(alignment: .topLeading, horizontalSpacing: Tokens.Space.s12, verticalSpacing: Tokens.Space.s6) {
                    ForEach(CompanyPresentation.codeLines(part, place: places[index], agent: planet(part.agent)), id: \.label) { line in
                        GridRow {
                            Text(line.label)
                                .font(Tokens.Fonts.caption)
                                .foregroundStyle(Tokens.Colors.textMuted)
                                .gridColumnAlignment(.leading)
                            Text(line.text)
                                .font(line.label == "O que muda" || line.label == "Quem faz" ? Tokens.Fonts.caption : Tokens.Fonts.mono12)
                                .foregroundStyle(line.label == "Quem faz" ? Tokens.Colors.textPrimary : Tokens.Colors.textSecondary)
                                .fixedSize(horizontal: false, vertical: true)
                                .textSelection(.enabled)
                        }
                        .accessibilityElement(children: .combine)
                    }
                }
            }
        }
    }

    public var body: some View {
        let state = CompanyPresentation.proposalState(proposal.state, automatic: proposal.isAutomatic)
        let full = CompanyPresentation.proposalText(proposal.kind) ?? (label: "", text: "")
        VStack(alignment: .leading, spacing: Tokens.Space.s8) {
            HStack(spacing: Tokens.Space.s8) {
                HUDLabel(CompanyPresentation.proposalKind(proposal.kind), color: isPending ? Tokens.Colors.attention : Tokens.Colors.textMuted, tracking: Tokens.Tracking.legend)
                if let author {
                    HUDLabel("· \(author)", color: Tokens.Colors.textMuted, tracking: Tokens.Tracking.legend)
                }
                Spacer(minLength: Tokens.Space.s8)
                HUDLabel(state.text, color: state.tone.color, tracking: Tokens.Tracking.legend)
            }
            // Na decisão, a pergunta é o cartão: o título "Decisão" já está no rótulo.
            Text(isDecision ? proposal.detail : proposal.title)
                .font(Tokens.Fonts.bodyLargeSemibold)
                .foregroundStyle(isPending || proposal.state == .approved ? Tokens.Colors.textPrimary : Tokens.Colors.textTertiary)
                .fixedSize(horizontal: false, vertical: true)
                .textSelection(.enabled)
            if let code {
                codeGrid(code)
            } else if !proposal.detail.isEmpty, !isDecision {
                Text(proposal.detail)
                    .font(Tokens.Fonts.caption)
                    .foregroundStyle(Tokens.Colors.textTertiary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let recommendation = proposal.recommendation, isPending || proposal.isAutomatic {
                Text("Recomendada: \(recommendation)")
                    .font(Tokens.Fonts.caption)
                    .foregroundStyle(Tokens.Colors.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
            }
            if let note = proposal.note, proposal.state == .failed || proposal.state == .expired {
                Text(note)
                    .font(Tokens.Fonts.caption)
                    .foregroundStyle(proposal.state == .failed ? Tokens.Colors.danger : Tokens.Colors.textTertiary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let note = proposal.note, proposal.state == .commented {
                Text("Você: \(note)")
                    .font(Tokens.Fonts.caption)
                    .foregroundStyle(Tokens.Colors.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
            }
            if showsText, !full.text.isEmpty {
                Group {
                    if let difference {
                        Text(CompanyPresentation.diffText(before: difference.before, after: difference.after))
                            .accessibilityLabel("Diferença do contexto: \(CompanyPresentation.spokenDiff(before: difference.before, after: difference.after))")
                    } else {
                        Text(full.text)
                            .foregroundStyle(Tokens.Colors.textSecondary)
                            .accessibilityLabel("\(full.label): \(full.text)")
                    }
                }
                .font(Tokens.Fonts.mono12)
                .lineSpacing(Tokens.Space.s4)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
                .padding(Tokens.Space.s12)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Tokens.Colors.promptBg, in: RoundedRectangle(cornerRadius: Tokens.Radius.control))
                .overlay(RoundedRectangle(cornerRadius: Tokens.Radius.control).strokeBorder(Tokens.Colors.promptBorder, lineWidth: Tokens.Stroke.hairline))
            }
            if isPending, isCommenting {
                commentField
            } else {
                buttons(full: full)
            }
            if let code, isPending {
                Text(CompanyPresentation.codeFooter(code, name: planet))
                    .font(Tokens.Fonts.caption)
                    .foregroundStyle(Tokens.Colors.textMuted)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.vertical, Tokens.Space.s14)
        .padding(.horizontal, Tokens.Space.s16)
        .frame(maxWidth: Tokens.Size.readingColumn, alignment: .leading)
        .background(isPending ? Tokens.Colors.attentionCard : Tokens.Colors.surfaceRaised, in: RoundedRectangle(cornerRadius: Tokens.Radius.panel))
        .overlay(RoundedRectangle(cornerRadius: Tokens.Radius.panel).strokeBorder(borderColor, lineWidth: Tokens.Stroke.hairline))
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Proposta \(String(state.text.dropFirst(2)).lowercased()): \(isDecision ? proposal.detail : proposal.title)")
    }

    private func buttons(full: (label: String, text: String)) -> some View {
        HStack(spacing: Tokens.Space.s8) {
            if isPending {
                Button("Aprovar") { answer(.approve) }
                    .buttonStyle(.orbita(.attention, height: Tokens.Size.reply))
                    .accessibilityLabel("Aprovar: \(proposal.title)")
                Button("Recusar") { answer(.reject) }
                    .buttonStyle(.orbita(.secondary, height: Tokens.Size.reply))
                    .accessibilityLabel("Recusar: \(proposal.title)")
                Button("Comentar") {
                    isCommenting = true
                    commentIsFocused = true
                }
                .buttonStyle(.orbita(.secondary, height: Tokens.Size.reply))
                .accessibilityLabel("Comentar: \(proposal.title)")
                .orbitaTip("Nem sim nem não: o comentário vai para a conversa e quem propôs responde.")
            }
            if !full.text.isEmpty {
                let what = difference != nil ? "a diferença" : code.map { $0.parts.count > 1 ? "os planos" : "o plano" } ?? "o texto"
                Button(showsText ? "Esconder \(what)" : "Ver \(what)") { showsText.toggle() }
                    .buttonStyle(.orbita(.secondary, height: Tokens.Size.reply))
                    .accessibilityLabel("\(showsText ? "Esconder" : "Ver") \(what) de \(proposal.title)")
            }
            if isBusy {
                Text("◌ gravando…").font(Tokens.Fonts.caption).foregroundStyle(Tokens.Colors.textTertiary)
            }
        }
        .disabled(isBusy)
        .padding(.top, Tokens.Space.s4)
    }

    private var commentField: some View {
        VStack(alignment: .leading, spacing: Tokens.Space.s8) {
            PromptField("Comentário sobre \(proposal.title)", text: $comment, prompt: "O que falta ou o que muda", lines: 1...5)
            .focused($commentIsFocused)
            .onSubmit(sendComment)
            .padding(Tokens.Space.s10)
            .background(Tokens.Colors.promptBg, in: RoundedRectangle(cornerRadius: Tokens.Radius.control))
            .overlay(RoundedRectangle(cornerRadius: Tokens.Radius.control).strokeBorder(Tokens.Colors.promptBorder, lineWidth: Tokens.Stroke.hairline))
            HStack(spacing: Tokens.Space.s8) {
                Button("Enviar comentário", action: sendComment)
                    .buttonStyle(.orbita(.primary, height: Tokens.Size.reply))
                    .disabled(trimmedComment.isEmpty)
                Button("Cancelar") { isCommenting = false }
                    .buttonStyle(.orbita(.secondary, height: Tokens.Size.reply))
                if isBusy {
                    Text("◌ gravando…").font(Tokens.Fonts.caption).foregroundStyle(Tokens.Colors.textTertiary)
                }
            }
        }
        .disabled(isBusy)
        .padding(.top, Tokens.Space.s4)
    }

    private func sendComment() {
        guard !trimmedComment.isEmpty else { return }
        answer(.comment(trimmedComment))
    }
}

// MARK: Equipe

/// A linha de um agente na barra lateral: a esfera, o nome com o cargo e o estado em texto.
public struct TeamMemberRow: View {
    private let agent: Agent
    private let activity: AgentActivity
    private let needsUser: Bool
    private let work: [Demand]
    private let isSelected: Bool
    private let action: () -> Void

    /// `needsUser`: tem proposta ou demanda esperando o usuário. `work`: as demandas que o ocupam
    /// (`CompanySnapshot.work(of:)`); sem nenhuma e parado, a linha diz "LIVRE".
    public init(
        _ agent: Agent, activity: AgentActivity, needsUser: Bool = false, work: [Demand] = [], isSelected: Bool,
        action: @escaping () -> Void
    ) {
        self.agent = agent
        self.activity = activity
        self.needsUser = needsUser
        self.work = work
        self.isSelected = isSelected
        self.action = action
    }

    private var isFailing: Bool {
        if case .failing = activity { return true }
        return false
    }

    public var body: some View {
        let state = CompanyPresentation.memberState(activity, needsUser: needsUser, work: work)
        Button(action: action) {
            HStack(alignment: .top, spacing: Tokens.Space.s10) {
                PlanetSphere(color: agent.color, isFailing: isFailing, size: Tokens.Size.lumeBar)
                    .frame(width: Tokens.Size.lumeBar, height: Tokens.Size.lumeBar)
                    .padding(.top, Tokens.Space.s1)
                VStack(alignment: .leading, spacing: Tokens.Space.s3) {
                    HStack(alignment: .firstTextBaseline, spacing: Tokens.Space.s6) {
                        Text(agent.planet)
                            .font(Tokens.Fonts.bodySemibold)
                            .foregroundStyle(Tokens.Colors.textPrimary)
                            .layoutPriority(1)
                        Text(agent.role)
                            .font(Tokens.Fonts.small)
                            .foregroundStyle(Tokens.Colors.textMuted)
                            .lineLimit(1)
                            .truncationMode(.tail)
                    }
                    HUDLabel(state.text, color: state.tone.color, tracking: Tokens.Tracking.legend)
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, Tokens.Space.s12)
            .padding(.vertical, Tokens.Space.s8)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(isSelected ? Tokens.Colors.surfaceSelected : .clear, in: RoundedRectangle(cornerRadius: Tokens.Radius.control))
            .contentShape(RoundedRectangle(cornerRadius: Tokens.Radius.control))
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(agent.planet), \(agent.role), \(CompanyPresentation.spokenMemberState(activity, needsUser: needsUser, work: work))")
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

/// A chave do expediente no cabeçalho: o texto do estado e o interruptor, numa cápsula. A cápsula
/// inteira liga e desliga.
public struct ShiftSwitch: View {
    private let isOn: Bool
    private let held: Int
    private let toggle: @MainActor (Bool) -> Void

    @Environment(\.isEnabled) private var isEnabled

    public init(isOn: Bool, held: Int, toggle: @escaping @MainActor (Bool) -> Void) {
        self.isOn = isOn
        self.held = held
        self.toggle = toggle
    }

    public var body: some View {
        Button {
            toggle(!isOn)
        } label: {
            HStack(spacing: Tokens.Space.s10) {
                Text(CompanyPresentation.shiftLabel(isOn: isOn, held: held))
                    .font(Tokens.Fonts.mono11)
                    .tracking(Tokens.Tracking.status)
                    .foregroundStyle(isOn ? Tokens.Colors.accent : Tokens.Colors.textTertiary)
                MiniToggle(isOn: isOn)
            }
            .padding(.leading, Tokens.Space.s12)
            .padding(.trailing, Tokens.Space.s8)
            .frame(height: Tokens.Size.buttonBar)
            .overlay(Capsule().strokeBorder(isOn ? Tokens.Colors.accent.opacity(Tokens.Opacity.shiftBorder) : Tokens.Colors.border, lineWidth: Tokens.Stroke.hairline))
            .contentShape(Capsule())
            .opacity(isEnabled ? 1 : Tokens.Opacity.disabled)
        }
        .buttonStyle(.plain)
        .orbitaTip(CompanyPresentation.shiftTip(isOn: isOn, held: held))
        .accessibilityLabel("Expediente")
        .accessibilityValue(String(CompanyPresentation.shiftLabel(isOn: isOn, held: held).dropFirst("EXPEDIENTE ".count)).lowercased())
        .accessibilityAddTraits(.isToggle)
    }
}

/// Resposta pronta que o Lume oferece ("Trocar modelo").
public struct ReplyButton: View {
    private let title: String
    private let action: () -> Void

    public init(_ title: String, action: @escaping () -> Void) {
        self.title = title
        self.action = action
    }

    public var body: some View {
        Button(title, action: action).buttonStyle(.orbita(.secondary, height: Tokens.Size.reply))
    }
}

#if DEBUG
struct CompanyComponents_Previews: PreviewProvider {
    static let draft = AgentDraft(
        planet: "Calisto", role: "Revisão de código",
        context: "Você é a Calisto, revisora de código. Lê cada proposta do Io e aponta o que pode quebrar.", skills: [.code]
    )
    static let conversation = UUID()

    static func proposal(_ state: Proposal.State, note: String? = nil) -> Proposal {
        Proposal(
            conversationID: conversation, author: .lume, kind: .createAgent(draft), title: "Criar Calisto",
            detail: "Revisão de código · Sonnet 5.5 · Código", state: state, note: note
        )
    }

    static let tita = Agent(id: AgentID("tita"), planet: "Titã", role: "Engenharia de prompt", context: "…", color: .violet)

    static let code = Proposal(
        conversationID: conversation, author: .agent(AgentID("io")),
        kind: .code(CodeChange(parts: [
            CodePart(
                agent: AgentID("io"), repository: "orbita-assistente",
                summary: "Prompt do Lume com a entrevista; a ficha exige os três pontos.",
                plan: "1. Mudar o prompt.\n2. Mudar a validação.\n3. Testes.", testing: "Scripts/test.sh --filter Lume"
            ),
            CodePart(
                agent: AgentID("tita"), repository: "orbita-site", summary: "A página de ajuda explica a entrevista.",
                plan: "1. Texto novo na ajuda.", testing: "pnpm test", type: .docs
            ),
        ])),
        title: "Entrevista do Lume antes de criar agente",
        detail: "orbita-assistente → branch feat/entrevista-do-lume-antes-de-criar-agente\norbita-site → branch docs/entrevista-do-lume-antes-de-criar-agente"
    )

    static var previews: some View {
        VStack(alignment: .leading, spacing: Tokens.Space.s20) {
            ConversationRow(.user, time: "09:12", text: "Quero alguém que revise o que o Io propõe.")
            ConversationRow(.lume, time: "09:13", text: "Proponho a **Calisto**, revisora de código.") {
                ProposalCardView(proposal(.pending)) { _ in }
            }
            ConversationRow(.agent(name: "Titã", color: .violet), time: "09:16", text: "Três problemas:\n- não pergunta o que decide sozinho;\n- não pede exemplo;\n- repete o cargo em `context`.")
            ConversationRow(.agent(name: "Titã", color: .violet), time: "09:17", text: """
                O símbolo:

                ```svg
                <svg viewBox="0 0 96 96"><circle cx="48" cy="48" r="40" fill="#1D4ED8"/></svg>
                ```
                """)
            ProposalCardView(code, name: { ["io": "Io", "tita": "Titã"][$0.rawValue] }) { _ in }
            ProposalCardView(proposal(.approved)) { _ in }
            ProposalCardView(proposal(.failed, note: "Já existe um agente chamado “Calisto”.")) { _ in }
            ProposalCardView(proposal(.expired, note: "Uma proposta mais nova tomou o lugar.")) { _ in }
            ProposalCardView(proposal(.commented, note: "Ela também olha os testes?")) { _ in }
            ConversationNotice("Limite do plano do Claude Code até 19:07.", isError: true)
        }
        .padding(Tokens.Space.s24)
        .frame(width: Tokens.Size.conversationColumn)
        .background(Tokens.Colors.bg)
        .preferredColorScheme(.dark)
        .previewDisplayName("Empresa · conversa e propostas")

        VStack(alignment: .leading, spacing: Tokens.Space.s8) {
            ShiftSwitch(isOn: true, held: 0) { _ in }
            ShiftSwitch(isOn: false, held: 12) { _ in }
            TeamMemberRow(tita, activity: .working, isSelected: true) {}
            TeamMemberRow(tita, activity: .idle, isSelected: false) {}
            TeamMemberRow(tita, activity: .holding(3), isSelected: false) {}
            TeamMemberRow(tita, activity: .idle, needsUser: true, isSelected: false) {}
            TeamMemberRow(tita, activity: .failing("Sem login."), isSelected: false) {}
        }
        .padding(Tokens.Space.s16)
        .frame(width: Tokens.Size.sidebar + Tokens.Space.s32)
        .background(Tokens.Colors.bgSidebar)
        .preferredColorScheme(.dark)
        .previewDisplayName("Empresa · equipe e expediente")
    }
}
#endif
