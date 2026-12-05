import Foundation
import OrbitaCore

/// As propostas: o que o Lume (e, depois, os agentes) pede e só vale com o Aprovar do usuário.
/// O cartão é escrito em código, e a execução também: o modelo nunca muda a empresa sozinho.
extension Company {
    /// O que uma proposta mudaria. Uma nova com o mesmo alvo toma o lugar da que esperava.
    private static func target(of kind: Proposal.Kind) -> String {
        switch kind {
        case .createAgent(let draft): "create:\(AgentID(planet: draft.planet).rawValue)"
        case .editAgent(let id, _): "edit:\(id.rawValue)"
        case .editManual: "manual"
        }
    }

    /// A proposta de uma ação, já conferida: a que não pode valer nasce como "não deu", com o
    /// motivo, e fica na conversa para quem propôs corrigir.
    func proposal(for action: ReceptionTurn.Action, in conversation: UUID, author: Author) -> Proposal {
        func make(_ kind: Proposal.Kind, _ title: String, _ detail: String, problem: String? = nil, base: Int? = nil) -> Proposal {
            Proposal(
                conversationID: conversation, author: author, kind: kind, title: title, detail: detail,
                state: problem == nil ? .pending : .failed, note: problem, baseVersion: base, createdAt: now(),
                resolvedAt: problem == nil ? nil : now()
            )
        }
        switch action {
        case .createAgent(let draft):
            let agent = draft.agent(existing: agents, now: now())
            let issues = validator.validate(agent, existing: agents, mode: .create)
            return make(
                .createAgent(draft), agent.planet.isEmpty ? "Criar agente" : "Criar \(agent.planet)", Self.summary(of: agent),
                problem: Self.problem(issues)
            )
        case .editAgent(let name, let draft):
            guard let current = agent(named: name) else {
                return make(
                    .editAgent(AgentID(planet: name), draft), "Mudar \(name)", "",
                    problem: "Não existe agente chamado “\(name)”."
                )
            }
            let edited = draft.applied(to: current)
            let changes = Self.changes(from: current, to: edited)
            let problem = changes.isEmpty ? "Nada muda na ficha." : Self.problem(validator.validate(edited, existing: agents, mode: .update))
            return make(
                .editAgent(current.id, draft), "Mudar \(current.planet)", changes.joined(separator: "\n"),
                problem: problem, base: current.version
            )
        case .editManual(let text):
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            var problem: String?
            if trimmed.count > CompanyManual.maxText {
                problem = "O manual passa de \(UsageMeter.grouped(CompanyManual.maxText)) caracteres."
            } else if trimmed == manual.text {
                problem = "O manual já diz isso."
            }
            return make(
                .editManual(trimmed), "Mudar o manual",
                trimmed.isEmpty ? "O manual fica vazio." : "Texto novo com \(UsageMeter.grouped(trimmed.count)) caracteres.",
                problem: problem
            )
        }
    }

    private static func problem(_ issues: [AgentIssue]) -> String? {
        issues.isEmpty ? nil : issues.map(\.message).joined(separator: " ")
    }

    /// "Engenharia de prompt · Sonnet 5.5 · Prompts, Web"
    static func summary(of agent: Agent) -> String {
        let skills = agent.sortedSkills.map(\.label).joined(separator: ", ")
        return [
            agent.role, ModelCatalog.label(of: agent.model.model) ?? agent.model.model,
            skills.isEmpty ? "Só conversa" : skills,
        ].filter { !$0.isEmpty }.joined(separator: " · ")
    }

    /// O que muda de uma ficha para a outra, uma linha por campo.
    static func changes(from current: Agent, to edited: Agent) -> [String] {
        var lines: [String] = []
        if edited.planet != current.planet { lines.append("Nome: \(current.planet) → \(edited.planet)") }
        if edited.role != current.role { lines.append("Cargo: \(current.role) → \(edited.role)") }
        if edited.context != current.context {
            lines.append("Contexto: texto novo com \(UsageMeter.grouped(edited.context.count)) caracteres")
        }
        if edited.skills != current.skills {
            let added = edited.skills.subtracting(current.skills).sorted().map { "+ \($0.label)" }
            let removed = current.skills.subtracting(edited.skills).sorted().map { "− \($0.label)" }
            lines.append("Habilidades: " + (added + removed).joined(separator: ", "))
        }
        if edited.model != current.model {
            let name = { (ref: ModelRef) in ModelCatalog.label(of: ref.model) ?? ref.model }
            lines.append("Modelo: \(name(current.model)) → \(name(edited.model))")
        }
        if edited.color != current.color { lines.append("Cor: \(current.color.rawValue) → \(edited.color.rawValue)") }
        return lines
    }

    /// Grava a proposta com a mensagem que a carrega. Uma que nasce valendo toma o lugar das que
    /// esperavam com o mesmo alvo.
    func add(_ proposal: Proposal, turn: UUID? = nil) async throws {
        if proposal.state == .pending {
            let target = Self.target(of: proposal.kind)
            await expireProposals(note: "Uma proposta mais nova tomou o lugar.") { Self.target(of: $0) == target }
        }
        try await database.proposals.insert(proposal)
        try await database.conversations.append(ConversationMessage(
            conversationID: proposal.conversationID, author: proposal.author, text: proposal.title,
            proposalID: proposal.id, turnID: turn, createdAt: proposal.createdAt
        ))
        if proposal.state == .pending { broadcast(.proposalAdded(proposal)) }
    }

    /// Fecha como expiradas as propostas pendentes que `matches` aponta, menos `keeping`.
    func expireProposals(note: String, keeping: UUID? = nil, where matches: (Proposal.Kind) -> Bool) async {
        let pending = (try? await database.proposals.pending()) ?? []
        var conversations: Set<UUID> = []
        for proposal in pending where proposal.id != keeping && matches(proposal.kind) {
            if (try? await database.proposals.resolve(proposal.id, as: .expired, note: note, at: now())) != nil {
                conversations.insert(proposal.conversationID)
            }
        }
        for conversation in conversations { await broadcastConversation(conversation) }
    }

    // MARK: Resposta do usuário

    func answerProposal(_ id: UUID, with answer: ProposalAnswer) async throws -> CompanyResponse {
        guard let proposal = try await database.proposals.get(id) else {
            return .failure(message: "Essa proposta não existe mais.")
        }
        if proposal.state == .pending {
            switch answer {
            case .reject:
                try await database.proposals.resolve(id, as: .rejected, at: now())
            case .approve:
                let (state, note) = try await execute(proposal)
                try await database.proposals.resolve(id, as: state, note: note, at: now())
            }
        }
        await broadcastSnapshot()
        guard let detail = try await detail(of: proposal.conversationID) else { return .failure(message: Self.unknownConversation) }
        broadcast(.conversation(detail))
        return .conversation(detail)
    }

    /// Faz o que a proposta aprovada pede, conferindo de novo contra o estado de agora: a equipe
    /// pode ter mudado desde que ela nasceu.
    private func execute(_ proposal: Proposal) async throws -> (Proposal.State, String?) {
        switch proposal.kind {
        case .createAgent(let draft):
            let agent = draft.agent(existing: agents, now: now())
            if let problem = Self.problem(validator.validate(agent, existing: agents, mode: .create)) {
                return (.failed, problem)
            }
            try await database.agents.upsert(agent)
            agents.append(agent)
            return (.approved, nil)
        case .editAgent(let id, let draft):
            guard let current = agents.first(where: { $0.id == id }) else {
                return (.expired, "Esse agente não existe mais.")
            }
            guard current.version == proposal.baseVersion else {
                return (.expired, "A ficha mudou depois desta proposta.")
            }
            let edited = draft.applied(to: current)
            if let problem = Self.problem(validator.validate(edited, existing: agents, mode: .update)) {
                return (.failed, problem)
            }
            try await store(edited, replacing: current, keeping: proposal.id)
            return (.approved, nil)
        case .editManual(let text):
            guard text.count <= CompanyManual.maxText else {
                return (.failed, "O manual passa de \(UsageMeter.grouped(CompanyManual.maxText)) caracteres.")
            }
            try await setManual(text, keeping: proposal.id)
            return (.approved, nil)
        }
    }
}
