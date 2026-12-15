import Foundation
import Testing
import OrbitaConnectors
import OrbitaCore
import OrbitaRuntime
import OrbitaStore
@testable import Orbita

/// O caminho do app ao Helper sem a janela no meio. A conversa inteira pelo XPC, com a empresa de
/// verdade do outro lado, está em `CompanyModelTests.overXPC`.
@MainActor
@Suite("App ↔ Helper por XPC")
struct XPCRoundTripTests {
    @Test("Queda da conexão: a janela avisa e volta sozinha, com os avisos chegando de novo")
    func reconnects() async throws {
        let company = Company(database: try OrbitaDatabase.inMemory(), provider: ScriptedProvider("{}"))
        try await company.start()
        let server = RuntimeXPCServer(port: company, listener: .anonymous())
        server.resume()
        defer { server.invalidate() }

        let client = XPCCompanyClient(target: .endpoint(server.endpoint))
        let model = CompanyModel(client: client, retryDelay: .milliseconds(20))
        model.start()
        await eventually { model.isConnected }

        client.disconnect()
        await eventually { !model.isConnected }
        await eventually { model.isConnected }

        // Depois de reconectar, a mudança feita por outra conexão chega por aviso.
        let other = XPCCompanyClient(target: .endpoint(server.endpoint))
        guard case .snapshot = try await other.send(.setShift(true)) else {
            Issue.record("o Helper recusou")
            return
        }
        await eventually { model.snapshot.shiftIsOn }
        model.stop()
        await company.stop()
    }

    @Test("Sem Helper do outro lado o pedido falha em vez de travar")
    func unreachable() async throws {
        let listener = NSXPCListener.anonymous()
        let client = XPCCompanyClient(target: .endpoint(listener.endpoint), timeout: .milliseconds(300))
        listener.invalidate()
        await #expect(throws: HelperClientError.unavailable) {
            _ = try await client.send(.snapshot)
        }
        await #expect(throws: HelperClientError.unavailable) {
            _ = try await client.subscribe()
        }
    }

    @Test("Atualizar os limites e ler o Claude Code esperam a leitura inteira; o resto responde na hora")
    func patience() throws {
        for maxAge in [0.0, 30] {
            let patience = try #require(XPCCompanyClient.patience(for: .planUsageRefresh(maxAge: maxAge)))
            #expect(patience > .seconds(PlanUsageTimeouts.read), "o prazo do pedido passa da leitura mais lenta")
        }
        for request in [CompanyRequest.refreshClaudeCode, .claudeCodeLogin, .setClaudeCodeReserve(profile: "default")] {
            let patience = try #require(XPCCompanyClient.patience(for: request))
            #expect(patience > .seconds(ClaudeCodeTimeouts.read), "o prazo do pedido passa da leitura mais lenta")
        }
        // A revisão lê o PR no GitHub; o merge faz, lê o estado e apaga a branch, um comando depois do outro.
        for request in [CompanyRequest.saveConnector(ConnectorDraft(name: "a", url: "https://a.com")), .connectConnector("a"), .refreshConnector("a")] {
            let patience = try #require(XPCCompanyClient.patience(for: request))
            #expect(patience > .seconds(ConnectorLimits.setupTimeout), "o prazo do pedido passa do prazo do Helper")
        }
        let review = try #require(XPCCompanyClient.patience(for: .pullRequestReview(demand: UUID(), url: "https://github.com/d/r/pull/1")))
        #expect(review > .seconds(PullRequestTimeouts.command))
        let order = PullRequestMerge(url: "https://github.com/d/r/pull/1", method: .merge, headCommit: "", deletesBranch: true)
        let merge = try #require(XPCCompanyClient.patience(for: .mergePullRequest(demand: UUID(), order)))
        #expect(merge > .seconds(PullRequestTimeouts.command * 3))
        for request in [CompanyRequest.planUsageConnect, .planUsageStatus, .planUsageDisconnect, .confirmClaudeCodeAuth, .snapshot] {
            #expect(XPCCompanyClient.patience(for: request) == nil)
        }
    }
}
