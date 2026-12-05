import Foundation
import OrbitaCore

/// Os textos fixos dos prompts da empresa (`Prompts/empresa/`).
public struct CompanyPrompts: Sendable {
    /// Como a empresa funciona e o formato da saída, para todo agente (`agente.md`).
    public let agent: String
    /// O Lume: recepção e RH (`lume.md`).
    public let lume: String

    public init(agent: String, lume: String) {
        self.agent = agent
        self.lume = lume
    }

    public static let bundled: CompanyPrompts = {
        let folder = RuntimeResources.folder("Prompts").appendingPathComponent("empresa", isDirectory: true)
        func text(_ name: String) -> String {
            let file = folder.appendingPathComponent("\(name).md")
            guard let text = try? String(contentsOf: file, encoding: .utf8) else {
                preconditionFailure("Prompt \(name).md não encontrado em \(folder.path)")
            }
            return text.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return CompanyPrompts(agent: text("agente"), lume: text("lume"))
    }()
}

/// Monta o SYSTEM e o USER de cada turno, em código, com o estado de agora. Não há sessão do
/// Claude Code: o que o modelo sabe é o que está aqui.
struct TurnAssembler: Sendable {
    /// Uma conversa que entra no turno, com as últimas mensagens.
    struct ConversationContext: Sendable {
        var conversation: Conversation
        var messages: [ConversationMessage]
        var proposals: [Proposal] = []
    }

    struct AgentPrompt: Sendable {
        /// A parte que se repete entre os turnos do agente.
        var system: String
        /// A memória, que muda: vai depois.
        var suffix: String
        var user: String
        /// A referência curta de cada conversa do turno (`c3`) e o id dela.
        var conversations: [String: UUID]
    }

    struct ReceptionPrompt: Sendable {
        var system: String
        var user: String
    }

    let prompts: CompanyPrompts
    let calendar: Calendar

    /// As mensagens mais antigas que as últimas `fullMessages` entram cortadas neste tamanho.
    static let oldMessageLimit = 1_500
    static let fullMessages = 6

    // MARK: Agente

    func agentTurn(
        agent: Agent, team: [Agent], manual: CompanyManual, pendings: [Pending],
        conversations: [ConversationContext], now: Date
    ) -> AgentPrompt {
        let skills = agent.sortedSkills.map(\.label).joined(separator: ", ")
        let identity = [
            "Nome: \(Self.escape(agent.planet))",
            "Cargo: \(Self.escape(agent.role))",
            "Habilidades na ficha: \(skills.isEmpty ? "nenhuma além de conversar" : skills)",
            // As ferramentas de cada habilidade entram aqui quando forem ligadas.
            "O que você pode fazer neste turno: escrever mensagens e atualizar a sua memória. Você não tem ferramentas agora.",
        ].joined(separator: "\n")

        let colleagues = team.filter { $0.id != agent.id }
        let teamLines = colleagues.isEmpty
            ? "Você é o único agente por enquanto."
            : colleagues.map(Self.teamLine).joined(separator: "\n")

        let system = [
            prompts.agent,
            tag("voce", identity),
            tag("seu_contexto", Self.escape(agent.context)),
            tag("manual_da_empresa", manual.text.isEmpty ? "(vazio)" : Self.escape(manual.text)),
            tag("equipe", teamLines),
        ].joined(separator: "\n\n")

        let suffix = tag("sua_memoria", agent.memory.isEmpty ? "(vazia)" : Self.escape(agent.memory))

        var refs: [String: UUID] = [:]
        for context in conversations { refs[context.conversation.ref] = context.conversation.id }
        let byID = Dictionary(uniqueKeysWithValues: conversations.map { ($0.conversation.id, $0.conversation) })

        var seen: Set<String> = []
        var pendingLines: [String] = []
        for pending in pendings {
            guard let conversation = byID[pending.conversationID] else { continue }
            let line: String
            switch pending.reason {
            case .directMessage:
                line = "- O usuário escreveu para você na conversa direta \(conversation.ref)."
            }
            if seen.insert(line).inserted { pendingLines.append(line) }
        }

        var user = ["Agora: \(longDate(now)).", tag("pendencias", pendingLines.joined(separator: "\n"))]
        for context in conversations {
            let body = history(context, team: team, viewer: agent.id)
            user.append("<conversa ref=\"\(context.conversation.ref)\" tipo=\"\(Self.kindText(context.conversation))\">\n\(body)\n</conversa>")
        }
        return AgentPrompt(system: system, suffix: suffix, user: user.joined(separator: "\n\n"), conversations: refs)
    }

    // MARK: Lume

    func reception(
        team: [Agent], activity: [AgentID: AgentActivity], manual: CompanyManual, shiftIsOn: Bool,
        pending: [Proposal], conversation: ConversationContext, readings: [String], now: Date
    ) -> ReceptionPrompt {
        let skills = Skill.allCases.map { "- \($0.rawValue) (\($0.label)): \($0.note)" }.joined(separator: "\n")
        let models = ModelCatalog.entries.compactMap { entry -> String? in
            guard let alias = ModelCatalog.alias(of: entry.model.model) else { return nil }
            return "- \(alias): \(ModelCatalog.label(of: entry.model.model) ?? entry.model.model)"
        }.joined(separator: "\n")
        let system = prompts.lume
            .replacingOccurrences(of: "{habilidades}", with: skills)
            .replacingOccurrences(of: "{modelos}", with: models)
            .replacingOccurrences(of: "{modelo_padrao}", with: ModelCatalog.alias(of: ModelCatalog.agentDefault.model) ?? "")

        var company = [
            shiftIsOn
                ? "Expediente: ligado."
                : "Expediente: desligado (os agentes só respondem ao usuário na conversa direta).",
        ]
        if team.isEmpty {
            company.append("Equipe: ainda não há agentes.")
        } else {
            company.append("Equipe (\(team.count)):")
            company += team.map { agent in
                "\(Self.teamLine(agent)) · modelo \(ModelCatalog.alias(of: agent.model.model) ?? agent.model.model) · \(Self.activityText(activity[agent.id] ?? .idle))"
            }
        }
        if !pending.isEmpty {
            company.append("Propostas esperando o usuário: " + pending.map { "“\(Self.escape($0.title))”" }.joined(separator: "; ") + ".")
        }

        var user = [
            "Agora: \(longDate(now)).",
            tag("empresa", company.joined(separator: "\n")),
            tag("manual_da_empresa", manual.text.isEmpty ? "(vazio)" : Self.escape(manual.text)),
        ]
        if !readings.isEmpty {
            user.append(tag("fichas_lidas", readings.joined(separator: "\n")))
        }
        user.append(tag("conversa", history(conversation, team: team, viewer: nil)))
        user.append("Responda à última fala do Usuário.")
        return ReceptionPrompt(system: system, user: user.joined(separator: "\n\n"))
    }

    /// A ficha inteira de um agente, para o Lume: o contexto e a memória, como dados.
    func reading(of agent: Agent) -> String {
        let skills = agent.sortedSkills.map(\.rawValue).joined(separator: ", ")
        let lines = [
            "Cargo: \(Self.escape(agent.role))",
            "Habilidades: \(skills.isEmpty ? "nenhuma" : skills)",
            "Modelo: \(ModelCatalog.alias(of: agent.model.model) ?? agent.model.model)",
            "Contexto:\n\(Self.escape(agent.context))",
            "Memória:\n\(agent.memory.isEmpty ? "(vazia)" : Self.escape(agent.memory))",
        ]
        return "<ficha agente=\"\(Self.escape(agent.planet))\">\n\(lines.joined(separator: "\n"))\n</ficha>"
    }

    func missingReading(_ name: String) -> String {
        "<ficha agente=\"\(Self.escape(name))\">\nNão existe agente com esse nome.\n</ficha>"
    }

    // MARK: Partes

    /// As mensagens da conversa, uma por linha, com a hora e o autor. `viewer` é o agente que lê:
    /// as dele saem marcadas com "(você)".
    func history(_ context: ConversationContext, team: [Agent], viewer: AgentID?) -> String {
        guard !context.messages.isEmpty else { return "(sem mensagens)" }
        let proposals = Dictionary(uniqueKeysWithValues: context.proposals.map { ($0.id, $0) })
        let firstFull = context.messages.count - Self.fullMessages
        return context.messages.enumerated().map { index, message in
            let stamp = "[\(shortDate(message.createdAt))]"
            if let proposal = message.proposalID.flatMap({ proposals[$0] }) {
                return "\(stamp) [proposta “\(Self.escape(proposal.title))”: \(Self.stateText(proposal))]"
            }
            var text = message.text
            if index < firstFull, text.count > Self.oldMessageLimit {
                text = String(text.prefix(Self.oldMessageLimit)) + "…"
            }
            return "\(stamp) \(authorName(message.author, team: team, viewer: viewer)): \(Self.escape(text))"
        }.joined(separator: "\n")
    }

    private func authorName(_ author: Author, team: [Agent], viewer: AgentID?) -> String {
        switch author {
        case .user: return "Usuário"
        case .lume: return "Lume"
        case .system: return "Órbita (aviso)"
        case .agent(let id):
            let name = Self.escape(team.first { $0.id == id }?.planet ?? id.rawValue)
            return id == viewer ? "\(name) (você)" : name
        }
    }

    static func teamLine(_ agent: Agent) -> String {
        let skills = agent.sortedSkills.map(\.label).joined(separator: ", ")
        return "- \(escape(agent.planet)) — \(escape(agent.role))" + (skills.isEmpty ? "" : " · \(skills)")
    }

    static func kindText(_ conversation: Conversation) -> String {
        switch conversation.kind {
        case .lume: "com o Lume"
        case .direct: "direta com o usuário"
        }
    }

    static func stateText(_ proposal: Proposal) -> String {
        let note = proposal.note.map { ": \(escape($0))" } ?? ""
        return switch proposal.state {
        case .pending: "esperando o usuário"
        case .approved: "aprovada"
        case .rejected: "recusada"
        case .expired: "expirou\(note)"
        case .failed: "não deu\(note)"
        }
    }

    static func activityText(_ activity: AgentActivity) -> String {
        switch activity {
        case .idle: "em espera"
        case .working: "trabalhando"
        case .holding(let count): count == 1 ? "1 pendência guardada" : "\(count) pendências guardadas"
        case .failing(let reason): "falhou no último turno (\(escape(PromptAssembler.oneLine(reason, limit: 160))))"
        }
    }

    /// O texto de quem escreve (usuário, agente, manual) não fecha nem abre as marcações do prompt.
    static func escape(_ text: String) -> String {
        PromptAssembler.escape(text)
    }

    private func tag(_ name: String, _ content: String) -> String {
        "<\(name)>\n\(content)\n</\(name)>"
    }

    private func formatter(_ format: String) -> DateFormatter {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "pt_BR")
        formatter.calendar = calendar
        formatter.timeZone = calendar.timeZone
        formatter.dateFormat = format
        return formatter
    }

    /// "sexta-feira, 4 de dezembro de 2026, 14:32"
    func longDate(_ date: Date) -> String {
        formatter("EEEE, d 'de' MMMM 'de' yyyy, HH:mm").string(from: date)
    }

    /// "04/12 14:32"
    func shortDate(_ date: Date) -> String {
        formatter("dd/MM HH:mm").string(from: date)
    }
}
