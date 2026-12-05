import Foundation
import OrbitaCore

/// As conversas que um agente escuta no WhatsApp. Roda no Mac, antes de qualquer gravação ou
/// chamada a modelo.
///
/// "Nunca ler" vence tudo, pela conversa ou pelo remetente; depois a conversa precisa estar entre
/// as escutadas.
public struct ListenFilter: Sendable, Hashable {
    private let never: Set<ContactID>
    private let chats: Set<ContactID>

    /// - Parameter blocked: os contatos em "Nunca ler". O bloqueio vale para todos os agentes.
    public init(chats: Set<ContactID>, blocked: Set<ContactID> = []) {
        self.never = blocked
        self.chats = chats
    }

    public func allows(_ message: IncomingMessage) -> Bool {
        allows(chat: message.chat, sender: message.sender)
    }

    public func allows(chat: ContactID, sender: ContactID) -> Bool {
        if never.contains(chat) || never.contains(sender) { return false }
        return chats.contains(chat)
    }

    /// A conversa é escutada, ainda que um remetente dela esteja em "Nunca ler".
    public func listens(to chat: ContactID) -> Bool {
        chats.contains(chat) && !never.contains(chat)
    }
}
