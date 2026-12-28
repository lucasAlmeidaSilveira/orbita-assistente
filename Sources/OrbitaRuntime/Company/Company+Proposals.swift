import Foundation
import OrbitaCore

/// As propostas: o que o Lume e os agentes pedem e só vale com o Aprovar do usuário, ou sem ele
/// quando quem propôs recomenda e o usuário deixou isso ligado (`Company+Automatic.swift`).
/// O cartão é escrito em código, e a execução também: o modelo nunca muda a empresa sozinho.
extension Company {
    /// O que uma proposta mudaria. Uma nova com o mesmo alvo toma o lugar da que esperava.
    /// Uma decisão não tem alvo: cada pergunta é uma.
    private static func target(of proposal: Proposal) -> String? {
        switch proposal.kind {
        case .createAgent(let draft): "create:\(AgentID(planet: draft.planet).rawValue)"
        case .editAgent(let id, _), .editContext(let id, _, _): "edit:\(id.rawValue)"
        case .editManual: "manual"
        case .decision: nil
        case .code: proposal.demandID.map { "code:\($0.uuidString)" }
        }
    }

    /// O agente cuja ficha a proposta muda.
    static func changesAgent(_ kind: Proposal.Kind) -> AgentID? {
        switch kind {
        case .editAgent(let id, _), .editContext(let id, _, _): id
        case .createAgent, .editManual, .decision, .code: nil
        }
    }

    /// O maior texto de uma pergunta de decisão.
    static let maxDecision = 1_000

    /// A proposta que um agente pede na saída do turno, já conferida como as do Lume. Mudar o
    /// contexto de alguém e criar agente pedem a habilidade Prompts; a decisão é de todos.
    func proposal(
        for request: TurnOutput.ProposalRequest.Kind, in conversation: Conversation, by author: Agent
    ) -> Proposal {
        func make(_ kind: Proposal.Kind, _ title: String, _ detail: String, problem: String? = nil, base: Int? = nil) -> Proposal {
            Proposal(
                conversationID: conversation.id, demandID: conversation.demandID, author: .agent(author.id), kind: kind,
                title: title, detail: detail, state: problem == nil ? .pending : .failed, note: problem, baseVersion: base,
                createdAt: now(), resolvedAt: problem == nil ? nil : now()
            )
        }
        let needsPrompts = "Só quem tem a habilidade Prompts propõe mudar um contexto, trocar skills ou criar agente."
        switch request {
        case .editContext(let name, let text):
            let context = text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard let current = agent(named: name) else {
                return make(
                    .editContext(AgentID(planet: name), before: "", after: context), "Mudar o contexto de \(name)", "",
                    problem: "Não existe agente chamado “\(name)”."
                )
            }
            var problem: String?
            if !author.skills.contains(.prompts) {
                problem = needsPrompts
            } else if context == current.context {
                problem = "O contexto já é esse."
            } else {
                var edited = current
                edited.context = context
                problem = Self.problem(issues(in: edited, mode: .update))
            }
            return make(
                .editContext(current.id, before: current.context, after: context), "Mudar o contexto de \(current.planet)",
                "Contexto: \(UsageMeter.grouped(current.context.count)) → \(UsageMeter.grouped(context.count)) caracteres",
                problem: problem, base: current.version
            )
        case .createAgent(let draft):
            let agent = draft.agent(existing: agents, now: now())
            let issues = issues(in: agent, mode: .create)
            return make(
                .createAgent(draft), agent.planet.isEmpty ? "Criar agente" : "Criar \(agent.planet)", Self.summary(of: agent),
                problem: author.skills.contains(.prompts) ? Self.problem(issues) : needsPrompts
            )
        case .editPacks(let name, let packs):
            guard let current = agent(named: name) else {
                return make(
                    .editAgent(AgentID(planet: name), AgentDraft(planet: name, role: "", context: "", packs: packs)),
                    "Mudar as skills de \(name)", "", problem: "Não existe agente chamado “\(name)”."
                )
            }
            // A ficha de agora com as skills trocadas: o resto não muda.
            let draft = AgentDraft(
                planet: current.planet, role: current.role, context: current.context, skills: current.skills, packs: packs
            )
            let edited = draft.applied(to: current)
            let changes = Self.changes(from: current, to: edited)
            var problem: String?
            if !author.skills.contains(.prompts) {
                problem = needsPrompts
            } else if changes.isEmpty {
                problem = "As skills de \(current.planet) já são essas."
            } else {
                problem = Self.problem(issues(in: edited, mode: .update))
            }
            return make(
                .editAgent(current.id, draft), "Mudar as skills de \(current.planet)", changes.joined(separator: "\n"),
                problem: problem, base: current.version
            )
        case .decision(let text):
            let question = text.trimmingCharacters(in: .whitespacesAndNewlines)
            var problem: String?
            if question.isEmpty {
                problem = "A decisão veio sem a pergunta."
            } else if question.count > Self.maxDecision {
                problem = "A pergunta passa de \(UsageMeter.grouped(Self.maxDecision)) caracteres."
            }
            return make(.decision(question), "Decisão", question, problem: problem)
        case .code(_, let requests):
            // A de código nasce em `codeProposal`, com a demanda já achada: por aqui ela não tem onde ficar.
            let change = CodeChange(parts: requests.map { request in
                CodePart(agent: agent(named: request.agent)?.id ?? author.id, repository: request.repository, summary: request.summary)
            })
            return make(.code(change), "Alterar código", requests.first?.summary ?? "", problem: "A proposta de código precisa de uma demanda.")
        }
    }

    /// A proposta de uma ação, já conferida: a que não pode valer nasce como "não deu", com o
    /// motivo, e fica na conversa para quem propôs corrigir.
    /// `nil` para o que não é proposta (as ações de demanda e o pedido a um agente, que valem na hora).
    func proposal(for action: ReceptionTurn.Action, in conversation: UUID, author: Author) -> Proposal? {
        func make(
            _ kind: Proposal.Kind, _ title: String, _ detail: String, problem: String? = nil, base: Int? = nil, recommendation: String = ""
        ) -> Proposal {
            Proposal(
                conversationID: conversation, author: author, kind: kind, title: title, detail: detail,
                state: problem == nil ? .pending : .failed, note: problem, baseVersion: base, createdAt: now(),
                resolvedAt: problem == nil ? nil : now(), recommendation: Proposal.recommendation(from: recommendation)
            )
        }
        switch action {
        case .createAgent(let draft, let recommendation):
            let agent = draft.agent(existing: agents, now: now())
            let issues = issues(in: agent, mode: .create)
            return make(
                .createAgent(draft), agent.planet.isEmpty ? "Criar agente" : "Criar \(agent.planet)", Self.summary(of: agent),
                problem: Self.problem(issues), recommendation: recommendation
            )
        case .editAgent(let name, let draft, let recommendation):
            guard let current = agent(named: name) else {
                return make(
                    .editAgent(AgentID(planet: name), draft), "Mudar \(name)", "",
                    problem: "Não existe agente chamado “\(name)”."
                )
            }
            let edited = draft.applied(to: current)
            let changes = Self.changes(from: current, to: edited)
            let problem = changes.isEmpty ? "Nada muda na ficha." : Self.problem(issues(in: edited, mode: .update))
            return make(
                .editAgent(current.id, draft), "Mudar \(current.planet)", changes.joined(separator: "\n"),
                problem: problem, base: current.version, recommendation: recommendation
            )
        case .editManual(let text, let recommendation):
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
                problem: problem, recommendation: recommendation
            )
        case .createDemand, .updateDemand, .askAgent:
            return nil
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
            agent.packs.isEmpty ? "" : "skills: \(agent.packs.joined(separator: ", "))",
            agent.routine.map { "rotina: \(Routine.describe($0).lowercased())" } ?? "",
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
        if edited.packs != current.packs {
            let added = edited.packs.filter { !current.packs.contains($0) }.map { "+ \($0)" }
            let removed = current.packs.filter { !edited.packs.contains($0) }.map { "− \($0)" }
            lines.append("Skills: " + (added.isEmpty && removed.isEmpty ? "ordem nova" : (added + removed).joined(separator: ", ")))
        }
        if edited.model != current.model {
            let name = { (ref: ModelRef) in ModelCatalog.label(of: ref.model) ?? ref.model }
            lines.append("Modelo: \(name(current.model)) → \(name(edited.model))")
        }
        if edited.color != current.color { lines.append("Cor: \(current.color.rawValue) → \(edited.color.rawValue)") }
        if edited.routine != current.routine {
            let name = { (routine: String?) in routine.map { Routine.describe($0).lowercased() } ?? "nenhuma" }
            lines.append("Rotina: \(name(current.routine)) → \(name(edited.routine))")
        }
        return lines
    }

    /// Grava a proposta com a mensagem que a carrega. Uma que nasce valendo toma o lugar das que
    /// esperavam com o mesmo alvo. A recomendada pode ser aprovada aqui mesmo, sem o usuário.
    /// `fromOutside`: o turno que a escreveu trouxe mensagens do WhatsApp.
    func add(_ incoming: Proposal, turn: UUID? = nil, fromOutside: Bool = false) async throws {
        var proposal = incoming
        // Fica gravado: o texto da que veio de um turno com o WhatsApp não vai ao celular.
        proposal.fromOutside = fromOutside
        if proposal.state == .pending, let target = Self.target(of: proposal) {
            await expireProposals(note: "Uma proposta mais nova tomou o lugar.") { Self.target(of: $0) == target }
        }
        try await database.proposals.insert(proposal)
        try await database.conversations.append(ConversationMessage(
            conversationID: proposal.conversationID, author: proposal.author, text: proposal.title,
            proposalID: proposal.id, turnID: turn, createdAt: proposal.createdAt
        ))
        if proposal.state == .pending {
            // Uma proposta é progresso: a contagem da trava recomeça.
            await progress(in: proposal.conversationID)
            if await approvesAlone(proposal, fromOutside: fromOutside), await approveAlone(proposal) { return }
            broadcast(.proposalAdded(proposal))
        }
    }

    /// Fecha como expiradas as propostas pendentes que `matches` aponta, menos `keeping`.
    func expireProposals(note: String, keeping: UUID? = nil, where matches: (Proposal) -> Bool) async {
        let pending = (try? await database.proposals.pending()) ?? []
        var conversations: Set<UUID> = []
        for proposal in pending where proposal.id != keeping && matches(proposal) {
            if (try? await database.proposals.resolve(proposal.id, as: .expired, note: note, at: now())) != nil {
                conversations.insert(proposal.conversationID)
            }
        }
        for conversation in conversations { await broadcastConversation(conversation) }
    }

    // MARK: Resposta do usuário

    /// Aprovar executa, Recusar fecha, e Comentar fecha com o comentário, que vai para a conversa.
    /// Quem propôs fica sabendo: o agente ganha uma pendência, e o Lume responde ao comentário.
    func answerProposal(_ id: UUID, with answer: ProposalAnswer) async throws -> CompanyResponse {
        guard let proposal = try await database.proposals.get(id) else {
            return .failure(message: "Essa proposta não existe mais.")
        }
        guard let conversation = try await database.conversations.get(proposal.conversationID) else {
            return .failure(message: Self.unknownConversation)
        }
        if proposal.state == .pending {
            var comment: String?
            switch answer {
            case .reject:
                try await database.proposals.resolve(id, as: .rejected, at: now())
            case .approve:
                let (state, note) = try await execute(proposal)
                try await database.proposals.resolve(id, as: state, note: note, at: now())
            case .comment(let text):
                let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !trimmed.isEmpty else { return .failure(message: "Escreva o comentário.") }
                guard trimmed.count <= ConversationMessage.maxText else {
                    return .failure(message: "O comentário passa de \(UsageMeter.grouped(ConversationMessage.maxText)) caracteres.")
                }
                try await database.proposals.resolve(id, as: .commented, note: trimmed, at: now())
                try await post(trimmed, by: .user, in: conversation)
                comment = trimmed
            }
            switch proposal.author {
            case .agent(let author):
                try await tell(
                    author,
                    .proposalAnswered(proposal: id, conversation: conversation.id, inDirect: conversation.agent != nil),
                    unless: .user
                )
            case .lume:
                if comment != nil { startLume(in: conversation) }
            case .user, .system:
                break
            }
            // A resposta do usuário destrava a conversa, como uma fala dele.
            await unlock(conversation.id)
        }
        await broadcastSnapshot()
        guard let detail = try await detail(of: proposal.conversationID) else { return .failure(message: Self.unknownConversation) }
        broadcast(.conversation(detail))
        return .conversation(detail)
    }

    /// Faz o que a proposta aprovada pede, conferindo de novo contra o estado de agora: a equipe
    /// pode ter mudado desde que ela nasceu.
    func execute(_ proposal: Proposal) async throws -> (Proposal.State, String?) {
        switch proposal.kind {
        case .createAgent(let draft):
            let agent = draft.agent(existing: agents, now: now())
            if let problem = Self.problem(issues(in: agent, mode: .create)) {
                return (.failed, problem)
            }
            try await database.agents.upsert(agent)
            agents.append(agent)
            await refreshOutside()
            return (.approved, nil)
        case .editAgent(let id, let draft):
            guard let current = agents.first(where: { $0.id == id }) else {
                return (.expired, "Esse agente não existe mais.")
            }
            guard current.version == proposal.baseVersion else {
                return (.expired, "A ficha mudou depois desta proposta.")
            }
            let edited = draft.applied(to: current)
            if let problem = Self.problem(issues(in: edited, mode: .update)) {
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
        case .editContext(let id, _, let context):
            guard let current = agents.first(where: { $0.id == id }) else {
                return (.expired, "Esse agente não existe mais.")
            }
            guard current.version == proposal.baseVersion else {
                return (.expired, "A ficha mudou depois desta proposta.")
            }
            var edited = current
            edited.context = context
            if let problem = Self.problem(issues(in: edited, mode: .update)) {
                return (.failed, problem)
            }
            try await store(edited, replacing: current, keeping: proposal.id)
            return (.approved, nil)
        case .decision:
            // Só registra a resposta: quem perguntou lê e segue.
            return (.approved, nil)
        case .code(let change):
            return try await grantCode(proposal, change)
        }
    }
}
