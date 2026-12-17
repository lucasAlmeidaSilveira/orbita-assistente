import Foundation
import os
import OrbitaCore
import OrbitaProviders
import OrbitaStore

/// Soma o consumo de cada conta (um agente ou o Lume) depois de toda chamada ao modelo. Só mede:
/// não há limite de tokens nem de chamadas, e nada espera nem é recusado por ele.
///
/// O consumo é somado no banco (`usage`), por dia do fuso do Mac, e os Ajustes mostram o de hoje.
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
    /// O que saiu pela reserva no dia, por modelo (também está em `rows`).
    private var reserveRows: [String: UsageTotals] = [:]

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
        var stored: [UsageStore.Row] = []
        var reserve: [String: UsageTotals] = [:]
        do {
            stored = try await store.rows(day: today)
            reserve = try await store.reserveRows(day: today)
        } catch {
            Self.log.error("Consumo do dia não pôde ser lido: \(String(describing: type(of: error)), privacy: .public)")
        }
        // Outra chamada pode ter carregado o dia enquanto esta esperava o banco.
        guard day != today else { return }
        day = today
        rows = [:]
        for row in stored {
            rows[Key(account: row.account, purpose: row.purpose, model: row.model)] = row.totals
        }
        reserveRows = reserve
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

    /// A chamada saiu pela reserva (o login do `ant`, com o plano esgotado): soma também à parte, porque
    /// foi cobrada no crédito do Console. `record` já somou à conta de quem chamou.
    public func recordReserve(_ totals: UsageTotals, model: String) async {
        await loadDay()
        guard let day else { return }
        reserveRows[model] = (reserveRows[model] ?? UsageTotals()) + totals
        do {
            try await store.addReserve(totals, day: day, model: model)
        } catch {
            Self.log.error("Consumo da reserva não pôde ser gravado: \(String(describing: type(of: error)), privacy: .public)")
        }
    }

    // MARK: Relatório

    /// O que saiu pela reserva hoje, com a estimativa de custo; `nil` sem nenhuma chamada por ela.
    public func reserveLine() async -> UsageReport.Reserve? {
        await loadDay()
        var total = UsageTotals()
        var cost: Double? = 0
        for (model, totals) in reserveRows {
            total = total + totals
            if let price = ModelCatalog.price(of: model), let sum = cost {
                cost = sum + price.cost(of: totals)
            } else {
                cost = nil
            }
        }
        guard total.calls > 0 else { return nil }
        return UsageReport.Reserve(tokens: total.tokens, calls: total.calls, costUSD: cost)
    }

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
            await record(
                UsageTotals(
                    calls: 1, inputTokens: completion.inputTokens, cacheReadTokens: completion.cacheReadTokens,
                    cacheWriteTokens: completion.cacheWriteTokens, outputTokens: completion.outputTokens
                ),
                model: request.model, reserve: billed.isReserve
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
        await record(spent, model: model, reserve: billed.isReserve)
    }

    /// Soma à conta de quem chamou e, se a chamada saiu pela reserva, também à parte.
    private func record(_ totals: UsageTotals, model: String, reserve: Bool) async {
        await meter.record(totals, account: account, purpose: purpose, model: model)
        if reserve { await meter.recordReserve(totals, model: model) }
    }

    var pause: ProviderPause? { base.pause }

    func engine() async -> ModelEngine { await base.engine() }

    func liftGuessedPause(readAt: Date) -> Bool { base.liftGuessedPause(readAt: readAt) }

    /// O turno inteiro com ferramentas conta como uma chamada, com todos os tokens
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
            await record(
                UsageTotals(
                    calls: 1, inputTokens: completion.inputTokens, cacheReadTokens: completion.cacheReadTokens,
                    cacheWriteTokens: completion.cacheWriteTokens, outputTokens: completion.outputTokens
                ),
                model: request.model, reserve: billed.isReserve
            )
            return run
        } catch {
            await recordFailed(billed, model: request.model)
            throw error
        }
    }
}
