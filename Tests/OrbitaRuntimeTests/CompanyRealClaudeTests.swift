import Foundation
import Testing
import OrbitaCore
import OrbitaProviders
import OrbitaStore
@testable import OrbitaRuntime

/// O caminho inteiro da etapa 1 com o `claude` deste Mac, sem o Helper e num banco em memória.
/// Só roda a pedido, porque chama o modelo (conta no limite do plano):
///
///     ORBITA_REAL_CLAUDE=1 Scripts/test.sh --filter CompanyRealClaudeTests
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
