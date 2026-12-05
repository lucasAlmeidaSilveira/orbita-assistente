import Foundation
import Testing
import OrbitaCore
import OrbitaProviders
import OrbitaStore
@testable import OrbitaRuntime

/// Os caminhos das etapas 1 e 2 com o `claude` deste Mac, sem o Helper e num banco em memória.
/// Só roda a pedido, porque chama o modelo (conta no limite do plano):
///
///     ORBITA_REAL_CLAUDE=1 Scripts/test.sh --filter CompanyRealClaudeTests
///     ORBITA_REAL_CLAUDE=1 Scripts/test.sh --filter CompanyRealClaudeTests/stageTwo
@Suite("Empresa pelo Claude Code de verdade", .enabled(if: ProcessInfo.processInfo.environment["ORBITA_REAL_CLAUDE"] != nil))
struct CompanyRealClaudeTests {
    @Test("O Lume propõe um agente, o Aprovar cria, e o agente responde na conversa direta com o expediente desligado", .timeLimit(.minutes(15)))
    func stageOne() async throws {
        let connection = ClaudeCodeConnection()
        let provider = ClaudeCodeProvider(connection: connection)
        let company = Company(database: try OrbitaDatabase.inMemory(), provider: provider, claudeCode: connection)
        try await company.start()

        guard case .claudeCode(let status?) = await company.handle(.refreshClaudeCode) else {
            Issue.record("o Helper não leu o Claude Code")
            return
        }
        try #require(status.isReady, "o Claude Code não está pronto: \(status.text)")

        guard case .conversation(let opened) = await company.handle(.lumeConversation) else {
            Issue.record("a conversa com o Lume não abriu")
            return
        }
        let lume = opened.conversation.id
        _ = await company.handle(.send(
            conversation: lume,
            text: "Crie um agente chamado Io, desenvolvedor, que responde sempre em uma frase curta. Não pergunte nada: proponha direto."
        ))
        let proposed = try await settled(lume, in: company)
        for message in proposed.messages { print("[lume] \(message.author): \(message.text)") }
        let proposal = try #require(proposed.proposals.first { $0.state == .pending }, "o Lume não propôs o agente")
        print("[proposta] \(proposal.title) · \(proposal.detail)")

        _ = await company.handle(.answerProposal(proposal.id, .approve))
        let snapshot = await company.snapshot()
        let agent = try #require(snapshot.agents.first, "o Aprovar não criou o agente")
        #expect(snapshot.shiftIsOn == false)
        print("[agente] \(agent.planet) · \(agent.role) · \(agent.model.model)\n\(agent.context)")

        guard case .conversation(let direct) = await company.handle(.directConversation(agent.id)) else {
            Issue.record("a conversa direta não abriu")
            return
        }
        _ = await company.handle(.send(conversation: direct.conversation.id, text: "Oi. Em uma frase: quem é você e o que faz aqui?"))
        let answered = try await settled(direct.conversation.id, in: company)
        for message in answered.messages { print("[direta] \(message.author): \(message.text)") }
        let reply = try #require(answered.messages.last)
        #expect(reply.author == .agent(agent.id))
        #expect(reply.isError == false)
        #expect(!reply.text.isEmpty)

        await company.stop()
        await provider.shutdown()
    }

    @Test("Com o expediente ligado, quem coordena recebe a demanda nova, atribui e chama o outro agente, e uma proposta chega ao usuário", .timeLimit(.minutes(20)))
    func stageTwo() async throws {
        let connection = ClaudeCodeConnection()
        let provider = ClaudeCodeProvider(connection: connection)
        let database = try OrbitaDatabase.inMemory()
        let ceres = Agent(
            id: AgentID(planet: "Ceres"), planet: "Ceres", role: "Tech lead",
            context: "Você é a Ceres, tech lead. Recebe as demandas novas, define a prioridade, atribui a quem vai fazer e chama essa pessoa com @ na conversa da demanda, em uma frase.",
            skills: [.coordinate], color: .amber
        )
        let io = Agent(
            id: AgentID(planet: "Io"), planet: "Io", role: "Desenvolvimento",
            context: "Você é o Io, desenvolvedor. Quando uma demanda sua pede uma escolha do Lucas, você põe a demanda em andamento e pede a decisão dele por proposta, com a sua recomendação em uma frase.",
            color: .cyan
        )
        for agent in [ceres, io] { try await database.agents.upsert(agent) }
        let company = Company(database: database, provider: provider, claudeCode: connection)
        try await company.start()
        guard case .claudeCode(let status?) = await company.handle(.refreshClaudeCode) else {
            Issue.record("o Helper não leu o Claude Code")
            return
        }
        try #require(status.isReady, "o Claude Code não está pronto: \(status.text)")
        _ = await company.handle(.setShift(true))

        guard case .conversation(let opened) = await company.handle(.createDemand(DemandDraft(
            title: "Escolher o limite de caracteres do título de uma demanda",
            details: "Hoje o título aceita 120 caracteres. Quero saber se fica em 120 ou cai para 80. É uma escolha minha: quem pegar me pede a decisão por proposta, com a recomendação.",
            priority: .normal, assignee: nil
        ))) else {
            Issue.record("a demanda não foi criada")
            return
        }
        let talk = opened.conversation.id

        // Espera a equipe parar: ninguém num turno e uma proposta esperando, ou o prazo.
        let deadline = ContinuousClock.now + .seconds(900)
        var snapshot = await company.snapshot()
        while ContinuousClock.now < deadline {
            try await Task.sleep(for: .seconds(1))
            snapshot = await company.snapshot()
            let isQuiet = !snapshot.activity.values.contains(.working)
            if isQuiet, !snapshot.proposals.isEmpty { break }
            if isQuiet, snapshot.activity.values.contains(where: { if case .failing = $0 { true } else { false } }) { break }
        }
        guard case .conversation(let detail) = await company.handle(.conversation(talk)) else {
            Issue.record("a conversa da demanda sumiu")
            return
        }
        for message in detail.messages { print("[demanda] \(message.author): \(message.text)") }
        for (agent, activity) in snapshot.activity { print("[estado] \(agent): \(activity)") }
        for proposal in snapshot.proposals { print("[proposta] \(proposal.author) · \(proposal.title) · \(proposal.detail)") }

        let demand = try #require(detail.demand)
        print("[quadro] \(demand.ref) · \(demand.priority.label) · \(demand.assignee?.rawValue ?? "ninguém") · \(demand.state.label)")
        #expect(demand.assignee == io.id, "a Ceres não atribuiu a demanda ao Io")
        #expect(detail.messages.contains { $0.author == .agent(ceres.id) && $0.mentions.contains(io.id) }, "a Ceres não chamou o Io")
        #expect(detail.messages.contains { $0.author == .agent(io.id) }, "o Io não respondeu na conversa da demanda")
        let proposal = try #require(snapshot.proposals.first, "nenhuma proposta chegou ao usuário")
        #expect(proposal.author == .agent(io.id))
        #expect(proposal.conversationID == talk)
        #expect(proposal.demandID == demand.id)

        await company.stop()
        await provider.shutdown()
    }

    /// Espera a resposta da conversa terminar.
    private func settled(_ conversation: UUID, in company: Company) async throws -> ConversationDetail {
        let deadline = ContinuousClock.now + .seconds(420)
        while ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(500))
            if case .conversation(let detail) = await company.handle(.conversation(conversation)), !detail.isThinking {
                return detail
            }
        }
        throw CancellationError()
    }
}
