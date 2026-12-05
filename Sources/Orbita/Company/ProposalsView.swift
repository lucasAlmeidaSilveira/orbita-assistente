import SwiftUI
import OrbitaCore
import OrbitaDesign

/// Tudo o que a empresa propôs a você: o que espera resposta em cima, o que já foi respondido
/// embaixo. Cada cartão responde aqui mesmo e leva à conversa em que nasceu.
struct ProposalsView: View {
    let model: CompanyModel
    /// Abre a conversa de uma proposta.
    let open: (Proposal) -> Void

    private var pending: [Proposal] { model.snapshot.proposals }
    private var answered: [Proposal] { model.recentProposals.filter { $0.state != .pending } }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Tokens.Space.s16) {
                VStack(alignment: .leading, spacing: Tokens.Space.s6) {
                    Text("Propostas").font(Tokens.Fonts.inspectorName).accessibilityAddTraits(.isHeader)
                    Text("O que muda um agente, o manual ou pede uma decisão sua passa por aqui. Nada muda antes do seu Aprovar; o Comentar devolve a quem propôs.")
                        .font(Tokens.Fonts.body)
                        .foregroundStyle(Tokens.Colors.textTertiary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                HUDLabel(pending.isEmpty ? "Esperando você" : "Esperando você (\(pending.count))", color: pending.isEmpty ? Tokens.Colors.textMuted : Tokens.Colors.attention)
                    .accessibilityAddTraits(.isHeader)
                if pending.isEmpty {
                    Text(model.isConnected ? "Nenhuma proposta espera você." : "As propostas aparecem quando o Helper responder.")
                        .font(Tokens.Fonts.body)
                        .foregroundStyle(Tokens.Colors.textMuted)
                }
                ForEach(pending) { proposal in card(proposal) }
                if !answered.isEmpty {
                    HUDLabel("Respondidas")
                        .padding(.top, Tokens.Space.s8)
                        .accessibilityAddTraits(.isHeader)
                    ForEach(answered) { proposal in card(proposal) }
                }
            }
            .frame(maxWidth: Tokens.Size.boardColumn, alignment: .leading)
            .padding(.horizontal, Tokens.Space.s24)
            .padding(.vertical, Tokens.Space.s20)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        // As respondidas não vêm no retrato: relê quando as pendentes mudam.
        .task(id: Reload(pending: pending.map(\.id), isConnected: model.isConnected)) {
            if model.isConnected { await model.loadProposals() }
        }
    }

    private struct Reload: Hashable {
        let pending: [UUID]
        let isConnected: Bool
    }

    private func card(_ proposal: Proposal) -> some View {
        let author = CompanyPresentation.origin(proposal.author) { model.agent($0)?.planet }
        return VStack(alignment: .leading, spacing: Tokens.Space.s6) {
            ProposalCardView(proposal, author: author, isBusy: model.answering.contains(proposal.id)) { answer in
                Task { await model.answer(proposal, with: answer) }
            }
            Button { open(proposal) } label: {
                Text("\(place(of: proposal)) · \(CompanyPresentation.time(proposal.createdAt)) ›")
                    .font(Tokens.Fonts.small)
                    .foregroundStyle(Tokens.Colors.textMuted)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .padding(.leading, Tokens.Space.s16)
            .accessibilityLabel("Abrir \(place(of: proposal))")
        }
    }

    /// Onde a proposta nasceu, como a tela diz.
    private func place(of proposal: Proposal) -> String {
        guard let conversation = model.snapshot.conversations.first(where: { $0.id == proposal.conversationID })?.conversation else {
            return "a conversa"
        }
        switch conversation.kind {
        case .lume: return "conversa com o Lume"
        case .direct(let agent): return "conversa com \(model.agent(agent)?.planet ?? agent.rawValue)"
        case .team(let topic): return "# \(topic)"
        }
    }
}
