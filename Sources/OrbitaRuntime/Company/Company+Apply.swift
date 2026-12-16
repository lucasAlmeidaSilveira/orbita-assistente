import Foundation
import OrbitaCore

/// A saída de um turno, item por item: cada um é conferido contra as habilidades do agente e o
/// estado de agora. O que vale é executado aqui, em código; o que não vale fica recusado, com o motivo.
extension Company {
    /// O que um turno pediu e não valeu.
    struct Rejection {
        var text: String
        /// Um pedido recusado, que vale avisar na conversa. Um ajuste (texto cortado) só fica no registro.
        var isRefusal = true
    }

    /// O que a aplicação de uma saída deixou.
    struct Applied {
        var rejections: [Rejection] = []
        /// As conversas em que o agente falou.
        var answered: Set<UUID> = []
        /// As conversas que mudaram, para avisar as telas.
        var touched: Set<UUID> = []
        /// As demandas que este turno criou, na ordem: a proposta de código cita a primeira como "nova".
        var created: [Demand] = []
        /// Os aprendizados que este turno gravou ou corrigiu, uma linha por um: viram aviso na conversa.
        var learned: [String] = []

        mutating func refuse(_ text: String) { rejections.append(Rejection(text: text)) }
    }

    /// Quantos itens de cada tipo um turno pode pedir. Não é limite de consumo: é o que segura
    /// uma saída que saiu do trilho.
    static let turnMessages = 12
    static let turnConversations = 3
    static let turnDemands = 10
    static let turnDemandUpdates = 20
    static let turnProposals = 3
    static let turnTitles = 3
    static let turnDigests = 6

    private func capped<Item>(_ items: [Item], _ limit: Int, _ what: String, _ applied: inout Applied) -> [Item] {
        if items.count > limit { applied.refuse("Só \(limit) \(what) por turno: o resto ficou de fora.") }
        return Array(items.prefix(limit))
    }

    private func clipped(_ text: String, for what: String, _ applied: inout Applied) -> String {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count > ConversationMessage.maxText else { return trimmed }
        applied.rejections.append(Rejection(
            text: "Mensagem para \(what) cortada em \(ConversationMessage.maxText) caracteres.", isRefusal: false
        ))
        return String(trimmed.prefix(ConversationMessage.maxText - 1)) + "…"
    }

    /// Os colegas que os nomes apontam. Quem não existe, ou é o próprio agente, é recusado.
    private func colleagues(_ names: [String], of agent: AgentID, _ applied: inout Applied) -> [AgentID] {
        var found: [AgentID] = []
        for name in names {
            if let colleague = self.agent(named: name), colleague.id != agent {
                if !found.contains(colleague.id) { found.append(colleague.id) }
            } else {
                applied.refuse("Menção a “\(name)”: não é um colega.")
            }
        }
        return found
    }

    /// O que o turno do WhatsApp levou para a conversa de uma demanda aberta acorda o responsável,
    /// mesmo quando é ele quem escreveu: no turno da demanda ele tem as ferramentas (web, rotas de
    /// API) que o do WhatsApp não tem. Quem a fala já chamou com @ já acordou. A concluída não
    /// acorda ninguém: quem decide se ela volta é o usuário.
    private func wakeForOutside(_ notes: [UUID: (message: UUID, called: Set<AgentID>)]) async {
        for (id, note) in notes {
            guard let demand = try? await database.demands.get(id), demand.state.isOpen, let assignee = demand.assignee,
                  !note.called.contains(assignee), agents.contains(where: { $0.id == assignee }) else { continue }
            do {
                try await database.pendings.insert(Pending(
                    agent: assignee,
                    reason: .whatsappContext(demand: id, conversation: demand.conversationID, message: note.message),
                    createdAt: now()
                ))
                wake(assignee)
            } catch {
                Self.log.error("Pendência do contexto do WhatsApp não pôde ser gravada: \(String(describing: type(of: error)), privacy: .public)")
            }
        }
    }

    func apply(
        _ output: TurnOutput, of agent: Agent, prompt: TurnAssembler.AgentPrompt, turn: UUID, into applied: inout Applied
    ) async {
        func conversation(_ ref: String) async -> Conversation? {
            guard let id = prompt.conversations[ref.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()] else { return nil }
            return try? await database.conversations.get(id)
        }
        func demand(_ ref: String) async -> Demand? {
            guard let id = prompt.demands[ref.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()] else { return nil }
            return try? await database.demands.get(id)
        }

        // Consultas que sobraram: as que valem já rodaram antes, e a saída delas não chega aqui.
        if !output.queries.isEmpty {
            if !agent.skills.contains(.database) {
                applied.refuse("Consulta ao banco: você não tem a habilidade Banco de dados.")
            } else if agent.databases.isEmpty {
                applied.refuse("Consulta ao banco: nenhum banco foi apontado na sua ficha.")
            } else {
                applied.refuse("Consulta ao banco: o turno já usou as \(Self.queryRounds) rodadas de consulta; as desta rodada não rodaram.")
            }
        }
        // Chamadas que sobraram, do mesmo jeito: nenhuma delas saiu.
        if !output.calls.isEmpty {
            if !agent.skills.contains(.api) {
                applied.refuse("Chamada de API: você não tem a habilidade Rotas de API.")
            } else if agent.apis.isEmpty {
                applied.refuse("Chamada de API: nenhuma API foi marcada na sua ficha.")
            } else {
                applied.refuse("Chamada de API: o turno já usou as \(Self.queryRounds) rodadas; as chamadas desta rodada não foram feitas.")
            }
        }

        // Os usos de conectores que sobraram, do mesmo jeito.
        if !output.connectorCalls.isEmpty {
            if !agent.skills.contains(.connectors) {
                applied.refuse("Uso de conector: você não tem a habilidade Conectores.")
            } else if agent.connectors.isEmpty {
                applied.refuse("Uso de conector: nenhum conector foi marcado na sua ficha.")
            } else {
                applied.refuse("Uso de conector: o turno já usou as \(Self.queryRounds) rodadas; os usos desta rodada não foram feitos.")
            }
        }
        // As leituras de log que sobraram, do mesmo jeito.
        if !output.logs.isEmpty {
            if !agent.skills.contains(.code) {
                applied.refuse("Leitura de log: você não tem a habilidade Código.")
            } else if prompt.readsLogs {
                applied.refuse("Leitura de log: o turno já usou as \(Self.queryRounds) rodadas; os logs desta rodada não foram lidos.")
            } else {
                applied.refuse("Leitura de log: nenhum repositório da sua ficha foi achado.")
            }
        }

        // Com mensagens do WhatsApp no turno, o que ele escreve na conversa de uma demanda é o que
        // chegou por lá e completa o trabalho: a última fala em cada uma, e quem ela já chamou.
        var outsideNotes: [UUID: (message: UUID, called: Set<AgentID>)] = [:]
        func noteOutside(_ message: ConversationMessage, in conversation: Conversation, called: [AgentID]) {
            guard prompt.fromOutside, let demand = conversation.demandID else { return }
            outsideNotes[demand] = (message.id, (outsideNotes[demand]?.called ?? []).union(called))
        }

        // Mensagens
        for item in capped(output.messages, Self.turnMessages, "mensagens", &applied) {
            guard let target = await conversation(item.conversation) else {
                applied.refuse("Mensagem para “\(item.conversation)”: essa conversa não veio neste turno.")
                continue
            }
            let text = clipped(item.text, for: target.ref, &applied)
            guard !text.isEmpty else {
                applied.refuse("Mensagem vazia para \(target.ref).")
                continue
            }
            guard target.state == .open else {
                applied.refuse("Mensagem para \(target.ref): a conversa está pausada, esperando o usuário.")
                continue
            }
            var called = colleagues(item.mentions, of: agent.id, &applied)
            if !target.isTeam, !called.isEmpty {
                applied.refuse("Menção em \(target.ref): a conversa direta é só com o usuário. Para chamar colegas, abra uma conversa de equipe.")
                called = []
            }
            do {
                let message = try await post(text, by: .agent(agent.id), in: target, mentions: called, turn: turn)
                noteOutside(message, in: target, called: called)
                applied.answered.insert(target.id)
                applied.touched.insert(target.id)
            } catch {
                applied.refuse("Mensagem para \(target.ref) não pôde ser gravada.")
            }
        }

        // Títulos: só a conversa direta de assunto do próprio agente, enquanto ninguém deu um. O
        // usuário pode ter dado enquanto o modelo respondia: o dele fica.
        for item in capped(output.titles, Self.turnTitles, "títulos", &applied) {
            guard let target = await conversation(item.conversation) else {
                applied.refuse("Título para “\(item.conversation)”: essa conversa não veio neste turno.")
                continue
            }
            guard target.agent == agent.id, !target.isGeneral else {
                applied.refuse("Título em \(target.ref): só a sua conversa direta de assunto ganha título.")
                continue
            }
            guard target.title == nil else { continue }
            var title = Conversation.normalizedTitle(item.title)
            if title.count > Conversation.maxTitle {
                title = String(title.prefix(Conversation.maxTitle - 1)) + "…"
                applied.rejections.append(Rejection(text: "Título de \(target.ref) cortado em \(Conversation.maxTitle) caracteres.", isRefusal: false))
            }
            guard !title.isEmpty else { continue }
            if (try? await database.conversations.setTitle(title, of: target.id)) != nil {
                applied.touched.insert(target.id)
            } else {
                applied.refuse("O título de \(target.ref) não pôde ser gravado.")
            }
        }

        // Conversas novas
        for item in capped(output.newConversations, Self.turnConversations, "conversas novas", &applied) {
            let topic = item.topic.trimmingCharacters(in: .whitespacesAndNewlines)
            let text = clipped(item.text, for: "a conversa nova", &applied)
            let called = colleagues(item.with, of: agent.id, &applied)
            guard !topic.isEmpty, topic.count <= Conversation.maxTopic, !text.isEmpty else {
                applied.refuse("Conversa nova “\(topic.prefix(40))”: precisa de tema (até \(Conversation.maxTopic) caracteres) e de mensagem.")
                continue
            }
            guard !called.isEmpty else {
                applied.refuse("Conversa nova “\(topic)”: ninguém da equipe foi chamado.")
                continue
            }
            do {
                let created = try await database.conversations.create(
                    Conversation(kind: .team(topic: topic), openedBy: .agent(agent.id), createdAt: now())
                )
                try await post(text, by: .agent(agent.id), in: created, mentions: called, turn: turn)
                applied.touched.insert(created.id)
            } catch {
                applied.refuse("Conversa nova “\(topic)” não pôde ser gravada.")
            }
        }

        // Demandas novas
        for item in capped(output.newDemands, Self.turnDemands, "demandas novas", &applied) {
            var assignee: AgentID?
            let name = item.assignee.trimmingCharacters(in: .whitespacesAndNewlines)
            if !name.isEmpty, name != TurnOutput.nobody {
                if !agent.skills.contains(.coordinate) {
                    applied.refuse("Demanda “\(item.title.prefix(60))”: atribuir pede a habilidade Coordenar. Ela foi criada sem responsável.")
                } else if let found = self.agent(named: name) {
                    assignee = found.id
                } else {
                    applied.refuse("Demanda “\(item.title.prefix(60))”: não existe agente chamado “\(name)”. Ela foi criada sem responsável.")
                }
            }
            // A citação é a mensagem do WhatsApp que este turno mostrou com essa referência.
            var quote: DemandQuote?
            let reference = item.quote.trimmingCharacters(in: .whitespacesAndNewlines)
            if !reference.isEmpty {
                if let found = prompt.quotes[reference] {
                    quote = found
                } else {
                    applied.refuse("Demanda “\(item.title.prefix(60))”: a citação “\(reference.prefix(20))” não é de uma mensagem deste turno. Ela foi criada sem citação.")
                }
            }
            // A conversa de equipe deste turno que vira a da demanda: o assunto continua onde estava.
            var adopting: Conversation?
            let place = item.conversation.trimmingCharacters(in: .whitespacesAndNewlines)
            if !place.isEmpty {
                if let found = await conversation(place), found.isTeam, found.demandID == nil {
                    adopting = found
                } else {
                    applied.refuse(
                        "Demanda “\(item.title.prefix(60))”: “\(place.prefix(20))” não é uma conversa de equipe deste turno sem demanda. "
                            + "Ela foi criada com a conversa dela."
                    )
                }
            }
            let called = colleagues(item.with, of: agent.id, &applied)
            do {
                let (demand, created) = try await createDemand(
                    title: item.title, details: item.details, priority: item.priority, assignee: assignee,
                    by: .agent(agent.id), quote: quote, adopting: adopting, turn: turn
                )
                applied.created.append(demand)
                applied.touched.insert(created.id)
                // Quem vai trabalhar junto é chamado na conversa da demanda, e não numa conversa à parte.
                let others = called.filter { $0 != assignee }
                if !others.isEmpty {
                    let names = others.map { self.name(of: .agent($0)) }
                    let list = names.count == 1 ? names[0] : names.dropLast().joined(separator: ", ") + " e " + names[names.count - 1]
                    try await post(
                        "\(agent.planet) chamou \(list) para a \(demand.ref).", by: .system, in: created, mentions: others, turn: turn
                    )
                }
            } catch {
                applied.refuse("Demanda “\(item.title.prefix(60))”: \(Self.text(of: error))")
            }
        }

        // Mudanças de demanda
        for item in capped(output.demandUpdates, Self.turnDemandUpdates, "mudanças de demanda", &applied) {
            guard let target = await demand(item.demand) else {
                applied.refuse("Mudança em “\(item.demand)”: essa demanda não veio neste turno.")
                continue
            }
            var change = DemandChange(priority: item.priority, state: item.state)
            switch item.assignee {
            case .keep:
                break
            case .none:
                change.assignee = .none
            case .named(let name):
                guard let found = self.agent(named: name) else {
                    applied.refuse("Mudança em \(target.ref): não existe agente chamado “\(name)”.")
                    continue
                }
                change.assignee = .agent(found.id)
            }
            do {
                try await changeDemand(target, change, by: .agent(agent.id), turn: turn)
                applied.touched.insert(target.conversationID)
            } catch {
                applied.refuse("Mudança em \(target.ref): \(Self.text(of: error))")
            }
            // Comentar é livre, mesmo quando a mudança não valeu.
            let comment = clipped(item.comment, for: target.ref, &applied)
            if !comment.isEmpty, let place = try? await database.conversations.get(target.conversationID) {
                if place.state == .open, let message = try? await post(comment, by: .agent(agent.id), in: place, turn: turn) {
                    noteOutside(message, in: place, called: [])
                    applied.touched.insert(place.id)
                } else {
                    applied.refuse("Comentário em \(target.ref): a conversa está pausada, esperando o usuário.")
                }
            }
        }
        await wakeForOutside(outsideNotes)

        // Os PRs, um por liberação. As pastas de trabalho do turno sem pedido sobem os commits novos
        // para o PR que já está aberto.
        var requested: Set<UUID> = []
        for request in capped(output.pullRequests, CodeChange.maxParts, "pedidos de PR", &applied) {
            if let target = await demand(request.demand) {
                if let grant = await openPullRequest(request, for: target, of: agent, turn: turn, into: &applied) {
                    requested.insert(grant.id)
                }
            } else {
                applied.refuse("PR em “\(request.demand)”: essa demanda não veio neste turno.")
            }
        }
        for grant in prompt.grants where !requested.contains(grant.id) {
            await pushReview(of: grant, by: agent, turn: turn, into: &applied)
        }

        // Os vereditos de revisão: só de quem tem Revisar, e só da demanda que este turno pediu para revisar.
        for item in capped(output.reviews, Self.turnReviews, "revisões", &applied) {
            let name = PromptText.oneLine(item.demand, limit: 20)
            guard agent.skills.contains(.review) else {
                applied.refuse("Revisão de “\(name)”: você não tem a habilidade Revisar.")
                continue
            }
            guard let target = await demand(item.demand), prompt.reviews.contains(target.id) else {
                applied.refuse("Revisão de “\(name)”: este turno não pediu a revisão dessa demanda.")
                continue
            }
            await concludeReview(item, on: target, by: agent, turn: turn, into: &applied)
        }

        // Propostas
        for item in capped(output.proposals, Self.turnProposals, "propostas", &applied) {
            var proposal: Proposal
            let target: Conversation
            if case .code(let ref, let parts) = item.kind {
                // O cartão de código vai para a conversa da demanda, que pode ter nascido neste turno.
                let isNew = ref.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == TurnOutput.newDemand
                let wanted = isNew ? applied.created.first : await demand(ref)
                guard let wanted, let place = try? await database.conversations.get(wanted.conversationID) else {
                    applied.refuse(
                        isNew
                            ? "Proposta de código na demanda “nova”: este turno não criou demanda."
                            : "Proposta de código em “\(ref)”: essa demanda não veio neste turno."
                    )
                    continue
                }
                target = place
                proposal = await codeProposal(parts, for: wanted, in: place, by: agent)
            } else {
                guard let place = await conversation(item.conversation) else {
                    applied.refuse("Proposta em “\(item.conversation)”: essa conversa não veio neste turno.")
                    continue
                }
                target = place
                proposal = self.proposal(for: item.kind, in: place, by: agent)
            }
            proposal.recommendation = Proposal.recommendation(from: item.recommendation)
            do {
                try await add(proposal, turn: turn, fromOutside: prompt.fromOutside)
                applied.touched.insert(target.id)
                if proposal.state == .failed {
                    applied.rejections.append(Rejection(text: "Proposta “\(proposal.title)”: \(proposal.note ?? "não vale").", isRefusal: false))
                }
            } catch {
                applied.refuse("Proposta “\(proposal.title)” não pôde ser gravada.")
            }
        }

        // Os resumos das conversas longas, por último: nada acima regrava a conversa por cima deles.
        // Só vale o da conversa de que este turno mostrou as mensagens que saem; o resto fica só no registro.
        for item in capped(output.digests, Self.turnDigests, "resumos", &applied) {
            guard let target = await conversation(item.conversation), let covered = prompt.digests[target.id] else {
                applied.rejections.append(Rejection(
                    text: "Resumo de “\(PromptText.oneLine(item.conversation, limit: 20))”: este turno não pediu o resumo dessa conversa.",
                    isRefusal: false
                ))
                continue
            }
            if item.text.trimmingCharacters(in: .whitespacesAndNewlines).count > ConversationDigest.maxText {
                applied.rejections.append(Rejection(
                    text: "Resumo de \(target.ref) cortado em \(UsageMeter.grouped(ConversationDigest.maxText)) caracteres.", isRefusal: false
                ))
            }
            await storeDigest(item.text, covering: covered, of: target.id, by: .agent(agent.id))
        }

        // Aprendizados da equipe
        await record(output.lessons, of: agent, prompt: prompt, into: &applied)
        await markUsed(Set(prompt.lessons.values))

        // Memória
        if let memory = output.memory?.trimmingCharacters(in: .whitespacesAndNewlines) {
            if memory.count > Agent.maxMemory {
                applied.refuse("Memória com mais de \(Agent.maxMemory) caracteres: ficou a anterior.")
            } else if var current = agents.first(where: { $0.id == agent.id }), current.memory != memory {
                // A memória é do agente: gravá-la não sobe a versão da ficha, que é do usuário.
                current.memory = memory
                do {
                    try await database.agents.upsert(current)
                    if let index = agents.firstIndex(where: { $0.id == agent.id }) { agents[index] = current }
                } catch {
                    applied.refuse("A memória não pôde ser gravada.")
                }
            }
        }
    }
}
