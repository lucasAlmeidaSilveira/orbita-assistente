import Foundation
import OrbitaConnectors
import OrbitaCore

/// O texto de cada mensagem que vai ao celular. É texto puro, escrito em código: o que o modelo
/// escreveu entra cortado, e o que saiu de um turno com mensagens do WhatsApp não entra.
enum PhoneCards {
    static let approve = "a"
    static let reject = "r"
    static let confirm = "y"
    static let back = "n"
    static let resume = "g"

    static let proposalButtons = [[TelegramButton("Aprovar", data: approve), TelegramButton("Recusar", data: reject)]]
    static let confirmButtons = [[TelegramButton("Confirmar aprovação", data: confirm), TelegramButton("Voltar", data: back)]]
    static let pausedButtons = [[TelegramButton("Continuar", data: resume)]]

    static let help = """
        Aqui chegam as propostas e as demandas que pedem você, e por aqui você fala com o Lume e com a equipe.

        • Toque em Aprovar ou Recusar numa proposta.
        • Responda a uma proposta (o "responder" do Telegram) para comentar.
        • Responda a uma demanda ou a uma fala de agente para falar na conversa dela.
        • Escreva sem responder a nada para falar com o Lume.
        • /agente Io <mensagem> fala com um agente. /agente sozinho mostra a equipe.
        • /orbita <nome> escolhe a órbita do Lume e dos agentes. /orbita sozinho mostra as órbitas.
        • /pendentes manda de novo o que espera você.

        Merge e fichas ficam no Mac.
        """
    static let paired = "● Órbita pareado com este celular.\n\n" + help
    static let onlyText = "Por aqui só texto."
    static let forgotten = "Essa mensagem é antiga e o Órbita já não sabe de que ela trata. /pendentes manda de novo o que espera você."
    static let nothingWaiting = "Nada espera você agora."
    static let sent = "✓ Enviado."

    /// A confirmação da fala que o usuário mandou por iniciativa dele.
    static func sent(to who: String, orbit: String?) -> String {
        "✓ Enviado a \(who)" + (orbit.map { " · \($0)" } ?? "") + "."
    }

    static let unavailable = "✕ O Órbita não respondeu agora. Tente de novo."

    static func team(_ names: [String], orbit: String?) -> String {
        let place = orbit.map { " de \($0)" } ?? ""
        guard !names.isEmpty else { return "A equipe\(place) ainda não tem agentes. Escreva sem comando para falar com o Lume." }
        return "A equipe\(place): \(names.joined(separator: ", ")).\nPara falar com alguém: /agente \(names[0]) <mensagem>"
    }

    static func unknownAgent(_ names: [String], orbit: String?) -> String {
        "Não achei esse agente. " + team(names, orbit: orbit)
    }

    static func emptyMessage(to who: String) -> String {
        "Escreva a mensagem depois do nome: /agente \(who) <mensagem>"
    }

    static func orbits(_ names: [String], current: String?) -> String {
        guard names.count > 1 else { return "Só há uma órbita\(names.first.map { ": \($0)" } ?? "")." }
        let list = names.map { $0 == current ? "• \($0) (escolhida)" : "• \($0)" }.joined(separator: "\n")
        return "O Lume e os agentes com quem você fala por aqui são os da órbita escolhida:\n\(list)\n\nPara trocar: /orbita <nome>. "
            + "As pendências chegam de todas."
    }

    static func unknownOrbit(_ names: [String]) -> String {
        "Não achei essa órbita. As órbitas: \(names.joined(separator: ", "))."
    }

    static func orbitChosen(_ name: String) -> String {
        "✓ Agora você fala com o Lume e os agentes de \(name). As pendências seguem chegando de todas as órbitas."
    }
    static let commented = "✓ Comentário enviado."
    static let alreadyAnswered = "Essa proposta já foi respondida."
    static let stayedOnMac = "O texto ficou no Mac, porque saiu de um turno com mensagens do WhatsApp."

    /// O texto cortado em `limit`, com reticências.
    static func clip(_ text: String, to limit: Int) -> String {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.count > limit ? String(trimmed.prefix(limit - 1)) + "…" : trimmed
    }

    /// Como a demanda é citada: a referência e o título. A que nasceu de uma mensagem do WhatsApp
    /// vai só com a referência: o título dela foi escrito por quem leu a mensagem.
    static func name(of demand: Demand, to limit: Int = 120) -> String {
        demand.quote == nil ? "\(demand.ref) \(clip(demand.title, to: limit))" : "\(demand.ref) (nasceu no WhatsApp)"
    }

    private static func heading(_ label: String, orbit: String?) -> String {
        orbit.map { "\(label) · \($0)" } ?? label
    }

    static func kind(of proposal: Proposal) -> String {
        switch proposal.kind {
        case .createAgent: "Criar agente"
        case .editAgent: "Mudar agente"
        case .editManual: "Mudar o manual"
        case .editContext: "Mudar o contexto"
        case .decision: "Decisão"
        case .code: "Alteração de código"
        }
    }

    /// Aprovar uma alteração de código pede um segundo toque.
    static func confirms(_ proposal: Proposal) -> Bool {
        if case .code = proposal.kind { return true }
        return false
    }

    /// - Parameters:
    ///   - author: o nome de quem propôs.
    ///   - orbit: o nome da órbita, quando há mais de uma.
    ///   - demand: a demanda da proposta, se ela ainda está no quadro.
    ///   - names: o nome de cada agente, para as partes do código.
    static func proposal(_ proposal: Proposal, author: String, orbit: String?, demand: Demand?, names: [AgentID: String] = [:]) -> String {
        var lines = [heading("◐ PROPOSTA · \(kind(of: proposal))", orbit: orbit)]
        lines.append(demand.map { "De \(author) · \(name(of: $0, to: 80))" } ?? "De \(author)")
        guard !proposal.fromOutside else {
            return (lines + ["", stayedOnMac, "Responda por lá."]).joined(separator: "\n")
        }
        lines.append("")
        switch proposal.kind {
        case .decision(let question):
            lines.append(clip(question, to: PhoneLimits.maxDetail))
        case .code(let change):
            if demand == nil { lines.append(clip(proposal.title, to: 120)) }
            for part in change.parts {
                let who = names[part.agent] ?? part.agent.rawValue
                lines.append("• \(part.repository) (\(who)): \(clip(part.summary, to: 400))")
            }
            if !proposal.detail.isEmpty { lines.append(clip(proposal.detail, to: 400)) }
        case .editContext, .editManual:
            lines.append(clip(proposal.title, to: 120))
            if !proposal.detail.isEmpty { lines.append(clip(proposal.detail, to: PhoneLimits.maxDetail)) }
            lines.append("O texto novo está no Mac.")
        case .createAgent, .editAgent:
            lines.append(clip(proposal.title, to: 120))
            if !proposal.detail.isEmpty { lines.append(clip(proposal.detail, to: PhoneLimits.maxDetail)) }
        }
        if let recommendation = proposal.recommendation {
            lines.append("")
            lines.append("\(author) recomenda aprovar: \(recommendation)")
        }
        return clip(lines.joined(separator: "\n"), to: PhoneLimits.maxMessage)
    }

    /// Como a proposta terminou, para o fim do cartão. `nil` enquanto ela espera.
    static func outcome(of proposal: Proposal) -> String? {
        let note = proposal.note.map { clip($0, to: 300) }
        switch proposal.state {
        case .pending: return nil
        case .approved: return proposal.isAutomatic ? "● APROVADA SEM VOCÊ" : "● APROVADA"
        case .rejected: return "✕ RECUSADA"
        case .commented: return "● COMENTADA"
        case .expired: return "◌ EXPIROU" + (note.map { ": \($0)" } ?? "")
        case .failed: return "✕ NÃO DEU" + (note.map { ": \($0)" } ?? "")
        }
    }

    /// O cartão de uma proposta respondida: o mesmo texto, com o resultado embaixo.
    static func closed(_ card: String, outcome: String) -> String {
        clip(card, to: PhoneLimits.maxMessage - outcome.count - 2) + "\n\n" + outcome
    }

    /// - Parameter last: a última fala de quem trabalha na demanda; `nil` quando ela ficou no Mac
    ///   ou não há nenhuma.
    static func demand(_ demand: Demand, assignee: String?, orbit: String?, last: (author: String, text: String)?, stayed: Bool) -> String {
        var lines = [heading("◐ PEDE VOCÊ · \(name(of: demand))", orbit: orbit)]
        if let assignee { lines.append("Com \(assignee)") }
        for request in demand.pullRequests where request.state == .open { lines.append("PR: \(request.url)") }
        if let last {
            lines.append("")
            lines.append("\(last.author): \(clip(last.text, to: PhoneLimits.maxDetail))")
        } else if stayed {
            lines.append("")
            lines.append(stayedOnMac)
        }
        lines.append("")
        lines.append("Responda a esta mensagem para falar na conversa da demanda.")
        return clip(lines.joined(separator: "\n"), to: PhoneLimits.maxMessage)
    }

    static func paused(_ conversation: Conversation, demand: Demand?, orbit: String?) -> String {
        let name = demand.map { Self.name(of: $0) } ?? conversation.topic.map { clip($0, to: 120) } ?? "conversa de equipe"
        return [
            heading("◐ CONVERSA PAUSADA · \(name)", orbit: orbit),
            "A equipe trocou \(Conversation.streakLimit) falas seguidas sem você. Toque em Continuar, ou responda a esta mensagem para falar nela.",
        ].joined(separator: "\n")
    }

    static let resumed = "▸ Conversa retomada."
    static let alreadyResumed = "Essa conversa já foi retomada por aqui."

    /// A fala de um agente numa conversa em que o usuário respondeu pelo celular.
    static func line(by author: String, text: String?, isError: Bool, where place: String?, orbit: String?) -> String {
        let head = heading([author, place].compactMap { $0 }.joined(separator: " · "), orbit: orbit)
        let body = text.map { (isError ? "✕ " : "") + clip($0, to: PhoneLimits.maxDetail) } ?? stayedOnMac
        return head + "\n" + body
    }
}
