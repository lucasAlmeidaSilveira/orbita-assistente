import Foundation
import Testing
import OrbitaCore
import OrbitaProviders
import OrbitaRuntime
import OrbitaStore
@testable import Orbita

@MainActor
@Suite("Empresa: modelo da janela")
struct CompanyModelTests {
    @Test("Na demonstração, a janela conecta, conversa com um agente e aprova uma proposta do Lume")
    func demo() async throws {
        let model = CompanyModel(client: DemoCompanyClient(replyDelay: .milliseconds(10)), retryDelay: .milliseconds(20))
        model.start()
        await eventually { model.isConnected }
        #expect(model.agents.map(\.planet) == ["Ceres", "Titã", "Io", "Europa"])
        #expect(model.statusLine == "4 NA EQUIPE · 3 PEDEM VOCÊ")
        #expect(model.manual.text.hasPrefix("Somos uma equipe pequena"))
        #expect(model.claudeCode??.isReady == true)

        // A conversa direta abre, a mensagem vai e a resposta chega por aviso.
        let direct = try #require(await model.openDirect(AgentID("io")))
        #expect(model.directConversations[AgentID("io")] == direct)
        #expect(await model.send("  Oi.  ", to: direct))
        #expect(model.conversations[direct]?.messages.map(\.text) == ["Oi."])
        await eventually { model.conversations[direct]?.messages.count == 2 }
        #expect(model.conversations[direct]?.isThinking == false)
        #expect(model.conversations[direct]?.messages.last?.author == .agent(AgentID("io")))
        #expect(await model.send("   ", to: direct) == false)

        // A proposta do Lume vira agente com o Aprovar.
        let lume = try #require(await model.openLume())
        let proposal = try #require(model.conversations[lume]?.proposals.first)
        await model.answer(proposal, with: .approve)
        #expect(model.conversations[lume]?.proposal(proposal.id)?.state == .approved)
        // A equipe nova chega pelo aviso do Helper.
        await eventually { model.agents.map(\.planet).contains("Calisto") }
        #expect(!model.snapshot.proposals.contains { $0.id == proposal.id })
        #expect(model.statusLine == "5 NA EQUIPE · 2 PEDEM VOCÊ")

        // A ficha: o Helper devolve o problema, e o que vale é gravado.
        var io = try #require(model.agent(AgentID("io")))
        io.role = ""
        let refused = await model.update(io)
        #expect(refused.saved == false)
        #expect(refused.issues.map(\.field) == ["role"])
        io.role = "Dev"
        #expect(await model.update(io).saved)
        #expect(model.agent(AgentID("io"))?.role == "Dev")

        // Apagado, o agente e a conversa dele saem da janela.
        #expect(await model.delete(AgentID("io")))
        #expect(model.agent(AgentID("io")) == nil)
        #expect(model.directConversations[AgentID("io")] == nil)
        #expect(model.conversations[direct] == nil)
        model.stop()
    }

    @Test("Sem o Helper, a janela diz que ele está indisponível e nenhuma ação derruba o app")
    func offline() async {
        let model = CompanyModel(client: DeadCompanyClient(), retryDelay: .milliseconds(20))
        model.start()
        await eventually { model.connection != .connecting }
        #expect(model.isConnected == false)
        #expect(model.statusLine == "HELPER INDISPONÍVEL")
        #expect(model.agents.isEmpty)
        #expect(await model.openLume() == nil)
        #expect(model.notice != nil)
        await model.setShift(true)
        #expect(model.snapshot.shiftIsOn == false)
        model.stop()
    }

    @Test("Pelo XPC, a janela fala com a empresa de verdade: expediente, manual e conversa direta")
    func overXPC() async throws {
        let database = try OrbitaDatabase.inMemory()
        try await database.agents.upsert(Agent(id: AgentID("tita"), planet: "Titã", role: "Prompts", context: "Você é a Titã."))
        let provider = ScriptedProvider(#"{"messages":[{"conversation":"c1","text":"Oi, Lucas.","mentions":[]}],"memory":{"update":false,"text":""}}"#)
        let company = Company(database: database, provider: provider)
        try await company.start()
        let server = RuntimeXPCServer(port: company, listener: .anonymous())
        server.resume()
        defer { server.invalidate() }

        let model = CompanyModel(client: XPCCompanyClient(target: .endpoint(server.endpoint)), retryDelay: .milliseconds(20))
        model.start()
        await eventually { model.isConnected }
        #expect(model.agents.map(\.planet) == ["Titã"])
        #expect(model.snapshot.shiftIsOn == false)

        await model.setShift(true)
        #expect(model.snapshot.shiftIsOn)
        #expect(await model.saveManual("Somos diretos."))
        #expect(model.manual.text == "Somos diretos.")

        let direct = try #require(await model.openDirect(AgentID("tita")))
        #expect(await model.send("Oi.", to: direct))
        await eventually { model.conversations[direct]?.messages.count == 2 && model.conversations[direct]?.isThinking == false }
        #expect(model.conversations[direct]?.messages.last?.text == "Oi, Lucas.")
        // A resposta chega antes de o agente voltar a "em espera": o aviso do estado vem logo depois.
        await eventually { model.activity(of: AgentID("tita")) == .idle }
        #expect(model.activity(of: AgentID("tita")) == .idle)
        #expect(model.snapshot.conversations.first?.lastText == "Oi, Lucas.")

        // Sem o Claude Code nesta montagem, o pedido volta com o motivo, sem derrubar a janela.
        await model.refreshClaudeCode()
        #expect(model.notice == "O Claude Code não está disponível nesta cópia do Órbita.")
        model.stop()
        await company.stop()
    }
}

/// Um provedor que devolve sempre a mesma saída, para o caminho inteiro pelo XPC.
private struct ScriptedProvider: LLMProvider {
    let id = ProviderID.anthropic
    let reply: String

    init(_ reply: String) { self.reply = reply }

    func complete<Output: Decodable & Sendable>(_ request: CompletionRequest, returning: Output.Type) async throws -> Completion<Output> {
        Completion(output: try OrbitaJSON.decode(Output.self, from: reply), model: request.model, inputTokens: 10, outputTokens: 5, latencyMs: 1)
    }

    func stream(_ request: CompletionRequest) -> AsyncThrowingStream<String, any Error> {
        AsyncThrowingStream { $0.finish() }
    }
}
