import Foundation
import OrbitaCore

/// Uma ação proposta pelo Lume, guardada na conversa até o seu clique.
struct LumeProposal: Sendable {
    var card: LumeActionCard
    let action: LumeAction
    /// `editAgent`: o manifesto editado e a versão do agente em que ele se baseia. Se o agente
    /// mudar antes do clique, a edição é recusada em vez de apagar a mudança do meio.
    let edited: AgentManifest?
    let baseVersion: Int?
}

/// As ações do painel do Lume: conferidas em código quando o Lume propõe (o texto do cartão também
/// sai daqui, nunca do modelo) e executadas só no Confirmar, pelo mesmo `handle` das telas: as
/// regras de cada pedido valem igual.
extension RuntimeService {
    /// O que uma ação faz, ou por que ela não vale.
    enum LumeActionCheck {
        case valid(title: String, detail: String, isDestructive: Bool = false, destination: LumeDestination? = nil,
                   edited: AgentManifest? = nil, baseVersion: Int? = nil)
        case invalid(title: String, reason: String)
    }

    // MARK: Propor

    /// Os cartões das ações do turno, guardados na conversa. Ação que não vale vira um cartão
    /// "não deu" com o motivo: o Lume vê na próxima fala, e nada é consertado.
    func propose(_ turn: LumeAssistantTurn, in id: UUID) async -> [LumeActionCard] {
        var proposals: [LumeProposal] = []
        for action in turn.actions {
            let card: LumeActionCard
            var edited: AgentManifest?
            var baseVersion: Int?
            switch await check(action, draft: turn.draft) {
            case .valid(let title, let detail, let isDestructive, let destination, let manifest, let version):
                card = LumeActionCard(
                    kind: action.kind, title: title, detail: detail, isDestructive: isDestructive, destination: destination
                )
                edited = manifest
                baseVersion = version
            case .invalid(let title, let reason):
                card = LumeActionCard(kind: action.kind, title: title, detail: "", state: .failed, error: reason)
            }
            proposals.append(LumeProposal(card: card, action: action, edited: edited, baseVersion: baseVersion))
        }
        guard lumeConversations[id] != nil else { return [] }
        for proposal in proposals { lumeConversations[id]?.actions[proposal.card.id] = proposal }
        return proposals.map(\.card)
    }

    func check(_ action: LumeAction, draft: AgentManifestDraft?) async -> LumeActionCheck {
        switch action.kind {
        case .pauseAgent, .resumeAgent, .deleteAgent, .setAgentBudget, .editAgent:
            return checkAgent(action, draft: draft)
        case .connect, .disconnect, .pauseConnection, .resumeConnection:
            return checkConnection(action)
        case .approve, .decline:
            return await checkApproval(action)
        case .completeTask, .reopenTask, .renameTask, .moveTask, .regeneratePrompt, .openInClaudeCode:
            return await checkTask(action)
        case .createProject, .renameProject, .deleteProject:
            return await checkProject(action)
        case .setLumeBudget, .setLumeModel, .setRetention, .setTranscription, .disconnectWhatsApp:
            return await checkSetting(action)
        case .open:
            return checkOpen(action)
        }
    }

    private func checkAgent(_ action: LumeAction, draft: AgentManifestDraft?) -> LumeActionCheck {
        guard let agent = agents.first(where: { $0.id.rawValue == action.agent }) else {
            return .invalid(title: Self.fallbackTitle(action), reason: "Não existe um agente “\(action.agent)”.")
        }
        let name = agent.planet
        switch action.kind {
        case .pauseAgent:
            guard agent.isEnabled else { return .invalid(title: "Pausar \(name)", reason: "\(name) já está em eclipse.") }
            return .valid(title: "Pausar \(name)", detail: "Termina o que está fazendo e fica em eclipse até você retomar.")
        case .resumeAgent:
            guard !agent.isEnabled else { return .invalid(title: "Retomar \(name)", reason: "\(name) já está em órbita.") }
            return .valid(title: "Retomar \(name)", detail: "Volta a orbitar e a decidir.")
        case .deleteAgent:
            return .valid(
                title: "Excluir \(name)",
                detail: "Sai do sistema com as ligações dele. O log de decisões fica. Não dá para desfazer.",
                isDestructive: true
            )
        case .setAgentBudget:
            let title = "Limite de \(name): \(Self.number(action.number)) tokens por dia"
            let budget = Budget(maxTokensPerDay: action.number, maxCallsPerMinute: agent.budget.maxCallsPerMinute)
            if let problem = budget.problem { return .invalid(title: title, reason: problem) }
            guard budget != agent.budget else { return .invalid(title: title, reason: "Esse já é o limite de \(name).") }
            return .valid(title: title, detail: "Hoje o limite é \(Self.number(agent.budget.maxTokensPerDay)).")
        case .editAgent:
            guard let draft else { return .invalid(title: "Editar \(name)", reason: "O Lume não mandou o manifesto editado.") }
            let edited = Self.edited(agent, with: draft, now: now())
            let issues = validator.validate(edited, existing: agents, mode: .update)
            guard issues.isEmpty else {
                return .invalid(title: "Editar \(name)", reason: issues.map(\.message).joined(separator: " "))
            }
            let changed = ManifestField.allCases.filter(ManifestField.changed(from: agent, to: edited).contains)
            guard !changed.isEmpty else { return .invalid(title: "Editar \(name)", reason: "Nada muda no manifesto.") }
            var detail = "Muda " + changed.map { $0.label.lowercased() }.joined(separator: ", ") + "."
            if edited.autonomy != agent.autonomy {
                detail += " Autonomia: \(Self.autonomyText(agent.autonomy)) → \(Self.autonomyText(edited.autonomy))."
            }
            if edited.model != agent.model {
                let label = { (model: ModelRef) in ModelCatalog.label(of: model.model) ?? model.model }
                detail += " Modelo: \(label(agent.model)) → \(label(edited.model))."
            }
            if edited.planet != agent.planet { detail += " Passa a se chamar \(edited.planet)." }
            let acts = edited.autonomy == .act && agent.autonomy != .act
            if acts { detail += " Agindo, ele faz sem pedir você." }
            return .valid(title: "Editar \(name)", detail: detail, isDestructive: acts, edited: edited, baseVersion: agent.version)
        default:
            return .invalid(title: Self.fallbackTitle(action), reason: "Ação fora de agentes.")
        }
    }

    /// O manifesto do agente com o que o Lume mudou: id, estado, orçamento, widget e datas ficam
    /// os do agente; regra igual mantém o id, e as regras desligadas continuam como estão.
    static func edited(_ agent: AgentManifest, with draft: AgentManifestDraft, now: Date) -> AgentManifest {
        let rebuilt = draft.manifest(now: now, previous: agent)
        var edited = agent
        edited.planet = rebuilt.planet
        edited.planetMeaning = rebuilt.planetMeaning
        edited.planetSource = rebuilt.planetSource
        edited.role = rebuilt.role
        edited.summary = rebuilt.summary
        edited.orbit = rebuilt.orbit
        edited.trigger = rebuilt.trigger
        // A fonte que já existe fica como está (com a configuração dela); só a nova entra do rascunho.
        edited.sources = rebuilt.sources.map { new in agent.sources.first { $0.source == new.source } ?? new }
        edited.filters = rebuilt.filters
        edited.rules = rebuilt.rules + agent.rules.filter { !$0.isEnabled }
        edited.sensitivity = rebuilt.sensitivity
        edited.model = rebuilt.model
        edited.autonomy = rebuilt.autonomy
        edited.permissions = rebuilt.permissions
        edited.outputs = rebuilt.outputs
        edited.updatedAt = now
        return edited
    }

    private func checkConnection(_ action: LumeAction) -> LumeActionCheck {
        let from = emitter(action.agent)
        let fromName = emitterName(action.agent)
        let toAgent = agents.first { $0.id.rawValue == action.target }
        let toName = toAgent?.planet ?? action.target
        let pair = "\(fromName) → \(toName)"
        let title = switch action.kind {
        case .connect: "Ligar \(pair)"
        case .disconnect: "Desligar \(pair)"
        case .pauseConnection: "Pausar a ligação \(pair)"
        default: "Retomar a ligação \(pair)"
        }
        guard let from else { return .invalid(title: title, reason: "Não existe “\(action.agent)” para emitir.") }
        guard let toAgent else { return .invalid(title: title, reason: "Não existe um agente “\(action.target)”.") }
        let existing = trajectories.first { $0.from == from && $0.to == toAgent.id }
        switch action.kind {
        case .connect:
            guard let carries = PayloadKind(rawValue: action.carries) else {
                return .invalid(title: title, reason: "Falta o tipo que a ligação leva.")
            }
            let list = Self.connecting(trajectories, from: from, to: toAgent.id, carries: carries)
            if existing?.carries.contains(carries) == true {
                return .invalid(title: title, reason: "\(fromName) já manda \(Self.payloadText(carries)) para \(toName).")
            }
            guard TrajectoryRules(agents: agents).carries(from: from, to: toAgent.id).contains(carries) else {
                return .invalid(title: title, reason: "\(fromName) não manda \(Self.payloadText(carries)) que \(toName) receba.")
            }
            if let reason = TrajectoryRules(agents: agents).refusal(for: list, current: trajectories) {
                return .invalid(title: title, reason: reason)
            }
            return .valid(title: title, detail: "Leva \(Self.payloadText(carries)).")
        case .disconnect:
            guard existing != nil else { return .invalid(title: title, reason: "Não há ligação \(pair).") }
            return .valid(title: title, detail: "\(toName) para de receber o que \(fromName) manda por aqui.")
        case .pauseConnection:
            guard let existing else { return .invalid(title: title, reason: "Não há ligação \(pair).") }
            guard !existing.isPaused else { return .invalid(title: title, reason: "A ligação \(pair) já está pausada.") }
            return .valid(title: title, detail: "Nada passa por ela até você retomar.")
        default:
            guard let existing else { return .invalid(title: title, reason: "Não há ligação \(pair).") }
            guard existing.isPaused else { return .invalid(title: title, reason: "A ligação \(pair) não está pausada.") }
            return .valid(title: title, detail: "Volta a passar o que \(fromName) manda.")
        }
    }

    private func checkApproval(_ action: LumeAction) async -> LumeActionCheck {
        let verb = action.kind == .approve ? "Aprovar" : "Recusar"
        guard let id = UUID(uuidString: action.target),
              let approval = try? await database.approvals.get(id), approval.status == .pending else {
            return .invalid(title: "\(verb) um pedido", reason: "Esse pedido não existe ou já foi resolvido.")
        }
        let name = agents.first { $0.id == approval.agent }?.planet ?? approval.agent.rawValue
        return .valid(title: "\(verb) o pedido de \(name)", detail: Self.clip(approval.title, 160))
    }

    private func checkTask(_ action: LumeAction) async -> LumeActionCheck {
        guard let id = UUID(uuidString: action.target), let task = try? await database.tasks.get(id) else {
            return .invalid(title: Self.fallbackTitle(action), reason: "Essa tarefa não existe.")
        }
        let title = "“\(Self.clip(task.title, 60))”"
        switch action.kind {
        case .completeTask:
            guard task.status != .done else { return .invalid(title: "Concluir \(title)", reason: "A tarefa já está concluída.") }
            return .valid(title: "Concluir \(title)", detail: "Sai das abertas e vai para as concluídas.")
        case .reopenTask:
            guard task.status == .done else { return .invalid(title: "Reabrir \(title)", reason: "A tarefa não está concluída.") }
            return .valid(title: "Reabrir \(title)", detail: "Volta para as abertas.")
        case .renameTask:
            let name = action.text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !name.isEmpty, name != task.title else {
                return .invalid(title: "Renomear \(title)", reason: "Falta o título novo.")
            }
            return .valid(title: "Renomear \(title)", detail: "Passa a ser “\(Self.clip(name, 80))”.")
        case .moveTask:
            let projects = (try? await database.projects.all()) ?? []
            let target: Project?
            if action.text.isEmpty {
                target = nil
            } else if let id = UUID(uuidString: action.text), let project = projects.first(where: { $0.id == id }) {
                target = project
            } else {
                return .invalid(title: "Mover \(title)", reason: "Esse projeto não existe.")
            }
            guard target?.id != task.project else {
                return .invalid(title: "Mover \(title)", reason: "A tarefa já está \(target.map { "em \($0.name)" } ?? "na Caixa geral").")
            }
            return .valid(title: "Mover \(title) para \(target?.name ?? "a Caixa geral")", detail: "Muda só o lugar da tarefa.")
        case .regeneratePrompt:
            guard task.needsCode else { return .invalid(title: "Gerar o prompt de \(title)", reason: "Essa tarefa não pede código.") }
            return .valid(title: "Gerar de novo o prompt de \(title)", detail: "Chama o modelo do agente que escreve o prompt; a versão atual fica guardada.")
        default:
            guard task.prompt != nil else { return .invalid(title: "Abrir \(title) no Claude Code", reason: "A tarefa ainda não tem prompt.") }
            return .valid(title: "Abrir \(title) no Claude Code", detail: "Abre o Terminal com o prompt na pasta do projeto.")
        }
    }

    private func checkProject(_ action: LumeAction) async -> LumeActionCheck {
        let projects = (try? await database.projects.all()) ?? []
        let name = action.text.trimmingCharacters(in: .whitespacesAndNewlines)
        if action.kind == .createProject {
            let title = "Criar o projeto \(name)"
            guard !name.isEmpty else { return .invalid(title: "Criar um projeto", reason: "Falta o nome.") }
            guard !projects.contains(where: { $0.name.foldedForMatching == name.foldedForMatching }) else {
                return .invalid(title: title, reason: "Já existe um projeto chamado “\(name)”.")
            }
            return .valid(title: title, detail: "Em Tarefas, as tarefas dele ficam juntas.")
        }
        guard let id = UUID(uuidString: action.target), let project = projects.first(where: { $0.id == id }) else {
            return .invalid(title: Self.fallbackTitle(action), reason: "Esse projeto não existe.")
        }
        if action.kind == .renameProject {
            let title = "Renomear o projeto \(project.name)"
            guard !name.isEmpty, name != project.name else { return .invalid(title: title, reason: "Falta o nome novo.") }
            guard !projects.contains(where: { $0.id != id && $0.name.foldedForMatching == name.foldedForMatching }) else {
                return .invalid(title: title, reason: "Já existe um projeto chamado “\(name)”.")
            }
            return .valid(title: title, detail: "Passa a se chamar \(name).")
        }
        return .valid(
            title: "Excluir o projeto \(project.name)", detail: "As tarefas dele voltam para a Caixa geral.", isDestructive: true
        )
    }

    private func checkSetting(_ action: LumeAction) async -> LumeActionCheck {
        switch action.kind {
        case .setLumeBudget:
            let title = "Limite do Lume: \(Self.number(action.number)) tokens por dia"
            let budget = Budget(maxTokensPerDay: action.number, maxCallsPerMinute: lumeBudget.maxCallsPerMinute)
            if let problem = budget.problem { return .invalid(title: title, reason: problem) }
            guard budget != lumeBudget else { return .invalid(title: title, reason: "Esse já é o limite do Lume.") }
            return .valid(title: title, detail: "Hoje o limite é \(Self.number(lumeBudget.maxTokensPerDay)). Vale para esta conversa, o Lançar, nomes e testes.")
        case .setLumeModel:
            guard let entry = ModelCatalog.entries.first(where: { $0.model.model == action.text }) else {
                return .invalid(title: "Trocar o modelo da conversa", reason: "Esse modelo não está na lista do Órbita.")
            }
            let title = "Conversa do Lume no \(entry.label)"
            guard entry.model != lumeModel else { return .invalid(title: title, reason: "A conversa já usa o \(entry.label).") }
            return .valid(title: title, detail: "Vale a partir da próxima mensagem: \(entry.note).")
        case .setRetention:
            let title = "Guardar as mensagens por \(action.number) dias"
            guard PrivacySettings.retentionChoices.contains(action.number) else {
                let choices = PrivacySettings.retentionChoices.map(String.init).joined(separator: ", ")
                return .invalid(title: title, reason: "Os prazos possíveis são \(choices) dias.")
            }
            guard action.number != (await privacy()).retentionDays else {
                return .invalid(title: title, reason: "Esse já é o prazo.")
            }
            return .valid(title: title, detail: "As mais antigas saem na próxima limpeza.")
        case .setTranscription:
            let title = action.flag ? "Ligar a transcrição de áudio" : "Desligar a transcrição de áudio"
            guard action.flag != (await privacy()).transcribeAudio else {
                return .invalid(title: title, reason: "A transcrição já está \(action.flag ? "ligada" : "desligada").")
            }
            return .valid(
                title: title,
                detail: action.flag ? "Os áudios viram texto aqui no Mac, sem sair dele." : "Os áudios novos ficam sem texto."
            )
        default:
            guard whatsapp != nil else {
                return .invalid(title: "Desconectar o WhatsApp", reason: "O WhatsApp não está instalado neste Mac.")
            }
            return .valid(
                title: "Desconectar o WhatsApp",
                detail: "Os agentes param de receber mensagens até você conectar de novo pelo QR, em Fontes.",
                isDestructive: true
            )
        }
    }

    private func checkOpen(_ action: LumeAction) -> LumeActionCheck {
        let agent = agents.first { $0.id.rawValue == action.agent }
        if !action.agent.isEmpty, agent == nil {
            return .invalid(title: "Abrir uma tela", reason: "Não existe um agente “\(action.agent)”.")
        }
        switch action.target {
        case "sistema": return .valid(title: "Abrir o Sistema", detail: "", destination: .sistema)
        case "fluxo": return .valid(title: "Abrir o Fluxo", detail: "", destination: .fluxo)
        case "aguardando": return .valid(title: "Abrir Aguardando você", detail: "", destination: .aguardando)
        case "fontes": return .valid(title: "Abrir Fontes", detail: "", destination: .fontes)
        case "modelos": return .valid(title: "Abrir Modelos", detail: "", destination: .modelos)
        case "tarefas":
            if action.text.isEmpty { return .valid(title: "Abrir Tarefas", detail: "", destination: .tarefas(nil)) }
            guard let id = UUID(uuidString: action.text) else {
                return .invalid(title: "Abrir a tarefa", reason: "Essa tarefa não existe.")
            }
            return .valid(title: "Abrir a tarefa em Tarefas", detail: "", destination: .tarefas(id))
        case "log":
            let title = agent.map { "Abrir o log de \($0.planet)" } ?? "Abrir o log de decisões"
            return .valid(title: title, detail: "", destination: .log(agent?.id))
        case "config":
            guard let agent else { return .invalid(title: "Abrir a configuração", reason: "Falta o agente.") }
            return .valid(title: "Abrir a configuração de \(agent.planet)", detail: "", destination: .config(agent.id))
        default:
            return .invalid(title: "Abrir uma tela", reason: "O Órbita não tem a tela “\(action.target)”.")
        }
    }

    // MARK: Confirmar

    /// O clique no cartão. Confirmar executa o pedido de verdade com o estado de agora; o que
    /// aconteceu entra na conversa, para o Lume saber na próxima fala.
    func resolveLumeAction(_ actionID: UUID, in id: UUID, approve: Bool) async -> RuntimeResponse {
        guard let conversation = lumeConversations[id], conversation.kind == .assistant else {
            return .failure(message: Self.lumeLost)
        }
        guard let proposal = conversation.actions[actionID] else { return .failure(message: "Esse cartão não existe mais.") }
        guard proposal.card.state == .pending else { return .failure(message: "Esse cartão já foi resolvido.") }
        guard approve else {
            settle(actionID, in: id, state: .declined, error: nil, note: "Recusei: \(proposal.card.title).")
            return .ok
        }
        // Marca antes de esperar: um segundo clique no mesmo cartão não executa duas vezes.
        lumeConversations[id]?.actions[actionID]?.card.state = .done
        let response = proposal.action.kind == .open ? .ok : await execute(proposal)
        switch response {
        case .failure(let message):
            settle(actionID, in: id, state: .failed, error: message, note: "Confirmei: \(proposal.card.title). Não deu: \(message)")
            return response
        case .invalid(let issues):
            let message = issues.map(\.message).joined(separator: " ")
            settle(actionID, in: id, state: .failed, error: message, note: "Confirmei: \(proposal.card.title). Não deu: \(message)")
            return .failure(message: message)
        default:
            settle(actionID, in: id, state: .done, error: nil, note: "Confirmei: \(proposal.card.title). Feito.")
            return .ok
        }
    }

    private func settle(_ actionID: UUID, in id: UUID, state: LumeActionCard.State, error: String?, note: String) {
        guard var conversation = lumeConversations[id] else { return }
        conversation.actions[actionID]?.card.state = state
        conversation.actions[actionID]?.card.error = error
        conversation.lines.append(.init(role: .user, text: note))
        conversation.lines = Array(conversation.lines.suffix(LumeLimits.storedLines))
        conversation.lastActive = now()
        lumeConversations[id] = conversation
    }

    /// O pedido de cada ação, montado com o estado de agora e mandado por `handle`.
    private func execute(_ proposal: LumeProposal) async -> RuntimeResponse {
        let action = proposal.action
        let agent = agents.first { $0.id.rawValue == action.agent }
        switch action.kind {
        case .pauseAgent, .resumeAgent:
            guard let agent else { return .failure(message: "Esse agente não existe mais.") }
            return await handle(.setEnabled(agent.id, action.kind == .resumeAgent))
        case .deleteAgent:
            guard let agent else { return .failure(message: "Esse agente não existe mais.") }
            return await handle(.deleteAgent(agent.id))
        case .setAgentBudget:
            guard var agent else { return .failure(message: "Esse agente não existe mais.") }
            agent.budget.maxTokensPerDay = action.number
            return await handle(.upsertManifest(agent))
        case .editAgent:
            guard let agent, let edited = proposal.edited else { return .failure(message: "Esse agente não existe mais.") }
            guard agent.version == proposal.baseVersion else {
                return .failure(message: "\(agent.planet) mudou depois da proposta. Peça a edição de novo.")
            }
            var manifest = edited
            manifest.isEnabled = agent.isEnabled
            manifest.budget = agent.budget
            return await handle(.upsertManifest(manifest))
        case .connect, .disconnect, .pauseConnection, .resumeConnection:
            guard let from = emitter(action.agent), let to = agents.first(where: { $0.id.rawValue == action.target })?.id else {
                return .failure(message: "Um dos lados da ligação não existe mais.")
            }
            var list = trajectories
            switch action.kind {
            case .connect:
                guard let carries = PayloadKind(rawValue: action.carries) else { return .failure(message: "Falta o tipo.") }
                list = Self.connecting(list, from: from, to: to, carries: carries)
            case .disconnect:
                list.removeAll { $0.from == from && $0.to == to }
                guard list.count < trajectories.count else { return .failure(message: "Essa ligação não existe mais.") }
            default:
                guard let index = list.firstIndex(where: { $0.from == from && $0.to == to }) else {
                    return .failure(message: "Essa ligação não existe mais.")
                }
                list[index].isPaused = action.kind == .pauseConnection
            }
            return await handle(.setTrajectories(list))
        case .approve, .decline:
            guard let id = UUID(uuidString: action.target) else { return .failure(message: "Esse pedido não existe.") }
            return await handle(.resolveApproval(id, approve: action.kind == .approve))
        case .completeTask, .reopenTask, .renameTask, .moveTask:
            guard let id = UUID(uuidString: action.target), var task = try? await database.tasks.get(id) else {
                return .failure(message: "Essa tarefa não existe mais.")
            }
            switch action.kind {
            case .completeTask: task.status = .done
            case .reopenTask: task.status = .open
            case .renameTask: task.title = action.text.trimmingCharacters(in: .whitespacesAndNewlines)
            default: task.project = action.text.isEmpty ? nil : UUID(uuidString: action.text)
            }
            return await handle(.updateTask(task))
        case .regeneratePrompt, .openInClaudeCode:
            guard let id = UUID(uuidString: action.target) else { return .failure(message: "Essa tarefa não existe mais.") }
            return await handle(action.kind == .regeneratePrompt ? .regeneratePrompt(task: id) : .openInClaudeCode(task: id))
        case .createProject:
            return await handle(.upsertProject(Project(name: action.text)))
        case .renameProject, .deleteProject:
            guard let id = UUID(uuidString: action.target) else { return .failure(message: "Esse projeto não existe mais.") }
            guard action.kind == .renameProject else { return await handle(.deleteProject(id)) }
            guard var project = ((try? await database.projects.all()) ?? []).first(where: { $0.id == id }) else {
                return .failure(message: "Esse projeto não existe mais.")
            }
            project.name = action.text
            return await handle(.upsertProject(project))
        case .setLumeBudget:
            return await handle(.setLumeBudget(Budget(maxTokensPerDay: action.number, maxCallsPerMinute: lumeBudget.maxCallsPerMinute)))
        case .setLumeModel:
            guard let entry = ModelCatalog.entries.first(where: { $0.model.model == action.text }) else {
                return .failure(message: "Esse modelo não está na lista do Órbita.")
            }
            return await handle(.setLumeModel(entry.model))
        case .setRetention, .setTranscription:
            var settings = await privacy()
            if action.kind == .setRetention { settings.retentionDays = action.number } else { settings.transcribeAudio = action.flag }
            return await handle(.setPrivacy(settings))
        case .disconnectWhatsApp:
            return await handle(.whatsappDisconnect)
        case .open:
            return .ok
        }
    }

    // MARK: Apoio

    /// A lista com a ligação nova, ou com o tipo a mais numa ligação que já existe.
    static func connecting(_ list: [Trajectory], from: EmitterID, to: AgentID, carries: PayloadKind) -> [Trajectory] {
        var list = list
        if let index = list.firstIndex(where: { $0.from == from && $0.to == to }) {
            list[index].carries.insert(carries)
        } else {
            list.append(Trajectory(from: from, to: to, carries: [carries]))
        }
        return list
    }

    /// Quem emite numa ligação: um agente pelo id ou uma fonte ("whatsapp", "claude-code").
    func emitter(_ text: String) -> EmitterID? {
        if let agent = agents.first(where: { $0.id.rawValue == text }) { return .agent(agent.id) }
        let source = SourceID(text)
        return source == .whatsapp || source == .claudeCode ? .source(source) : nil
    }

    func emitterName(_ text: String) -> String {
        if let agent = agents.first(where: { $0.id.rawValue == text }) { return agent.planet }
        switch SourceID(text) {
        case .whatsapp: return "WhatsApp"
        case .claudeCode: return "Claude Code"
        default: return text
        }
    }

    static func fallbackTitle(_ action: LumeAction) -> String {
        switch action.kind {
        case .pauseAgent: "Pausar um agente"
        case .resumeAgent: "Retomar um agente"
        case .editAgent: "Editar um agente"
        case .deleteAgent: "Excluir um agente"
        case .setAgentBudget: "Mudar o limite de um agente"
        case .connect: "Ligar dois agentes"
        case .disconnect: "Desligar uma ligação"
        case .pauseConnection: "Pausar uma ligação"
        case .resumeConnection: "Retomar uma ligação"
        case .approve: "Aprovar um pedido"
        case .decline: "Recusar um pedido"
        case .completeTask: "Concluir uma tarefa"
        case .reopenTask: "Reabrir uma tarefa"
        case .renameTask: "Renomear uma tarefa"
        case .moveTask: "Mover uma tarefa"
        case .regeneratePrompt: "Gerar de novo um prompt"
        case .openInClaudeCode: "Abrir uma tarefa no Claude Code"
        case .createProject: "Criar um projeto"
        case .renameProject: "Renomear um projeto"
        case .deleteProject: "Excluir um projeto"
        case .setLumeBudget: "Mudar o limite do Lume"
        case .setLumeModel: "Trocar o modelo da conversa"
        case .setRetention: "Mudar o prazo das mensagens"
        case .setTranscription: "Mudar a transcrição de áudio"
        case .disconnectWhatsApp: "Desconectar o WhatsApp"
        case .open: "Abrir uma tela"
        }
    }

    static func autonomyText(_ autonomy: Autonomy) -> String {
        switch autonomy {
        case .observe: "Observar"
        case .suggest: "Sugerir"
        case .act: "Agir"
        }
    }

    static func payloadText(_ kind: PayloadKind) -> String {
        switch kind {
        case .message: "mensagens"
        case .task: "tarefas"
        case .alert: "avisos"
        case .metric: "métricas"
        case .summary: "resumos"
        case .codePrompt: "prompts de código"
        case .tick: "tiques"
        }
    }

    static func number(_ value: Int) -> String {
        value.formatted(.number.locale(Locale(identifier: "pt_BR")))
    }

    static func clip(_ text: String, _ limit: Int) -> String {
        let flat = text.split(whereSeparator: \.isNewline).joined(separator: " ")
        return flat.count > limit ? String(flat.prefix(limit)) + "…" : flat
    }
}
