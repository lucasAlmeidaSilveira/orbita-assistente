import SwiftUI
import OrbitaCore

// MARK: O diff de um arquivo

/// Um arquivo do PR: a linha com o caminho e os números, que abre e fecha, e o diff embaixo, em
/// mono, com a linha que entra em ciano e a que sai em vermelho (com o sinal na frente, além da cor).
public struct PullRequestFileDiff: View {
    private let file: PullRequestReview.File
    @Binding private var isExpanded: Bool

    public init(_ file: PullRequestReview.File, isExpanded: Binding<Bool>) {
        self.file = file
        self._isExpanded = isExpanded
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            if isExpanded {
                Rectangle().fill(Tokens.Colors.borderSubtle).frame(height: Tokens.Stroke.hairline)
                if !file.patch.isEmpty { lines }
                if let missing = CompanyPresentation.missingDiff(file) {
                    Text(missing)
                        .font(Tokens.Fonts.caption)
                        .foregroundStyle(Tokens.Colors.textMuted)
                        .padding(.horizontal, Tokens.Space.s12)
                        .padding(.vertical, Tokens.Space.s8)
                }
            }
        }
        .background(Tokens.Colors.promptBg, in: RoundedRectangle(cornerRadius: Tokens.Radius.control))
        .clipShape(RoundedRectangle(cornerRadius: Tokens.Radius.control))
        .overlay(RoundedRectangle(cornerRadius: Tokens.Radius.control).strokeBorder(Tokens.Colors.cardBorder, lineWidth: Tokens.Stroke.hairline))
    }

    private var header: some View {
        let counts = CompanyPresentation.diffCount(additions: file.additions, deletions: file.deletions)
        return Button { isExpanded.toggle() } label: {
            HStack(spacing: Tokens.Space.s8) {
                Image(systemName: isExpanded ? "chevron.down" : "chevron.right")
                    .font(Tokens.Fonts.iconClose)
                    .foregroundStyle(Tokens.Colors.textTertiary)
                    .frame(width: Tokens.Space.s10)
                Text(CompanyPresentation.shortPath(file.path))
                    .font(Tokens.Fonts.mono12)
                    .foregroundStyle(Tokens.Colors.textPrimary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Spacer(minLength: Tokens.Space.s12)
                Text(counts.added).font(Tokens.Fonts.mono11).foregroundStyle(Tokens.Colors.accent)
                Text(counts.removed).font(Tokens.Fonts.mono11).foregroundStyle(Tokens.Colors.danger)
            }
            .padding(.horizontal, Tokens.Space.s12)
            .frame(height: Tokens.Size.menuRow)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .orbitaTip(file.path)
        .accessibilityLabel("\(file.path), \(CompanyPresentation.spokenDiffCount(additions: file.additions, deletions: file.deletions))")
        .accessibilityValue(isExpanded ? "aberto" : "fechado")
        .accessibilityHint(isExpanded ? "Esconde o diff" : "Mostra o diff")
    }

    /// Uma linha de texto por linha do diff, quebrando a linha longa. `LazyVStack`: o diff grande só
    /// desenha o que está à vista.
    private var lines: some View {
        let rows = Array(file.patch.split(separator: "\n", omittingEmptySubsequences: false).enumerated())
        return LazyVStack(alignment: .leading, spacing: 0) {
            ForEach(rows, id: \.offset) { _, line in row(line) }
        }
        .padding(.vertical, Tokens.Space.s4)
        .textSelection(.enabled)
    }

    private func row(_ line: Substring) -> some View {
        let kind = CompanyPresentation.diffLine(line)
        let (color, background): (Color, Color) = switch kind {
        case .hunk: (Tokens.Colors.textMuted, .clear)
        case .added: (Tokens.Colors.codeTagText, Tokens.Colors.diffAddedBg)
        case .removed: (Tokens.Colors.danger, Tokens.Colors.diffRemovedBg)
        case .context: (Tokens.Colors.textTertiary, .clear)
        case .note: (Tokens.Colors.textMuted, .clear)
        }
        return Text(line.isEmpty ? " " : String(line))
            .font(Tokens.Fonts.mono11)
            .foregroundStyle(color)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, Tokens.Space.s12)
            .padding(.vertical, Tokens.Space.s1)
            .background(background)
            .padding(.top, kind == .hunk && line.startIndex != file.patch.startIndex ? Tokens.Space.s6 : 0)
    }
}

// MARK: O painel

/// O painel Revisar PR: o que o PR muda, se os checks passaram, se há conflito, e o merge. É a
/// confirmação do merge: o usuário abriu, viu o diff, escolheu o jeito e clicou. Não pede nada
/// sozinho: quem lê o PR e faz o merge é o modelo da tela, pelas ações.
public struct PullRequestReviewPanel: View {
    /// Onde a leitura do PR está.
    public enum Phase: Equatable {
        case loading
        case failed(String)
        case ready(PullRequestReview)
    }

    /// O que os botões fazem. `askChanges` devolve se a mensagem foi.
    public struct Actions {
        public var retry: () -> Void
        public var openOnGitHub: () -> Void
        public var askChanges: (String) async -> Bool
        public var merge: () -> Void
        public var close: () -> Void

        public init(
            retry: @escaping () -> Void, openOnGitHub: @escaping () -> Void, askChanges: @escaping (String) async -> Bool,
            merge: @escaping () -> Void, close: @escaping () -> Void
        ) {
            self.retry = retry
            self.openOnGitHub = openOnGitHub
            self.askChanges = askChanges
            self.merge = merge
            self.close = close
        }
    }

    private let phase: Phase
    private let request: PullRequestRef
    private let demand: String
    /// Quem abriu o PR, pelo nome; quem responde ao "Pedir mudanças".
    private let agent: String?
    /// O responsável da demanda, que conclui depois do merge.
    private let assignee: String?
    @Binding private var method: MergeMethod
    @Binding private var deletesBranch: Bool
    private let isMerging: Bool
    /// Por que o último merge não saiu.
    private let problem: String?
    private let actions: Actions

    @State private var expanded: Set<String> = []
    @State private var didExpand = false
    @State private var isAsking = false
    @State private var changes = ""
    @State private var isSending = false
    @FocusState private var changesIsFocused: Bool

    /// Os arquivos com diff até este tamanho (em linhas) abrem já abertos; os maiores, fechados.
    public static let openFileLines = 400

    public init(
        phase: Phase, request: PullRequestRef, demand: String, agent: String?, assignee: String?,
        method: Binding<MergeMethod>, deletesBranch: Binding<Bool>, isMerging: Bool = false, problem: String? = nil, actions: Actions
    ) {
        self.phase = phase
        self.request = request
        self.demand = demand
        self.agent = agent
        self.assignee = assignee
        self._method = method
        self._deletesBranch = deletesBranch
        self.isMerging = isMerging
        self.problem = problem
        self.actions = actions
    }

    private var review: PullRequestReview? {
        if case .ready(let review) = phase { return review }
        return nil
    }

    public var body: some View {
        VStack(spacing: 0) {
            header
            divider
            content.frame(maxWidth: .infinity, maxHeight: .infinity)
            divider
            footer
        }
        .background(Tokens.Colors.bg)
        .foregroundStyle(Tokens.Colors.textPrimary)
        .onChange(of: review?.headCommit, initial: true) { openSmallFiles() }
    }

    private var divider: some View {
        Rectangle().fill(Tokens.Colors.border).frame(height: Tokens.Stroke.hairline)
    }

    // MARK: Cabeçalho

    private var header: some View {
        HStack(alignment: .top, spacing: Tokens.Space.s12) {
            VStack(alignment: .leading, spacing: Tokens.Space.s6) {
                HUDLabel("Revisar PR · \(demand)", tracking: Tokens.Tracking.legend)
                Text(review.map { $0.title.isEmpty ? request.title : "\(request.title) · \($0.title)" } ?? request.title)
                    .font(Tokens.Fonts.inspectorName)
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
                    .accessibilityAddTraits(.isHeader)
                Text(CompanyPresentation.reviewPlace(request, base: review?.baseBranch, agent: review == nil ? nil : agent))
                    .font(Tokens.Fonts.caption)
                    .foregroundStyle(Tokens.Colors.textTertiary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                if let review { status(review) }
            }
            Spacer(minLength: Tokens.Space.s12)
            Button(action: actions.close) {
                Image(systemName: "xmark")
                    .font(Tokens.Fonts.iconArrow)
                    .foregroundStyle(Tokens.Colors.textTertiary)
                    .frame(width: Tokens.Size.reply, height: Tokens.Size.reply)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .keyboardShortcut(.cancelAction)
            .accessibilityLabel("Fechar a revisão")
            .orbitaTip("Fechar (Esc)")
        }
        .padding(.horizontal, Tokens.Space.s24)
        .padding(.top, Tokens.Space.s20)
        .padding(.bottom, Tokens.Space.s14)
    }

    /// Os selos, o tamanho e os números do diff.
    private func status(_ review: PullRequestReview) -> some View {
        let counts = CompanyPresentation.diffCount(additions: review.additions, deletions: review.deletions)
        return HStack(spacing: Tokens.Space.s8) {
            ForEach(Array(CompanyPresentation.reviewTags(review).enumerated()), id: \.offset) { _, tag in
                BoardTag(tag.text, tone: tag.tone).fixedSize()
            }
            Text(CompanyPresentation.reviewSize(review))
                .font(Tokens.Fonts.mono11)
                .foregroundStyle(Tokens.Colors.textMuted)
                .padding(.leading, Tokens.Space.s4)
            Text(counts.added).font(Tokens.Fonts.mono11).foregroundStyle(Tokens.Colors.accent)
            Text(counts.removed).font(Tokens.Fonts.mono11).foregroundStyle(Tokens.Colors.danger)
        }
        .padding(.top, Tokens.Space.s4)
        .accessibilityElement(children: .combine)
    }

    // MARK: Os arquivos

    @ViewBuilder
    private var content: some View {
        switch phase {
        case .loading:
            Text("◌ Lendo o PR no GitHub…")
                .font(Tokens.Fonts.body)
                .foregroundStyle(Tokens.Colors.textTertiary)
        case .failed(let reason):
            VStack(spacing: Tokens.Space.s12) {
                Text("✕ \(reason)")
                    .font(Tokens.Fonts.body)
                    .foregroundStyle(Tokens.Colors.danger)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
                Button("Tentar de novo", action: actions.retry)
                    .buttonStyle(.orbita(.secondary, height: Tokens.Size.reply))
            }
            .frame(maxWidth: Tokens.Size.readingColumn)
            .padding(Tokens.Space.s24)
        case .ready(let review):
            ScrollView {
                LazyVStack(alignment: .leading, spacing: Tokens.Space.s10) {
                    HUDLabel(review.files.count == 1 ? "1 arquivo" : "\(review.files.count) arquivos", tracking: Tokens.Tracking.legend)
                    ForEach(review.files) { file in
                        PullRequestFileDiff(file, isExpanded: binding(for: file.path))
                    }
                    if review.isDiffCut || review.changedFiles > review.files.count {
                        HStack(spacing: Tokens.Space.s8) {
                            Text("O diff passou do que o Órbita mostra: o resto está no GitHub.")
                                .font(Tokens.Fonts.caption)
                                .foregroundStyle(Tokens.Colors.textMuted)
                            Button("Abrir no GitHub", action: actions.openOnGitHub)
                                .buttonStyle(.orbita(.secondary, height: Tokens.Size.reply, isCompact: true))
                        }
                    }
                }
                .padding(.horizontal, Tokens.Space.s24)
                .padding(.vertical, Tokens.Space.s16)
            }
        }
    }

    private func binding(for path: String) -> Binding<Bool> {
        Binding(
            get: { expanded.contains(path) },
            set: { isOpen in if isOpen { expanded.insert(path) } else { expanded.remove(path) } }
        )
    }

    /// Na primeira leitura, os arquivos pequenos abrem; os grandes ficam fechados.
    private func openSmallFiles() {
        guard let review, !didExpand else { return }
        didExpand = true
        expanded = Set(review.files.filter { file in
            !file.patch.isEmpty && file.patch.reduce(0) { $1 == "\n" ? $0 + 1 : $0 } <= Self.openFileLines
        }.map(\.path))
    }

    // MARK: O pé

    private var footer: some View {
        VStack(alignment: .leading, spacing: Tokens.Space.s10) {
            if isAsking {
                changesField
            } else {
                notes
                buttons
            }
        }
        .padding(.horizontal, Tokens.Space.s24)
        .padding(.vertical, Tokens.Space.s16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Tokens.Colors.bgChrome)
    }

    /// O que impede o merge, o aviso dos checks, o que o clique faz e o motivo do último merge que
    /// não saiu.
    @ViewBuilder
    private var notes: some View {
        if let review, let blocker = review.blocker {
            note("✕ \(blocker)", color: review.request.state == .open ? Tokens.Colors.danger : Tokens.Colors.textTertiary)
        } else if let review {
            if let warning = CompanyPresentation.mergeWarning(review) { note("◐ \(warning)", color: Tokens.Colors.attention) }
            note(CompanyPresentation.mergeOutcome(review, method: method, demand: demand, assignee: assignee), color: Tokens.Colors.textMuted)
        }
        if let problem {
            HStack(alignment: .firstTextBaseline, spacing: Tokens.Space.s8) {
                note("✕ \(problem)", color: Tokens.Colors.danger)
                Button("Ler o PR de novo", action: actions.retry)
                    .buttonStyle(.orbita(.secondary, height: Tokens.Size.reply, isCompact: true))
                    .fixedSize()
            }
        }
    }

    private func note(_ text: String, color: Color) -> some View {
        Text(text)
            .font(Tokens.Fonts.caption)
            .foregroundStyle(color)
            .fixedSize(horizontal: false, vertical: true)
            .textSelection(.enabled)
    }

    private var canMerge: Bool {
        guard let review else { return false }
        return review.blocker == nil && !isMerging
    }

    private var buttons: some View {
        HStack(spacing: Tokens.Space.s8) {
            if review?.request.state == .open {
                Button("Pedir mudanças…") {
                    isAsking = true
                    changesIsFocused = true
                }
                .buttonStyle(.orbita(.secondary, height: Tokens.Size.reply))
                .orbitaTip("Nem merge nem fechar: o pedido vai para a conversa da demanda, e \(agent ?? "o agente") corrige na mesma branch.")
            }
            Button("Abrir no GitHub", action: actions.openOnGitHub)
                .buttonStyle(.orbita(.secondary, height: Tokens.Size.reply))
            Spacer(minLength: Tokens.Space.s12)
            if let review, review.request.state == .open {
                mergeControls(review)
            } else {
                Button("Fechar", action: actions.close)
                    .buttonStyle(.orbita(.secondary, height: Tokens.Size.reply))
            }
        }
        .disabled(isMerging)
    }

    @ViewBuilder
    private func mergeControls(_ review: PullRequestReview) -> some View {
        HStack(spacing: Tokens.Space.s12) {
            if review.methods.count > 1 {
                OrbitaMenu {
                    OrbitaMenuEntry.header("Jeito do merge")
                    review.methods.map { option in
                        .item(option.label, detail: option.detail, isChecked: option == method) { method = option }
                    }
                } label: { isOpen in
                    BoardTag(method.label, showsMenuIndicator: true, isOpen: isOpen)
                }
                .accessibilityLabel("Jeito do merge: \(method.label)")
            } else {
                BoardTag(method.label)
            }
            if review.deletesBranchOnMerge {
                Text("O GitHub apaga a branch")
                    .font(Tokens.Fonts.caption)
                    .foregroundStyle(Tokens.Colors.textMuted)
            } else {
                Button { deletesBranch.toggle() } label: {
                    HStack(spacing: Tokens.Space.s6) {
                        MiniToggle(isOn: deletesBranch)
                        Text("Apagar a branch")
                            .font(Tokens.Fonts.caption)
                            .foregroundStyle(Tokens.Colors.textSecondary)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Apagar a branch \(request.branch) no GitHub depois do merge")
                .accessibilityValue(deletesBranch ? "ligado" : "desligado")
                .accessibilityAddTraits(.isToggle)
            }
            Button(isMerging ? "Fazendo merge…" : CompanyPresentation.mergeButton(review), action: actions.merge)
                .buttonStyle(.orbita(review.checks.failed.isEmpty ? .primary : .attention, height: Tokens.Size.reply))
                .disabled(!canMerge)
                .accessibilityLabel("\(CompanyPresentation.mergeButton(review)) do \(request.title)")
        }
    }

    // MARK: Pedir mudanças

    private var changesField: some View {
        VStack(alignment: .leading, spacing: Tokens.Space.s8) {
            HUDLabel("Pedir mudanças\(agent.map { " a \($0)" } ?? "")", tracking: Tokens.Tracking.legend)
            PromptField("O que precisa mudar no \(request.title)", text: $changes, prompt: "O que precisa mudar, e onde", lines: 2...6)
                .focused($changesIsFocused)
                .padding(Tokens.Space.s10)
                .background(Tokens.Colors.promptBg, in: RoundedRectangle(cornerRadius: Tokens.Radius.control))
                .overlay(RoundedRectangle(cornerRadius: Tokens.Radius.control).strokeBorder(Tokens.Colors.promptBorder, lineWidth: Tokens.Stroke.hairline))
            HStack(spacing: Tokens.Space.s8) {
                Button(agent.map { "Mandar para \($0)" } ?? "Mandar", action: sendChanges)
                    .buttonStyle(.orbita(.primary, height: Tokens.Size.reply))
                    .disabled(changes.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                Button("Cancelar") { isAsking = false }
                    .buttonStyle(.orbita(.secondary, height: Tokens.Size.reply))
                if isSending {
                    Text("◌ mandando…").font(Tokens.Fonts.caption).foregroundStyle(Tokens.Colors.textTertiary)
                }
            }
            Text("Vai para a conversa da \(demand). \(agent ?? "Quem abriu o PR") corrige na mesma branch, e os commits novos sobem para o PR.")
                .font(Tokens.Fonts.small)
                .foregroundStyle(Tokens.Colors.textMuted)
                .fixedSize(horizontal: false, vertical: true)
        }
        .disabled(isSending)
    }

    private func sendChanges() {
        let text = changes.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, !isSending else { return }
        isSending = true
        Task {
            let sent = await actions.askChanges(text)
            isSending = false
            if sent {
                changes = ""
                isAsking = false
            }
        }
    }
}

#if DEBUG
struct PullRequestReview_Previews: PreviewProvider {
    static let request = PullRequestRef(
        url: "https://github.com/lucas/orbita-assistente/pull/12", number: 12, branch: "fix/corrigir-o-atalho-da-busca", repository: "orbita-assistente"
    )

    static let patch = """
        @@ -112,7 +112,10 @@ struct CompanyShell: View {
             var body: some View {
        -        HStack(spacing: 0) {
        +        HStack(spacing: 0) {
        +            // O ⌘K vale na janela inteira.
                     CompanySidebar(model: model, route: $route)
        @@ -140,3 +143,4 @@
        +        .keyboardShortcut("k", modifiers: .command)
         }
        \\ No newline at end of file
        """

    static func review(
        checks: PullRequestReview.Checks = .init(passed: 3), mergeable: PullRequestReview.Mergeable = .clean,
        state: PullRequestRef.State = .open, isDraft: Bool = false, isBlocked: Bool = false, isDiffCut: Bool = false
    ) -> PullRequestReview {
        var ref = request
        ref.state = state
        return PullRequestReview(
            demandID: UUID(), request: ref, title: "Faz o ⌘K abrir a busca de qualquer campo", agent: AgentID("io"), baseBranch: "main",
            headCommit: String(repeating: "a", count: 40), commits: 1, additions: 15, deletions: 1, changedFiles: 3, isDraft: isDraft,
            mergeable: mergeable, isBlocked: isBlocked, checks: checks,
            files: [
                .init(path: "Sources/Orbita/Company/CompanyShell.swift", additions: 4, deletions: 1, patch: patch),
                .init(path: "Tests/OrbitaTests/ShortcutTests.swift", additions: 11, deletions: 0, patch: "@@ -0,0 +1,2 @@\n+import Testing\n+@testable import Orbita"),
                .init(path: "docs/images/busca.png", additions: 0, deletions: 0, isBinary: true),
            ],
            isDiffCut: isDiffCut
        )
    }

    static let actions = PullRequestReviewPanel.Actions(retry: {}, openOnGitHub: {}, askChanges: { _ in true }, merge: {}, close: {})

    static func panel(_ phase: PullRequestReviewPanel.Phase, isMerging: Bool = false, problem: String? = nil) -> some View {
        PullRequestReviewPanel(
            phase: phase, request: request, demand: "d6", agent: "Io", assignee: "Io", method: .constant(.merge),
            deletesBranch: .constant(true), isMerging: isMerging, problem: problem, actions: actions
        )
        .frame(width: Tokens.Size.reviewSheet.width, height: Tokens.Size.reviewSheet.height)
    }

    static var previews: some View {
        panel(.ready(review())).previewDisplayName("Revisar PR · pronto para o merge")
        panel(.ready(review(checks: .init(passed: 2, failed: ["build"])))).previewDisplayName("Revisar PR · check falhou")
        panel(.ready(review(checks: .init(passed: 1, pending: 2), mergeable: .unknown))).previewDisplayName("Revisar PR · checks rodando")
        panel(.ready(review(mergeable: .conflicting))).previewDisplayName("Revisar PR · conflito")
        panel(.ready(review(isDraft: true, isBlocked: true))).previewDisplayName("Revisar PR · rascunho e proteção")
        panel(.ready(review(isDiffCut: true)), problem: "O GitHub não fez o merge: Head branch was modified.").previewDisplayName("Revisar PR · merge recusado")
        panel(.ready(review()), isMerging: true).previewDisplayName("Revisar PR · fazendo merge")
        panel(.ready(review(state: .merged))).previewDisplayName("Revisar PR · já aceito")
        panel(.loading).previewDisplayName("Revisar PR · lendo")
        panel(.failed("O gh não leu o PR: HTTP 404")).previewDisplayName("Revisar PR · falhou")
    }
}
#endif
