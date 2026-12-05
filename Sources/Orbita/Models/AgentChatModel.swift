import Foundation
import Observation
import OrbitaCore

/// O chat de um agente: a conversa vive no Helper (só enquanto o app está aberto); a tela mostra
/// o que ele manda e pede por `RuntimeClient`. Nada aqui chama o modelo sozinho: só o enviar.
@Observable
@MainActor
final class AgentChatModel {
    let agent: AgentID
    private(set) var state: AgentChatState
    /// A recusa do último pedido ("Vega ainda está respondendo."), em frase.
    private(set) var notice: String?
    /// Os cartões com o Confirmar ou o Recusar em andamento.
    private(set) var resolving: Set<UUID> = []
    private(set) var isSending = false

    @ObservationIgnored private let client: any RuntimeClient
    @ObservationIgnored private let hub: UpdateHub?
    @ObservationIgnored private var listener: Task<Void, Never>?

    init(agent: AgentID, client: any RuntimeClient, hub: UpdateHub? = nil) {
        self.agent = agent
        self.state = AgentChatState(agent: agent)
        self.client = client
        self.hub = hub
    }

    /// Esperando a resposta: o enviar fica desligado.
    var isThinking: Bool { state.isThinking || isSending }

    func start() {
        guard listener == nil else { return }
        if let hub {
            let updates = hub.stream()
            listener = Task { [weak self] in
                for await update in updates {
                    guard let self, case .agentChat(let fresh) = update, fresh.agent == self.agent else { continue }
                    self.state = fresh
                }
            }
        }
        Task { await load() }
    }

    func stop() {
        listener?.cancel()
        listener = nil
    }

    func load() async {
        if case .agentChat(let fresh)? = try? await client.send(.agentChat(agent)) { state = fresh }
    }

    /// O Helper voltou: a conversa que ele guardava se perdeu, e a tela mostra o que ele tem agora.
    func helperRestarted() {
        notice = nil
        Task { await load() }
    }

    /// Devolve se a mensagem foi aceita (o campo esvazia).
    @discardableResult
    func send(_ text: String) async -> Bool {
        let message = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !message.isEmpty, !isThinking else { return false }
        isSending = true
        defer { isSending = false }
        notice = nil
        do {
            switch try await client.send(.agentChatSend(agent, text: message)) {
            case .agentChat(let fresh):
                absorb(fresh)
                return true
            case .failure(let reason):
                notice = reason
            default:
                notice = RuntimeClientError.badReply.errorDescription
            }
        } catch {
            notice = error.localizedDescription
        }
        return false
    }

    func resolve(_ card: AgentChatCard, approve: Bool) async {
        guard !resolving.contains(card.id) else { return }
        resolving.insert(card.id)
        defer { resolving.remove(card.id) }
        notice = nil
        do {
            switch try await client.send(.agentChatConfirm(agent, card: card.id, approve: approve)) {
            case .agentChat(let fresh):
                absorb(fresh)
            case .failure(let reason):
                notice = reason
                // O cartão pode ter deixado de valer: a conversa mostra por quê.
                await load()
            default:
                notice = RuntimeClientError.badReply.errorDescription
            }
        } catch {
            notice = error.localizedDescription
        }
    }

    func clear() async {
        notice = nil
        if case .agentChat(let fresh)? = try? await client.send(.agentChatClear(agent)) { state = fresh }
    }

    /// A resposta de um pedido pode chegar depois do aviso com a fala do agente: a mais velha não
    /// pisa na mais nova.
    private func absorb(_ fresh: AgentChatState) {
        if let last = fresh.messages.last,
           let index = state.messages.lastIndex(where: { $0.id == last.id }),
           index < state.messages.count - 1 {
            return
        }
        state = fresh
    }
}
