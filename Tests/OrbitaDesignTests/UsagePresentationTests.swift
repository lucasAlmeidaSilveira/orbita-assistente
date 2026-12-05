import Foundation
import Testing
import OrbitaCore
@testable import OrbitaDesign

@Suite("Consumo em texto")
struct UsagePresentationTests {
    private func line(tokens: Int, calls: Int, cost: Double?) -> UsageReport.Line {
        UsageReport.Line(account: AgentID("proxima"), tokens: tokens, calls: calls, costUSD: cost)
    }

    @Test("Números com ponto de milhar, como se escreve em português")
    func numbers() {
        #expect(UsagePresentation.number(999) == "999")
        #expect(UsagePresentation.number(1_000) == "1.000")
        #expect(UsagePresentation.number(50_000_000) == "50.000.000")
        #expect(UsagePresentation.consumption(tokens: 34_200) == "34.200 tokens hoje")
    }

    @Test("Chamadas no singular, no plural e nenhuma")
    func calls() {
        #expect(UsagePresentation.calls(0) == "nenhuma chamada")
        #expect(UsagePresentation.calls(1) == "1 chamada")
        #expect(UsagePresentation.calls(1_212) == "1.212 chamadas")
    }

    @Test("O custo é estimativa em dólar; sem gasto ou sem preço de tabela ele não aparece")
    func cost() {
        #expect(UsagePresentation.cost(nil) == nil)
        #expect(UsagePresentation.cost(0) == nil)
        #expect(UsagePresentation.cost(0.004) == "menos de US$ 0,01")
        #expect(UsagePresentation.cost(0.09) == "≈ US$ 0,09")
        #expect(UsagePresentation.cost(12.5) == "≈ US$ 12,50")
    }

    @Test("A linha de Modelos junta consumo, custo e chamadas, sem limite")
    func summary() {
        #expect(UsagePresentation.summary(line(tokens: 34_200, calls: 41, cost: 0.09)) == "34.200 tokens hoje · ≈ US$ 0,09 · 41 chamadas")
        #expect(UsagePresentation.summary(line(tokens: 0, calls: 0, cost: 0)) == "0 tokens hoje · nenhuma chamada")
        // Modelo fora do catálogo: sem preço, a linha sai sem custo em vez de inventar um.
        #expect(UsagePresentation.summary(line(tokens: 900, calls: 2, cost: nil)) == "900 tokens hoje · 2 chamadas")
        // Muito gasto não muda nada: não há teto.
        #expect(UsagePresentation.summary(line(tokens: 5_000_000, calls: 3_000, cost: 12.5)) == "5.000.000 tokens hoje · ≈ US$ 12,50 · 3.000 chamadas")
    }

    @Test("O preço de cada modelo do catálogo, entrada e saída por milhão de tokens")
    func prices() throws {
        let prices = ModelCatalog.entries.map { UsagePresentation.price($0.price) }
        #expect(prices == ["US$ 0,10 / 0,50 por milhão", "US$ 2 / 10 por milhão", "US$ 8 / 40 por milhão"])
        #expect(UsagePresentation.price(try #require(ModelCatalog.price(of: "claude-haiku-5-5")), unit: false) == "US$ 0,10 / 0,50")
        #expect(ModelCatalog.price(of: "modelo-desconhecido") == nil)
    }

    @Test("O esforço tem nome e uma dica do que muda; o padrão sai do que o agente produz")
    func effort() {
        #expect(Effort.allCases.map(\.displayName) == ["Baixo", "Médio", "Alto"])
        #expect(Effort.allCases.allSatisfy { !$0.hint.isEmpty })

        let now = Date(timeIntervalSince1970: 1_796_212_800)
        var agent = AgentManifest(
            id: AgentID("proxima"), planet: "Proxima", planetMeaning: "", role: "Escuta WhatsApp", summary: "",
            orbit: .comunicacao, trigger: .event(.message),
            model: ModelRef(provider: .anthropic, model: "claude-haiku-5-5"), outputs: [.task],
            isEnabled: true, createdAt: now, updatedAt: now
        )
        #expect(agent.defaultEffort == .low && agent.effectiveEffort == .low)
        // Escrever prompt de código pede mais do que classificar uma mensagem.
        agent.outputs = [.codePrompt]
        #expect(agent.defaultEffort == .medium && agent.effectiveEffort == .medium)
        // O que foi escolhido em Modelos vence o padrão.
        agent.model.effort = .high
        #expect(agent.defaultEffort == .medium && agent.effectiveEffort == .high)
    }
}
