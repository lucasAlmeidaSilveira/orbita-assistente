import Foundation
import OrbitaCore

/// Quem um agente escuta no WhatsApp. Roda no Mac, antes de qualquer gravação ou chamada a modelo.
///
/// Ordem das regras: `never` vence tudo; depois a conversa precisa estar em `chat`; por fim,
/// em grupo com `groupSenders`, só passam as pessoas listadas. `keyword` não libera nada.
public struct ListenFilter: Sendable, Hashable {
    private let never: Set<ContactID>
    private let chats: Set<ContactID>
    private let senders: [ContactID: Set<ContactID>]

    /// - Parameter blocked: contatos em "Nunca ler" de qualquer agente. Um bloqueio vale para todos.
    public init(_ filters: [Filter], blocked: Set<ContactID> = []) {
        var never = blocked
        var chats: Set<ContactID> = []
        var senders: [ContactID: Set<ContactID>] = [:]
        for filter in filters {
            switch filter {
            case .never(let contact): never.insert(contact)
            case .chat(let contact): chats.insert(contact)
            case .groupSenders(let group, let people): senders[group, default: []].formUnion(people)
            case .keyword: break
            }
        }
        self.never = never
        self.chats = chats
        self.senders = senders
    }

    public func allows(_ message: IncomingMessage) -> Bool {
        allows(chat: message.chat, sender: message.sender, isGroup: message.isGroup)
    }

    public func allows(chat: ContactID, sender: ContactID, isGroup: Bool) -> Bool {
        if never.contains(chat) || never.contains(sender) { return false }
        guard chats.contains(chat) else { return false }
        if isGroup, let allowed = senders[chat] { return allowed.contains(sender) }
        return true
    }

    /// A conversa é escutada, ainda que só parte dos remetentes passe.
    public func listens(to chat: ContactID) -> Bool {
        chats.contains(chat) && !never.contains(chat)
    }

    /// Todos os contatos em "Nunca ler" de um conjunto de manifestos.
    public static func blocked(in manifests: [AgentManifest]) -> Set<ContactID> {
        var blocked: Set<ContactID> = []
        for manifest in manifests {
            for case .never(let contact) in manifest.filters { blocked.insert(contact) }
        }
        return blocked
    }
}
