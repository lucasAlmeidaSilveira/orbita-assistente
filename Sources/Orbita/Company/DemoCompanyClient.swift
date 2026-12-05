import Foundation
import OrbitaCore

/// A empresa de demonstração (`--demo=empresa`): tudo em memória, sem Helper e sem modelo. Serve
/// para conferir as telas e para as prévias; as respostas são frases prontas.
final class DemoCompanyClient: CompanyClient, @unchecked Sendable {
    enum Sample: String, Sendable {
        /// A equipe do desenho: Ceres, Titã, Io e Europa, com conversas e uma proposta esperando.
        case team = "empresa"
        /// O primeiro dia: só o Lume.
        case empty = "empresa-vazia"
    }

    private let company: DemoCompany

    init(sample: Sample = .team, claudeCode: ClaudeCodeStatus? = DemoCompany.connected, replyDelay: Duration = .milliseconds(500)) {
        company = DemoCompany(sample: sample, claudeCode: claudeCode, replyDelay: replyDelay)
    }

    func send(_ request: CompanyRequest) async throws -> CompanyResponse {
        await company.handle(request)
    }

    func subscribe() async throws -> AsyncStream<CompanyUpdate> {
        await company.updates()
    }
}

/// Cliente que sempre falha: o que as telas mostram sem o Helper (prévias e testes).
struct DeadCompanyClient: CompanyClient {
    func send(_ request: CompanyRequest) async throws -> CompanyResponse { throw RuntimeClientError.unavailable }
    func subscribe() async throws -> AsyncStream<CompanyUpdate> { throw RuntimeClientError.unavailable }
}

actor DemoCompany {
    static let connected = ClaudeCodeStatus(state: .connected, version: "2.1.337", authMethod: ClaudeCodeStatus.planAuthMethod, plan: "max")

    private var agents: [Agent] = []
    private var conversations: [Conversation] = []
    private var messages: [UUID: [ConversationMessage]] = [:]
    private var proposals: [Proposal] = []
    private var thinking: Set<UUID> = []
    private var manual = CompanyManual.empty
    private var shiftIsOn = false
    private var claudeCode: ClaudeCodeStatus?
    private var plan = PlanUsageState.disconnected
    private let replyDelay: Duration
    private var subscribers: [UUID: AsyncStream<CompanyUpdate>.Continuation] = [:]
    /// A hora das mensagens de exemplo: hoje às 9h, para as capturas saírem iguais.
    private var clock = Calendar.current.startOfDay(for: Date()).addingTimeInterval(9 * 3600)

    init(sample: DemoCompanyClient.Sample, claudeCode: ClaudeCodeStatus?, replyDelay: Duration) {
        self.claudeCode = claudeCode
        self.replyDelay = replyDelay
        // No `init` o relógio é uma variável daqui: o do actor só anda depois.
        let start = clock
        var time = start
        func step() -> Date {
            time.addTimeInterval(45)
            return time
        }
        let lume = Conversation(number: 1, kind: .lume, createdAt: start)
        conversations = [lume]
        messages[lume.id] = []
        guard sample == .team else { return }

        manual = CompanyManual(
            text: "Somos uma equipe pequena que cuida do Órbita. Respostas curtas e diretas. Quem não sabe diz que não sabe. Mudança de código só com proposta aprovada pelo Lucas.",
            updatedAt: start
        )
        agents = [
            Agent(
                id: AgentID("ceres"), planet: "Ceres", role: "Tech lead",
                context: "Você é a Ceres, tech lead da equipe. Recebe as demandas, decide a prioridade e diz quem cuida de cada uma. Quando uma demanda é vaga, pergunta antes de distribuir.",
                skills: [.coordinate], model: ModelRef(provider: .anthropic, model: "claude-fable-5-2"), color: .amber, createdAt: start
            ),
            Agent(
                id: AgentID("tita"), planet: "Titã", role: "Engenharia de prompt",
                context: "Você é a Titã, engenheira de prompt. Lê o contexto dos colegas, aponta o que está vago ou contraditório e propõe o texto novo, sempre com o antes e o depois.",
                skills: [.prompts, .web], memory: "O Lucas prefere exemplos concretos a regras gerais.", color: .violet,
                createdAt: start.addingTimeInterval(60)
            ),
            Agent(
                id: AgentID("io"), planet: "Io", role: "Desenvolvimento",
                context: "Você é o Io, desenvolvedor. Lê o código antes de opinar, propõe a mudança com o plano e os testes, e só altera depois da aprovação.",
                skills: [.code], color: .cyan, createdAt: start.addingTimeInterval(120)
            ),
            Agent(
                id: AgentID("europa"), planet: "Europa", role: "Demandas",
                context: "Você é a Europa. Guarda os pedidos que chegam, com quem pediu e quando, e avisa a Ceres do que é novo.",
                skills: [.readWhatsApp], model: ModelRef(provider: .anthropic, model: "claude-haiku-5-5"), color: .green,
                createdAt: start.addingTimeInterval(180)
            ),
        ]
        let tita = Conversation(number: 2, kind: .direct(AgentID("tita")), createdAt: start)
        conversations.append(tita)
        messages[tita.id] = [
            ConversationMessage(conversationID: tita.id, author: .user, text: "O contexto do Io está bom?", createdAt: step()),
            ConversationMessage(
                conversationID: tita.id, author: .agent(AgentID("tita")),
                text: "Está curto, e isso é bom. Falta dizer o que ele faz quando o teste falha: hoje ele não sabe se tenta de novo ou se te chama. Sugiro uma linha: \"Teste que falha duas vezes vira pergunta para o Lucas\".",
                createdAt: step()
            ),
        ]
        let draft = AgentDraft(
            planet: "Calisto", role: "Revisão de código",
            context: "Você é a Calisto, revisora de código. Lê cada proposta do Io antes de ela chegar ao Lucas e aponta o que pode quebrar, em até cinco linhas. Não reescreve: aponta.",
            skills: [.code]
        )
        let proposal = Proposal(
            conversationID: lume.id, author: .lume, kind: .createAgent(draft), title: "Criar Calisto",
            detail: "Revisão de código · Sonnet 5.5 · Código", createdAt: start
        )
        proposals = [proposal]
        messages[lume.id] = [
            ConversationMessage(conversationID: lume.id, author: .user, text: "Quero alguém que revise o que o Io propõe antes de chegar em mim.", createdAt: step()),
            ConversationMessage(
                conversationID: lume.id, author: .lume,
                text: "Proponho a Calisto, revisora de código. Ela lê cada proposta do Io e aponta o que pode quebrar, sem reescrever. Fica com a habilidade Código, só para ler.",
                createdAt: step()
            ),
            ConversationMessage(conversationID: lume.id, author: .lume, text: proposal.title, proposalID: proposal.id, createdAt: time),
        ]
        clock = time
    }

    private func tick() -> Date {
        clock.addTimeInterval(45)
        return clock
    }

    // MARK: Avisos

    func updates() -> AsyncStream<CompanyUpdate> {
        let id = UUID()
        let (stream, continuation) = AsyncStream.makeStream(of: CompanyUpdate.self, bufferingPolicy: .bufferingNewest(100))
        subscribers[id] = continuation
        continuation.onTermination = { [weak self] _ in Task { await self?.unsubscribe(id) } }
        return stream
    }

    private func unsubscribe(_ id: UUID) { subscribers[id] = nil }

    private func broadcast(_ update: CompanyUpdate) {
        subscribers.values.forEach { $0.yield(update) }
    }

    private func snapshot() -> CompanySnapshot {
        var activity: [AgentID: AgentActivity] = [:]
        for agent in agents {
            let direct = conversations.first { $0.agent == agent.id }
            activity[agent.id] = direct.map { thinking.contains($0.id) } == true ? .working : .idle
        }
        let summaries = conversations.sorted { $0.updatedAt > $1.updatedAt }.map { conversation in
            let last = messages[conversation.id]?.last
            return ConversationSummary(conversation: conversation, lastAuthor: last?.author, lastText: last.map { String($0.text.prefix(120)) })
        }
        return CompanySnapshot(
            agents: agents, activity: activity, shiftIsOn: shiftIsOn, conversations: summaries,
            proposals: proposals.filter { $0.state == .pending },
            lumeIsThinking: conversations.first.map { thinking.contains($0.id) } ?? false
        )
    }

    private func detail(_ conversation: Conversation) -> ConversationDetail {
        ConversationDetail(
            conversation: conversation, messages: messages[conversation.id] ?? [],
            proposals: proposals.filter { $0.conversationID == conversation.id }, isThinking: thinking.contains(conversation.id)
        )
    }

    private func append(_ message: ConversationMessage) {
        messages[message.conversationID, default: []].append(message)
        if let index = conversations.firstIndex(where: { $0.id == message.conversationID }) {
            conversations[index].updatedAt = message.createdAt
        }
    }

    private func publish(_ conversation: UUID) {
        if let found = conversations.first(where: { $0.id == conversation }) { broadcast(.conversation(detail(found))) }
        broadcast(.snapshot(snapshot()))
    }

    // MARK: Pedidos

    func handle(_ request: CompanyRequest) -> CompanyResponse {
        switch request {
        case .snapshot:
            return .snapshot(snapshot())
        case .setShift(let isOn):
            shiftIsOn = isOn
            broadcast(.snapshot(snapshot()))
            return .snapshot(snapshot())
        case .lumeConversation:
            return .conversation(detail(conversations[0]))
        case .directConversation(let agent):
            guard agents.contains(where: { $0.id == agent }) else { return .failure(message: "Esse agente não existe mais.") }
            if let existing = conversations.first(where: { $0.agent == agent }) { return .conversation(detail(existing)) }
            let conversation = Conversation(number: (conversations.map(\.number).max() ?? 0) + 1, kind: .direct(agent), createdAt: tick())
            conversations.append(conversation)
            broadcast(.snapshot(snapshot()))
            return .conversation(detail(conversation))
        case .conversation(let id):
            guard let conversation = conversations.first(where: { $0.id == id }) else { return .failure(message: "Essa conversa não existe mais.") }
            return .conversation(detail(conversation))
        case .send(let id, let text):
            guard let conversation = conversations.first(where: { $0.id == id }) else { return .failure(message: "Essa conversa não existe mais.") }
            append(ConversationMessage(conversationID: id, author: .user, text: text, createdAt: tick()))
            thinking.insert(id)
            publish(id)
            Task { await self.reply(in: conversation, to: text) }
            return .conversation(detail(conversation))
        case .clearLumeConversation:
            let lume = conversations[0]
            messages[lume.id] = []
            proposals.removeAll { $0.conversationID == lume.id }
            thinking.remove(lume.id)
            publish(lume.id)
            return .conversation(detail(lume))
        case .answerProposal(let id, let answer):
            guard let index = proposals.firstIndex(where: { $0.id == id }) else { return .failure(message: "Essa proposta não existe mais.") }
            if proposals[index].state == .pending { resolve(index, with: answer) }
            publish(proposals[index].conversationID)
            return conversations.first { $0.id == proposals[index].conversationID }.map { .conversation(detail($0)) } ?? .ok
        case .updateAgent(let incoming):
            guard let index = agents.firstIndex(where: { $0.id == incoming.id }) else { return .failure(message: "Esse agente não existe mais.") }
            let issues = AgentValidator().validate(incoming, existing: agents, mode: .update)
            guard issues.isEmpty else { return .invalid(issues) }
            var edited = incoming
            edited.version = agents[index].version + 1
            agents[index] = edited
            broadcast(.snapshot(snapshot()))
            return .snapshot(snapshot())
        case .deleteAgent(let id):
            agents.removeAll { $0.id == id }
            for conversation in conversations where conversation.agent == id { messages[conversation.id] = nil }
            conversations.removeAll { $0.agent == id }
            broadcast(.snapshot(snapshot()))
            return .snapshot(snapshot())
        case .manual:
            return .manual(manual)
        case .updateManual(let text):
            manual = CompanyManual(text: text.trimmingCharacters(in: .whitespacesAndNewlines), updatedAt: tick())
            return .manual(manual)
        case .usage:
            let lines = [UsageReport.Line(account: .lume, tokens: 18_400, calls: 3, costUSD: nil)]
                + agents.enumerated().map { UsageReport.Line(account: $1.id, tokens: 6_200 * ($0 + 1), calls: $0 + 1, costUSD: nil) }
            return .usage(UsageReport(lines: lines))
        case .claudeCodeStatus, .refreshClaudeCode, .confirmClaudeCodeAuth:
            return .claudeCode(claudeCode)
        case .claudeCodeLogin:
            return .ok
        case .planUsageStatus, .planUsageConnect, .planUsageDisconnect, .planUsageRefresh, .setPlanUsagePreferences:
            return .planUsage(plan)
        }
    }

    private func resolve(_ index: Int, with answer: ProposalAnswer) {
        proposals[index].resolvedAt = tick()
        guard answer == .approve else {
            proposals[index].state = .rejected
            return
        }
        proposals[index].state = .approved
        switch proposals[index].kind {
        case .createAgent(let draft):
            let agent = draft.agent(existing: agents, now: clock)
            if let issue = AgentValidator().validate(agent, existing: agents, mode: .create).first {
                proposals[index].state = .failed
                proposals[index].note = issue.message
            } else {
                agents.append(agent)
            }
        case .editAgent(let id, let draft):
            if let position = agents.firstIndex(where: { $0.id == id }) {
                var edited = draft.applied(to: agents[position])
                edited.version += 1
                agents[position] = edited
            }
        case .editManual(let text):
            manual = CompanyManual(text: text, updatedAt: clock)
        }
    }

    /// A resposta pronta: o Lume propõe um agente quando pedem para criar; os agentes respondem
    /// dizendo que são de demonstração.
    private func reply(in conversation: Conversation, to text: String) async {
        try? await Task.sleep(for: replyDelay)
        guard thinking.contains(conversation.id) else { return }
        thinking.remove(conversation.id)
        switch conversation.kind {
        case .lume:
            if text.lowercased().contains("cri") {
                let draft = AgentDraft(
                    planet: "Ganimedes", role: "Pesquisa",
                    context: "Você é o Ganimedes, pesquisador. Recebe uma pergunta, procura, e devolve o que achou em até dez linhas, com a fonte de cada afirmação.",
                    skills: [.web]
                )
                let proposal = Proposal(
                    conversationID: conversation.id, author: .lume, kind: .createAgent(draft), title: "Criar Ganimedes",
                    detail: "Pesquisa · Sonnet 5.5 · Web", createdAt: tick()
                )
                proposals.append(proposal)
                append(ConversationMessage(
                    conversationID: conversation.id, author: .lume,
                    text: "Proponho o Ganimedes, pesquisador. Ele devolve o que achou em até dez linhas, com a fonte.", createdAt: proposal.createdAt
                ))
                append(ConversationMessage(
                    conversationID: conversation.id, author: .lume, text: proposal.title, proposalID: proposal.id, createdAt: proposal.createdAt
                ))
                broadcast(.proposalAdded(proposal))
            } else {
                append(ConversationMessage(
                    conversationID: conversation.id, author: .lume,
                    text: "Esta é a demonstração: aqui eu só mostro como a conversa fica. Peça para criar um agente e eu proponho um.",
                    createdAt: tick()
                ))
            }
        case .direct(let agent):
            let planet = agents.first { $0.id == agent }?.planet ?? agent.rawValue
            append(ConversationMessage(
                conversationID: conversation.id, author: .agent(agent),
                text: "Sou \(planet), na demonstração. Com o Helper no ar, eu respondo de verdade pelo Claude Code.",
                createdAt: tick()
            ))
        }
        publish(conversation.id)
    }
}
