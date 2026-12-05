import Foundation
import OrbitaCore

/// A conversa com um agente, só na memória do Helper.
struct AgentChatSession: Sendable {
    var state: AgentChatState
    var lastActivity: Date
    /// A resposta em andamento e o turno dela: limpar a conversa no meio faz a resposta ser ignorada.
    var task: Task<Void, Never>?
    var turn: UUID?
    /// A mudança proposta que espera o Confirmar (uma por vez) e a versão do agente em que ela se baseia.
    var proposal: Proposal?

    struct Proposal: Sendable {
        let card: UUID
        let edit: AgentSelfEdit
        let baseVersion: Int
    }
}

/// O chat de cada agente: você conversa com ele, pede que faça alguma coisa (as saídas seguem a
/// autonomia dele, como numa decisão) ou que mude a própria inteligência (instruções, regras,
/// autonomia), o que só vale com o Confirmar no cartão.
extension RuntimeService {
    /// A conversa parada por mais que isto é apagada.
    static let chatIdle: TimeInterval = 2 * 60 * 60
    /// Conversas guardadas ao mesmo tempo; passando disso, sai a parada há mais tempo.
    static let maxChats = 8

    func respondToAgentChat(_ request: RuntimeRequest) async -> RuntimeResponse {
        pruneChats()
        switch request {
        case .agentChat(let id):
            return .agentChat(agentChats[id]?.state ?? AgentChatState(agent: id))
        case .agentChatSend(let id, let text):
            return sendChat(id, text: text)
        case .agentChatConfirm(let id, let card, let approve):
            return await confirmChat(id, card: card, approve: approve)
        case .agentChatClear(let id):
            clearChat(id)
            return .agentChat(AgentChatState(agent: id))
        default:
            return .failure(message: "Pedido fora do chat.")
        }
    }

    private func sendChat(_ id: AgentID, text: String) -> RuntimeResponse {
        let message = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !message.isEmpty else { return .failure(message: "Escreva uma mensagem.") }
        guard message.count <= AgentChatState.maxText else {
            return .failure(message: "A mensagem passa de \(UsageMeter.grouped(AgentChatState.maxText)) caracteres.")
        }
        guard let manifest = agents.first(where: { $0.id == id }) else {
            return .failure(message: "Não existe um agente “\(id.rawValue)”.")
        }
        guard manifest.isEnabled, let runner = runners[id]?.runner else {
            return .failure(message: AgentChatError.eclipse(manifest.planet).errorDescription ?? "")
        }
        var session = agentChats[id] ?? AgentChatSession(state: AgentChatState(agent: id), lastActivity: now())
        guard !session.state.isThinking else { return .failure(message: "\(manifest.planet) ainda está respondendo.") }
        let history = session.state.messages
        Self.append(AgentChatMessage(role: .user, text: message, createdAt: now()), to: &session)
        let turn = UUID()
        session.turn = turn
        session.state.isThinking = true
        session.lastActivity = now()
        session.task = Task { [weak self] in
            let result: Result<AgentRunner.ChatReply, any Error>
            do {
                result = .success(try await runner.chat(message, history: history))
            } catch {
                result = .failure(error)
            }
            await self?.finishChat(id, turn: turn, result: result)
        }
        agentChats[id] = session
        return .agentChat(session.state)
    }

    private func finishChat(_ id: AgentID, turn: UUID, result: Result<AgentRunner.ChatReply, any Error>) {
        // A conversa foi apagada (ou começou outra) enquanto ele respondia.
        guard var session = agentChats[id], session.turn == turn else { return }
        session.task = nil
        session.turn = nil
        session.state.isThinking = false
        session.lastActivity = now()
        switch result {
        case .success(let reply):
            let text = reply.text.trimmingCharacters(in: .whitespacesAndNewlines)
            var message = AgentChatMessage(
                role: .agent, text: text.isEmpty ? "(sem texto na resposta)" : text, createdAt: now(), decision: reply.decision?.id
            )
            if let edit = reply.edit, let agent = agents.first(where: { $0.id == id }) {
                Self.expirePending(in: &session)
                switch chatCard(for: edit, agent: agent) {
                case .valid(let card):
                    message.card = card
                    session.proposal = AgentChatSession.Proposal(card: card.id, edit: edit, baseVersion: agent.version)
                case .invalid(let card):
                    message.card = card
                }
            }
            Self.append(message, to: &session)
        case .failure(let error):
            guard !(error is CancellationError) else { break }
            let text = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
            Self.append(AgentChatMessage(role: .system, text: text, createdAt: now(), isError: true), to: &session)
        }
        agentChats[id] = session
        broadcast(.agentChat(session.state))
    }

    enum ChatCardCheck {
        case valid(AgentChatCard)
        case invalid(AgentChatCard)
    }

    /// O cartão da mudança proposta, escrito em código. A mudança passa pelo `ManifestValidator`
    /// e precisa mudar alguma coisa; senão o cartão já nasce "não deu", com o motivo.
    func chatCard(for edit: AgentSelfEdit, agent: AgentManifest) -> ChatCardCheck {
        let title = "Editar \(agent.planet)"
        let failed = { (reason: String) in
            ChatCardCheck.invalid(AgentChatCard(title: title, detail: "", isDestructive: false, state: .failed, note: reason))
        }
        let edited = edit.applied(to: agent)
        let issues = validator.validate(edited, existing: agents, mode: .update)
        guard issues.isEmpty else { return failed(issues.map(\.message).joined(separator: " ")) }
        let rules = { (manifest: AgentManifest) in manifest.rules.map { [$0.kind.rawValue, $0.text, String($0.isEnabled)] } }
        var changed: [String] = []
        if edited.instructions != agent.instructions { changed.append("instruções") }
        if rules(edited) != rules(agent) { changed.append("regras") }
        if edited.autonomy != agent.autonomy { changed.append("autonomia") }
        guard !changed.isEmpty else { return failed("Nada muda em \(agent.planet).") }
        let listed = changed.count == 1 ? changed[0] : changed.dropLast().joined(separator: ", ") + " e " + changed[changed.count - 1]
        var detail = "Muda \(listed)."
        if edited.autonomy != agent.autonomy {
            detail += " Autonomia: \(Self.autonomyText(agent.autonomy)) → \(Self.autonomyText(edited.autonomy))."
        }
        if let rules = edit.rules {
            let before = agent.rules.filter(\.isEnabled).count
            detail += " Regras ativas: \(before) → \(rules.filter { !$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }.count)."
        }
        let acts = edited.autonomy == .act && agent.autonomy != .act
        if acts { detail += " Agindo, ele faz sem pedir você." }
        return .valid(AgentChatCard(title: title, detail: detail, isDestructive: acts))
    }

    private func confirmChat(_ id: AgentID, card: UUID, approve: Bool) async -> RuntimeResponse {
        guard var session = agentChats[id], let proposal = session.proposal, proposal.card == card else {
            return .failure(message: "Esse cartão não vale mais.")
        }
        session.proposal = nil
        let title = Self.card(card, in: session)?.title ?? "Editar"
        guard approve else {
            Self.setCard(card, to: .declined, in: &session)
            Self.append(AgentChatMessage(role: .system, text: "Recusei: \(title).", createdAt: now()), to: &session)
            return store(session)
        }
        guard let agent = agents.first(where: { $0.id == id }) else {
            return .failure(message: "Não existe um agente “\(id.rawValue)”.")
        }
        guard agent.version == proposal.baseVersion else {
            let reason = "\(agent.planet) mudou depois da proposta. Peça a mudança de novo."
            Self.setCard(card, to: .expired, note: reason, in: &session)
            Self.append(AgentChatMessage(role: .system, text: reason, createdAt: now()), to: &session)
            _ = store(session)
            return .failure(message: reason)
        }
        agentChats[id] = session
        // Pelo mesmo pedido do editor: as regras de gravar um manifesto valem igual.
        let response = await handle(.upsertManifest(proposal.edit.applied(to: agent)))
        guard var latest = agentChats[id] else { return response }
        let problem: String? = switch response {
        case .failure(let message): message
        case .invalid(let issues): issues.map(\.message).joined(separator: " ")
        default: nil
        }
        if let problem {
            Self.setCard(card, to: .failed, note: problem, in: &latest)
            Self.append(AgentChatMessage(role: .system, text: "Confirmei: \(title). Não deu: \(problem)", createdAt: now()), to: &latest)
            _ = store(latest)
            return .failure(message: problem)
        }
        Self.setCard(card, to: .confirmed, in: &latest)
        Self.append(AgentChatMessage(role: .system, text: "Confirmei: \(title). Feito.", createdAt: now()), to: &latest)
        return store(latest)
    }

    private func store(_ session: AgentChatSession) -> RuntimeResponse {
        var session = session
        session.lastActivity = now()
        agentChats[session.state.agent] = session
        broadcast(.agentChat(session.state))
        return .agentChat(session.state)
    }

    /// Apaga a conversa; a resposta em andamento é cancelada (e o processo do Claude Code, encerrado).
    func clearChat(_ id: AgentID) {
        guard let session = agentChats.removeValue(forKey: id) else { return }
        session.task?.cancel()
        broadcast(.agentChat(AgentChatState(agent: id)))
    }

    /// Tira as conversas paradas há mais de 2 horas e, passando de 8, as paradas há mais tempo.
    private func pruneChats() {
        let moment = now()
        for (id, session) in agentChats where !session.state.isThinking && moment.timeIntervalSince(session.lastActivity) > Self.chatIdle {
            agentChats[id] = nil
        }
        let idle = agentChats.filter { !$0.value.state.isThinking }.sorted { $0.value.lastActivity < $1.value.lastActivity }
        for (id, _) in idle.prefix(max(0, agentChats.count - Self.maxChats)) {
            agentChats[id] = nil
        }
    }

    private static func append(_ message: AgentChatMessage, to session: inout AgentChatSession) {
        session.state.messages.append(message)
        if session.state.messages.count > AgentChatState.maxMessages {
            session.state.messages.removeFirst(session.state.messages.count - AgentChatState.maxMessages)
        }
    }

    private static func expirePending(in session: inout AgentChatSession) {
        session.proposal = nil
        for index in session.state.messages.indices where session.state.messages[index].card?.state == .pending {
            session.state.messages[index].card?.state = .expired
        }
    }

    private static func card(_ id: UUID, in session: AgentChatSession) -> AgentChatCard? {
        session.state.messages.lazy.compactMap(\.card).first { $0.id == id }
    }

    private static func setCard(_ id: UUID, to state: AgentChatCard.State, note: String? = nil, in session: inout AgentChatSession) {
        for index in session.state.messages.indices where session.state.messages[index].card?.id == id {
            session.state.messages[index].card?.state = state
            session.state.messages[index].card?.note = note
        }
    }
}
