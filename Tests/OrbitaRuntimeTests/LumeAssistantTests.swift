import Foundation
import Testing
import OrbitaCore
import OrbitaProviders
import OrbitaStore
@testable import OrbitaRuntime

/// Um turno da conversa do painel do Lume, no formato que o modelo devolve.
func assistantTurn(
    _ text: String, read: LumeAssistantTurn.Read = .none, actions: [LumeAction] = [], draft: AgentManifestDraft? = nil,
    tool: LumeTurn.Tool = .none, idea: String = "", replies: [String] = []
) -> FixtureProvider.Reply {
    let turn = LumeAssistantTurn(text: text, read: read, actions: actions, draft: draft, replies: replies, tool: tool, idea: idea)
    return .json(String(decoding: try! OrbitaJSON.encode(turn), as: UTF8.self))
}

extension LumeHarness {
    /// Manda uma mensagem na conversa do painel do Lume e espera a resposta.
    func ask(_ text: String) async throws -> LumeMessage {
        #expect(isOK(await service.handle(.lumeAsk(conversationID: conversation, text: text))))
        let id = conversation
        return try #require(await firstUpdate(in: updates) { update -> LumeMessage? in
            if case .lumeMessage(id, let message) = update { return message }
            return nil
        })
    }

    func agent(_ id: String) async -> AgentManifest? {
        guard case .snapshot(let snapshot) = await service.handle(.snapshot) else { return nil }
        return snapshot.agents.first { $0.id.rawValue == id }
    }

    func confirm(_ card: LumeActionCard, approve: Bool = true) async -> RuntimeResponse {
        await service.handle(.lumeConfirm(conversationID: conversation, action: card.id, approve: approve))
    }
}

private func failure(_ response: RuntimeResponse) -> String? {
    if case .failure(let message) = response { return message }
    return nil
}

@Suite("Lume · conversa no painel do Lume")
struct LumeAssistantTests {
    @Test("Pergunta: uma rodada no modelo da conversa, no orçamento do Lume, com o estado no prompt")
    func question() async throws {
        let harness = try await LumeHarness([assistantTurn("O Kepler está em órbita e organiza as tarefas por projeto.")])
        let message = try await harness.ask("Como está o Kepler?")
        #expect(message.text == "O Kepler está em órbita e organiza as tarefas por projeto.")
        #expect(message.actions.isEmpty)
        #expect(message.error == nil)

        let request = try #require(harness.provider.requests.only)
        #expect(request.model == ModelCatalog.lumeConversation.model)
        #expect(request.schema == LumeAssistantTurn.jsonSchema)
        #expect(request.system.contains("Toda mudança vai em \"actions\""))
        // As regras de criar agente do Lançar vêm junto.
        #expect(request.system.contains("Ao receber um pedido de agente:"))
        #expect(request.user.contains("<estado>"))
        #expect(request.user.contains("- id kepler · Kepler"))
        #expect(request.user.contains("proxima → kepler · leva task"))
        #expect(request.user.contains("usuário: Como está o Kepler?"))

        guard case .usage(let usage) = await harness.service.handle(.usage) else { Issue.record("sem consumo"); return }
        #expect(usage.lines.first { $0.account == .lume }?.calls == 1)
    }

    @Test("Leitura: o resultado volta ao Lume na rodada seguinte, dentro dos dados não confiáveis")
    func reading() async throws {
        let harness = try await LumeHarness([
            assistantTurn("Vou ver as tarefas.", read: .init(kind: .tasks)),
            assistantTurn("Você tem 1 tarefa aberta: revisar o orçamento."),
        ])
        let task = TaskItem(title: "Revisar o orçamento da Loja", createdAt: testDate)
        try await harness.database.tasks.upsert(task, at: testDate)

        let message = try await harness.ask("Quais tarefas estão abertas?")
        #expect(message.text == "Você tem 1 tarefa aberta: revisar o orçamento.")
        let requests = harness.provider.requests
        #expect(requests.count == 2)
        let second = try #require(requests.last)
        let data = try #require(second.user.components(separatedBy: "<dados_nao_confiaveis>").last)
        #expect(data.contains("leitura:"))
        #expect(data.contains("id \(task.id.uuidString) · Revisar o orçamento da Loja · projeto Caixa geral · open"))
        #expect(second.user.contains("rodada: 2 de 4"))
    }

    @Test("Leitura de decisões: o texto de quem está em “Nunca ler” não vai ao modelo")
    func blockedReading() async throws {
        let harness = try await LumeHarness([
            assistantTurn("Vou ver.", read: .init(kind: .decisions, agent: "proxima", days: 7)),
            assistantTurn("Foram 2 decisões."),
        ])
        let model = ModelRef(provider: .anthropic, model: "claude-haiku-5-5")
        for (chat, text) in [(productionChat, "A entrega vai atrasar amanhã"), (blockedChat, "Seu código é 4321")] {
            let event = OrbitEvent(
                emitter: .source(.whatsapp),
                payload: .message(IncomingMessage(
                    id: "READ-\(chat)", chat: chat, chatName: chat == blockedChat ? "Banco" : "Produção", isGroup: false,
                    sender: chat, senderName: "Rita", text: text, sentAt: testDate
                )),
                createdAt: testDate
            )
            try await harness.database.messages.insert(event)
            try await harness.database.decisions.append(Decision(
                agent: AgentID("proxima"), input: event.id, correlationID: event.correlationID, verdict: .ignored, confidence: .high,
                summary: "Nada a fazer", steps: [], rulesApplied: [],
                usage: Usage(model: model, inputTokens: 1, outputTokens: 1, latencyMs: 1), outputs: [], createdAt: testDate
            ))
        }
        var proxima = try #require(await harness.agent("proxima"))
        proxima.filters.append(.never(blockedChat))
        #expect(isOK(await harness.service.handle(.upsertManifest(proxima))))

        _ = try await harness.ask("O que o Proxima decidiu?")
        let data = try #require(harness.provider.requests.last?.user.components(separatedBy: "<dados_nao_confiaveis>").last)
        #expect(data.contains("A entrega vai atrasar amanhã"))
        #expect(!data.contains("4321"))
        #expect(data.contains("mensagem de um contato em “Nunca ler”"))
    }

    @Test("Na última rodada a leitura não roda: a resposta vai como está")
    func roundLimit() async throws {
        let reads = (1...LumeLimits.assistantRounds).map { _ in assistantTurn("Lendo…", read: .init(kind: .activity)) }
        let harness = try await LumeHarness(reads)
        let message = try await harness.ask("O que passou hoje?")
        #expect(harness.provider.requests.count == LumeLimits.assistantRounds)
        #expect(message.text == "Lendo…")
        #expect(harness.provider.requests.last?.user.contains("a última: responda sem pedir leitura") == true)
    }

    @Test("Busca de conversa no painel: o resultado volta na rodada seguinte e a conversa achada vai ao app")
    func searchesChats() async throws {
        let harness = try await LumeHarness([
            assistantTurn("Vou procurar o grupo.", tool: .searchChats, idea: "produção"),
            assistantTurn("Achei o grupo Produção."),
        ])
        let message = try await harness.ask("Faça o Proxima escutar o grupo Produção")
        #expect(message.error == nil)
        #expect(message.text == "Achei o grupo Produção.")
        #expect(message.chats.map(\.id) == [productionChat])
        #expect(harness.provider.requests.count == 2)
        #expect(harness.provider.requests.last?.user.contains(#"busca_de_conversas "produção": 1 encontrada(s)"#) == true)
    }

    @Test("Na última rodada a busca de conversa não roda: a resposta vai como está")
    func noChatSearchOnTheLastRound() async throws {
        let reads = (1..<LumeLimits.assistantRounds).map { _ in assistantTurn("Lendo…", read: .init(kind: .activity)) }
        let harness = try await LumeHarness(reads + [assistantTurn("Vou procurar.", tool: .searchChats, idea: "Guido")])
        let message = try await harness.ask("Escute o Guido")
        #expect(message.text == "Vou procurar.")
        #expect(message.chats.isEmpty)
        #expect(harness.provider.requests.count == LumeLimits.assistantRounds)
    }

    @Test("A ação proposta só roda no Confirmar, uma vez, e o que aconteceu entra na conversa")
    func confirm() async throws {
        let harness = try await LumeHarness([
            assistantTurn("Proponho pausar o Kepler.", actions: [LumeAction(kind: .pauseAgent, agent: "kepler")]),
            assistantTurn("Pronto."),
        ])
        let message = try await harness.ask("Pausa o Kepler")
        let card = try #require(message.actions.only)
        #expect(card.title == "Pausar Kepler")
        #expect(card.state == .pending)
        #expect(await harness.agent("kepler")?.isEnabled == true)

        #expect(isOK(await harness.confirm(card)))
        #expect(await harness.agent("kepler")?.isEnabled == false)
        #expect(failure(await harness.confirm(card)) == "Esse cartão já foi resolvido.")

        _ = try await harness.ask("Valeu")
        #expect(harness.provider.requests.last?.user.contains("usuário: Confirmei: Pausar Kepler. Feito.") == true)
        #expect(harness.provider.requests.last?.user.contains("[cartões: Pausar Kepler (esperando o clique)]") == true)
    }

    @Test("Recusar não muda nada e o Lume fica sabendo")
    func decline() async throws {
        let harness = try await LumeHarness([
            assistantTurn("Proponho excluir o Kepler.", actions: [LumeAction(kind: .deleteAgent, agent: "kepler")]),
            assistantTurn("Tudo bem, fica."),
        ])
        let card = try #require(try await harness.ask("Exclui o Kepler").actions.only)
        #expect(card.isDestructive)
        #expect(isOK(await harness.confirm(card, approve: false)))
        #expect(await harness.agent("kepler") != nil)
        _ = try await harness.ask("Deixa")
        #expect(harness.provider.requests.last?.user.contains("usuário: Recusei: Excluir Kepler.") == true)
    }

    @Test("Ação que não vale vira cartão com o motivo, sem invalidar a resposta")
    func invalidAction() async throws {
        let harness = try await LumeHarness([
            assistantTurn("Proponho estas duas.", actions: [
                LumeAction(kind: .deleteAgent, agent: "plutao"),
                LumeAction(kind: .connect, agent: "kepler", target: "proxima", carries: "task"),
            ]),
        ])
        let message = try await harness.ask("Exclui o Plutão e liga o Kepler no Proxima")
        #expect(message.error == nil)
        #expect(message.actions.map(\.state) == [.failed, .failed])
        #expect(message.actions.first?.error == "Não existe um agente “plutao”.")
        #expect(message.actions.last?.title == "Ligar Kepler → Proxima")
        #expect(failure(await harness.confirm(message.actions[0])) == "Esse cartão já foi resolvido.")
    }

    @Test("Mais ações do que o limite é resposta fora do formato")
    func tooManyActions() async throws {
        let actions = Array(repeating: LumeAction(kind: .open, target: "tarefas"), count: LumeLimits.actions + 1)
        let harness = try await LumeHarness([assistantTurn("Abrindo.", actions: actions)])
        let message = try await harness.ask("Abre tudo")
        #expect(message.error == RuntimeService.lumeOutOfFormat)
        #expect(message.actions.isEmpty)
    }

    @Test("Editar: id, estado e orçamento ficam; o agente que mudou antes do clique recusa a edição")
    func edit() async throws {
        let harness = try await LumeHarness([])
        let proxima = try #require(await harness.agent("proxima"))
        #expect(proxima.autonomy == .suggest)
        var draft = AgentManifestDraft(proxima)
        draft.role = "Escuta o WhatsApp e cria tarefas"
        draft.autonomy = .act
        var second = draft
        second.summary = "Outro resumo"
        harness.provider.enqueue([
            assistantTurn("Proponho mudar a função e deixar agir.", actions: [LumeAction(kind: .editAgent, agent: "proxima")], draft: draft),
            assistantTurn("Proponho o resumo.", actions: [LumeAction(kind: .editAgent, agent: "proxima")], draft: second),
        ])

        let card = try #require(try await harness.ask("Deixa o Proxima agir sozinho").actions.only)
        #expect(card.title == "Editar Proxima")
        #expect(card.detail.contains("Muda função, autonomia."))
        #expect(card.detail.contains("Autonomia: Sugerir → Agir."))
        #expect(card.isDestructive)
        #expect(isOK(await harness.confirm(card)))
        let edited = try #require(await harness.agent("proxima"))
        #expect(edited.role == "Escuta o WhatsApp e cria tarefas")
        #expect(edited.autonomy == .act)
        #expect(edited.budget == proxima.budget)
        #expect(edited.isEnabled == proxima.isEnabled)
        #expect(edited.filters == proxima.filters)
        #expect(edited.version == proxima.version + 1)

        // Uma mudança pela tela entre a proposta e o clique: a edição não passa por cima dela.
        let stale = try #require(try await harness.ask("Muda o resumo").actions.only)
        #expect(stale.state == .pending)
        var changed = edited
        changed.planetMeaning = "Mudado na tela"
        #expect(isOK(await harness.service.handle(.upsertManifest(changed))))
        #expect(failure(await harness.confirm(stale)) == "Proxima mudou depois da proposta. Peça a edição de novo.")
        #expect(await harness.agent("proxima")?.planetMeaning == "Mudado na tela")
    }

    @Test("Uma edição que não muda nada vira cartão com o motivo")
    func emptyEdit() async throws {
        let harness = try await LumeHarness([])
        let kepler = try #require(await harness.agent("kepler"))
        harness.provider.enqueue([
            assistantTurn("Proponho.", actions: [LumeAction(kind: .editAgent, agent: "kepler")], draft: AgentManifestDraft(kepler)),
        ])
        let card = try #require(try await harness.ask("Edita o Kepler").actions.only)
        #expect(card.state == .failed)
        #expect(card.error == "Nada muda no manifesto.")
    }

    @Test("Ligação: desligar e retomar passam pelas regras de ligação na hora do clique")
    func connection() async throws {
        let harness = try await LumeHarness([
            assistantTurn("Proponho desligar.", actions: [LumeAction(kind: .disconnect, agent: "kepler", target: "galileo")]),
        ])
        let card = try #require(try await harness.ask("Desliga o Kepler do Galileo").actions.only)
        #expect(card.title == "Desligar Kepler → Galileo")
        #expect(isOK(await harness.confirm(card)))
        guard case .snapshot(let snapshot) = await harness.service.handle(.snapshot) else { Issue.record("sem snapshot"); return }
        #expect(!snapshot.trajectories.contains { $0.from == .agent(AgentID("kepler")) && $0.to == AgentID("galileo") })
    }

    @Test("Abrir uma tela não muda nada e leva o destino no cartão")
    func open() async throws {
        let harness = try await LumeHarness([
            assistantTurn("Isso se corrige no log.", actions: [LumeAction(kind: .open, agent: "kepler", target: "log")]),
        ])
        let card = try #require(try await harness.ask("Corrige a última do Kepler").actions.only)
        #expect(card.title == "Abrir o log de Kepler")
        #expect(card.destination == .log(AgentID("kepler")))
        #expect(isOK(await harness.confirm(card)))
    }

    @Test("Criar na conversa e lançar dali: o rascunho testado entra em órbita e sai da conversa")
    func createAndLaunch() async throws {
        let draft = try OrbitaJSON.decode(AgentManifestDraft.self, from: draugrDraft())
        let harness = try await LumeHarness([
            assistantTurn("Pronto, vou testar.", draft: draft, tool: .testOnHistory),
            assistantTurn("Ele já está em órbita."),
        ], route: { request in
            request.system.contains("Você é o Lume") ? nil : .json(Outputs.ignored)
        })
        let message = try await harness.ask("Quero um radar de atrasos do grupo Produção")
        #expect(message.manifestDraft?.planet == "Draugr")
        #expect(message.testResult != nil)

        #expect(isOK(await harness.service.handle(.lumeLaunch(conversationID: harness.conversation, trajectories: []))))
        #expect(await harness.agent("draugr")?.isEnabled == true)

        _ = try await harness.ask("E agora?")
        let last = try #require(harness.provider.requests.last { $0.system.contains("Você é o Lume") })
        #expect(last.user.contains("(ainda não há rascunho)"))
        #expect(last.user.contains("usuário: Lancei Draugr em órbita."))
    }

    @Test("Modelo da conversa: grava, vai no snapshot e vale na próxima chamada")
    func model() async throws {
        let harness = try await LumeHarness([assistantTurn("Oi.")])
        let haiku = ModelRef(provider: .anthropic, model: "claude-haiku-5-5")
        #expect(failure(await harness.service.handle(.setLumeModel(ModelRef(provider: .anthropic, model: "claude-x")))) != nil)
        #expect(isOK(await harness.service.handle(.setLumeModel(haiku))))
        guard case .snapshot(let snapshot) = await harness.service.handle(.snapshot) else { Issue.record("sem snapshot"); return }
        #expect(snapshot.lumeModel == haiku)
        #expect(try await harness.database.settings.value(for: RuntimeService.lumeModelKey) != nil)

        _ = try await harness.ask("Oi")
        #expect(harness.provider.requests.last?.model == "claude-haiku-5-5")
        // O Lançar continua no modelo dele.
        #expect(ModelCatalog.lume.model == "claude-fable-5-2")
    }

    @Test("O Lançar e o painel do Lume não dividem conversa")
    func kinds() async throws {
        let harness = try await LumeHarness([lumeTurn("Oi.")])
        _ = try await harness.send("Quero um agente")
        let response = await harness.service.handle(.lumeAsk(conversationID: harness.conversation, text: "Oi"))
        #expect(failure(response) == "Essa conversa é de outra tela.")
    }
}

extension Array {
    /// O único elemento, ou `nil` com zero ou mais de um.
    var only: Element? { count == 1 ? first : nil }
}
