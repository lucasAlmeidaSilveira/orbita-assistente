import Foundation

/// Uma chamada em curso entre dois agentes: `to` está num turno porque `from` o chamou com `@`
/// nesta conversa. É o sinal que corre na linha entre os dois na tela Órbitas; some quando o
/// turno grava a resposta.
public struct AgentCall: Codable, Sendable, Hashable {
    public let from: AgentID
    public let to: AgentID
    public let conversation: UUID

    public init(from: AgentID, to: AgentID, conversation: UUID) {
        self.from = from
        self.to = to
        self.conversation = conversation
    }

    public var pair: AgentPair { AgentPair(from, to) }
}

/// Dois agentes, sem ordem: a ligação entre eles vale nos dois sentidos.
public struct AgentPair: Sendable, Hashable {
    public let first: AgentID
    public let second: AgentID

    public init(_ one: AgentID, _ other: AgentID) {
        if one.rawValue <= other.rawValue {
            first = one
            second = other
        } else {
            first = other
            second = one
        }
    }

    public func contains(_ agent: AgentID) -> Bool { first == agent || second == agent }

    /// O outro lado da ligação; `nil` se `agent` não é dela.
    public func other(than agent: AgentID) -> AgentID? {
        if agent == first { return second }
        if agent == second { return first }
        return nil
    }
}

/// A ligação entre dois agentes: as conversas de equipe em que os dois estão.
public struct AgentRelation: Sendable, Hashable, Identifiable {
    public let pair: AgentPair
    /// Da mais recente para a mais antiga.
    public var conversations: [Conversation]

    public var id: AgentPair { pair }

    public init(pair: AgentPair, conversations: [Conversation]) {
        self.pair = pair
        self.conversations = conversations
    }

    /// A hora da última mensagem numa conversa dos dois.
    public var lastAt: Date { conversations.map(\.updatedAt).max() ?? .distantPast }
}

extension CompanySnapshot {
    /// Quem divide conversa de equipe com quem, da ligação mais recente para a mais antiga. Sai
    /// dos participantes de cada conversa (quem foi chamado ou falou nela); quem saiu da equipe
    /// não entra.
    public var relations: [AgentRelation] {
        let alive = Set(agents.map(\.id))
        var order: [AgentPair] = []
        var shared: [AgentPair: [Conversation]] = [:]
        for summary in teamConversations {
            let members = summary.conversation.participants.filter(alive.contains)
            for (index, one) in members.enumerated() {
                for other in members.dropFirst(index + 1) where other != one {
                    let pair = AgentPair(one, other)
                    if shared[pair] == nil { order.append(pair) }
                    shared[pair, default: []].append(summary.conversation)
                }
            }
        }
        return order.map { AgentRelation(pair: $0, conversations: shared[$0] ?? []) }
    }

    /// As chamadas em curso entre agentes que ainda estão na equipe.
    public var liveCalls: [AgentCall] {
        let alive = Set(agents.map(\.id))
        return calls.filter { alive.contains($0.from) && alive.contains($0.to) }
    }
}
