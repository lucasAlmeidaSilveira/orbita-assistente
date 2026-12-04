import Foundation
import os
import OrbitaCore
import OrbitaProviders
import OrbitaStore

/// A conta gastou os tokens do dia. Vira o texto do log e da resposta ao app.
public struct BudgetError: Error, LocalizedError, Equatable, Sendable {
    public let limit: Int

    public init(limit: Int) { self.limit = limit }

    public var errorDescription: String? {
        "Orçamento do dia esgotado: \(BudgetMeter.grouped(limit)) tokens. Volta à meia-noite."
    }
}

/// Confere o orçamento de cada conta (`Budget`) em código, antes de toda chamada ao modelo.
///
/// - Tokens por dia: somados no banco (`usage`), por dia do fuso do Mac. Ao passar do limite a
///   conta fecha até a meia-noite. A conferência é antes da chamada, então o dia pode fechar
///   uma chamada acima do limite.
/// - Chamadas por minuto: só na memória. A chamada que passa do limite espera a janela de 60 s.
public actor BudgetMeter {
    /// O que o agente faz com um evento que chegou.
    public enum Gate: Sendable, Equatable {
        /// Pode decidir. `missed` > 0: ele acaba de voltar e tantos eventos ficaram sem decisão.
        case open(missed: Int)
        /// Orçamento esgotado. `isFirst`: é o evento que bateu no limite, o que vai ao log com o motivo.
        case closed(isFirst: Bool)
    }

    private struct Key: Hashable {
        let account: AgentID
        let purpose: UsagePurpose
        let model: String
    }

    private let store: UsageStore
    private let calendar: Calendar
    private let now: @Sendable () -> Date
    private let sleep: @Sendable (Duration) async throws -> Void

    /// O dia que está na memória. Ao virar, o consumo é lido de novo (e começa do zero).
    private var day: String?
    private var rows: [Key: UsageTotals] = [:]
    private var spent: [AgentID: Int] = [:]
    /// Quando saíram as chamadas dos últimos 60 s de cada conta.
    private var recent: [AgentID: [Date]] = [:]
    /// Contas fechadas pelo orçamento e quantos eventos cada uma deixou sem decisão.
    private var missed: [AgentID: Int] = [:]
    /// Avisado quando uma conta acaba de gastar os tokens do dia: é como o app fica sabendo na hora,
    /// e não só no evento seguinte.
    private var onClosed: (@Sendable (AgentID) async -> Void)?

    private static let log = Logger(subsystem: OrbitaXPC.appBundleID, category: "orçamento")
    static let window: TimeInterval = 60

    public init(
        store: UsageStore, calendar: Calendar, now: @escaping @Sendable () -> Date = { Date() },
        sleep: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) }
    ) {
        self.store = store
        self.calendar = calendar
        self.now = now
        self.sleep = sleep
    }

    // MARK: Dia

    /// "2026-12-02" no fuso do Mac.
    public static func dayKey(_ date: Date, calendar: Calendar) -> String {
        let parts = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", parts.year ?? 0, parts.month ?? 0, parts.day ?? 0)
    }

    /// A próxima meia-noite: quando o consumo zera.
    public func resetsAt() -> Date {
        let start = calendar.startOfDay(for: now())
        return calendar.date(byAdding: .day, value: 1, to: start) ?? start.addingTimeInterval(86_400)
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
        spent = [:]
        for row in stored {
            rows[Key(account: row.account, purpose: row.purpose, model: row.model)] = row.totals
            spent[row.account, default: 0] += row.totals.tokens
        }
    }

    public func setOnClosed(_ handler: (@Sendable (AgentID) async -> Void)?) {
        onClosed = handler
    }

    // MARK: Antes e depois da chamada

    /// Lança `BudgetError` se a conta já gastou os tokens do dia. Não conta chamada.
    public func ensureOpen(_ account: AgentID, budget: Budget) async throws {
        await loadDay()
        guard spent[account, default: 0] < budget.maxTokensPerDay else {
            throw BudgetError(limit: budget.maxTokensPerDay)
        }
    }

    /// Chamada antes de cada pedido ao modelo: confere o dia e espera a vez no minuto.
    public func admit(_ account: AgentID, budget: Budget) async throws {
        let limit = max(1, budget.maxCallsPerMinute)
        while true {
            try await ensureOpen(account, budget: budget)
            let moment = now()
            var calls = recent[account, default: []].filter { moment.timeIntervalSince($0) < Self.window }
            if calls.count < limit {
                calls.append(moment)
                recent[account] = calls
                return
            }
            recent[account] = calls
            // A mais antiga da janela diz quando abre a próxima vaga.
            let wait = Self.window - moment.timeIntervalSince(calls[0])
            try await sleep(.milliseconds(Int(max(wait, 0.05) * 1000)))
        }
    }

    /// Chamada depois de cada resposta do modelo: soma o que ela gastou.
    /// - Parameter budget: o limite da conta. Com ele, a chamada que fecha o dia avisa `onClosed`.
    public func record(
        _ totals: UsageTotals, account: AgentID, purpose: UsagePurpose, model: String, budget: Budget? = nil
    ) async {
        await loadDay()
        guard let day else { return }
        let key = Key(account: account, purpose: purpose, model: model)
        rows[key] = (rows[key] ?? UsageTotals()) + totals
        let before = spent[account, default: 0]
        spent[account] = before + totals.tokens
        do {
            try await store.add(totals, account: account, day: day, purpose: purpose, model: model)
        } catch {
            Self.log.error("Consumo não pôde ser gravado: \(String(describing: type(of: error)), privacy: .public)")
        }
        if let budget, before < budget.maxTokensPerDay, before + totals.tokens >= budget.maxTokensPerDay {
            await onClosed?(account)
        }
    }

    // MARK: Agente parado pelo orçamento

    /// O agente pergunta a cada evento. Fechado, o evento é contado como sem decisão.
    public func gate(_ account: AgentID, budget: Budget) async -> Gate {
        await loadDay()
        if spent[account, default: 0] >= budget.maxTokensPerDay {
            let isFirst = missed[account] == nil
            missed[account, default: 0] += 1
            return .closed(isFirst: isFirst)
        }
        return .open(missed: missed.removeValue(forKey: account) ?? 0)
    }

    /// O dia virou ou o limite subiu: se a conta estava fechada e abriu, devolve quantos eventos
    /// ficaram sem decisão. `nil` se não estava fechada ou continua fechada.
    public func reopen(_ account: AgentID, budget: Budget) async -> Int? {
        await loadDay()
        guard missed[account] != nil, spent[account, default: 0] < budget.maxTokensPerDay else { return nil }
        return missed.removeValue(forKey: account)
    }

    public func isExhausted(_ account: AgentID, budget: Budget) async -> Bool {
        await loadDay()
        return spent[account, default: 0] >= budget.maxTokensPerDay
    }

    /// Eventos sem decisão desde que a conta fechou.
    public func missedCount(_ account: AgentID) -> Int {
        missed[account] ?? 0
    }

    // MARK: Relatório

    /// A linha de uma conta no relatório de consumo de hoje.
    public func line(for account: AgentID, budget: Budget) async -> UsageReport.Line {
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
        return UsageReport.Line(
            account: account, tokens: total.tokens, calls: total.calls, costUSD: cost, budget: budget,
            isExhausted: total.tokens >= budget.maxTokensPerDay
        )
    }

    /// "200.000": milhar com ponto, como no resto da interface.
    public static func grouped(_ value: Int) -> String {
        value.formatted(.number.locale(Locale(identifier: "pt_BR")).grouping(.automatic))
    }
}

/// O provedor com o medidor na frente: confere o orçamento antes de cada chamada e soma o gasto
/// depois. É por ele que toda chamada ao modelo passa.
struct MeteredProvider: LLMProvider {
    let base: any LLMProvider
    let meter: BudgetMeter
    let account: AgentID
    let purpose: UsagePurpose
    let budget: Budget

    var id: ProviderID { base.id }

    func complete<Output: Decodable & Sendable>(
        _ request: CompletionRequest, returning: Output.Type
    ) async throws -> Completion<Output> {
        try await meter.admit(account, budget: budget)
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
                account: account, purpose: purpose, model: request.model, budget: budget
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
        await meter.record(spent, account: account, purpose: purpose, model: model, budget: budget)
    }

    func stream(_ request: CompletionRequest) -> AsyncThrowingStream<String, any Error> {
        base.stream(request)
    }

    var pause: ProviderPause? { base.pause }

    func searchWeb(_ request: WebSearchRequest) async throws -> WebSearchResult {
        try await meter.admit(account, budget: budget)
        let billed = BilledUsage()
        do {
            let result = try await BilledUsage.$current.withValue(billed) { try await base.searchWeb(request) }
            await meter.record(
                UsageTotals(calls: 1, inputTokens: result.inputTokens, outputTokens: result.outputTokens),
                account: account, purpose: purpose, model: request.model, budget: budget
            )
            return result
        } catch {
            await recordFailed(billed, model: request.model)
            throw error
        }
    }
}
