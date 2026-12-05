import Foundation
import OrbitaCore
import OrbitaDesign

/// Runtime de mentira, em memória, com o sistema desenhado em `Orbital.dc.html`.
/// Serve às prévias, aos testes dos modelos de tela e ao modo `--demo` (comparar com o design).
/// Atende o que as telas das fases 1 e 2 usam; nada aqui chega perto do Helper de verdade.
actor DemoRuntimeClient: RuntimeClient {
    private var agents: [AgentManifest]
    private var trajectories: [Trajectory]
    private var approvals: [ApprovalRequest]
    private var decisions: [Decision]
    /// Lançados nesta demonstração: seguem `● NOVO`, porque aqui ninguém decide nada.
    private var launched: Set<AgentID> = []
    private var keys: Set<ProviderID>
    private var whatsapp: WhatsAppStatus
    private let chats: [ChatSummary]
    private let messages: [DemoSystem.Preview]
    private var projects: [Project]
    private var privacy: PrivacySettings
    private let transcription: TranscriptionStatus
    private var tasks: [TaskItem]
    private var log: [DecisionDetail]
    /// A tarefa que cada decisão de quem organiza recebeu, pelo id do evento de entrada: é de onde
    /// "Não era duplicata" traz a tarefa de volta (no Helper, o evento guardado).
    private let received: [UUID: TaskDraft]
    private let proposal: String?
    private let flow: DemoSystem.FlowActivitySample
    /// Consumo de hoje por conta.
    private let usage: [AgentID: DemoSystem.UsageSample]
    /// A fonte Claude Code de mentira (fase 7): os números não mudam sozinhos.
    private var plan: PlanUsageState
    /// Por onde as chamadas da Anthropic sairiam (fase 8) e o Claude Code do Mac de mentira.
    private var access: AnthropicAccess
    private var claudeCode: ClaudeCodeStatus
    /// O "Helper" já leu o Claude Code: com a chave escolhida, só ao trocar ou em "Verificar de novo".
    private var hasReadClaudeCode: Bool
    /// "Entrar no Claude Code" abriu o Terminal: a próxima leitura acha o login feito.
    private var loginOpened = false
    private var subscribers: [UUID: AsyncStream<RuntimeUpdate>.Continuation] = [:]
    /// Conversas com o Lume roteirizado: quantas mensagens cada uma já recebeu e o rascunho dela.
    private var lumeTurns: [UUID: Int] = [:]
    /// O texto de cada versão guardada do prompt, por tarefa (as 10 últimas).
    private var promptHistory: [UUID: [Int: CodePrompt]] = [:]
    private var lumeDrafts: [UUID: AgentManifest] = [:]
    /// Painel do Lume: os cartões propostos, pelo id, e de qual agente cada um fala.
    private var lumeCards: [UUID: (card: LumeActionCard, agent: AgentID?)] = [:]
    /// Painel do Lume: as conversas que estão criando um agente (seguem o roteiro do Lançar).
    private var lumeCreating: Set<UUID> = []
    private var lumeModel = ModelCatalog.lumeConversation
    /// O chat de cada agente, roteirizado: conversa e, quando o pedido fala de regra, instrução ou
    /// autonomia, propõe um cartão de mudança.
    private var agentChats: [AgentID: AgentChatState] = [:]
    /// Rascunhos cuja prévia "já foi calculada" (o cache do Helper, de mentira).
    private var previewed: Set<PreviewKey> = []

    private struct PreviewKey: Hashable {
        let agent: AgentID
        let rules: [Rule]
        let sensitivity: Sensitivity
        let model: ModelRef

        init(_ manifest: AgentManifest) {
            agent = manifest.id
            rules = manifest.rules
            sensitivity = manifest.sensitivity
            model = manifest.model
        }
    }
    private let lumeDelay: Duration

    init(sample: DemoSystem = .design, lumeDelay: Duration = .milliseconds(350)) {
        self.lumeDelay = lumeDelay
        agents = sample.agents
        trajectories = sample.trajectories
        approvals = sample.approvals
        decisions = sample.decisions
        keys = sample.keys
        whatsapp = sample.whatsapp
        chats = sample.chats
        messages = sample.preview
        // A demonstração abre com a prévia das regras gravadas já feita, como na imagem do design.
        previewed = sample.previewCached ? Set(sample.agents.map(PreviewKey.init)) : []
        projects = sample.projects
        privacy = sample.privacy
        transcription = sample.transcription
        tasks = sample.tasks
        log = sample.log
        received = sample.received
        proposal = sample.proposal
        flow = sample.flow
        usage = sample.usage
        plan = sample.plan
        access = sample.anthropicAccess
        claudeCode = sample.claudeCode
        hasReadClaudeCode = sample.anthropicAccess == .claudeCode
    }

    func subscribe() -> AsyncStream<RuntimeUpdate> {
        let id = UUID()
        let (stream, continuation) = AsyncStream.makeStream(of: RuntimeUpdate.self)
        subscribers[id] = continuation
        continuation.onTermination = { [weak self] _ in Task { await self?.remove(id) } }
        return stream
    }

    func send(_ request: RuntimeRequest) -> RuntimeResponse {
        switch request {
        case .snapshot:
            return .snapshot(snapshot)

        case .setEnabled(let id, let isEnabled):
            guard let index = agents.firstIndex(where: { $0.id == id }) else {
                return .failure(message: "Esse agente não existe.")
            }
            agents[index].isEnabled = isEnabled
            broadcast()
            return .ok

        case .upsertManifest(var manifest):
            // Como o Helper: o Lume fica de fora e as ligações acompanham
            // o que o agente recebe e produz, recusadas antes de gravar (fase 9).
            guard manifest.id != .lume else {
                return .failure(message: "O manifesto do Lume não é editável pela interface.")
            }
            let issues = ManifestValidator().validate(manifest, existing: agents)
            guard issues.isEmpty else { return .invalid(issues) }
            guard let index = agents.firstIndex(where: { $0.id == manifest.id }) else {
                manifest.isNative = false
                agents.append(manifest)
                broadcast()
                return .ok
            }
            let current = agents[index]
            let rules = TrajectoryRules(agents: agents.map { $0.id == manifest.id ? manifest : $0 })
            let linked = rules.reconcile(trajectories, changing: current)
            if linked != trajectories, let reason = rules.refusal(for: linked, current: trajectories) {
                return .failure(message: reason)
            }
            manifest.isNative = current.isNative
            manifest.createdAt = current.createdAt
            manifest.version = current.version + 1
            manifest.updatedAt = Date()
            agents[index] = manifest
            trajectories = linked
            broadcast()
            return .ok

        case .originalInstructions(var manifest):
            manifest.isNative = agents.first { $0.id == manifest.id }?.isNative ?? false
            return .instructions(DemoSystem.originalInstructions(for: manifest))

        case .decisions(let query):
            let wanted = query.agents.map(Set.init)
            return .decisions(Array(decisions.filter { wanted?.contains($0.agent) ?? true }.prefix(query.limit)))

        case .resolveApproval(let id, _):
            guard approvals.contains(where: { $0.id == id }) else {
                return .failure(message: "Esse pedido não existe ou já foi resolvido.")
            }
            approvals.removeAll { $0.id == id }
            broadcast()
            return .ok

        case .providerStatus:
            return .providers(providerStatuses)

        case .setProviderKey(let provider, let key):
            guard provider == .anthropic else {
                return .failure(message: "Esse provedor ainda não está disponível nesta versão.")
            }
            if key == nil { keys.remove(provider) } else { keys.insert(provider) }
            return .ok

        case .whatsappStatus:
            return .whatsapp(whatsapp)

        case .whatsappConnect:
            // O pareamento de mentira para no código: não há celular do outro lado.
            if whatsapp.state != .connected {
                whatsapp = WhatsAppStatus(state: .waitingForQR, qrCode: "2@demonstracao-orbita,sem-celular-do-outro-lado,AAAA")
                send(.whatsapp(whatsapp))
            }
            return .whatsapp(whatsapp)

        case .whatsappDisconnect:
            whatsapp = WhatsAppStatus(state: .disconnected)
            send(.whatsapp(whatsapp))
            return .whatsapp(whatsapp)

        case .listChats(let query):
            guard whatsapp.state == .connected else { return .failure(message: "O WhatsApp não está conectado.") }
            let needle = query?.foldedForMatching ?? ""
            return .chats(chats.filter { needle.isEmpty || $0.name.foldedForMatching.contains(needle) })

        case .projects:
            return .projects(projects)

        case .upsertProject(let project):
            if let index = projects.firstIndex(where: { $0.id == project.id }) {
                projects[index] = project
            } else {
                projects.append(project)
            }
            send(.projectsChanged(projects))
            return .ok

        case .deleteProject(let id):
            projects.removeAll { $0.id == id }
            for index in tasks.indices where tasks[index].project == id {
                tasks[index].project = nil
                send(.taskChanged(tasks[index]))
            }
            send(.projectsChanged(projects))
            return .ok

        case .privacy:
            return .privacy(privacy)

        case .setPrivacy(let settings):
            if settings.transcribeAudio, transcription.state != .ready {
                return .failure(message: transcription.reason ?? "A transcrição não pôde ser ligada.")
            }
            privacy = settings
            return .privacy(privacy)

        case .transcription:
            return .transcription(transcription)

        case .previewRules(let draft, let refresh):
            guard whatsapp.state == .connected else { return .preview(PreviewResult(items: [])) }
            let heard = messages.filter { preview in
                preview.item.message.map { Self.listens(draft.filters, to: $0) } ?? false
            }
            // Como no Helper: o que decide (regras, sensibilidade, modelo) é a chave do cache. Mudar
            // só o filtro aproveita o que já foi decidido; mudar uma regra deixa tudo sem prévia até
            // o botão "Atualizar prévia".
            let key = PreviewKey(draft)
            if refresh { previewed.insert(key) }
            guard previewed.contains(key) else { return .preview(PreviewResult(items: [], pending: heard.count)) }
            return .preview(PreviewResult(items: heard.map { $0.decided(by: draft) }))

        case .tasks(let query):
            return .tasks(tasks.filter { task in
                (query.status?.contains(task.status) ?? true) && (query.needsCode.map { $0 == task.needsCode } ?? true)
                    && (query.project.map { $0 == task.project } ?? true)
            })

        case .updateTask(let task):
            guard let index = tasks.firstIndex(where: { $0.id == task.id }) else {
                return .failure(message: "Essa tarefa não existe.")
            }
            var changed = task
            // Como o runtime: a tela só conclui e reabre; reabrir com prompt volta a "prompt pronto".
            let stored = tasks[index]
            if task.status != stored.status {
                changed.status = switch task.status {
                case .done: .done
                case .open where stored.status == .done: stored.prompt == nil ? .open : .promptReady
                default: stored.status
                }
            }
            changed.completedAt = changed.status == .done ? (stored.completedAt ?? Date()) : nil
            // Como o runtime: o texto editado sobe a versão; lacunas e contexto não mudam pela tela.
            if var prompt = tasks[index].prompt {
                _ = history(of: task.id, current: prompt)
                if let edited = task.prompt {
                    if edited.markdown != prompt.markdown { prompt.markdown = edited.markdown; prompt.version += 1 }
                    prompt.startInPlanMode = edited.startInPlanMode
                }
                changed.prompt = prompt
                remember(prompt, of: task.id)
            }
            tasks[index] = changed
            send(.taskChanged(changed))
            return .ok

        case .answerGap(let taskID, let gapID, let answer):
            guard let index = tasks.firstIndex(where: { $0.id == taskID }), var prompt = tasks[index].prompt,
                  let gap = prompt.gaps.firstIndex(where: { $0.id == gapID }), prompt.gaps[gap].answer == nil else {
                return .failure(message: "Essa lacuna não existe ou já foi respondida.")
            }
            _ = history(of: taskID, current: prompt)
            prompt.markdown = prompt.markdown.replacingOccurrences(of: prompt.gaps[gap].placeholder, with: answer)
            prompt.gaps[gap].answer = answer
            prompt.version += 1
            remember(prompt, of: taskID)
            tasks[index].prompt = prompt
            send(.taskChanged(tasks[index]))
            return .ok

        case .regeneratePrompt(let taskID):
            guard let index = tasks.firstIndex(where: { $0.id == taskID }) else {
                return .failure(message: "Essa tarefa não existe.")
            }
            tasks[index].status = .generatingPrompt
            send(.taskChanged(tasks[index]))
            return .ok

        case .promptVersions(let taskID):
            guard let current = tasks.first(where: { $0.id == taskID })?.prompt else { return .promptVersions([]) }
            let kept = history(of: taskID, current: current)
            return .promptVersions(kept.keys.sorted(by: >).map { version in
                PromptVersion(version: version, savedAt: Date().addingTimeInterval(Double(version - current.version) * 5_400))
            })

        case .restorePrompt(let taskID, let version, let draft):
            // As mesmas recusas do Helper, na mesma ordem.
            guard let index = tasks.firstIndex(where: { $0.id == taskID }), let current = tasks[index].prompt else {
                return .failure(message: "Essa tarefa não tem prompt.")
            }
            guard tasks[index].status != .generatingPrompt else {
                return .failure(message: "O prompt está sendo gerado de novo. Restaure quando ele chegar.")
            }
            guard tasks[index].status != .done else {
                return .failure(message: "Tarefa concluída não muda de prompt. Reabra a tarefa para restaurar.")
            }
            guard version != current.version else { return .failure(message: "A versão \(version) já é a atual.") }
            guard var restored = history(of: taskID, current: current)[version] else {
                return .failure(message: "A versão \(version) não está mais guardada: ficam as \(PromptVersion.kept) últimas.")
            }
            var latest = current
            if let draft, draft != current.markdown {
                latest.markdown = draft
                latest.version += 1
                remember(latest, of: taskID)
            }
            restored.version = latest.version + 1
            restored.startInPlanMode = current.startInPlanMode
            remember(restored, of: taskID)
            tasks[index].prompt = restored
            send(.taskChanged(tasks[index]))
            return .ok

        case .openInClaudeCode(let taskID):
            guard let index = tasks.firstIndex(where: { $0.id == taskID }), tasks[index].prompt != nil else {
                return .failure(message: "Essa tarefa ainda não tem prompt.")
            }
            guard projects.first(where: { $0.id == tasks[index].project })?.repositoryPath != nil else {
                return .failure(message: "Configure o repositório do projeto para abrir no Claude Code.")
            }
            // Na demonstração nada abre: só o andamento muda.
            tasks[index].status = .inProgress
            send(.taskChanged(tasks[index]))
            return .ok

        case .decisionLog(let query):
            return .decisionLog(Array(log.map(\.entry).filter { Self.matches($0, query) }.prefix(query.limit)))

        case .decisionDetail(let id):
            guard let detail = log.first(where: { $0.entry.id == id }) else {
                return .failure(message: "Essa decisão não existe.")
            }
            return .decisionDetail(DecisionDetail(
                entry: detail.entry, context: detail.context, outputs: detail.outputs, rules: detail.rules,
                mode: mode(of: detail.entry.decision)
            ))

        case .proposeRule(let correction):
            guard let index = log.firstIndex(where: { $0.entry.id == correction.decision }) else {
                return .failure(message: "Essa decisão não existe.")
            }
            let decision = log[index].entry.decision
            guard agents.contains(where: { $0.id == decision.agent }) else {
                return .failure(message: "O agente dessa decisão não existe mais: não há onde guardar a regra.")
            }
            let mode = mode(of: decision)
            // As recusas do Helper, na mesma ordem: o que o `correct` recusaria não vira proposta.
            guard mode != .confirmOnly else {
                return .failure(message: "Esta decisão só aceita “Estava certo”. Prompt se refaz pelo “Gerar de novo” da tarefa; mover ou mesclar tarefas se decide em “Aguardando você”.")
            }
            guard correction.contradicts(decision) else {
                return .failure(message: "Sem correção não há regra a propor.")
            }
            if mode == .project, correction.expected != decision.verdict || correction.taskOverride == nil {
                return .failure(message: "Para esta decisão a correção é “Projeto errado”: escolha o projeto certo.")
            }
            if mode == .duplicate, correction.expected != .task {
                return .failure(message: "Para esta decisão a correção é “Não era duplicata”.")
            }
            // A proposta pronta da demonstração fala de mensagens: só serve à correção de veredito.
            let reason = correction.reason?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            guard let text = reason.isEmpty ? (mode == .verdict ? proposal : nil) : reason else {
                return .failure(message: "Não deu para propor uma regra agora. Escreva o motivo da correção para ele virar a regra.")
            }
            guard mode == .verdict else {
                return .ruleProposal(RuleProposal(rule: Rule(kind: .condition, text: text, origin: .correction(decision.id)), similar: []))
            }
            let similar = log.map(\.entry).filter {
                $0.id != decision.id && $0.decision.agent == decision.agent && $0.decision.verdict == decision.verdict
                    && !$0.isCorrected && $0.message?.chat == log[index].entry.message?.chat
            }
            return .ruleProposal(RuleProposal(
                rule: Rule(kind: correction.expected == .ignored ? .ignore : .create, text: text, origin: .correction(decision.id)),
                similar: similar.map(\.id)
            ))

        case .correct(let correction, let rule):
            guard let index = log.firstIndex(where: { $0.entry.id == correction.decision }) else {
                return .failure(message: "Essa decisão não existe.")
            }
            let old = log[index]
            let mode = mode(of: old.entry.decision)
            guard old.entry.correction == nil else { return .failure(message: "Essa decisão já foi corrigida.") }
            if mode == .verdict, (correction.expected == .task || correction.expected == .needsApproval), correction.taskOverride?.title.isEmpty ?? true {
                return .failure(message: "Diga o título da tarefa.")
            }
            // Decisão sobre tarefa: as mesmas recusas do Helper, antes de gravar qualquer coisa.
            let confirms = !correction.contradicts(old.entry.decision)
            var moved: (index: Int, project: Project?)?
            var restored: TaskItem?
            if mode != .verdict, !confirms {
                switch mode {
                case .project:
                    guard let wanted = correction.taskOverride, correction.expected == old.entry.decision.verdict else {
                        return .failure(message: "Para esta decisão a correção é “Projeto errado”: escolha o projeto certo.")
                    }
                    // A tarefa tem o id do evento que a criou, e esse evento é a entrada da decisão.
                    guard let task = tasks.firstIndex(where: { $0.id == old.entry.decision.input }) else {
                        return .failure(message: "A tarefa dessa decisão não existe mais.")
                    }
                    var target: Project?
                    if let name = wanted.projectHint?.foldedForMatching, !name.isEmpty {
                        guard let found = projects.first(where: { $0.name.foldedForMatching == name }) else {
                            return .failure(message: "Esse projeto não existe mais. Escolha outro.")
                        }
                        target = found
                    }
                    guard tasks[task].project != target?.id else {
                        return .failure(message: target.map { "A tarefa já está em “\($0.name)”." } ?? "A tarefa já está na Caixa geral.")
                    }
                    moved = (task, target)
                case .duplicate:
                    guard correction.expected == .task else {
                        return .failure(message: "Para esta decisão a correção é “Não era duplicata”.")
                    }
                    guard let draft = received[old.entry.decision.input] else {
                        return .failure(message: "O pedido que criou essa tarefa não está mais guardado.")
                    }
                    // A tarefa volta com o id do evento que a criou; se ainda existe, nada muda.
                    if !tasks.contains(where: { $0.id == old.entry.decision.input }) {
                        restored = TaskItem(
                            id: old.entry.decision.input, title: draft.title,
                            project: projects.first { $0.name.foldedForMatching == draft.projectHint?.foldedForMatching }?.id,
                            due: draft.due, urgency: draft.urgency, needsCode: draft.needsCode,
                            origin: TaskOrigin(agents: [old.entry.decision.agent], messageIDs: draft.sourceMessageIDs),
                            correlationID: old.entry.decision.correlationID
                        )
                    }
                default:
                    return .failure(message: "Esta decisão só aceita “Estava certo”. Prompt se refaz pelo “Gerar de novo” da tarefa; mover ou mesclar tarefas se decide em “Aguardando você”.")
                }
            }
            if rule != nil, !agents.contains(where: { $0.id == old.entry.decision.agent }) {
                return .failure(message: "O agente dessa decisão não existe mais: não há onde guardar a regra.")
            }
            // De quem organiza a regra é sempre condição, venha da tela o tipo que vier.
            let rule = rule.map { mode == .verdict ? $0 : Rule(id: $0.id, kind: .condition, text: $0.text, origin: $0.origin) }
            let stored = Correction(
                id: correction.id, decision: correction.decision, expected: correction.expected,
                taskOverride: correction.taskOverride, reason: correction.reason, createdRule: rule?.id,
                reprocessSimilar: correction.reprocessSimilar, createdAt: Date()
            )
            log[index] = DecisionDetail(
                entry: DecisionEntry(decision: old.entry.decision, message: old.entry.message, correction: stored),
                context: old.context, outputs: old.outputs, rules: old.rules
            )
            if let rule, let agent = agents.firstIndex(where: { $0.id == old.entry.decision.agent }) {
                agents[agent].rules.append(rule)
                broadcast()
            }
            if let moved {
                // "Projeto errado": a tarefa da decisão muda de projeto, sem criar outra.
                tasks[moved.index].project = moved.project?.id
                send(.taskChanged(tasks[moved.index]))
            }
            if let restored {
                // "Não era duplicata": a tarefa que ele descartou volta à lista.
                tasks.insert(restored, at: 0)
                send(.taskChanged(restored))
            }
            if mode == .verdict, correction.expected == .task, let draft = correction.taskOverride {
                let task = TaskItem(
                    title: draft.title,
                    project: projects.first { $0.name.foldedForMatching == draft.projectHint?.foldedForMatching }?.id,
                    due: draft.due,
                    origin: TaskOrigin(
                        agents: [old.entry.decision.agent], messageIDs: draft.sourceMessageIDs,
                        quote: old.entry.message?.text, senderName: old.entry.message?.senderName
                    ),
                    correlationID: old.entry.decision.correlationID
                )
                tasks.insert(task, at: 0)
                send(.taskChanged(task))
            }
            return .ok

        case .lumeSend(let id, let text):
            let replies = scriptedLume(id, text: text)
            let delay = lumeDelay
            Task {
                try? await Task.sleep(for: delay)
                for reply in replies { self.send(.lumeMessage(conversationID: id, reply)) }
            }
            return .ok

        case .lumeAsk(let id, let text):
            let reply: [LumeMessage]
            let open = tasks.filter { $0.status != .done }.count
            if lumeCreating.contains(id) {
                reply = scriptedLume(id, text: text)
            } else {
                switch DemoLume.assistant(text: text, agents: agents, approvals: approvals.count, tasks: open) {
                case .create:
                    lumeCreating.insert(id)
                    reply = scriptedLume(id, text: text)
                case .message(let message):
                    let folded = text.foldedForMatching
                    let agent = agents.first { folded.contains($0.planet.foldedForMatching) }
                        ?? agents.first { message.actions.first?.kind == .resumeAgent ? !$0.isEnabled : $0.isEnabled }
                    for card in message.actions { lumeCards[card.id] = (card, agent?.id) }
                    reply = [message]
                }
            }
            let delay = lumeDelay
            Task {
                try? await Task.sleep(for: delay)
                for message in reply { self.send(.lumeMessage(conversationID: id, message)) }
            }
            return .ok

        case .agentChat, .agentChatSend, .agentChatConfirm, .agentChatClear:
            return chat(request)

        case .lumeConfirm(_, let action, let approve):
            guard let (card, agent) = lumeCards[action] else { return .failure(message: "Esse cartão não existe mais.") }
            guard card.state == .pending else { return .failure(message: "Esse cartão já foi resolvido.") }
            var settled = card
            settled.state = approve ? .done : .declined
            lumeCards[action] = (settled, agent)
            guard approve else { return .ok }
            switch card.kind {
            case .pauseAgent, .resumeAgent:
                guard let agent else { return .failure(message: "Esse agente não existe mais.") }
                return send(.setEnabled(agent, card.kind == .resumeAgent))
            case .deleteAgent:
                guard let agent else { return .failure(message: "Esse agente não existe mais.") }
                return send(.deleteAgent(agent))
            default:
                return .ok
            }

        case .lumeLaunch(let id, let proposed):
            guard let draft = lumeDrafts[id] else { return .failure(message: "Não há rascunho para lançar.") }
            let response = send(.launch(draft, trajectories: proposed))
            if case .ok = response {
                lumeDrafts[id] = nil
                lumeTurns[id] = nil
                lumeCreating.remove(id)
            }
            return response

        case .setLumeModel(let model):
            guard ModelCatalog.entries.contains(where: { $0.model == model }) else {
                return .failure(message: "Esse modelo não está na lista do Órbita.")
            }
            lumeModel = model
            broadcast()
            return .ok

        case .lumeUpdateDraft(let id, let manifest):
            guard lumeTurns[id] != nil else { return .failure(message: "A conversa com o Lume foi perdida. Comece de novo com o rascunho atual.") }
            let manifest = AgentManifestDraft(manifest).manifest(now: Date(), previous: lumeDrafts[id])
            lumeDrafts[id] = manifest
            let issues = ManifestValidator().validate(manifest, existing: agents, mode: .create)
            return issues.isEmpty ? .ok : .invalid(issues)

        case .lumeCancel(let id):
            lumeTurns[id] = nil
            lumeDrafts[id] = nil
            lumeCreating.remove(id)
            return .ok

        case .testOnHistory(let manifest, _):
            return .testResult(manifest.trigger == .event(.message) ? DemoLume.testItems : [])

        case .launch(let incoming, let proposed):
            // Como o Helper: o id sai do nome.
            var manifest = AgentManifestDraft(incoming).manifest(now: Date(), previous: incoming)
            let issues = ManifestValidator().validate(manifest, existing: agents, mode: .create)
            guard issues.isEmpty else { return .invalid(issues) }
            manifest.isEnabled = true
            agents.append(manifest)
            launched.insert(manifest.id)
            // Como o Helper: uma ligação por fonte, a do Claude Code já com "Só quando passar de 90%".
            trajectories += TrajectoryRules(agents: agents).sourceTrajectories(for: manifest)
            trajectories += proposed
            broadcast()
            return .ok

        case .deleteAgent(let id):
            // Como o Helper: qualquer agente; os pedidos dele saem de "Aguardando você" e as
            // decisões ficam no log.
            guard agents.contains(where: { $0.id == id }) else {
                return .failure(message: "Não existe um agente “\(id.rawValue)”.")
            }
            agents.removeAll { $0.id == id }
            launched.remove(id)
            trajectories.removeAll { $0.to == id || $0.from == .agent(id) }
            approvals.removeAll { $0.agent == id }
            broadcast()
            return .ok

        case .setTrajectories(let list):
            // As mesmas regras do Helper: tipo, repetição e ciclo.
            if let reason = TrajectoryRules(agents: agents).refusal(for: list, current: trajectories) {
                return .failure(message: reason)
            }
            trajectories = list
            broadcast()
            return .ok

        case .flowActivity:
            var counts: [Trajectory.ID: Int] = [:]
            var pending: [Trajectory.ID: PendingDelivery] = [:]
            for trajectory in trajectories {
                let key = DemoSystem.FlowActivitySample.key(trajectory)
                counts[trajectory.id] = flow.counts[key] ?? 0
                if case .batched = trajectory.delivery, let waiting = flow.pending[key] { pending[trajectory.id] = waiting }
            }
            return .flowActivity(FlowActivity(trajectories: counts, outputs: flow.outputs, pending: pending))

        case .trajectoryActivity(let id):
            guard let trajectory = trajectories.first(where: { $0.id == id }) else {
                return .failure(message: "Essa trajetória não existe mais.")
            }
            return .trajectoryActivity(flow.passages[DemoSystem.FlowActivitySample.key(trajectory)] ?? [])

        case .usage:
            return .usage(UsageReport(lines: [usageLine(.lume)] + agents.map { usageLine($0.id) }))

        case .planUsageStatus:
            return .planUsage(plan)

        case .planUsageConnect:
            if !plan.isConnected {
                let preferences = plan.preferences
                plan = DemoSystem.plan(.normal)
                plan.preferences = preferences
                broadcastPlan()
            }
            return .planUsage(plan)

        case .planUsageDisconnect:
            plan = PlanUsageState(isConnected: false, preferences: plan.preferences)
            broadcastPlan()
            return .planUsage(plan)

        case .planUsageRefresh:
            return .planUsage(plan)

        case .setPlanUsagePreferences(let preferences):
            plan.preferences = preferences.normalized()
            broadcastPlan()
            return .planUsage(plan)

        case .setAnthropicAccess(let chosen):
            access = chosen
            if chosen == .claudeCode { readClaudeCode() }
            return .providers(providerStatuses)

        case .refreshClaudeCode:
            readClaudeCode()
            return .providers(providerStatuses)

        case .confirmClaudeCodeAuth:
            if claudeCode.state == .otherCredential { claudeCode.isOtherCredentialAccepted = true }
            return .providers(providerStatuses)

        case .claudeCodeLogin:
            guard claudeCode.isInstalled else { return .failure(message: DemoSystem.claudeCodeMissing) }
            loginOpened = true
            return .ok
        }
    }

    private var providerStatuses: [ProviderStatus] {
        ProviderID.allCases.map {
            ProviderStatus(
                provider: $0, isAvailable: $0 == .anthropic, hasKey: keys.contains($0),
                access: $0 == .anthropic ? access : nil,
                claudeCode: $0 == .anthropic && hasReadClaudeCode ? claudeCode : nil
            )
        }
    }

    /// A leitura do Claude Code de mentira: depois de "Entrar no Claude Code", o login está feito.
    private func readClaudeCode() {
        hasReadClaudeCode = true
        guard loginOpened, claudeCode.offersLogin else { return }
        loginOpened = false
        claudeCode = DemoSystem.claudeCode(.connected)
    }

    private func broadcastPlan() {
        let update = RuntimeUpdate.planUsage(plan)
        subscribers.values.forEach { $0.yield(update) }
    }

    private func usageLine(_ account: AgentID) -> UsageReport.Line {
        let sample = usage[account] ?? DemoSystem.UsageSample()
        return UsageReport.Line(account: account, tokens: sample.tokens, calls: sample.calls, costUSD: sample.cost)
    }

    /// O mesmo critério do `ListenFilter` do runtime, em miniatura: nunca > conversa > pessoas do grupo.
    private static func listens(_ filters: [Filter], to message: IncomingMessage) -> Bool {
        var listened = false
        var senders: [ContactID]?
        for filter in filters {
            switch filter {
            case .never(let chat) where chat == message.chat: return false
            case .chat(let chat) where chat == message.chat: listened = true
            case .groupSenders(let group, let list) where group == message.chat: senders = list
            default: break
            }
        }
        return listened && (senders?.contains(message.sender) ?? true)
    }

    private static func matches(_ entry: DecisionEntry, _ query: DecisionQuery) -> Bool {
        let decision = entry.decision
        if let agents = query.agents, !agents.contains(decision.agent) { return false }
        if let verdicts = query.verdicts, !verdicts.contains(decision.verdict) { return false }
        if let ceiling = query.maxConfidence {
            let order: [Confidence] = [.low, .medium, .high]
            guard let own = order.firstIndex(of: decision.confidence), let limit = order.firstIndex(of: ceiling), own <= limit else {
                return false
            }
        }
        if query.onlyCorrected, !entry.isCorrected { return false }
        if let search = query.search?.foldedForMatching, !search.isEmpty {
            let haystack = [decision.summary, entry.message?.text, entry.message?.senderName, entry.message?.chatName]
                .compactMap { $0?.foldedForMatching }
            guard haystack.contains(where: { $0.contains(search) }) else { return false }
        }
        return true
    }

    private func chat(_ request: RuntimeRequest) -> RuntimeResponse {
        switch request {
        case .agentChat(let id):
            return .agentChat(agentChats[id] ?? AgentChatState(agent: id))
        case .agentChatClear(let id):
            agentChats[id] = nil
            return .agentChat(AgentChatState(agent: id))
        case .agentChatSend(let id, let text):
            guard let agent = agents.first(where: { $0.id == id }) else { return .failure(message: "Esse agente não existe.") }
            guard agent.isEnabled else { return .failure(message: "\(agent.planet) está em eclipse. Retome para conversar.") }
            var state = agentChats[id] ?? AgentChatState(agent: id)
            guard !state.isThinking else { return .failure(message: "\(agent.planet) ainda está respondendo.") }
            state.messages.append(AgentChatMessage(role: .user, text: text, createdAt: Date()))
            state.isThinking = true
            agentChats[id] = state
            let folded = text.foldedForMatching
            let edits = ["regra", "instru", "autonomia", "mude", "mudar"].contains { folded.contains($0) }
            let delay = lumeDelay
            Task {
                try? await Task.sleep(for: delay)
                self.answerChat(id, planet: agent.planet, edits: edits)
            }
            return .agentChat(state)
        case .agentChatConfirm(let id, let card, let approve):
            guard var state = agentChats[id],
                  let index = state.messages.firstIndex(where: { $0.card?.id == card && $0.card?.state == .pending }),
                  let title = state.messages[index].card?.title else { return .failure(message: "Esse cartão não vale mais.") }
            state.messages[index].card?.state = approve ? .confirmed : .declined
            let text = approve ? "Confirmei: \(title). Feito." : "Recusei: \(title)."
            state.messages.append(AgentChatMessage(role: .system, text: text, createdAt: Date()))
            agentChats[id] = state
            send(.agentChat(state))
            return .agentChat(state)
        default:
            return .failure(message: "Pedido fora do chat.")
        }
    }

    private func answerChat(_ id: AgentID, planet: String, edits: Bool) {
        guard var state = agentChats[id], state.isThinking else { return }
        state.isThinking = false
        var reply = AgentChatMessage(
            role: .agent,
            text: edits
                ? "Proponho mudar minhas regras: passo a ignorar mensagens só com figurinha. Confirme no cartão."
                : "Na demonstração eu só converso. Com o Helper, eu respondo com o que tenho e sigo a minha autonomia.",
            createdAt: Date()
        )
        if edits {
            reply.card = AgentChatCard(
                title: "Editar \(planet)", detail: "Muda regras. Regras ativas: 1 → 2.", isDestructive: false
            )
        }
        state.messages.append(reply)
        agentChats[id] = state
        send(.agentChat(state))
    }

    private func send(_ update: RuntimeUpdate) {
        subscribers.values.forEach { $0.yield(update) }
    }

    /// As versões guardadas do prompt de uma tarefa, com o texto de cada uma: as 10 últimas, como no
    /// Helper. As que a demonstração já traz prontas (anteriores à atual) nascem com o texto de agora.
    private func history(of task: UUID, current: CodePrompt) -> [Int: CodePrompt] {
        if promptHistory[task] == nil {
            var seeded: [Int: CodePrompt] = [:]
            for version in max(1, current.version - PromptVersion.kept + 1)...current.version {
                var copy = current
                copy.version = version
                seeded[version] = copy
            }
            promptHistory[task] = seeded
        }
        remember(current, of: task)
        return promptHistory[task] ?? [:]
    }

    private func remember(_ prompt: CodePrompt, of task: UUID) {
        var kept = promptHistory[task] ?? [:]
        kept[prompt.version] = prompt
        for version in kept.keys.sorted(by: >).dropFirst(PromptVersion.kept) { kept[version] = nil }
        promptHistory[task] = kept
    }

    /// Que correção cabe, como o Helper decide: pelo que o agente faz e pelo veredito.
    private func mode(of decision: Decision) -> CorrectionMode {
        let detail = log.first { $0.entry.id == decision.id }
        guard let agent = agents.first(where: { $0.id == decision.agent }) else {
            // O agente foi apagado: decisão sobre mensagem ainda aceita o veredito; sobre tarefa, só confirmação.
            return detail?.entry.message == nil ? .confirmOnly : .verdict
        }
        guard case .event(.task) = agent.trigger else { return .verdict }
        guard agent.outputs.contains(.task), decision.verdict != .failed else { return .confirmOnly }
        switch decision.verdict {
        case .task, .reclassified:
            // Mover ou mesclar tarefas que já existiam se decide em "Aguardando você".
            let rearranges = (detail?.outputs ?? []).contains { output in
                if case .task(let draft) = output.payload { return !draft.replaces.isEmpty }
                return false
            }
            return rearranges ? .confirmOnly : .project
        case .ignored:
            return decision.isFromCode ? .confirmOnly : .duplicate
        default:
            return .confirmOnly
        }
    }

    /// O roteiro de criar agente do Lançar, que o painel do Lume também segue.
    private func scriptedLume(_ id: UUID, text: String) -> [LumeMessage] {
        let turn = lumeTurns[id, default: 0]
        lumeTurns[id] = turn + 1
        let replies = DemoLume.replies(turn: turn, text: text, previous: lumeDrafts[id], agents: agents)
        if let draft = replies.last?.manifestDraft { lumeDrafts[id] = draft }
        return replies
    }

    private var snapshot: SystemSnapshot {
        var status: [AgentID: AgentStatus] = [:]
        for agent in agents {
            if !agent.isEnabled {
                status[agent.id] = .eclipse
            } else if approvals.contains(where: { $0.agent == agent.id }) {
                status[agent.id] = .waitingForYou
            } else {
                status[agent.id] = .orbiting
            }
        }
        return SystemSnapshot(
            agents: agents, trajectories: trajectories, agentStatus: status, pendingApprovals: approvals,
            fresh: launched, lumeModel: lumeModel
        )
    }

    private func broadcast() {
        let update = RuntimeUpdate.snapshot(snapshot)
        subscribers.values.forEach { $0.yield(update) }
    }

    private func remove(_ id: UUID) {
        subscribers.removeValue(forKey: id)
    }
}

/// Dados fictícios do sistema de demonstração.
struct DemoSystem: Sendable {
    /// A decisão do Kepler que espera aprovação, como aparece no log (mesmo id, hora do log).
    fileprivate static func keplerLogDecision(_ decision: Decision, at date: Date) -> Decision {
        Decision(
            id: decision.id, agent: decision.agent, input: decision.input, correlationID: decision.correlationID,
            verdict: decision.verdict, confidence: .medium, summary: "Mover 2 tarefas de “Caixa geral” para “Loja”",
            steps: [ReasoningStep(kind: .info, text: "Aguardando sua aprovação")], rulesApplied: [],
            usage: decision.usage, outputs: [], createdAt: date
        )
    }

    var agents: [AgentManifest]
    var trajectories: [Trajectory]
    var approvals: [ApprovalRequest]
    var decisions: [Decision]
    var keys: Set<ProviderID> = []
    var whatsapp = WhatsAppStatus(state: .disconnected)
    var chats: [ChatSummary] = []
    var preview: [Preview] = []
    /// `false`: nenhuma mensagem tem prévia ainda, como depois de mudar uma regra (`--demo=previa`).
    var previewCached = true
    var projects: [Project] = []
    var privacy = PrivacySettings()
    /// O que o "Helper" responde sobre a transcrição local.
    var transcription = TranscriptionStatus.ready
    var tasks: [TaskItem] = []
    /// A tarefa recebida por cada decisão de quem organiza, pelo id do evento de entrada.
    var received: [UUID: TaskDraft] = [:]
    var log: [DecisionDetail] = []
    /// A regra que a demonstração "propõe" quando a correção vem sem motivo.
    var proposal: String?
    /// Atividade do dia nas ligações, por origem e destino.
    var flow = FlowActivitySample()
    /// Consumo de hoje por conta (`AgentID.lume` para o Lume).
    var usage: [AgentID: UsageSample] = [:]
    /// Os limites do Claude Code (fase 7).
    var plan = DemoSystem.plan(.normal)
    /// Por onde as chamadas da Anthropic saem e o Claude Code do Mac (fase 8).
    var anthropicAccess = AnthropicAccess.standard
    var claudeCode = DemoSystem.claudeCode(.connected)

    /// O texto do Helper quando o `claude` não está no Mac (`ProviderError.claudeCodeMissing`).
    static let claudeCodeMissing = "O Claude Code não está instalado neste Mac. Instale e toque em Verificar de novo, em Modelos."

    /// As instruções originais como o Helper as monta (fase 9). O app não tem os prompts do runtime:
    /// os nativos levam um resumo do arquivo, com a mesma primeira linha, e o genérico é o de
    /// `Prompts/generic.md` (os testes de paridade conferem os dois).
    static func originalInstructions(for manifest: AgentManifest) -> String {
        if manifest.isNative, let native = nativeInstructions[manifest.id.rawValue] {
            return native.replacingOccurrences(of: "{planet}", with: manifest.planet)
        }
        let outputs = manifest.outputs.map(\.rawValue).sorted().joined(separator: ", ")
        return genericInstructions
            .replacingOccurrences(of: "{planet}", with: manifest.planet)
            .replacingOccurrences(of: "{role}", with: manifest.role)
            .replacingOccurrences(of: "{summary}", with: manifest.summary)
            .replacingOccurrences(of: "{outputs}", with: outputs.isEmpty ? "nenhuma" : outputs)
            .replacingOccurrences(of: "{tarefas}", with: manifest.outputs.contains(.task) ? genericTasks : "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static let genericInstructions = """
        Você é {planet}, um agente do Órbita com a função "{role}": {summary}
        Siga as <regras> do manifesto. Gere só as saídas listadas no manifesto: {outputs}.
        Quando as regras não cobrirem o caso, prefira "ignored" com confidence low a inventar uma ação.
        {tarefas}
        """

    /// `Prompts/generic-tarefas.md`: o que o genérico ganha quando o agente cria tarefa.
    static let genericTasks = """
        Para cada tarefa: título curto no imperativo; projectHint pelo projeto cujas pessoas ou sinais combinam (null quando nenhum combina); prazo só se estiver explícito ou claramente implícito; needsCode = true quando o pedido exigir alterar software, site ou sistema (os projetos com "código" têm repositório).
        Em details, o que o título não diz e quem recebe a tarefa depois de você precisa saber: o que aconteceu, quem pediu e o que a conversa já combinou. Uma ou duas frases, sem inventar; null quando o título basta.
        """

    static let nativeInstructions: [String: String] = [
        "proxima": """
            Você é o {planet}. Você lê mensagens que chegaram ao usuário e decide se alguma delas cria uma tarefa para ele.

            Crie tarefa quando houver um pedido dirigido ao usuário, um prazo combinado ou um compromisso (reunião, ligação).
            Ignore conversa casual, cumprimentos, memes, pedidos para outra pessoa e assuntos já cobertos por tarefa aberta.

            Verdicts permitidos: task, ignored.
            """,
        "kepler": """
            Você é o {planet}. Você recebe tarefas propostas por outros agentes e as organiza.

            1. Escolha o projeto pelas pessoas e sinais de cada projeto. Sem correspondência clara, use a Caixa geral.
            2. Detecte duplicatas: se uma das tarefas existentes já cobre o mesmo pedido, devolva "ignored".
            3. Mover uma tarefa de projeto ou mesclar tarefas é ação com impacto: devolva "needsApproval".

            Verdicts permitidos: task, reclassified, needsApproval, ignored.
            """,
        "galileo": """
            Você é o {planet}. Você transforma uma tarefa que exige código num prompt pronto para o Claude Code.

            Escreva o prompt em markdown com as seções # Contexto, # Objetivo, # Critérios de aceite, # Pontos de atenção e # Como trabalhar, nesta ordem.
            Nunca invente arquivos, caminhos ou requisitos. O que você não sabe vira uma lacuna ⟨descrição curta: aguardando você⟩.

            Verdict: promptGenerated.
            """,
    ]

    /// Os estados do Claude Code que as prévias e as capturas mostram.
    enum ClaudeCodeSample: String, CaseIterable, Sendable {
        case connected, signedOut, loginExpired, notInstalled, otherCredential, accepted, planLimit

        /// O nome em `--claude-code=`: "conectado", "sem-login", "vencido", "nao-instalado",
        /// "outra-credencial", "aceita", "limite".
        init?(option: String) {
            let names: [String: ClaudeCodeSample] = [
                "conectado": .connected, "sem-login": .signedOut, "vencido": .loginExpired, "nao-instalado": .notInstalled,
                "outra-credencial": .otherCredential, "aceita": .accepted, "limite": .planLimit,
            ]
            guard let sample = names[option] else { return nil }
            self = sample
        }
    }

    /// O Claude Code 2.1.336, com o login do plano Max válido por mais duas semanas e meia, em
    /// cada estado. No limite do plano, a volta é daqui a 2 h 14 min, com o texto do Helper
    /// (`ProviderError.planExhaustedText`): "até 19:07" hoje, "até amanhã às 01:07" depois da meia-noite.
    static func claudeCode(_ sample: ClaudeCodeSample, now: Date = Date(), calendar: Calendar = .current) -> ClaudeCodeStatus {
        let version = "2.1.336"
        let expires = now.addingTimeInterval(17 * 86_400)
        switch sample {
        case .connected:
            return ClaudeCodeStatus(state: .connected, version: version, authMethod: "claude.ai", plan: "max", loginExpiresAt: expires)
        case .signedOut:
            return ClaudeCodeStatus(state: .signedOut, version: version)
        case .loginExpired:
            return ClaudeCodeStatus(
                state: .loginExpired, version: version, authMethod: "claude.ai", plan: "max",
                loginExpiresAt: now.addingTimeInterval(-86_400)
            )
        case .notInstalled:
            return ClaudeCodeStatus(state: .notInstalled)
        case .otherCredential, .accepted:
            return ClaudeCodeStatus(
                state: .otherCredential, version: version, authMethod: "api_key", isOtherCredentialAccepted: sample == .accepted
            )
        case .planLimit:
            var status = claudeCode(.connected, now: now, calendar: calendar)
            let back = now.addingTimeInterval(2 * 3600 + 14 * 60)
            let time = DayLabel.time(back, calendar: calendar)
            let when = calendar.isDate(back, inSameDayAs: now)
                ? time : "\(DayLabel.text(for: back, relativeTo: now, calendar: calendar)) às \(time)"
            status.lastError = "Limite do plano do Claude Code até \(when)"
            return status
        }
    }

    /// Os estados da fonte Claude Code que as prévias e as capturas mostram.
    enum PlanSample: String, CaseIterable, Sendable {
        case normal, elevated, critical, errorWithNumbers, error, loading, disconnected

        /// O nome em `--plano=`: "normal", "elevado", "critico", "erro-numeros", "erro",
        /// "carregando", "desconectado".
        init?(option: String) {
            let names: [String: PlanSample] = [
                "normal": .normal, "elevado": .elevated, "critico": .critical, "erro-numeros": .errorWithNumbers,
                "erro": .error, "carregando": .loading, "desconectado": .disconnected,
            ]
            guard let sample = names[option] else { return nil }
            self = sample
        }
    }

    /// Uma leitura como a do desenho (`docs/design/limites.png`): sessão a 2 h 14 min de reiniciar,
    /// semana a 2 d 10 h. Os números mudam com o estado.
    static func plan(_ sample: PlanSample, now: Date = Date()) -> PlanUsageState {
        func reading(session: Double, weekly: Double, fable: Double, age: TimeInterval = 60) -> PlanUsage {
            let week = now.addingTimeInterval(2 * 86_400 + 10 * 3600 + 34 * 60)
            return PlanUsage(limits: [
                PlanLimit(id: "session", kind: .session, usedPercent: session, resetsAt: now.addingTimeInterval(2 * 3600 + 14 * 60)),
                PlanLimit(id: "weekly", kind: .weekly, usedPercent: weekly, resetsAt: week),
                PlanLimit(id: "weekly:fable", kind: .weeklyModel("Fable"), usedPercent: fable, resetsAt: week),
            ], plan: "max", fetchedAt: now.addingTimeInterval(-age))
        }
        let next = now.addingTimeInterval(60)
        switch sample {
        case .normal:
            return PlanUsageState(isConnected: true, usage: reading(session: 42, weekly: 25, fable: 46), nextReadAt: next)
        case .elevated:
            return PlanUsageState(isConnected: true, usage: reading(session: 74, weekly: 25, fable: 46), nextReadAt: next)
        case .critical:
            return PlanUsageState(isConnected: true, usage: reading(session: 93, weekly: 71, fable: 46), nextReadAt: next)
        case .errorWithNumbers:
            return PlanUsageState(
                isConnected: true, usage: reading(session: 42, weekly: 25, fable: 46, age: 24 * 60), error: .network,
                nextReadAt: now.addingTimeInterval(240)
            )
        case .error:
            return PlanUsageState(isConnected: true, error: .sessionExpired, nextReadAt: now.addingTimeInterval(120))
        case .loading:
            return PlanUsageState(isConnected: true, isRefreshing: true, nextReadAt: now)
        case .disconnected:
            return .disconnected
        }
    }

    struct UsageSample: Sendable {
        var tokens = 0
        var calls = 0
        var cost: Double? = 0
    }

    struct FlowActivitySample: Sendable {
        /// Chave "source:whatsapp>proxima": a trajetória muda de id a cada carga, origem e destino não.
        var counts: [String: Int] = [:]
        var outputs: [AgentID: [PayloadKind: Int]] = [:]
        var passages: [String: [TrajectoryPassage]] = [:]
        var pending: [String: PendingDelivery] = [:]

        static func key(_ trajectory: Trajectory) -> String {
            "\(trajectory.from.wireValue)>\(trajectory.to.rawValue)"
        }
    }

    /// Uma mensagem de hoje e o que a demonstração decide sobre ela.
    struct Preview: Sendable {
        var item: PreviewItem
        /// Regra de ignorar que sustenta a decisão: sem ela no rascunho, a mensagem vira tarefa.
        var dependsOn: String?
        var otherwise: String?
        /// Pedido frouxo ("quando puder"): no modo conservador não vira tarefa.
        var isLoose = false

        func decided(by draft: AgentManifest) -> PreviewItem {
            if let dependsOn, let otherwise,
               !draft.rules.contains(where: { $0.kind == .ignore && $0.isEnabled && $0.text.foldedForMatching.contains(dependsOn) }) {
                return PreviewItem(message: item.message, verdict: .task, detail: otherwise)
            }
            if isLoose, draft.sensitivity == .conservative {
                return PreviewItem(message: item.message, verdict: .ignored, detail: "sem pedido explícito")
            }
            return item
        }
    }

    /// O sistema da imagem `docs/design/orbital.png`: Proxima em órbita, Kepler pedindo você e
    /// Hypatia em eclipse. O Janssen da imagem saiu do app na fase 5.
    static let design: DemoSystem = {
        let day = Calendar.current.startOfDay(for: Date())
        let created = day.addingTimeInterval(-30 * 86_400 + 9 * 3600)
        let sonnet = ModelRef(provider: .anthropic, model: "claude-sonnet-5-5")
        let ana: ContactID = "5511900000001@s.whatsapp.net"
        let thiago: ContactID = "5511900000002@s.whatsapp.net"
        let marina: ContactID = "5511900000003@s.whatsapp.net"
        let carlos: ContactID = "5511900000004@s.whatsapp.net"
        let producao: ContactID = "120363000000000001@g.us"
        let vip: ContactID = "120363000000000002@g.us"
        let familia: ContactID = "120363000000000003@g.us"
        let outraPessoa = Rule(kind: .ignore, text: "O pedido é para outra pessoa")

        let proxima = AgentManifest(
            id: AgentID("proxima"), planet: "Proxima", planetMeaning: "A estrela mais próxima do Sol.",
            role: "Escuta WhatsApp", summary: "Lê mensagens e cria tarefas quando detecta um pedido ou compromisso.",
            orbit: .comunicacao, trigger: .event(.message), sources: [SourceRef(source: .whatsapp)],
            filters: [
                .chat(ana), .chat(producao), .groupSenders(group: producao, senders: [thiago, ana]),
                .chat(vip), .chat(thiago), .never(familia),
            ],
            rules: [
                Rule(kind: .create, text: "Alguém me pede algo diretamente"),
                Rule(kind: .create, text: "Há um prazo ou data combinada"),
                Rule(kind: .create, text: "Marcam reunião ou ligação comigo"),
                Rule(kind: .ignore, text: "Conversa casual, bom dia, memes"),
                outraPessoa,
                Rule(kind: .ignore, text: "Já existe uma tarefa igual aberta"),
            ],
            model: sonnet, autonomy: .suggest, permissions: [.readMessages, .createTasks], outputs: [.task],
            isEnabled: true, isNative: true, createdAt: created, updatedAt: created
        )
        let hypatia = AgentManifest(
            id: AgentID("hypatia"), planet: "Hypatia", planetMeaning: "Exoplaneta com nome da matemática de Alexandria.",
            role: "Resumo da Ana", summary: "Resume as mensagens da Ana toda sexta.",
            orbit: .comunicacao, trigger: .schedule(cron: "0 18 * * 5"), sources: [SourceRef(source: .whatsapp)],
            filters: [.chat(ana)], model: sonnet, autonomy: .observe,
            permissions: [.readMessages, .createNotes], outputs: [.summary],
            isEnabled: false, isNative: true, createdAt: created.addingTimeInterval(60), updatedAt: created
        )
        let kepler = AgentManifest(
            id: AgentID("kepler"), planet: "Kepler", planetMeaning: "O telescópio que encontrou milhares de planetas.",
            role: "Organizador", summary: "Coloca cada tarefa no projeto certo.",
            orbit: .projetos, trigger: .event(.task), model: sonnet, autonomy: .suggest,
            permissions: [.createTasks], outputs: [.task],
            isEnabled: true, isNative: true, createdAt: created.addingTimeInterval(120), updatedAt: created
        )
        let galileo = AgentManifest(
            id: AgentID("galileo"), planet: "Galileo", planetMeaning: "Galileu observou e descreveu com precisão.",
            role: "Redator de prompts", summary: "Transforma tarefas que exigem código num prompt pronto para o Claude Code.",
            orbit: .projetos, trigger: .event(.task), model: ModelRef(provider: .anthropic, model: "claude-haiku-5-5"),
            autonomy: .act, permissions: [.readMessages, .readRepository, .createCodePrompt], outputs: [.codePrompt],
            isEnabled: true, isNative: true, createdAt: created.addingTimeInterval(150), updatedAt: created
        )
        func decision(
            _ agent: AgentID, at offset: TimeInterval, _ verdict: Verdict, _ summary: String,
            confidence: Confidence = .high, steps: [ReasoningStep]? = nil, rules: [Rule] = [], correlation: UUID = UUID()
        ) -> Decision {
            Decision(
                agent: agent, input: UUID(), correlationID: correlation, verdict: verdict, confidence: confidence,
                summary: summary, steps: steps ?? [ReasoningStep(kind: .ok, text: summary)], rulesApplied: rules.map(\.id),
                usage: Usage(model: sonnet, inputTokens: 756, outputTokens: 64, latencyMs: 1_200),
                outputs: [], createdAt: day.addingTimeInterval(offset)
            )
        }
        func at(_ hour: Int, _ minute: Int) -> TimeInterval { TimeInterval(hour * 3600 + minute * 60) }
        func message(
            _ id: String, from sender: ContactID, _ name: String, in chat: ContactID? = nil, _ chatName: String? = nil,
            at offset: TimeInterval, _ text: String, mentionsMe: Bool = false
        ) -> IncomingMessage {
            IncomingMessage(
                id: id, chat: chat ?? sender, chatName: chatName ?? name, isGroup: chat != nil, sender: sender,
                senderName: name, text: text, mentionsMe: mentionsMe, sentAt: day.addingTimeInterval(offset)
            )
        }

        let loja = Project(
            // O Carlos está no projeto e não é escutado: é dele o cartão "Lume sugere".
            name: "Loja", people: [ana, vip, carlos], signals: ["pedido", "orçamento", "arte", "entrega"],
            repositoryPath: "~/dev/loja", stack: "Next.js + Tailwind"
        )
        let site = Project(name: "Site novo", people: [thiago], signals: ["deploy", "layout", "staging", "bug"])

        let orcamento = message("m1", from: ana, "Ana", at: at(9, 12), "Consegue me mandar o orçamento revisado até amanhã?")
        let bomDia = message("m2", from: thiago, "Thiago", in: producao, "Grupo Produção", at: at(10, 3), "Bom dia pessoal!")
        let pedido = message("m3", from: marina, "Marina", in: vip, "Clientes VIP", at: at(11, 20), "O pedido 1043 ainda não chegou, consegue verificar?")
        let layout = message("m4", from: thiago, "Thiago", at: at(13, 40), "Subi o layout novo no staging, dá uma olhada quando puder")
        let arte = message("m5", from: ana, "Ana", in: producao, "Grupo Produção", at: at(13, 45), "O cliente da Loja mandou uma arte nova, tá no drive")
        let mencao = message("m6", from: thiago, "Thiago", in: producao, "Grupo Produção", at: at(13, 47), "@Lucas consegue ver isso hoje?", mentionsMe: true)
        let caixas = message("m7", from: thiago, "Thiago", in: producao, "Grupo Produção", at: at(14, 5), "Ana, separa as caixas pro envio de amanhã?")

        let correlations = (orcamento: UUID(), pedido: UUID(), layout: UUID(), banner: UUID())
        func task(
            _ title: String, _ project: Project?, from sender: String? = nil, quote: String? = nil, due: Date? = nil,
            code: Bool = false, urgency: Urgency? = nil, at offset: TimeInterval, correlation: UUID = UUID(),
            prompt: CodePrompt? = nil, status: TaskStatus = .open, agents: [AgentID]? = nil
        ) -> TaskItem {
            TaskItem(
                title: title, project: project?.id, due: due, urgency: urgency, needsCode: code, prompt: prompt,
                status: status, origin: TaskOrigin(agents: agents ?? [proxima.id], quote: quote, senderName: sender),
                correlationID: correlation, createdAt: day.addingTimeInterval(offset)
            )
        }
        let pipeline = [proxima.id, kepler.id, AgentID("galileo")]
        // O prompt de `Tarefa.dc.html`, versão 2: uma lacuna respondida, outra aberta.
        let bannerPrompt = CodePrompt(
            version: 2,
            markdown: """
                # Contexto
                Projeto Loja — Next.js (App Router) + Tailwind, em ~/dev/loja.
                Pedido da Ana no WhatsApp (hoje, 16:05): “o cliente pediu pra
                trocar o banner da home e colocar aviso de frete grátis acima de 199”.

                # Objetivo
                1. Substituir o banner principal da home pela nova arte: ⟨local da arte: aguardando você⟩
                2. Exibir uma faixa “Frete grátis acima de R$ 199” no topo do site.

                # Critérios de aceite
                - Banner responsivo (desktop e mobile), com alt text descritivo.
                - Faixa visível em todas as páginas, sem deslocar o layout (CLS).
                - Valor mínimo (199) definido em um único lugar de configuração.
                - Frete grátis válido para todo o Brasil.

                # Pontos de atenção
                - Não alterar o cálculo de frete do checkout: é só comunicação visual.
                - Siga as convenções descritas no CLAUDE.md do projeto.

                # Como trabalhar
                Leia a estrutura do projeto e proponha um plano antes de editar.
                Ao final, rode lint e build e resuma o que mudou.
                """,
            gaps: [
                Gap(
                    question: "Onde está a arte nova do banner?",
                    options: ["na pasta public/banners", "no Drive do cliente", "adiciono depois"],
                    placeholder: "⟨local da arte: aguardando você⟩"
                ),
                Gap(
                    question: "O frete grátis vale para todo o Brasil?",
                    options: ["todo o Brasil", "só algumas regiões"],
                    placeholder: "⟨abrangência: aguardando você⟩", answer: "todo o Brasil"
                ),
            ],
            context: [
                .repository(path: "~/dev/loja"), .claudeMD(path: "CLAUDE.md"), .stack("Next.js + Tailwind"),
                .conversation(correlationID: correlations.banner),
            ]
        )
        let stagingPrompt = CodePrompt(
            markdown: """
                # Contexto
                Projeto Site novo. Pedido do Thiago no WhatsApp (hoje, 13:40): “Subi o layout novo no staging”.

                # Objetivo
                1. Revisar o layout novo no staging e listar o que diverge do combinado.

                # Critérios de aceite
                - Lista de divergências com a página e o que mudar.

                # Pontos de atenção
                - Não publicar nada em produção.

                # Como trabalhar
                Leia a estrutura do projeto e proponha um plano antes de editar.
                Ao final, rode lint e build e resuma o que mudou.
                """,
            context: [.conversation(correlationID: correlations.layout)]
        )
        let today = day.addingTimeInterval(at(18, 0))
        let tomorrow = today.addingTimeInterval(86_400)
        let friday = Calendar.current.nextDate(
            after: tomorrow, matching: DateComponents(hour: 18, weekday: 6), matchingPolicy: .nextTime
        )

        let mencaoDecision = decision(
            proxima.id, at: at(13, 47), .ignored, "Interpretado como conversa entre Thiago e Ana", confidence: .medium,
            steps: [
                ReasoningStep(kind: .ok, text: "Thiago está na lista de escuta do Grupo Produção."),
                ReasoningStep(kind: .warning, text: "“isso” se refere à mensagem da Ana, então tratou como conversa entre os dois."),
                ReasoningStep(kind: .info, text: "Não considerou a menção @Lucas."),
            ],
            rules: [outraPessoa]
        )
        let bannerDecision = decision(kepler.id, at: at(18, 2) - 86_400, .reclassified, "Tarefa “Trocar foto do banner”: Site novo → Loja", confidence: .medium)
        let keplerDecision = decision(kepler.id, at: 14 * 3600 + 5 * 60, .needsApproval, "Mover 2 tarefas para “Loja”")

        return DemoSystem(
            agents: [proxima, hypatia, kepler, galileo],
            trajectories: [
                Trajectory(from: .source(.whatsapp), to: proxima.id, carries: [.message]),
                Trajectory(from: .agent(proxima.id), to: kepler.id, carries: [.task]),
                Trajectory(from: .agent(kepler.id), to: galileo.id, carries: [.task]),
                Trajectory(from: .source(.whatsapp), to: hypatia.id, carries: [.message]),
            ],
            approvals: [
                ApprovalRequest(
                    agent: kepler.id, decision: keplerDecision.id, title: "Mover 2 tarefas para “Loja”",
                    proposed: [], createdAt: keplerDecision.createdAt
                ),
            ],
            decisions: [
                keplerDecision,
                decision(proxima.id, at: 14 * 3600 + 2 * 60, .task, "“Enviar orçamento revisado”"),
                decision(proxima.id, at: 13 * 3600 + 47 * 60, .ignored, "conversa casual"),
            ],
            whatsapp: WhatsAppStatus(
                state: .connected, me: "5511999990042:7@s.whatsapp.net", lastSyncAt: Date().addingTimeInterval(-12)
            ),
            chats: [
                ChatSummary(id: ana, name: "Ana", isGroup: false, lastMessageAt: orcamento.sentAt),
                ChatSummary(id: producao, name: "Grupo Produção", isGroup: true, participantCount: 14, lastMessageAt: caixas.sentAt),
                ChatSummary(id: vip, name: "Clientes VIP", isGroup: true, participantCount: 31, lastMessageAt: pedido.sentAt),
                ChatSummary(id: thiago, name: "Thiago", isGroup: false, lastMessageAt: layout.sentAt),
                ChatSummary(id: familia, name: "Família", isGroup: true, participantCount: 9),
                ChatSummary(id: marina, name: "Marina", isGroup: false, lastMessageAt: pedido.sentAt),
                ChatSummary(id: carlos, name: "Carlos (fornecedor)", isGroup: false, lastMessageAt: day.addingTimeInterval(at(16, 20) - 2 * 86_400)),
            ],
            preview: [
                Preview(item: PreviewItem(message: orcamento, verdict: .task, detail: "Loja · “Enviar orçamento revisado” · amanhã")),
                Preview(
                    item: PreviewItem(message: bomDia, verdict: .ignored, detail: "conversa casual"),
                    dependsOn: "casual", otherwise: "Caixa geral · “Responder o Thiago”"
                ),
                Preview(item: PreviewItem(message: pedido, verdict: .task, detail: "Loja · “Verificar entrega do pedido 1043”")),
                Preview(item: PreviewItem(message: layout, verdict: .task, detail: "Site novo · “Revisar layout no staging”"), isLoose: true),
                Preview(
                    item: PreviewItem(message: caixas, verdict: .ignored, detail: "pedido para outra pessoa"),
                    dependsOn: "outra pessoa", otherwise: "Loja · “Separar as caixas do envio” · amanhã"
                ),
            ],
            projects: [loja, site],
            tasks: [
                task(
                    "Trocar banner da home e mostrar frete grátis acima de R$ 199", loja, from: "Ana",
                    quote: "o cliente pediu pra trocar o banner da home e colocar aviso de frete grátis acima de 199",
                    due: today, code: true, at: at(16, 5), correlation: correlations.banner,
                    prompt: bannerPrompt, status: .promptReady, agents: pipeline
                ),
                task(
                    "Verificar entrega do pedido 1043", loja, from: "Marina", quote: pedido.text, due: today,
                    urgency: .urgent, at: at(11, 20), correlation: correlations.pedido
                ),
                task("Revisar arte nova do cliente", loja, from: "Thiago", quote: arte.text, due: today, at: at(13, 50)),
                task(
                    "Enviar orçamento revisado", loja, from: "Ana", quote: orcamento.text, due: tomorrow,
                    at: at(9, 12), correlation: correlations.orcamento
                ),
                task(
                    "Revisar layout no staging", site, from: "Thiago", quote: layout.text, code: true,
                    at: at(13, 40), correlation: correlations.layout, prompt: stagingPrompt, status: .promptReady,
                    agents: pipeline
                ),
                task(
                    "Corrigir filtro de categorias no mobile", site, from: "Thiago", quote: "o filtro de categorias quebrou no mobile",
                    code: true, at: at(10, 30), status: .generatingPrompt, agents: [proxima.id, kepler.id]
                ),
                task("Ligar para fornecedor", nil, due: friday, at: at(8, 15)),
            ],
            log: [
                DecisionDetail(
                    entry: DecisionEntry(
                        decision: decision(proxima.id, at: at(14, 5), .ignored, "Pedido para outra pessoa", rules: [outraPessoa]),
                        message: caixas
                    ),
                    context: [mencao], rules: [outraPessoa]
                ),
                DecisionDetail(entry: DecisionEntry(decision: mencaoDecision, message: mencao), context: [arte], rules: [outraPessoa]),
                DecisionDetail(
                    entry: DecisionEntry(
                        decision: decision(
                            proxima.id, at: at(13, 40), .task, "Site novo · “Revisar layout no staging”",
                            correlation: correlations.layout
                        ),
                        message: layout
                    ),
                    outputs: [OrbitEvent(emitter: .agent(proxima.id), payload: .task(TaskDraft(title: "Revisar layout no staging", projectHint: "Site novo")))]
                ),
                DecisionDetail(entry: DecisionEntry(decision: DemoSystem.keplerLogDecision(keplerDecision, at: day.addingTimeInterval(at(12, 30))))),
                DecisionDetail(
                    entry: DecisionEntry(
                        decision: decision(
                            proxima.id, at: at(11, 20), .task, "Loja · “Verificar entrega do pedido 1043”",
                            correlation: correlations.pedido
                        ),
                        message: pedido
                    ),
                    outputs: [OrbitEvent(emitter: .agent(proxima.id), payload: .task(TaskDraft(title: "Verificar entrega do pedido 1043", projectHint: "Loja", urgency: .urgent)))]
                ),
                DecisionDetail(entry: DecisionEntry(decision: decision(proxima.id, at: at(10, 3), .ignored, "Conversa casual"), message: bomDia)),
                DecisionDetail(
                    entry: DecisionEntry(
                        decision: decision(
                            proxima.id, at: at(9, 12), .task, "Loja · “Enviar orçamento revisado” · amanhã",
                            correlation: correlations.orcamento
                        ),
                        message: orcamento
                    ),
                    outputs: [OrbitEvent(emitter: .agent(proxima.id), payload: .task(TaskDraft(title: "Enviar orçamento revisado", projectHint: "Loja", due: tomorrow)))]
                ),
                DecisionDetail(
                    entry: DecisionEntry(
                        decision: bannerDecision,
                        correction: Correction(
                            decision: bannerDecision.id, expected: .reclassified,
                            taskOverride: TaskDraft(title: "Trocar foto do banner", projectHint: "Loja"),
                            reason: "Banner é sempre da Loja.",
                            createdRule: UUID(), createdAt: day.addingTimeInterval(at(18, 30) - 86_400)
                        )
                    )
                ),
            ],
            proposal: "Mensagens que me mencionam (@Lucas) nunca contam como pedido para outra pessoa.",
            flow: FlowActivitySample(
                counts: ["source:whatsapp>proxima": 7, "agent:proxima>kepler": 3, "agent:kepler>galileo": 1, "source:whatsapp>hypatia": 0],
                outputs: [AgentID("proxima"): [.task: 3], AgentID("kepler"): [.task: 1], AgentID("galileo"): [.codePrompt: 1]],
                passages: [
                    "agent:proxima>kepler": [
                        TrajectoryPassage(at: day.addingTimeInterval(at(14, 2)), text: "“Enviar orçamento revisado” → tarefa em Loja"),
                        TrajectoryPassage(at: day.addingTimeInterval(at(11, 20)), text: "Pedido 1043 atrasado → tarefa em Loja"),
                    ],
                ]
            ),
            usage: [
                .lume: UsageSample(tokens: 18_600, calls: 4, cost: 0.31),
                proxima.id: UsageSample(tokens: 34_200, calls: 41, cost: 0.09),
                hypatia.id: UsageSample(tokens: 8_400, calls: 6, cost: 0.02),
                kepler.id: UsageSample(tokens: 12_900, calls: 9, cost: 0.04),
                galileo.id: UsageSample(tokens: 21_000, calls: 3, cost: 0.16),
            ]
        )
    }()

    /// O sistema do design com duas decisões do Kepler ainda sem correção no topo do log: uma
    /// tarefa posta num projeto ("Projeto errado") e uma descartada como repetida ("Não era
    /// duplicata"). É o que abre com `--demo=organiza`.
    static let organizing: DemoSystem = {
        var sample = DemoSystem.design
        let kepler = AgentID("kepler")
        guard let task = sample.tasks.first(where: { $0.title == "Enviar orçamento revisado" }),
              let latest = sample.log.first?.entry.decision.createdAt else { return sample }
        // A entrada da decisão é o evento da tarefa, e a tarefa tem o id dele.
        func decision(
            _ verdict: Verdict, _ summary: String, steps: [ReasoningStep], input: UUID = UUID(), correlation: UUID, minutes: Double
        ) -> Decision {
            Decision(
                agent: kepler, input: input, correlationID: correlation, verdict: verdict, confidence: .medium,
                summary: summary, steps: steps, rulesApplied: [],
                usage: Usage(model: ModelRef(provider: .anthropic, model: "claude-sonnet-5-5"), inputTokens: 912, outputTokens: 58, latencyMs: 1_400),
                outputs: [], createdAt: latest.addingTimeInterval(minutes * 60)
            )
        }
        let placed = decision(
            .reclassified, "Tarefa “Enviar orçamento revisado”: Caixa geral → Loja",
            steps: [
                ReasoningStep(kind: .ok, text: "Ana está nas pessoas do projeto Loja."),
                ReasoningStep(kind: .info, text: "Nenhum sinal de outro projeto no pedido."),
            ],
            input: task.id, correlation: task.correlationID, minutes: 4
        )
        let dropped = decision(
            .ignored, "Duplicada de “Revisar layout no staging” (Site novo)",
            steps: [
                ReasoningStep(kind: .ok, text: "Mesmo remetente e mesmo assunto de uma tarefa aberta."),
                ReasoningStep(kind: .warning, text: "O pedido novo fala do layout da página de produto."),
            ],
            correlation: UUID(), minutes: 2
        )
        sample.received[dropped.input] = TaskDraft(title: "Revisar layout da página de produto", projectHint: "Site novo")
        sample.log.insert(contentsOf: [
            DecisionDetail(
                entry: DecisionEntry(decision: placed),
                outputs: [OrbitEvent(emitter: .agent(kepler), payload: .task(TaskDraft(title: task.title, projectHint: "Loja")))]
            ),
            DecisionDetail(entry: DecisionEntry(decision: dropped)),
        ], at: 0)
        return sample
    }()

    /// O sistema do design com Projetos cheio (10 planetas): no Órbitas, os nomes não se cruzam.
    static let crowded: DemoSystem = {
        var sample = DemoSystem.design
        guard let kepler = sample.agents.first(where: { $0.id == AgentID("kepler") }) else { return sample }
        let extra: [(String, String)] = [
            ("Vesta", "Revisor de pull requests"), ("Ceres", "Agenda de entregas da loja"),
            ("Tycho", "Orçamentos de clientes"), ("Halley", "Leitor de issues do GitHub"),
            ("Kuiper", "Notas de reunião"), ("Hubble", "Deploys de produção"),
            ("Lowell", "Contas a pagar"), ("Herschel", "Backups do servidor"),
        ]
        for (index, (planet, role)) in extra.enumerated() {
            let created = kepler.createdAt.addingTimeInterval(Double(index + 1) * 3600)
            sample.agents.append(AgentManifest(
                id: AgentID(planet: planet), planet: planet, planetMeaning: "", role: role, summary: role,
                orbit: .projetos, trigger: .event(.task), model: kepler.model, isEnabled: true,
                createdAt: created, updatedAt: created
            ))
        }
        return sample
    }()

    /// `--demo=ferramentas`: a Vega, planeta com ferramentas que cuida do site, com um comando
    /// esperando a sua aprovação.
    func withToolPlanet() -> DemoSystem {
        var sample = self
        let created = (sample.agents.map(\.createdAt).max() ?? Date()).addingTimeInterval(3600)
        let home = NSHomeDirectory()
        var vega = AgentManifest(
            id: AgentID("vega"), planet: "Vega", planetMeaning: "A estrela que foi a polar há 14 mil anos e voltará a ser.",
            role: "Cuida do site", summary: "Confere as dependências do site toda manhã e propõe o que atualizar.",
            orbit: .maquina, trigger: .schedule(cron: "0 9 * * 1-5"), model: ModelRef(provider: .anthropic, model: "claude-sonnet-5-5"),
            autonomy: .suggest, permissions: [.useWeb, .readFiles, .writeFiles, .runCommands, .createNotes], outputs: [.summary],
            isEnabled: true, createdAt: created, updatedAt: created
        )
        vega.tools = AgentTools(
            folders: [FolderGrant(path: home + "/Dev/site", canWrite: true), FolderGrant(path: home + "/Documents/Notas")],
            sites: ["github.com", "registry.npmjs.org"], maxMinutes: 10
        )
        sample.agents.append(vega)
        let input = UUID()
        let decision = Decision(
            agent: vega.id, input: input, correlationID: input, verdict: .needsApproval, confidence: .high,
            summary: "Atualizar o Astro para 5.2 e rodar o build",
            steps: [
                ReasoningStep(kind: .info, text: "Leu site/package.json"),
                ReasoningStep(kind: .info, text: "Pesquisou na web: astro 5.2 release notes"),
                ReasoningStep(kind: .info, text: "Abriu github.com/withastro/astro/releases"),
                ReasoningStep(kind: .ok, text: "A 5.2 corrige o build com imagens remotas, que o site usa."),
            ],
            rulesApplied: [], usage: Usage(model: vega.model, inputTokens: 18_400, outputTokens: 1_250, latencyMs: 74_000),
            outputs: [], createdAt: Date().addingTimeInterval(-25 * 60)
        )
        sample.decisions.insert(decision, at: 0)
        let action = AgentAction(kind: .runCommand, folder: home + "/Dev/site", command: "npm install astro@5.2 && npm run build")
        sample.approvals.append(ApprovalRequest(
            agent: vega.id, decision: decision.id, title: decision.summary,
            proposed: [OrbitEvent(emitter: .agent(vega.id), payload: .action(action), correlationID: input)],
            createdAt: decision.createdAt, notice: "Roda “\(action.command)” em site."
        ))
        return sample
    }

    /// `--demo=limites`: a amostra com um agente dos limites do Claude Code (disparado por métrica),
    /// ligado à fonte com "Só quando passar de 90%". É o que a estrela da fonte e a ligação dela
    /// precisam para aparecer no Sistema.
    func withClaudeCodeWatch() -> DemoSystem {
        var sample = self
        let created = (sample.agents.map(\.createdAt).max() ?? Date()).addingTimeInterval(3600)
        let cassini = AgentManifest(
            id: AgentID("cassini"), planet: "Cassini", planetMeaning: "A sonda que passou 13 anos em volta de Saturno.",
            role: "Vigia do plano", summary: "Avisa quando o plano do Claude Code passa de 90%.",
            orbit: .maquina, trigger: .event(.metric), model: ModelRef(provider: .anthropic, model: "claude-haiku-5-5"),
            autonomy: .act, permissions: [.notify], outputs: [.alert],
            isEnabled: true, createdAt: created, updatedAt: created
        )
        sample.agents.append(cassini)
        sample.trajectories.append(Trajectory(
            from: .source(.claudeCode), to: cassini.id, carries: [.metric],
            condition: Rule(kind: .condition, text: ConditionPreset.above90.rawValue)
        ))
        return sample
    }

    /// `--demo=ligacoes`: a carga de demonstração mais o Draugr, que escuta o WhatsApp e leva as
    /// urgências ao Kepler (só quando a urgência for URGENTE). A ligação Draugr → Kepler tem o que
    /// passou hoje para o inspetor da trajetória mostrar.
    static let linked: DemoSystem = {
        var sample = DemoSystem.design
        let day = Calendar.current.startOfDay(for: Date())
        guard let proxima = sample.agents.first(where: { $0.id == AgentID("proxima") }) else { return sample }
        let draugr = AgentManifest(
            id: AgentID("draugr"), planet: "Draugr", planetMeaning: "Um dos primeiros exoplanetas, em volta de um pulsar.",
            role: "Radar de urgências", summary: "Avisa quando algo parou ou vai atrasar uma entrega.",
            orbit: .comunicacao, trigger: .event(.message), sources: [SourceRef(source: .whatsapp)],
            filters: proxima.filters.filter { if case .never = $0 { false } else { true } },
            model: ModelRef(provider: .anthropic, model: "claude-haiku-5-5"), autonomy: .act,
            permissions: [.readMessages, .notify, .createTasks], outputs: [.alert, .task],
            isEnabled: true, createdAt: proxima.createdAt.addingTimeInterval(30), updatedAt: proxima.createdAt
        )
        sample.agents.insert(draugr, at: 1)
        sample.trajectories += [
            Trajectory(from: .source(.whatsapp), to: draugr.id, carries: [.message]),
            Trajectory(
                from: .agent(draugr.id), to: AgentID("kepler"), carries: [.task],
                condition: Rule(kind: .condition, text: "Só quando a urgência for URGENTE")
            ),
        ]
        sample.flow.counts["source:whatsapp>draugr"] = 5
        sample.flow.counts["agent:draugr>kepler"] = 2
        sample.flow.outputs[draugr.id] = [.alert: 2, .task: 2]
        sample.flow.passages["agent:draugr>kepler"] = [
            TrajectoryPassage(at: day.addingTimeInterval(15 * 3600 + 12 * 60), text: "Impressora 2 parou → tarefa em Loja"),
            TrajectoryPassage(at: day.addingTimeInterval(11 * 3600 + 20 * 60), text: "Pedido 1043 atrasado → tarefa em Loja"),
        ]
        return sample
    }()
}
