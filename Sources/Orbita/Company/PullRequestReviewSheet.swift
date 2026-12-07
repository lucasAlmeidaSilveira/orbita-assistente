import AppKit
import SwiftUI
import OrbitaCore
import OrbitaDesign

/// O PR que o painel Revisar PR abre: a demanda e o endereço dele.
struct PullRequestTarget: Identifiable, Hashable {
    let demand: UUID
    let url: String
    var id: String { url }
}

/// O painel Revisar PR numa folha por cima da janela. Lê o PR no GitHub ao abrir (e no "Tentar de
/// novo"); o merge e o "Pedir mudanças" só saem do clique. Feito o merge, a folha fecha e a conversa
/// da demanda mostra o aviso.
struct PullRequestReviewSheet: View {
    let model: CompanyModel
    let target: PullRequestTarget

    @Environment(\.dismiss) private var dismiss
    @State private var phase: PullRequestReviewPanel.Phase = .loading
    @State private var method: MergeMethod = .merge
    @State private var deletesBranch = true
    @State private var choseMethod = false
    @State private var isMerging = false
    @State private var problem: String?
    @State private var reading = 0

    private var demand: Demand? {
        model.snapshot.demand(target.demand) ?? model.allDemands.first { $0.id == target.demand }
    }

    private var review: PullRequestReview? {
        if case .ready(let review) = phase { return review }
        return nil
    }

    /// O PR como a demanda guarda; lido, como o GitHub diz agora.
    private var request: PullRequestRef {
        review?.request ?? demand?.pullRequests.first { $0.url == target.url }
            ?? PullRequestRef(url: target.url, number: PullRequestRef.number(in: target.url), branch: "")
    }

    private var agentName: String? { review?.agent.flatMap { model.agent($0)?.planet } }

    var body: some View {
        PullRequestReviewPanel(
            phase: phase, request: request, demand: demand?.ref ?? "", agent: agentName,
            assignee: demand?.assignee.flatMap { model.agent($0)?.planet }, method: chosenMethod, deletesBranch: $deletesBranch,
            isMerging: isMerging, problem: problem,
            actions: .init(
                retry: { reading += 1 }, openOnGitHub: openOnGitHub, askChanges: askChanges, merge: merge, close: { dismiss() }
            )
        )
        .frame(width: Tokens.Size.reviewSheet.width, height: Tokens.Size.reviewSheet.height)
        .preferredColorScheme(.dark)
        .interactiveDismissDisabled(isMerging)
        .task(id: reading) { await read() }
    }

    /// O jeito escolhido no menu; até lá, o padrão do GitHub para o repositório.
    private var chosenMethod: Binding<MergeMethod> {
        Binding(get: { method }, set: { method = $0; choseMethod = true })
    }

    private func read() async {
        phase = .loading
        problem = nil
        let result = await model.reviewPullRequest(demand: target.demand, url: target.url)
        guard let review = result.review else {
            phase = .failed(result.problem ?? "O PR não pôde ser lido.")
            return
        }
        if !choseMethod || !review.methods.contains(method) { method = review.preferredMethod }
        phase = .ready(review)
    }

    private func merge() {
        guard let review, review.blocker == nil, !isMerging else { return }
        isMerging = true
        problem = nil
        let order = PullRequestMerge(
            url: target.url, method: method, headCommit: review.headCommit, deletesBranch: deletesBranch && !review.deletesBranchOnMerge
        )
        Task {
            let failure = await model.mergePullRequest(demand: target.demand, order)
            isMerging = false
            if let failure {
                problem = failure
            } else {
                dismiss()
            }
        }
    }

    /// O pedido vai como mensagem na conversa da demanda, chamando quem abriu o PR.
    private func askChanges(_ text: String) async -> Bool {
        guard let conversation = demand?.conversationID else { return false }
        let sent = await model.send(CompanyPresentation.changeRequest(text, request: request, agent: agentName), to: conversation)
        if sent { dismiss() }
        return sent
    }

    private func openOnGitHub() {
        guard let url = URL(string: target.url), url.scheme == "https" else { return }
        NSWorkspace.shared.open(url)
    }
}
