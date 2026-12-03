import Foundation

/// Para que uma chamada ao modelo serviu. O consumo do dia é somado por conta, finalidade e modelo.
public enum UsagePurpose: String, Codable, Sendable, CaseIterable {
    /// A decisão de um agente sobre um evento, inclusive ao refazer depois de uma correção.
    case decision
    /// A prévia da tela de configuração.
    case preview
    /// O teste no histórico, antes de lançar.
    case test
    /// A regra proposta a partir de uma correção.
    case rule
    /// Uma rodada da conversa com o Lume.
    case lume
    /// A busca de nomes de planetas.
    case names
}

/// Tokens de um conjunto de chamadas, separados pelo preço que cada parte paga.
public struct UsageTotals: Codable, Sendable, Hashable {
    public var calls: Int
    /// Entrada pelo preço cheio.
    public var inputTokens: Int
    public var cacheReadTokens: Int
    public var cacheWriteTokens: Int
    public var outputTokens: Int

    public init(calls: Int = 0, inputTokens: Int = 0, cacheReadTokens: Int = 0, cacheWriteTokens: Int = 0, outputTokens: Int = 0) {
        self.calls = calls
        self.inputTokens = inputTokens
        self.cacheReadTokens = cacheReadTokens
        self.cacheWriteTokens = cacheWriteTokens
        self.outputTokens = outputTokens
    }

    /// O que o orçamento conta: tudo o que entrou e tudo o que saiu.
    public var tokens: Int { inputTokens + cacheReadTokens + cacheWriteTokens + outputTokens }

    public static func + (left: UsageTotals, right: UsageTotals) -> UsageTotals {
        UsageTotals(
            calls: left.calls + right.calls, inputTokens: left.inputTokens + right.inputTokens,
            cacheReadTokens: left.cacheReadTokens + right.cacheReadTokens,
            cacheWriteTokens: left.cacheWriteTokens + right.cacheWriteTokens,
            outputTokens: left.outputTokens + right.outputTokens
        )
    }
}

/// Preço de tabela de um modelo, em dólares por milhão de tokens.
public struct ModelPrice: Sendable, Hashable {
    public let input: Double
    public let output: Double
    /// Ler do cache de prompt, como fração do preço de entrada.
    public let cacheRead: Double
    /// Gravar no cache de prompt (5 minutos), como fração do preço de entrada.
    public let cacheWrite: Double

    public init(input: Double, output: Double, cacheRead: Double, cacheWrite: Double = 1.25) {
        self.input = input
        self.output = output
        self.cacheRead = cacheRead
        self.cacheWrite = cacheWrite
    }

    /// Custo estimado, em dólares. É estimativa: a fatura do provedor é que vale.
    public func cost(of totals: UsageTotals) -> Double {
        let entry = Double(totals.inputTokens)
            + Double(totals.cacheReadTokens) * cacheRead
            + Double(totals.cacheWriteTokens) * cacheWrite
        return (entry * input + Double(totals.outputTokens) * output) / 1_000_000
    }
}

/// O consumo de hoje de cada agente e do Lume, para a tela Modelos.
public struct UsageReport: Codable, Sendable, Hashable {
    public struct Line: Codable, Sendable, Hashable, Identifiable {
        /// O agente, ou `AgentID.lume` para o Lume (conversa, busca de nomes e teste de rascunho).
        public let account: AgentID
        public let tokens: Int
        public let calls: Int
        /// Estimativa pelo preço de tabela de cada modelo usado. `nil` se algum modelo não tem preço conhecido.
        public let costUSD: Double?
        public let budget: Budget
        public let isExhausted: Bool

        public var id: AgentID { account }

        public init(account: AgentID, tokens: Int, calls: Int, costUSD: Double?, budget: Budget, isExhausted: Bool) {
            self.account = account
            self.tokens = tokens
            self.calls = calls
            self.costUSD = costUSD
            self.budget = budget
            self.isExhausted = isExhausted
        }
    }

    public let lines: [Line]
    /// Quando o consumo do dia zera: a próxima meia-noite no fuso do Mac.
    public let resetsAt: Date

    public init(lines: [Line], resetsAt: Date) {
        self.lines = lines
        self.resetsAt = resetsAt
    }

    public static let empty = UsageReport(lines: [], resetsAt: .distantFuture)

    public func line(for account: AgentID) -> Line? {
        lines.first { $0.account == account }
    }
}

/// Um agente parado porque gastou os tokens do dia.
public struct BudgetPause: Codable, Sendable, Hashable {
    /// Quando ele volta sozinho: a próxima meia-noite no fuso do Mac.
    public let resumesAt: Date
    /// Eventos que chegaram e ficaram sem decisão desde que o orçamento acabou.
    public let missed: Int

    public init(resumesAt: Date, missed: Int) {
        self.resumesAt = resumesAt
        self.missed = missed
    }
}

extension Budget {
    /// O orçamento do Lume, que não tem manifesto (`settings`, chave `lumeBudget`).
    /// 30 chamadas por minuto: o teste no histórico de um rascunho é pago por esta conta e faz até
    /// 20 chamadas, mais as rodadas do próprio Lume em volta. Com 10, o teste esperava a janela.
    public static let lume = Budget(maxTokensPerDay: 300_000, maxCallsPerMinute: 30)

    public static let tokensRange = 1_000...50_000_000
    public static let callsRange = 1...600

    /// `nil` quando os dois limites estão dentro do aceito.
    public var problem: String? {
        if !Self.tokensRange.contains(maxTokensPerDay) {
            return "O limite de tokens por dia vai de 1.000 a 50.000.000."
        }
        if !Self.callsRange.contains(maxCallsPerMinute) {
            return "O limite de chamadas por minuto vai de 1 a 600."
        }
        return nil
    }
}
