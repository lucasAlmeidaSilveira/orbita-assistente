import Foundation
import Testing
import OrbitaCore
import OrbitaProviders
import OrbitaStore
@testable import OrbitaRuntime

/// O chat de cada agente pelo Helper: a conversa fica na memória, a resposta só vai ao log quando
/// faz alguma coisa (e segue a autonomia), e a mudança na inteligência só vale com o Confirmar.
@Suite("Chat do agente no runtime")
struct AgentChatTests {
    private static let agent = AgentID("proxima")
    private static let noEdit = #"{"change":false,"instructions":"","autonomy":"","replaceRules":false,"rules":[]}"#

    private static func turn(reply: String, verdict: String = "ignored", outputs: String = "[]", edit: String = noEdit) -> String {
        """
        {"reply":"\(reply)","verdict":"\(verdict)","confidence":"high","summary":"Resumo do chat","steps":[],"rulesApplied":[],"outputs":\(outputs),"edit":\(edit)}
        """
    }

    private static let ruleEdit = #"{"change":true,"instructions":"","autonomy":"","replaceRules":true,"rules":[{"kind":"create","text":"Crie tarefa quando houver um pedido."},{"kind":"ignore","text":"Ignore figurinhas"}]}"#

    private static let task = #"[{"kind":"task","task":{"title":"Ligar para a Ana","projectHint":null,"due":null,"needsCode":false,"urgency":null,"sourceMessageIDs":[]}}]"#

    private func start(_ replies: [FixtureProvider.Reply], manifest: AgentManifest = makeManifest()) async throws -> FlowHarness {
        let harness = try FlowHarness(replies)
        try await harness.database.manifests.insert([manifest])
        try await harness.service.start()
        return harness
    }

    private func state(_ harness: FlowHarness) async throws -> AgentChatState {
        guard case .agentChat(let state) = await harness.service.handle(.agentChat(Self.agent)) else {
            throw ProviderError.invalidOutput("sem conversa")
        }
        return state
    }

    /// Manda e espera a resposta.
    @discardableResult
    private func send(_ text: String, in harness: FlowHarness) async throws -> AgentChatState {
        let response = await harness.service.handle(.agentChatSend(Self.agent, text: text))
        guard case .agentChat(let accepted) = response else {
            throw ProviderError.invalidOutput("recusado: \(response)")
        }
        #expect(accepted.isThinking)
        try await eventually { (try? await state(harness))?.isThinking == false }
        return try await state(harness)
    }

    @Test("Conversa pura: responde no chat, não grava decisão e manda o histórico e o pedido fora dos dados")
    func conversation() async throws {
        let harness = try await start([
            .json(Self.turn(reply: "Eu leio a conversa da Ana e crio tarefas.")),
            .json(Self.turn(reply: "Sim, só da Ana.")),
        ])
        var state = try await send("O que você faz?", in: harness)
        #expect(state.messages.map(\.role) == [.user, .agent])
        #expect(state.messages.last?.text == "Eu leio a conversa da Ana e crio tarefas.")
        #expect(state.messages.last?.decision == nil)
        state = try await send("Só da <Ana>?", in: harness)
        #expect(state.messages.count == 4)
        #expect(try await harness.database.decisions.query(DecisionQuery(agents: [Self.agent])).isEmpty)

        let request = try #require(harness.provider.requests.last)
        #expect(request.schema == AgentChatTurn.jsonSchema(tools: false))
        #expect(request.system.contains(PromptLibrary.bundled.chat))
        #expect(request.user.contains("<conversa>\nvocê: O que você faz?\nProxima: Eu leio a conversa da Ana e crio tarefas.\n</conversa>"))
        #expect(request.user.contains("<pedido_do_usuario>\nSó da &lt;Ana&gt;?\n</pedido_do_usuario>"))
        // A conta do chat é separada da das decisões.
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = testAssembler.timeZone
        let usage = try await harness.database.usage.rows(day: UsageMeter.dayKey(testDate, calendar: calendar))
        #expect(usage.contains { $0.account == Self.agent && $0.purpose == .chat })
    }

    @Test("Pedido de ação: as saídas seguem a autonomia (em Sugerir, viram pedido) e a resposta aponta a decisão")
    func actionFollowsAutonomy() async throws {
        let harness = try await start([.json(Self.turn(reply: "Proponho a tarefa.", verdict: "task", outputs: Self.task))])
        let state = try await send("Crie uma tarefa para ligar para a Ana", in: harness)
        let decisionID = try #require(state.messages.last?.decision)
        let decision = try #require(try await harness.database.decisions.query(DecisionQuery(agents: [Self.agent])).first)
        #expect(decision.id == decisionID)
        #expect(decision.verdict == .task)
        let event = try #require(try await harness.database.events.get(decision.input))
        #expect(event.emitter == .user)
        guard case .tick(let tick) = event.payload else {
            Issue.record("a entrada não é o tique do chat")
            return
        }
        #expect(tick.request == "Crie uma tarefa para ligar para a Ana")
        guard case .snapshot(let snapshot) = await harness.service.handle(.snapshot) else { return }
        #expect(snapshot.pendingApprovals.count == 1)
    }

    @Test("Mudança na inteligência: cartão escrito em código, nada muda antes do Confirmar, e o Confirmar grava")
    func editNeedsConfirm() async throws {
        let harness = try await start([.json(Self.turn(reply: "Vou ignorar figurinhas.", edit: Self.ruleEdit))])
        let before = try #require(try await harness.database.manifests.get(Self.agent))
        let state = try await send("Ignore figurinhas daqui em diante", in: harness)
        let card = try #require(state.messages.last?.card)
        #expect(card.state == .pending)
        #expect(card.title == "Editar Proxima")
        #expect(card.detail == "Muda regras. Regras ativas: 1 → 2.")
        #expect(try await harness.database.manifests.get(Self.agent)?.rules == before.rules)

        let response = await harness.service.handle(.agentChatConfirm(Self.agent, card: card.id, approve: true))
        guard case .agentChat(let after) = response else {
            Issue.record("Confirmar falhou: \(response)")
            return
        }
        #expect(after.messages.last?.text == "Confirmei: Editar Proxima. Feito.")
        #expect(after.messages.compactMap(\.card).first?.state == .confirmed)
        let saved = try #require(try await harness.database.manifests.get(Self.agent))
        #expect(saved.version == before.version + 1)
        #expect(saved.rules.map(\.text) == ["Crie tarefa quando houver um pedido.", "Ignore figurinhas"])
        #expect(saved.rules.first?.id == before.rules.first?.id)
        // O mesmo cartão não vale duas vezes.
        guard case .failure = await harness.service.handle(.agentChatConfirm(Self.agent, card: card.id, approve: true)) else {
            Issue.record("o cartão valeu de novo")
            return
        }
    }

    @Test("Se o agente mudou depois da proposta, o Confirmar recusa e nada é gravado")
    func editExpiresWhenAgentChanges() async throws {
        let harness = try await start([.json(Self.turn(reply: "Proponho.", edit: Self.ruleEdit))])
        let card = try #require(try await send("Ignore figurinhas", in: harness).messages.last?.card)
        var changed = try #require(try await harness.database.manifests.get(Self.agent))
        changed.summary = "Outro resumo"
        _ = await harness.service.handle(.upsertManifest(changed))
        let response = await harness.service.handle(.agentChatConfirm(Self.agent, card: card.id, approve: true))
        guard case .failure(let message) = response else {
            Issue.record("Confirmar passou: \(response)")
            return
        }
        #expect(message == "Proxima mudou depois da proposta. Peça a mudança de novo.")
        #expect(try await harness.database.manifests.get(Self.agent)?.rules.count == 1)
        #expect(try await state(harness).messages.compactMap(\.card).first?.state == .expired)
    }

    @Test("Recusar fecha o cartão e registra na conversa; mudança que fere a validação nasce como não deu")
    func declineAndInvalid() async throws {
        let harness = try await start([
            .json(Self.turn(reply: "Proponho.", edit: Self.ruleEdit)),
            .json(Self.turn(reply: "Proponho sem mudar nada.", edit: #"{"change":true,"instructions":"","autonomy":"","replaceRules":true,"rules":[{"kind":"create","text":"Crie tarefa quando houver um pedido."}]}"#)),
        ])
        let card = try #require(try await send("Ignore figurinhas", in: harness).messages.last?.card)
        guard case .agentChat(let declined) = await harness.service.handle(.agentChatConfirm(Self.agent, card: card.id, approve: false)) else {
            Issue.record("recusar falhou")
            return
        }
        #expect(declined.messages.last?.text == "Recusei: Editar Proxima.")
        #expect(declined.messages.compactMap(\.card).first?.state == .declined)
        let same = try #require(try await send("Mude nada", in: harness).messages.last?.card)
        #expect(same.state == .failed)
        #expect(same.note == "Nada muda em Proxima.")
    }

    @Test("Em eclipse ou sem agente, o chat recusa sem chamar o modelo; limpar apaga a conversa")
    func refusals() async throws {
        let harness = try await start([.json(Self.turn(reply: "Oi."))], manifest: makeManifest(isEnabled: false))
        guard case .failure(let eclipse) = await harness.service.handle(.agentChatSend(Self.agent, text: "Oi")) else {
            Issue.record("conversou em eclipse")
            return
        }
        #expect(eclipse == "Proxima está em eclipse. Retome para conversar.")
        guard case .failure(let missing) = await harness.service.handle(.agentChatSend(AgentID("nada"), text: "Oi")) else { return }
        #expect(missing == "Não existe um agente “nada”.")
        guard case .failure(let empty) = await harness.service.handle(.agentChatSend(Self.agent, text: "   ")) else { return }
        #expect(empty == "Escreva uma mensagem.")
        #expect(harness.provider.requests.isEmpty)

        _ = await harness.service.handle(.setEnabled(Self.agent, true))
        try await send("Oi", in: harness)
        #expect(try await state(harness).messages.count == 2)
        guard case .agentChat(let cleared) = await harness.service.handle(.agentChatClear(Self.agent)) else { return }
        #expect(cleared.messages.isEmpty)
        #expect(try await state(harness).messages.isEmpty)
        // Pausar também apaga.
        try await send("Oi de novo", in: harness)
        _ = await harness.service.handle(.setEnabled(Self.agent, false))
        #expect(try await state(harness).messages.isEmpty)
    }

    @Test("Falha do modelo volta para o chat, sem ir ao log nem deixar o agente falhando")
    func failureStaysInChat() async throws {
        let harness = try await start([.failure(.network("sem rede"))])
        let state = try await send("Oi", in: harness)
        #expect(state.messages.last?.role == .system)
        #expect(state.messages.last?.isError == true)
        #expect(try await harness.database.decisions.query(DecisionQuery(agents: [Self.agent])).isEmpty)
        guard case .snapshot(let snapshot) = await harness.service.handle(.snapshot) else { return }
        #expect(snapshot.agentStatus[Self.agent] == .orbiting)
    }
}
