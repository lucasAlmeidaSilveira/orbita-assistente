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
                    Text("O que muda um agente, o manual ou pede uma decisão sua passa por aqui. O Comentar devolve a quem propôs.")
                        .font(Tokens.Fonts.body)
                        .foregroundStyle(Tokens.Colors.textTertiary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                automatic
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
        .task(id: Reload(pending: pending.map(\.id), latest: model.snapshot.approvesRecommended ? model.snapshot.conversations.first?.conversation.updatedAt : nil, isConnected: model.isConnected)) {
            if model.isConnected { await model.loadProposals() }
        }
    }

    private struct Reload: Hashable {
        let pending: [UUID]
        /// A que o Órbita aprova sozinho nunca aparece esperando: quem a traz é a conversa dela, que anda.
        let latest: Date?
        let isConnected: Bool
    }

    /// A chave da aprovação sem o usuário. Cada toque vai na hora ao Helper; a tela muda quando ele responde.
    private var automatic: some View {
        let isOn = model.snapshot.approvesRecommended
        return FichaCard("Aprovar as recomendadas", caption: CompanyPresentation.approvesRecommended(isOn)) {
            HStack(spacing: Tokens.Space.s12) {
                OrbitaToggle(
                    isOn: Binding(get: { isOn }, set: { value in Task { await model.setApprovesRecommended(value) } }),
                    label: "Aprovar sem mim o que a equipe recomenda"
                )
                Text(isOn ? "Ligado" : "Desligado")
                    .font(Tokens.Fonts.bodyMedium)
                    .foregroundStyle(isOn ? Tokens.Colors.textPrimary : Tokens.Colors.textMuted)
                    .accessibilityHidden(true)
            }
            if let notice = model.notice {
                Text("✕ \(notice)").font(Tokens.Fonts.caption).foregroundStyle(Tokens.Colors.danger)
            }
        }
        .frame(maxWidth: Tokens.Size.readingColumn, alignment: .leading)
        .disabled(!model.isConnected)
    }

    private func card(_ proposal: Proposal) -> some View {
        let author = CompanyPresentation.origin(proposal.author) { model.agent($0)?.planet }
        return VStack(alignment: .leading, spacing: Tokens.Space.s6) {
            ProposalCardView(
                proposal, author: author, isBusy: model.answering.contains(proposal.id), name: { model.agent($0)?.planet }
            ) { answer in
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
        CompanyPresentation.place(of: model.snapshot.conversations.first { $0.id == proposal.conversationID }?.conversation) {
            model.agent($0)?.planet
        }
    }
}
