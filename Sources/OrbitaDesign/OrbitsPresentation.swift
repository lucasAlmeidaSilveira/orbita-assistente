import Foundation
import OrbitaCore

/// Os textos da tela Órbitas, para a tela, o VoiceOver e os testes dizerem a mesma coisa.
public enum OrbitsPresentation {
    /// "4 planetas · 5 ligações · 1 sinal agora"
    public static func summary(agents: Int, relations: Int, calls: Int) -> String {
        guard agents > 0 else { return "Só o Lume, por enquanto" }
        var parts = [plural(agents, "planeta", "planetas"), relations == 0 ? "nenhuma ligação" : plural(relations, "ligação", "ligações")]
        if calls > 0 { parts.append("\(plural(calls, "sinal", "sinais")) agora") }
        return parts.joined(separator: " · ")
    }

    /// O selo da barra lateral enquanto alguém responde a um colega: "● 2 SINAIS". Sem sinal, nada.
    public static func signalsBadge(_ calls: Int) -> String? {
        calls > 0 ? "● \(plural(calls, "sinal", "sinais").uppercased())" : nil
    }

    /// "2 conversas · última 09:19"
    public static func relationLine(_ relation: AgentRelation, now: Date = Date(), calendar: Calendar = .current) -> String {
        let count = plural(relation.conversations.count, "conversa", "conversas")
        return "\(count) · última \(CompanyPresentation.time(relation.lastAt, now: now, calendar: calendar))"
    }

    /// "Ceres chamou Titã"
    public static func call(from: String, to: String) -> String {
        "\(from) chamou \(to)"
    }

    /// "Titã responde em “Lume cria agentes vagos”"
    public static func callDetail(to: String, topic: String?) -> String {
        guard let topic, !topic.isEmpty else { return "\(to) está respondendo" }
        return "\(to) responde em “\(topic)”"
    }

    /// A segunda linha de uma conversa: "09:19 · Io: No prompt. A ficha só confere…"
    public static func conversationLine(
        _ summary: ConversationSummary, name: (AgentID) -> String?, now: Date = Date(), calendar: Calendar = .current
    ) -> String {
        let time = CompanyPresentation.time(summary.conversation.updatedAt, now: now, calendar: calendar)
        guard let author = summary.lastAuthor, let text = summary.lastText, !text.isEmpty else { return time }
        return "\(time) · \(CompanyPresentation.origin(author, name: name)): \(text)"
    }

    /// O que o VoiceOver lê num planeta do céu: "Titã, Engenharia de prompt, trabalhando,
    /// respondendo a Ceres, na mesma conversa que Ceres e Io".
    public static func spokenPlanet(_ agent: Agent, state: String, answering: [String], linked: [String]) -> String {
        var parts = [agent.planet, agent.role, state]
        if !answering.isEmpty { parts.append("respondendo a \(list(answering))") }
        parts.append(linked.isEmpty ? "sem ligações" : "na mesma conversa que \(list(linked))")
        return parts.joined(separator: ", ")
    }

    /// O tamanho aproximado do texto de um planeta no céu (o nome e, se houver, o estado embaixo),
    /// para escolher de que lado da esfera ele fica. Não precisa ser exato: serve para comparar.
    public static func labelSize(name: String, state: String?) -> CGSize {
        let nameWidth = CGFloat(name.count) * 8.4
        guard let state else { return CGSize(width: nameWidth, height: Tokens.Size.planetNameLine) }
        let stateWidth = CGFloat(state.count) * (6 + Tokens.Tracking.legend)
        return CGSize(width: max(nameWidth, stateWidth), height: Tokens.Size.planetNameLine * 2)
    }

    /// "Ceres", "Ceres e Io", "Ceres, Io e Europa"
    public static func list(_ names: [String]) -> String {
        guard names.count > 1, let last = names.last else { return names.first ?? "" }
        return "\(names.dropLast().joined(separator: ", ")) e \(last)"
    }

    private static func plural(_ count: Int, _ one: String, _ many: String) -> String {
        "\(count) \(count == 1 ? one : many)"
    }
}
