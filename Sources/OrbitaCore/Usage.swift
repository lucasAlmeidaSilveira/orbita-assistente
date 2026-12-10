import Foundation

/// Para que uma chamada ao modelo serviu. O consumo do dia é somado por conta, finalidade e modelo.
public enum UsagePurpose: String, Codable, Sendable, CaseIterable {
    /// Uma rodada da conversa com o Lume.
    case lume
    /// Um turno de um agente, numa conversa.
    case chat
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

    /// O consumo: tudo o que entrou (inclusive lido ou gravado no cache) e tudo o que saiu.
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

/// O consumo de hoje de cada agente e do Lume, para os Ajustes.
public struct UsageReport: Codable, Sendable, Hashable {
    public struct Line: Codable, Sendable, Hashable, Identifiable {
        /// O agente, ou `AgentID.lume` para o Lume.
        public let account: AgentID
        public let tokens: Int
        public let calls: Int
        /// Estimativa pelo preço de tabela de cada modelo usado. `nil` se algum modelo não tem preço conhecido.
        public let costUSD: Double?

        public var id: AgentID { account }

        public init(account: AgentID, tokens: Int, calls: Int, costUSD: Double?) {
            self.account = account
            self.tokens = tokens
            self.calls = calls
            self.costUSD = costUSD
        }
    }

    /// O que saiu pela reserva hoje (o login do `ant`, com o plano esgotado), cobrado no crédito da
    /// organização do Console. As mesmas chamadas também estão nas linhas de cada um.
    public struct Reserve: Codable, Sendable, Hashable {
        public let tokens: Int
        public let calls: Int
        /// Estimativa pelo preço de tabela de cada modelo usado. `nil` se algum modelo não tem preço conhecido.
        public let costUSD: Double?

        public init(tokens: Int, calls: Int, costUSD: Double?) {
            self.tokens = tokens
            self.calls = calls
            self.costUSD = costUSD
        }
    }

    public let lines: [Line]
    /// `nil` sem nenhuma chamada pela reserva hoje.
    public let reserve: Reserve?

    public init(lines: [Line], reserve: Reserve? = nil) {
        self.lines = lines
        self.reserve = reserve
    }

    public static let empty = UsageReport(lines: [])

    public func line(for account: AgentID) -> Line? {
        lines.first { $0.account == account }
    }
}
