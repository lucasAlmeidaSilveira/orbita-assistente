import Foundation
import GRDB
import OrbitaCore

/// Eventos que entraram em alguma decisão. Só de inserção.
public struct EventStore: Sendable {
    let queue: DatabaseQueue

    /// Grava os eventos que ainda não existem. Um evento já gravado nunca é alterado.
    public func append(_ events: [OrbitEvent]) async throws {
        guard !events.isEmpty else { return }
        let rows = try events.map { event in
            (event, try OrbitaJSON.encodeString(event))
        }
        try await queue.write { db in
            for (event, json) in rows {
                try db.execute(
                    sql: """
                        INSERT OR IGNORE INTO events (id, kind, emitter, correlationID, createdAt, json)
                        VALUES (?, ?, ?, ?, ?, ?)
                        """,
                    arguments: [
                        event.id.uuidString, event.kind.rawValue, event.emitter.wireValue,
                        event.correlationID.uuidString, event.createdAt.timeIntervalSince1970, json,
                    ]
                )
            }
        }
    }

    public func get(_ id: OrbitEvent.ID) async throws -> OrbitEvent? {
        try await queue.read { db in
            try Row.fetchOne(db, sql: "SELECT json FROM events WHERE id = ?", arguments: [id.uuidString])?
                .decoded(OrbitEvent.self)
        }
    }

    /// Toda a cadeia que nasceu do mesmo evento de origem, em ordem.
    public func chain(_ correlationID: UUID) async throws -> [OrbitEvent] {
        try await queue.read { db in
            try Row.fetchAll(
                db, sql: "SELECT json FROM events WHERE correlationID = ? ORDER BY createdAt, rowid",
                arguments: [correlationID.uuidString]
            ).map { try $0.decoded(OrbitEvent.self) }
        }
    }
}

/// Log de decisões. Imutável: toda decisão vira um registro, inclusive as falhas.
public struct DecisionStore: Sendable {
    let queue: DatabaseQueue

    public func append(_ decision: Decision) async throws {
        let json = try OrbitaJSON.encodeString(decision)
        try await queue.write { db in
            try db.execute(
                sql: """
                    INSERT INTO decisions (id, agent, verdict, confidence, correlationID, summary, createdAt, json)
                    VALUES (?, ?, ?, ?, ?, ?, ?, ?)
                    """,
                arguments: [
                    decision.id.uuidString, decision.agent.rawValue, decision.verdict.rawValue,
                    decision.confidence.rank, decision.correlationID.uuidString, decision.summary,
                    decision.createdAt.timeIntervalSince1970, json,
                ]
            )
        }
    }

    /// Registra a falha de um agente ao processar um evento como decisão `failed`.
    @discardableResult
    public func recordFailure(
        _ message: String, event: OrbitEvent, agent: AgentID, model: ModelRef,
        latencyMs: Int = 0, at date: Date = Date()
    ) async throws -> Decision {
        let decision = Decision(
            agent: agent, input: event.id, correlationID: event.correlationID,
            verdict: .failed, confidence: .low, summary: "Falha ao decidir",
            steps: [], rulesApplied: [],
            usage: Usage(model: model, inputTokens: 0, outputTokens: 0, latencyMs: latencyMs),
            outputs: [], error: message, createdAt: date
        )
        try await append(decision)
        return decision
    }

    public func get(_ id: Decision.ID) async throws -> Decision? {
        try await queue.read { db in
            try Row.fetchOne(db, sql: "SELECT json FROM decisions WHERE id = ?", arguments: [id.uuidString])?
                .decoded(Decision.self)
        }
    }

    /// Mais recentes primeiro. `onlyCorrected` ainda não tem o que devolver: as correções chegam na fase 2.
    public func query(_ query: DecisionQuery) async throws -> [Decision] {
        guard !query.onlyCorrected, query.limit > 0 else { return [] }

        var clauses: [String] = []
        var arguments: [(any DatabaseValueConvertible)?] = []
        if let agents = query.agents {
            guard !agents.isEmpty else { return [] }
            clauses.append("agent IN (\(placeholders(agents.count)))")
            arguments.append(contentsOf: agents.map(\.rawValue))
        }
        if let verdicts = query.verdicts {
            guard !verdicts.isEmpty else { return [] }
            clauses.append("verdict IN (\(placeholders(verdicts.count)))")
            arguments.append(contentsOf: verdicts.map(\.rawValue))
        }
        if let minimum = query.minConfidence {
            clauses.append("confidence >= ?")
            arguments.append(minimum.rank)
        }
        if let search = query.search?.trimmingCharacters(in: .whitespacesAndNewlines), !search.isEmpty {
            let escaped = search
                .replacingOccurrences(of: "\\", with: "\\\\")
                .replacingOccurrences(of: "%", with: "\\%")
                .replacingOccurrences(of: "_", with: "\\_")
            clauses.append("summary LIKE ? ESCAPE '\\'")
            arguments.append("%\(escaped)%")
        }
        if let before = query.before {
            clauses.append("createdAt < ?")
            arguments.append(before.timeIntervalSince1970)
        }
        arguments.append(query.limit)

        let filter = clauses.isEmpty ? "" : "WHERE " + clauses.joined(separator: " AND ")
        let sql = "SELECT json FROM decisions \(filter) ORDER BY createdAt DESC, rowid DESC LIMIT ?"
        let statementArguments = StatementArguments(arguments)
        return try await queue.read { db in
            try Row.fetchAll(db, sql: sql, arguments: statementArguments).map { try $0.decoded(Decision.self) }
        }
    }
}
