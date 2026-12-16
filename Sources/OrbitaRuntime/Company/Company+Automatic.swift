import Foundation
import OrbitaCore

/// A aprovação sem o usuário: com ela ligada na tela Propostas, o Órbita aprova na hora o que quem
/// propôs recomenda (`Proposal.recommendation`). O modelo só escreve o motivo; quem decide se a
/// proposta pode valer sozinha é este arquivo, e quem a executa é o mesmo código do Aprovar, com as
/// mesmas conferências. O merge fica de fora: ele não é proposta, e só sai do clique do usuário.
extension Company {
    static let approvesRecommendedKey = "company.approvesRecommended"

    /// Quantas propostas seguidas o Órbita aprova sozinho numa conversa sem o usuário agir nela.
    /// Cada aprovação acorda quem propôs, que pode propor de novo: sem a trava, ninguém pararia.
    static let automaticLimit = 10

    static let automaticHeldBack = "O Órbita já aprovou \(automaticLimit) propostas seguidas aqui sem você. A próxima espera a sua resposta."

    /// Vale para as propostas que nascem dali em diante: as que já esperam continuam com o usuário.
    func setApprovesRecommended(_ isOn: Bool) async throws -> CompanyResponse {
        if isOn != approvesRecommended {
            try await database.settings.set(isOn ? "1" : "0", for: Self.approvesRecommendedKey)
            approvesRecommended = isOn
        }
        let snapshot = await snapshot()
        broadcast(.snapshot(snapshot))
        return .snapshot(snapshot)
    }

    /// A proposta, que acabou de nascer, vale sem o usuário. Nunca a que saiu de um turno com mensagens
    /// do WhatsApp (quem escreve lá não pode aprovar nada pelo usuário), nem a de uma conversa pausada.
    func approvesAlone(_ proposal: Proposal, fromOutside: Bool) async -> Bool {
        guard approvesRecommended, !fromOutside, proposal.state == .pending, proposal.recommendation != nil,
              let conversation = try? await database.conversations.get(proposal.conversationID), conversation.state == .open,
              let streak = await automaticStreak(in: conversation.id) else { return false }
        if streak >= Self.automaticLimit {
            await notice(Self.automaticHeldBack, in: conversation.id)
            return false
        }
        return true
    }

    /// Quantas o Órbita aprovou sozinho na conversa desde a última vez que o usuário escreveu ou
    /// respondeu uma proposta nela. `nil` quando o banco não respondeu.
    private func automaticStreak(in conversation: UUID) async -> Int? {
        guard let proposals = try? await database.proposals.all(of: conversation),
              let messages = try? await database.conversations.messages(of: conversation, limit: ConversationDetail.messageLimit) else { return nil }
        let answered = proposals.filter { !$0.isAutomatic && [.approved, .rejected, .commented].contains($0.state) }.compactMap(\.resolvedAt)
        let wrote = messages.filter { $0.author == .user }.map(\.createdAt)
        let last = (answered + wrote).max() ?? .distantPast
        return proposals.filter { $0.isAutomatic && ($0.resolvedAt ?? .distantPast) >= last }.count
    }

    /// Executa a proposta como o Aprovar faria e avisa quem propôs. `false` quando não deu para
    /// gravar: ela continua esperando o usuário. A trava da conversa não recomeça como na resposta dele.
    func approveAlone(_ proposal: Proposal) async -> Bool {
        var proposal = proposal
        proposal.isAutomatic = true
        do {
            let (state, note) = try await execute(proposal)
            try await database.proposals.resolve(proposal.id, as: state, note: note, automatic: true, at: now())
        } catch {
            Self.log.error("Proposta recomendada não pôde ser aprovada: \(String(describing: type(of: error)), privacy: .public)")
            return false
        }
        if case .agent(let author) = proposal.author, let conversation = try? await database.conversations.get(proposal.conversationID) {
            do {
                try await tell(
                    author,
                    .proposalAnswered(proposal: proposal.id, conversation: conversation.id, inDirect: conversation.agent != nil),
                    unless: .system
                )
            } catch {
                Self.log.error("Pendência da proposta aprovada não pôde ser gravada: \(String(describing: type(of: error)), privacy: .public)")
            }
        }
        return true
    }
}
