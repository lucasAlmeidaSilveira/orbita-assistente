import Foundation
import OrbitaCore

/// As conversas de equipe: quem é chamado com `@` entra e acorda, mensagem sem `@` não acorda
/// ninguém, e a trava pausa a conversa que anda em círculo.
extension Company {
    static let pausedNotice = "Conversa pausada: \(Conversation.streakLimit) mensagens seguidas da equipe sem proposta, "
        + "mudança de demanda nem mensagem do usuário. A mensagem dele ou o Continuar destrava."
    static let nobodyCalled = "Ninguém foi chamado. Use @nome para chamar alguém da equipe."

    func name(of author: Author) -> String {
        switch author {
        case .user: "o usuário"
        case .lume: "o Lume"
        case .system: "o Órbita"
        case .agent(let id): agents.first { $0.id == id }?.planet ?? id.rawValue
        }
    }

    /// "pelo usuário", "pelo Lume", "por Ceres": de um nome de planeta o app não sabe o gênero.
    func by(_ author: Author) -> String {
        switch author {
        case .user: "pelo usuário"
        case .lume: "pelo Lume"
        case .system: "pelo Órbita"
        case .agent: "por \(name(of: author))"
        }
    }

    /// Quem o texto chama com `@`, na ordem da equipe. O nome vale sem acento e sem caixa, e
    /// "@Io" não é "@Iolanda".
    func mentions(in text: String) -> [AgentID] {
        agents.filter { agent in
            var from = text.startIndex
            while let range = text.range(of: "@" + agent.planet, options: [.caseInsensitive, .diacriticInsensitive], range: from..<text.endIndex) {
                let next = range.upperBound < text.endIndex ? text[range.upperBound] : " "
                if !next.isLetter, !next.isNumber { return true }
                from = range.upperBound
            }
            return false
        }.map(\.id)
    }

    /// Grava uma fala numa conversa e faz o que ela provoca numa de equipe: quem fala e quem é
    /// chamado entram na conversa, quem é chamado ganha pendência, e a trava conta.
    @discardableResult
    func post(
        _ text: String, by author: Author, in conversation: Conversation, mentions: [AgentID] = [], turn: UUID? = nil,
        images: [UUID] = [], files: [MessageFile] = []
    ) async throws -> ConversationMessage {
        let called = mentions.filter { id in author != .agent(id) && agents.contains { $0.id == id } }
        let message = ConversationMessage(
            conversationID: conversation.id, author: author, text: text, mentions: called, turnID: turn, createdAt: now(),
            images: images, files: files
        )
        try await database.conversations.append(message)
        guard conversation.isTeam else { return message }

        let current = try await database.conversations.get(conversation.id) ?? conversation
        var updated = current
        var speakers = called
        if case .agent(let id) = author { speakers.insert(id, at: 0) }
        for id in speakers where !updated.participants.contains(id) { updated.participants.append(id) }
        // A fala do usuário zera a contagem em `unlock`, que quem chama faz depois.
        if case .agent = author { updated.agentStreak += 1 }
        let pauses = updated.state == .open && updated.agentStreak >= Conversation.streakLimit
        if pauses {
            updated.state = .paused
            paused.insert(updated.id)
        }
        if updated != current { try await database.conversations.update(updated) }
        if pauses {
            await notice(Self.pausedNotice, in: updated.id)
            broadcast(.conversationPaused(updated))
        }
        for id in called {
            try await database.pendings.insert(Pending(
                agent: id, reason: .mention(conversation: conversation.id, message: message.id), createdAt: message.createdAt
            ))
            wake(id)
        }
        return message
    }

    /// Houve progresso na conversa (proposta ou mudança de demanda): a contagem da trava recomeça.
    func progress(in conversation: UUID) async {
        guard let current = try? await database.conversations.get(conversation), current.agentStreak != 0 else { return }
        var updated = current
        updated.agentStreak = 0
        try? await database.conversations.update(updated)
    }

    /// O usuário agiu na conversa (escreveu, respondeu uma proposta, mudou a demanda, tocou em
    /// Continuar): a contagem da trava recomeça e, se estava pausada, ela destrava.
    func unlock(_ conversation: UUID) async {
        let wasPaused = paused.remove(conversation) != nil
        if let current = try? await database.conversations.get(conversation), current.isTeam {
            var updated = current
            updated.agentStreak = 0
            updated.state = .open
            if updated != current { try? await database.conversations.update(updated) }
        }
        if wasPaused { await wakeWaiting() }
    }

    /// A quem a mensagem do usuário sem `@` chega: numa conversa de demanda, o responsável; nas
    /// outras, quem abriu; sem um nem outro, o primeiro que foi chamado.
    func owner(of conversation: Conversation) async -> AgentID? {
        func exists(_ id: AgentID) -> Bool { agents.contains { $0.id == id } }
        if let demand = conversation.demandID, let assignee = try? await database.demands.get(demand)?.assignee, exists(assignee) {
            return assignee
        }
        if case .agent(let id) = conversation.openedBy, exists(id) { return id }
        return conversation.participants.first(where: exists)
    }

    /// A fala do usuário numa conversa de equipe: quem está no texto com `@` acorda; sem `@`,
    /// acorda de quem a conversa é.
    func userSpoke(_ text: String, in conversation: Conversation, images: [UUID] = [], files: [MessageFile] = []) async throws {
        let called = mentions(in: text)
        let message = try await post(text, by: .user, in: conversation, mentions: called, images: images, files: files)
        if called.isEmpty {
            if let owner = await owner(of: conversation) {
                try await database.pendings.insert(Pending(
                    agent: owner, reason: .userMessage(conversation: conversation.id, message: message.id), createdAt: message.createdAt
                ))
                wake(owner)
            } else {
                await notice(Self.nobodyCalled, in: conversation.id)
            }
        }
        await unlock(conversation.id)
    }

    /// O usuário abre uma conversa de equipe: o tema e a primeira mensagem, que chama com `@`.
    func openConversation(topic: String, text: String) async throws -> CompanyResponse {
        let topic = topic.trimmingCharacters(in: .whitespacesAndNewlines)
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !topic.isEmpty else { return .failure(message: "Dê um tema à conversa.") }
        guard topic.count <= Conversation.maxTopic else {
            return .failure(message: "O tema passa de \(Conversation.maxTopic) caracteres.")
        }
        guard !text.isEmpty else { return .failure(message: "Escreva a mensagem.") }
        guard text.count <= ConversationMessage.maxText else {
            return .failure(message: "A mensagem passa de \(UsageMeter.grouped(ConversationMessage.maxText)) caracteres.")
        }
        guard !mentions(in: text).isEmpty else {
            return .failure(message: "Chame alguém com @nome para abrir a conversa.")
        }
        let conversation = try await database.conversations.create(
            Conversation(kind: .team(topic: topic), openedBy: .user, createdAt: now())
        )
        try await userSpoke(text, in: conversation)
        await broadcastSnapshot()
        guard let detail = try await detail(of: conversation.id) else { return .failure(message: Self.unknownConversation) }
        broadcast(.conversation(detail))
        return .conversation(detail)
    }

    /// "Continuar" numa conversa pausada.
    func resumeConversation(_ id: UUID) async throws -> CompanyResponse {
        guard try await database.conversations.get(id) != nil else { return .failure(message: Self.unknownConversation) }
        await unlock(id)
        await broadcastSnapshot()
        guard let detail = try await detail(of: id) else { return .failure(message: Self.unknownConversation) }
        broadcast(.conversation(detail))
        return .conversation(detail)
    }
}
