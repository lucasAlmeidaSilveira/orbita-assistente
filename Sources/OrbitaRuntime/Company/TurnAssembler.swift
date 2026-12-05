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
        /// A referência curta de cada conversa em que o agente pode falar neste turno (`c3`) e o id dela.
        var conversations: [String: UUID]
        /// A referência curta de cada demanda que o turno mostra (`d12`) e o id dela.
        var demands: [String: UUID] = [:]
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
    /// Quanto da descrição de uma demanda entra na linha dela.
    static let demandDetails = 400

    // MARK: Agente

    /// `conversations` são as das pendências, com as mensagens; `linked`, as das demandas que o
    /// agente vê, que entram só pela referência.
    func agentTurn(
        agent: Agent, team: [Agent], manual: CompanyManual, shiftIsOn: Bool = true, pendings: [Pending],
        conversations: [ConversationContext], demands: [Demand] = [], linked: [Conversation] = [], now: Date
    ) -> AgentPrompt {
        let skills = agent.sortedSkills.map(\.label).joined(separator: ", ")
        var can = [
            "escrever mensagens, chamar colegas com @, abrir conversa de equipe, criar e comentar demandas, mudar o estado "
                + "das suas demandas, pedir uma decisão ao usuário e atualizar a sua memória",
        ]
        if agent.skills.contains(.coordinate) { can.append("priorizar, atribuir, concluir e descartar qualquer demanda (Coordenar)") }
        if agent.skills.contains(.prompts) {
            can.append("ler o contexto e a memória dos colegas em <fichas_da_equipe> e propor contexto novo ou agente novo (Prompts)")
        }
        let later = agent.sortedSkills.filter { [.readWhatsApp, .web, .code].contains($0) }.map(\.label)
        let identity = [
            "Nome: \(Self.escape(agent.planet))",
            "Cargo: \(Self.escape(agent.role))",
            "Habilidades na ficha: \(skills.isEmpty ? "nenhuma além de conversar" : skills)",
            "O que você pode fazer neste turno: \(can.joined(separator: "; ")).",
            // As ferramentas de cada habilidade entram aqui quando forem ligadas.
            later.isEmpty
                ? "Você não tem ferramentas: não lê arquivos, sites nem mensagens de fora."
                : "Ainda sem ferramenta (\(later.joined(separator: ", "))): você não lê arquivos, sites nem mensagens de fora agora.",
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
        for conversation in linked { refs[conversation.ref] = conversation.id }
        var conversationsByID = Dictionary(uniqueKeysWithValues: conversations.map { ($0.conversation.id, $0.conversation) })
        for conversation in linked { conversationsByID[conversation.id] = conversation }
        var demandRefs: [String: UUID] = [:]
        for demand in demands { demandRefs[demand.ref] = demand.id }
        let demandsByID = Dictionary(uniqueKeysWithValues: demands.map { ($0.id, $0) })
        let proposals = Dictionary(
            conversations.flatMap(\.proposals).map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first }
        )

        var seen: Set<String> = []
        var pendingLines: [String] = []
        for pending in pendings {
            guard let conversation = conversationsByID[pending.conversationID] else { continue }
            let demand = pending.demandID.flatMap { demandsByID[$0] }?.ref ?? "uma demanda"
            let line: String
            switch pending.reason {
            case .directMessage:
                line = "- O usuário escreveu para você na conversa direta \(conversation.ref)."
            case .mention:
                line = "- Você foi chamado com @ na conversa \(conversation.ref)."
            case .userMessage:
                line = "- O usuário escreveu na conversa \(conversation.ref), que é com você."
            case .demandAssigned:
                line = "- A demanda \(demand) agora é sua (conversa \(conversation.ref))."
            case .demandChanged:
                line = "- Mudaram a demanda \(demand) (conversa \(conversation.ref)): veja como ela está em <demandas>."
            case .newDemand:
                line = "- Demanda nova sem responsável: \(demand) (conversa \(conversation.ref)). Você tem Coordenar: priorize e atribua."
            case .proposalAnswered(let id, _, _):
                let about = proposals[id].map { "“\(Self.escape($0.title))”: \(Self.stateText($0))" } ?? "foi respondida"
                line = "- O usuário respondeu a sua proposta \(about) (conversa \(conversation.ref))."
            }
            if seen.insert(line).inserted { pendingLines.append(line) }
        }

        var user = [
            "Agora: \(longDate(now)).",
            shiftIsOn
                ? "Expediente: ligado."
                : "Expediente: desligado. Este turno é só da conversa direta com o usuário; o resto da equipe não está trabalhando.",
            tag("pendencias", pendingLines.joined(separator: "\n")),
        ]
        if !demands.isEmpty {
            let board = agent.skills.contains(.coordinate)
            let lines = demands.map { demand in
                demandLine(demand, team: team, viewer: agent.id, conversation: conversationsByID[demand.conversationID], withDetails: !board || demand.assignee == agent.id)
            }
            let title = board ? "O quadro inteiro, na ordem de prioridade:" : "As suas demandas, na ordem de prioridade:"
            user.append(tag("demandas", ([title] + lines).joined(separator: "\n")))
        }
        if agent.skills.contains(.prompts), !colleagues.isEmpty {
            user.append(tag("fichas_da_equipe", colleagues.map(reading(of:)).joined(separator: "\n")))
        }
        for context in conversations {
            let body = history(context, team: team, viewer: agent.id)
            user.append("<conversa \(attributes(of: context.conversation, demands: demandsByID))>\n\(body)\n</conversa>")
        }
        return AgentPrompt(system: system, suffix: suffix, user: user.joined(separator: "\n\n"), conversations: refs, demands: demandRefs)
    }

    /// `ref="c7" tipo="de equipe" tema="…" demanda="d4" estado="pausada"`
    private func attributes(of conversation: Conversation, demands: [UUID: Demand]) -> String {
        var parts = ["ref=\"\(conversation.ref)\"", "tipo=\"\(Self.kindText(conversation))\""]
        if let topic = conversation.topic { parts.append("tema=\"\(Self.attribute(topic))\"") }
        if let demand = conversation.demandID.flatMap({ demands[$0] }) { parts.append("demanda=\"\(demand.ref)\"") }
        if conversation.state == .paused { parts.append("estado=\"pausada\"") }
        return parts.joined(separator: " ")
    }

    /// "- d4 · Alta · Em andamento · responsável Io · conversa c7 · “Lume cria agentes vagos”"
    func demandLine(
        _ demand: Demand, team: [Agent], viewer: AgentID?, conversation: Conversation? = nil, withDetails: Bool = false
    ) -> String {
        var owner = "sem responsável"
        if let assignee = demand.assignee {
            owner = assignee == viewer ? "sua" : "responsável \(Self.escape(team.first { $0.id == assignee }?.planet ?? assignee.rawValue))"
        }
        var parts = [demand.ref, demand.priority.label, demand.state.label, owner]
        if let conversation { parts.append("conversa \(conversation.ref)") }
        parts.append("“\(Self.escape(demand.title))”")
        var line = "- " + parts.joined(separator: " · ")
        if withDetails, !demand.details.isEmpty {
            line += "\n  " + Self.escape(PromptAssembler.oneLine(demand.details, limit: Self.demandDetails))
        }
        return line
    }

    // MARK: Lume

    func reception(
        team: [Agent], activity: [AgentID: AgentActivity], manual: CompanyManual, shiftIsOn: Bool,
        pending: [Proposal], demands: [Demand] = [], conversation: ConversationContext, readings: [String], now: Date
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
                : "Expediente: desligado (os agentes só respondem ao usuário na conversa direta; o resto fica guardado).",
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
        if demands.isEmpty {
            company.append("Demandas abertas: nenhuma.")
        } else {
            company.append("Demandas abertas (\(demands.count)), na ordem de prioridade:")
            company += demands.map { demandLine($0, team: team, viewer: nil) }
        }

        var user = [
            "Agora: \(longDate(now)).",
            tag("empresa", company.joined(separator: "\n")),
            tag("manual_da_empresa", manual.text.isEmpty ? "(vazio)" : Self.escape(manual.text)),
        ]
        if !readings.isEmpty {
            user.append(tag("leituras", readings.joined(separator: "\n")))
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
        return "<ficha agente=\"\(Self.attribute(agent.planet))\">\n\(lines.joined(separator: "\n"))\n</ficha>"
    }

    func missingReading(_ name: String) -> String {
        "<ficha agente=\"\(Self.attribute(name))\">\nNão existe agente com esse nome.\n</ficha>"
    }

    /// Uma demanda inteira, para o Lume: a descrição e as últimas mensagens da conversa dela.
    func reading(of demand: Demand, conversation: ConversationContext, team: [Agent]) -> String {
        let lines = [
            demandLine(demand, team: team, viewer: nil),
            "Descrição:\n\(demand.details.isEmpty ? "(sem descrição)" : Self.escape(demand.details))",
            "Conversa:\n\(history(conversation, team: team, viewer: nil))",
        ]
        return "<demanda ref=\"\(demand.ref)\">\n\(lines.joined(separator: "\n"))\n</demanda>"
    }

    func missingDemand(_ ref: String) -> String {
        "<demanda ref=\"\(Self.attribute(ref))\">\nNão existe demanda com essa referência.\n</demanda>"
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
        case .team: "de equipe"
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
        case .commented: "o usuário comentou em vez de aprovar\(note)"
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

    /// Texto de fora dentro de um atributo: além do resto, não fecha as aspas.
    static func attribute(_ text: String) -> String {
        escape(PromptAssembler.oneLine(text, limit: 200)).replacingOccurrences(of: "\"", with: "'")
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
