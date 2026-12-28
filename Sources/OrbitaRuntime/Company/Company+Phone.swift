import Foundation
import OrbitaCore

/// O que a empresa diz ao canal do celular (`PhoneDesk`) sobre o que pode sair do Mac. O canal é
/// outro cliente dos mesmos pedidos da tela (`answerProposal`, `send`, `resumeConversation`, e
/// `lumeConversation` e `directConversation` para abrir a conversa em que o usuário fala): aqui não
/// há caminho novo para mudar a empresa.
extension Company {
    /// Quantos turnos a empresa lembra sem ir ao banco.
    static let rememberedTurns = 400

    /// Guarda se o turno trouxe mensagens do WhatsApp, antes de ele escrever qualquer coisa.
    func noteTurn(_ id: UUID, fromOutside: Bool) {
        recentTurns.append((id, fromOutside))
        if recentTurns.count > Self.rememberedTurns { recentTurns.removeFirst(recentTurns.count - Self.rememberedTurns) }
    }

    /// Dos turnos dados, os que não podem ter o texto mandado ao celular: os que trouxeram mensagens
    /// do WhatsApp e os que o Órbita já não sabe o que trouxeram (passaram da retenção).
    public func outsideTurns(among turns: [UUID]) async -> Set<UUID> {
        var outside: Set<UUID> = []
        var unknown: [UUID] = []
        for turn in Set(turns) {
            if let known = recentTurns.last(where: { $0.id == turn }) {
                if known.fromOutside { outside.insert(turn) }
            } else {
                unknown.append(turn)
            }
        }
        guard !unknown.isEmpty else { return outside }
        guard let stored = try? await database.pendings.turns(unknown) else { return outside.union(unknown) }
        return outside.union(stored.outside).union(Set(unknown).subtracting(stored.known))
    }
}
