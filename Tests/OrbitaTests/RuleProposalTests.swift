import Foundation
import Testing
import OrbitaCore
@testable import Orbita

/// A demonstração, anotando cada pedido de regra (que no Helper é uma chamada ao modelo) e
/// podendo segurar a resposta dele.
@MainActor
private final class ProposalClient: RuntimeClient {
    let base: DemoRuntimeClient
    private(set) var asked: [Correction] = []
    var holds = false
    private var waiting: [CheckedContinuation<Void, Never>] = []

    init(_ base: DemoRuntimeClient) {
        self.base = base
    }

    func release() {
        holds = false
        waiting.forEach { $0.resume() }
        waiting.removeAll()
    }

    func send(_ request: RuntimeRequest) async throws -> RuntimeResponse {
        if case .proposeRule(let correction) = request {
            asked.append(correction)
            if holds { await withCheckedContinuation { waiting.append($0) } }
        }
        return await base.send(request)
    }

    func subscribe() async throws -> AsyncStream<RuntimeUpdate> {
        await base.subscribe()
    }
}

@MainActor
@Suite("Regra proposta na correção")
struct RuleProposalTests {
    private func loaded(_ sample: DemoSystem = .design) async -> (DecisionLogModel, ProposalClient) {
        let client = ProposalClient(DemoRuntimeClient(sample: sample))
        let model = DecisionLogModel(client: client)
        await model.load()
        return (model, client)
    }

    private func select(_ model: DecisionLogModel, where matches: (DecisionEntry) -> Bool) async throws -> DecisionDetail {
        let found = model.entries.first(where: matches)
        let entry = try #require(found)
        model.selection = entry.id
        await eventually { model.detail?.entry.id == entry.id }
        return try #require(model.detail)
    }

    @Test("Só a escolha da correção e o botão pedem a regra: digitar o motivo não chama o modelo")
    func typingDoesNotAsk() async throws {
        let (model, client) = await loaded()
        _ = try await select(model) { $0.message?.mentionsMe == true }
        #expect(client.asked.isEmpty)

        model.choice = .task
        await eventually { model.proposalState == .ready }
        #expect(client.asked.count == 1)
        #expect(!model.canProposeAgain)
        let first = model.ruleText

        // Letra a letra, com pausas maiores que a espera que antes disparava o pedido.
        for text in ["Quando", "Quando me marcam", "Quando me marcam com @, é comigo."] {
            model.reason = text
            try await Task.sleep(for: .milliseconds(40))
        }
        #expect(client.asked.count == 1)
        #expect(model.ruleText == first)
        #expect(model.canProposeAgain)

        // O botão pede uma vez, com o motivo; a regra que estava na tela continua lá até a nova chegar.
        client.holds = true
        model.proposeAgain()
        await eventually { client.asked.count == 2 }
        #expect(client.asked.last?.reason == "Quando me marcam com @, é comigo.")
        #expect(model.proposalState == .ready)
        #expect(model.ruleText == first)
        #expect(!model.canProposeAgain)
        client.release()
        await eventually { model.ruleText == "Quando me marcam com @, é comigo." }
        #expect(client.asked.count == 2)

        // Motivo de volta ao que já foi pedido: nada a propor de novo. "Estava certo" não propõe.
        model.reason = "  Quando me marcam com @, é comigo. "
        #expect(!model.canProposeAgain)
        model.choice = .right
        #expect(model.proposalState == .none)
        #expect(!model.canProposeAgain)
        #expect(client.asked.count == 2)
    }

    @Test("Trocar o projeto certo invalida na hora a regra proposta para o projeto anterior")
    func changingTheProjectDropsTheProposal() async throws {
        let (model, client) = await loaded(.organizing)
        let detail = try await select(model) {
            $0.decision.agent == kepler && $0.decision.verdict == .reclassified && $0.correction == nil
        }
        model.choice = .project
        #expect(client.asked.isEmpty)

        model.reason = "Orçamento de site é do Site novo"
        model.destination = .project("Site novo")
        await eventually { model.proposalState == .ready }
        #expect(client.asked.count == 1)
        #expect(client.asked.last?.taskOverride?.projectHint == "Site novo")
        #expect(model.ruleText == "Orçamento de site é do Site novo")

        // Outro projeto: a regra que falava do Site novo some antes de a nova chegar.
        client.holds = true
        model.destination = .inbox
        #expect(model.proposal == nil)
        #expect(model.proposalState == .loading)
        await eventually { client.asked.count == 2 }
        #expect(client.asked.last?.taskOverride?.projectHint == nil)

        // Quem aplica nesse meio-tempo move a tarefa sem levar a regra do projeto anterior.
        await model.applyCorrection()
        #expect(model.notice == nil)
        client.release()
        let corrected = try #require(model.entries.first { $0.id == detail.entry.id })
        #expect(corrected.correction?.taskOverride?.projectHint == nil)
        #expect(corrected.correction?.createdRule == nil)
        guard case .snapshot(let snapshot) = await client.base.send(.snapshot) else { Issue.record("sem agentes"); return }
        #expect(snapshot.agents.first { $0.id == kepler }?.rules.contains { $0.text == "Orçamento de site é do Site novo" } == false)
    }

    @Test("A resposta de um pedido antigo não aparece depois de o projeto mudar")
    func staleAnswerIsDropped() async throws {
        let (model, client) = await loaded(.organizing)
        _ = try await select(model) {
            $0.decision.agent == kepler && $0.decision.verdict == .reclassified && $0.correction == nil
        }
        model.choice = .project
        model.reason = "Vai para o Site novo"
        client.holds = true
        model.destination = .project("Site novo")
        await eventually { client.asked.count == 1 }
        model.destination = nil
        #expect(model.proposalState == .none)
        client.release()
        try await Task.sleep(for: .milliseconds(40))
        #expect(model.proposal == nil)
        #expect(model.proposalState == .none)
        #expect(!model.canProposeAgain)
    }
}
