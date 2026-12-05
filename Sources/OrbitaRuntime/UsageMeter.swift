import Foundation
import os
import OrbitaCore
import OrbitaProviders
import OrbitaStore

/// Soma o consumo de cada conta (um agente ou o Lume) depois de toda chamada ao modelo. Só mede:
/// não há limite de tokens nem de chamadas, e nada espera nem é recusado por ele.
///
/// O consumo é somado no banco (`usage`), por dia do fuso do Mac, e a tela Modelos mostra o de hoje.
public actor UsageMeter {
    private struct Key: Hashable {
        let account: AgentID
        let purpose: UsagePurpose
        let model: String
    }

    private let store: UsageStore
    private let calendar: Calendar
    private let now: @Sendable () -> Date

    /// O dia que está na memória. Ao virar, o consumo é lido de novo (e começa do zero).
    private var day: String?
    private var rows: [Key: UsageTotals] = [:]

    private static let log = Logger(subsystem: OrbitaXPC.appBundleID, category: "consumo")

    public init(store: UsageStore, calendar: Calendar, now: @escaping @Sendable () -> Date = { Date() }) {
        self.store = store
        self.calendar = calendar
        self.now = now
    }

    // MARK: Dia

    /// "2026-12-02" no fuso do Mac.
    public static func dayKey(_ date: Date, calendar: Calendar) -> String {
        let parts = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", parts.year ?? 0, parts.month ?? 0, parts.day ?? 0)
    }

    private func loadDay() async {
        let today = Self.dayKey(now(), calendar: calendar)
        guard day != today else { return }
        let stored: [UsageStore.Row]
        do {
            stored = try await store.rows(day: today)
        } catch {
            Self.log.error("Consumo do dia não pôde ser lido: \(String(describing: type(of: error)), privacy: .public)")
            stored = []
        }
        // Outra chamada pode ter carregado o dia enquanto esta esperava o banco.
        guard day != today else { return }
        day = today
        rows = [:]
        for row in stored {
            rows[Key(account: row.account, purpose: row.purpose, model: row.model)] = row.totals
        }
    }

    // MARK: Depois da chamada

    /// Chamada depois de cada resposta do modelo: soma o que ela gastou.
    public func record(_ totals: UsageTotals, account: AgentID, purpose: UsagePurpose, model: String) async {
        await loadDay()
        guard let day else { return }
        let key = Key(account: account, purpose: purpose, model: model)
        rows[key] = (rows[key] ?? UsageTotals()) + totals
        do {
            try await store.add(totals, account: account, day: day, purpose: purpose, model: model)
        } catch {
            Self.log.error("Consumo não pôde ser gravado: \(String(describing: type(of: error)), privacy: .public)")
        }
    }

    // MARK: Relatório

    /// A linha de uma conta no relatório de consumo de hoje.
    public func line(for account: AgentID) async -> UsageReport.Line {
        await loadDay()
        var total = UsageTotals()
        var cost: Double? = 0
        for (key, totals) in rows where key.account == account {
            total = total + totals
            if let price = ModelCatalog.price(of: key.model), let sum = cost {
                cost = sum + price.cost(of: totals)
            } else {
                cost = nil
            }
        }
        return UsageReport.Line(account: account, tokens: total.tokens, calls: total.calls, costUSD: cost)
    }

    /// "200.000": milhar com ponto, como no resto da interface.
    public static func grouped(_ value: Int) -> String {
        value.formatted(.number.locale(Locale(identifier: "pt_BR")).grouping(.automatic))
    }
}

/// O provedor com o medidor na frente: soma o gasto depois de cada chamada. É por ele que toda
/// chamada ao modelo passa.
struct MeteredProvider: LLMProvider {
    let base: any LLMProvider
    let meter: UsageMeter
    let account: AgentID
    let purpose: UsagePurpose

    var id: ProviderID { base.id }

    func complete<Output: Decodable & Sendable>(
        _ request: CompletionRequest, returning: Output.Type
    ) async throws -> Completion<Output> {
        let billed = BilledUsage()
        do {
            let completion = try await BilledUsage.$current.withValue(billed) {
                try await base.complete(request, returning: returning)
            }
            await meter.record(
                UsageTotals(
                    calls: 1, inputTokens: completion.inputTokens, cacheReadTokens: completion.cacheReadTokens,
                    cacheWriteTokens: completion.cacheWriteTokens, outputTokens: completion.outputTokens
                ),
                account: account, purpose: purpose, model: request.model
            )
            return completion
        } catch {
            await recordFailed(billed, model: request.model)
            throw error
        }
    }

    /// A resposta chegou e foi cobrada, mas terminou em erro (cortada, recusada, fora do schema):
    /// o gasto entra na conta do mesmo jeito. Erro de rede ou do servidor não cobra nada.
    private func recordFailed(_ billed: BilledUsage, model: String) async {
        let spent = billed.totals
        guard spent.tokens > 0 else { return }
        await meter.record(spent, account: account, purpose: purpose, model: model)
    }

    func stream(_ request: CompletionRequest) -> AsyncThrowingStream<String, any Error> {
        base.stream(request)
    }

    var pause: ProviderPause? { base.pause }

    /// A execução inteira de um planeta com ferramentas conta como uma chamada, com todos os tokens
    /// das rodadas dela.
    func runTools<Output: Decodable & Sendable>(
        _ request: ToolRunRequest, returning: Output.Type
    ) async throws -> ToolRun<Output> {
        let billed = BilledUsage()
        do {
            let run = try await BilledUsage.$current.withValue(billed) {
                try await base.runTools(request, returning: returning)
            }
            let completion = run.completion
            await meter.record(
                UsageTotals(
                    calls: 1, inputTokens: completion.inputTokens, cacheReadTokens: completion.cacheReadTokens,
                    cacheWriteTokens: completion.cacheWriteTokens, outputTokens: completion.outputTokens
                ),
                account: account, purpose: purpose, model: request.model
            )
            return run
        } catch {
            await recordFailed(billed, model: request.model)
            throw error
        }
    }

    func searchWeb(_ request: WebSearchRequest) async throws -> WebSearchResult {
        let billed = BilledUsage()
        do {
            let result = try await BilledUsage.$current.withValue(billed) { try await base.searchWeb(request) }
            await meter.record(
                UsageTotals(calls: 1, inputTokens: result.inputTokens, outputTokens: result.outputTokens),
                account: account, purpose: purpose, model: request.model
            )
            return result
        } catch {
            await recordFailed(billed, model: request.model)
            throw error
        }
    }
}
