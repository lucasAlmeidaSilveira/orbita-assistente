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
        let helper = try await HelperFixture(database: try OrbitaDatabase.inMemory())
        let client = helper.client
        let model = CompanyModel(client: HelperFeed(client).client(for: .origin), retryDelay: .milliseconds(20))
        model.start()
        await eventually { model.isConnected }

        client.disconnect()
        await eventually { !model.isConnected }
        await eventually { model.isConnected }

        // Depois de reconectar, a mudança feita por outra conexão chega por aviso.
        guard case .company(.snapshot) = try await helper.client.send(.company(.origin, .setShift(true))) else {
            Issue.record("o Helper recusou")
            return
        }
        await eventually { model.snapshot.shiftIsOn }
        model.stop()
        await helper.stop()
    }

    @Test("Sem Helper do outro lado o pedido falha em vez de travar")
    func unreachable() async throws {
        let listener = NSXPCListener.anonymous()
        let client = XPCHelperClient(target: .endpoint(listener.endpoint), timeout: .milliseconds(300))
        listener.invalidate()
        await #expect(throws: HelperClientError.unavailable) {
            _ = try await client.send(.orbits)
        }
        await #expect(throws: HelperClientError.unavailable) {
            _ = try await client.subscribe()
        }
    }

    @Test("Atualizar os limites e ler o Claude Code esperam a leitura inteira; o resto responde na hora")
    func patience() throws {
        for maxAge in [0.0, 30] {
            let patience = try #require(XPCHelperClient.patience(for: .planUsageRefresh(maxAge: maxAge)))
            #expect(patience > .seconds(PlanUsageTimeouts.read), "o prazo do pedido passa da leitura mais lenta")
        }
        for request in [CompanyRequest.refreshClaudeCode, .claudeCodeLogin, .setClaudeCodeReserve(profile: "default")] {
            let patience = try #require(XPCHelperClient.patience(for: request))
            #expect(patience > .seconds(ClaudeCodeTimeouts.read), "o prazo do pedido passa da leitura mais lenta")
        }
        // A revisão lê o PR no GitHub; o merge faz, lê o estado e apaga a branch, um comando depois do outro.
        for request in [CompanyRequest.saveConnector(ConnectorDraft(name: "a", url: "https://a.com")), .connectConnector("a"), .refreshConnector("a")] {
            let patience = try #require(XPCHelperClient.patience(for: request))
            #expect(patience > .seconds(ConnectorLimits.setupTimeout), "o prazo do pedido passa do prazo do Helper")
        }
        let review = try #require(XPCHelperClient.patience(for: .pullRequestReview(demand: UUID(), url: "https://github.com/d/r/pull/1")))
        #expect(review > .seconds(PullRequestTimeouts.command))
        let order = PullRequestMerge(url: "https://github.com/d/r/pull/1", method: .merge, headCommit: "", deletesBranch: true)
        let merge = try #require(XPCHelperClient.patience(for: .mergePullRequest(demand: UUID(), order)))
        #expect(merge > .seconds(PullRequestTimeouts.command * 3))
        // Escolher, guardar e testar o Kaggle esperam o teste do notebook.
        for request in [CompanyRequest.setKaggle(KaggleDraft(address: "a", model: "m")), .selectEngine(usesKaggle: true), .checkKaggle] {
            let patience = try #require(XPCHelperClient.patience(for: request))
            #expect(patience > .seconds(KaggleTimeouts.check), "o prazo do pedido passa do teste do notebook")
        }
        for request in [CompanyRequest.planUsageConnect, .planUsageStatus, .planUsageDisconnect, .confirmClaudeCodeAuth, .snapshot, .kaggleStatus] {
            #expect(XPCHelperClient.patience(for: request) == nil)
        }
        // O pedido de uma empresa espera o mesmo com a órbita em volta; criar e apagar mexem em disco e em branches.
        #expect(XPCHelperClient.patience(for: .company(OrbitID("a"), .refreshClaudeCode)) == XPCHelperClient.patience(for: .refreshClaudeCode))
        #expect(XPCHelperClient.patience(for: .orbits) == nil)
        #expect(XPCHelperClient.patience(for: .createOrbit(OrbitDraft())) != nil)
        #expect(XPCHelperClient.patience(for: .deleteOrbit(OrbitID("a"))) != nil)
    }
}
