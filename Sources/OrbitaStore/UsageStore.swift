import Foundation
import GRDB
import OrbitaCore

/// Consumo do modelo por dia. Só soma: cada chamada acrescenta à linha da conta, do dia, da
/// finalidade e do modelo.
public struct UsageStore: Sendable {
    let queue: DatabaseQueue

    public struct Row: Sendable, Hashable {
        public let account: AgentID
        public let purpose: UsagePurpose
        public let model: String
        public let totals: UsageTotals

        public init(account: AgentID, purpose: UsagePurpose, model: String, totals: UsageTotals) {
            self.account = account
            self.purpose = purpose
            self.model = model
            self.totals = totals
        }
    }

    /// Soma `totals` à linha do dia. `day` é "aaaa-mm-dd" no fuso do Mac.
    public func add(_ totals: UsageTotals, account: AgentID, day: String, purpose: UsagePurpose, model: String) async throws {
        try await queue.write { db in
            try db.execute(
                sql: """
                    INSERT INTO usage (account, day, purpose, model, calls, inputTokens, cacheReadTokens, cacheWriteTokens, outputTokens)
                    VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?)
                    ON CONFLICT(account, day, purpose, model) DO UPDATE SET
                        calls = calls + excluded.calls,
                        inputTokens = inputTokens + excluded.inputTokens,
                        cacheReadTokens = cacheReadTokens + excluded.cacheReadTokens,
                        cacheWriteTokens = cacheWriteTokens + excluded.cacheWriteTokens,
                        outputTokens = outputTokens + excluded.outputTokens
                    """,
                arguments: [
                    account.rawValue, day, purpose.rawValue, model, totals.calls, totals.inputTokens,
                    totals.cacheReadTokens, totals.cacheWriteTokens, totals.outputTokens,
                ]
            )
        }
    }

    public func rows(day: String) async throws -> [Row] {
        try await queue.read { db in
            try GRDB.Row.fetchAll(db, sql: "SELECT * FROM usage WHERE day = ? ORDER BY account, purpose, model", arguments: [day])
                .compactMap { row in
                    guard let purpose = UsagePurpose(rawValue: row["purpose"]) else { return nil }
                    return Row(
                        account: AgentID(row["account"] as String), purpose: purpose, model: row["model"],
                        totals: UsageTotals(
                            calls: row["calls"], inputTokens: row["inputTokens"], cacheReadTokens: row["cacheReadTokens"],
                            cacheWriteTokens: row["cacheWriteTokens"], outputTokens: row["outputTokens"]
                        )
                    )
                }
        }
    }

    // MARK: Reserva

    /// Soma `totals` ao que saiu pela reserva no dia, com o modelo.
    public func addReserve(_ totals: UsageTotals, day: String, model: String) async throws {
        try await queue.write { db in
            try db.execute(
                sql: """
                    INSERT INTO usage_reserve (day, model, calls, inputTokens, cacheReadTokens, cacheWriteTokens, outputTokens)
                    VALUES (?, ?, ?, ?, ?, ?, ?)
                    ON CONFLICT(day, model) DO UPDATE SET
                        calls = calls + excluded.calls,
                        inputTokens = inputTokens + excluded.inputTokens,
                        cacheReadTokens = cacheReadTokens + excluded.cacheReadTokens,
                        cacheWriteTokens = cacheWriteTokens + excluded.cacheWriteTokens,
                        outputTokens = outputTokens + excluded.outputTokens
                    """,
                arguments: [
                    day, model, totals.calls, totals.inputTokens, totals.cacheReadTokens, totals.cacheWriteTokens,
                    totals.outputTokens,
                ]
            )
        }
    }

    /// O que saiu pela reserva no dia, por modelo.
    public func reserveRows(day: String) async throws -> [String: UsageTotals] {
        try await queue.read { db in
            var rows: [String: UsageTotals] = [:]
            for row in try GRDB.Row.fetchAll(db, sql: "SELECT * FROM usage_reserve WHERE day = ?", arguments: [day]) {
                rows[row["model"]] = UsageTotals(
                    calls: row["calls"], inputTokens: row["inputTokens"], cacheReadTokens: row["cacheReadTokens"],
                    cacheWriteTokens: row["cacheWriteTokens"], outputTokens: row["outputTokens"]
                )
            }
            return rows
        }
    }

    /// Apaga os dias anteriores a `day`, também os da reserva. Os dias são texto "aaaa-mm-dd", então a
    /// ordem é a do calendário.
    public func purge(before day: String) async throws {
        try await queue.write { db in
            try db.execute(sql: "DELETE FROM usage WHERE day < ?", arguments: [day])
            try db.execute(sql: "DELETE FROM usage_reserve WHERE day < ?", arguments: [day])
        }
    }
}
