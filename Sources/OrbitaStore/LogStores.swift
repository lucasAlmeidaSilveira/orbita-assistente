import Foundation
import GRDB
import OrbitaCore

/// Eventos que entraram em alguma decisão. Só de inserção.
///
/// As mensagens do WhatsApp são a exceção: moram em `messages`, que tem retenção (ver `MessageStore`).
/// Para quem lê, as duas tabelas são uma coisa só.
public struct EventStore: Sendable {
    let queue: DatabaseQueue

    /// Grava os eventos que ainda não existem. Um evento já gravado nunca é alterado.
    public func append(_ events: [OrbitEvent]) async throws {
        guard !events.isEmpty else { return }
        let rows = try events.map(Self.row)
        try await queue.write { db in
            for row in rows { try Self.insert(row, in: db) }
        }
    }

    typealias EventRow = (event: OrbitEvent, json: String)

    static func row(_ event: OrbitEvent) throws -> EventRow {
        (event, try OrbitaJSON.encodeString(event))
    }

    static func insert(_ row: EventRow, in db: Database) throws {
        if case .message(let message) = row.event.payload {
            try MessageStore.insert(row.event, message: message, json: row.json, in: db)
            return
        }
        try db.execute(
            sql: """
                INSERT OR IGNORE INTO events (id, kind, emitter, correlationID, createdAt, json)
                VALUES (?, ?, ?, ?, ?, ?)
                """,
            arguments: [
                row.event.id.uuidString, row.event.kind.rawValue, row.event.emitter.wireValue,
                row.event.correlationID.uuidString, row.event.createdAt.timeIntervalSince1970, row.json,
            ]
        )
    }

    public func get(_ id: OrbitEvent.ID) async throws -> OrbitEvent? {
        try await queue.read { db in
            let row = try Row.fetchOne(db, sql: "SELECT json FROM events WHERE id = ?", arguments: [id.uuidString])
                ?? Row.fetchOne(db, sql: "SELECT json FROM messages WHERE eventID = ?", arguments: [id.uuidString])
            return try row?.decoded(OrbitEvent.self)
        }
    }

    public func get(_ ids: [OrbitEvent.ID]) async throws -> [OrbitEvent] {
        guard !ids.isEmpty else { return [] }
        let arguments = StatementArguments(ids.map(\.uuidString))
        let found = try await queue.read { db in
            try Row.fetchAll(db, sql: "SELECT json FROM events WHERE id IN (\(placeholders(ids.count)))", arguments: arguments)
                .map { try $0.decoded(OrbitEvent.self) }
        }
        let byID = Dictionary(found.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        return ids.compactMap { byID[$0] }
    }

    /// A saída de agente chegou ao barramento. Publicar de novo não muda nada.
    public func markPublished(_ id: OrbitEvent.ID, at date: Date) async throws {
        try await queue.write { db in
            try db.execute(
                sql: "INSERT OR IGNORE INTO published (eventID, publishedAt) VALUES (?, ?)",
                arguments: [id.uuidString, date.timeIntervalSince1970]
            )
        }
    }

    /// Eventos de um tipo publicados por agentes desde `start`, os `limit` mais recentes, do mais
    /// antigo para o mais novo. Serve ao teste no histórico de quem recebe tarefas. Saída que ficou
    /// num pedido ou com o agente em Observar não conta: não foi publicada.
    /// - Parameters:
    ///   - excluding: o que esse emissor publicou fica de fora (o próprio agente testado).
    ///   - onlyCode: só tarefas com `needsCode`, para quem escreve prompt.
    public func published(
        _ kind: PayloadKind, since start: Date, limit: Int, excluding: EmitterID? = nil, onlyCode: Bool = false
    ) async throws -> [OrbitEvent] {
        try await queue.read { db in
            try Row.fetchAll(
                db, sql: """
                    SELECT json FROM events
                    WHERE kind = ? AND emitter LIKE 'agent:%' AND emitter != ? AND createdAt >= ?
                      AND id IN (SELECT eventID FROM published)
                      AND (? = 0 OR json_extract(json, '$.payload.task.needsCode') = 1)
                    ORDER BY createdAt DESC, rowid DESC LIMIT ?
                    """,
                arguments: [kind.rawValue, excluding?.wireValue ?? "", start.timeIntervalSince1970, onlyCode, limit]
            ).map { try $0.decoded(OrbitEvent.self) }.reversed()
        }
    }

    /// Toda a cadeia que nasceu do mesmo evento de origem, em ordem.
    public func chain(_ correlationID: UUID) async throws -> [OrbitEvent] {
        try await queue.read { db in
            try Row.fetchAll(
                db, sql: """
                    SELECT json, sentAt AS at, 0 AS place, rowid FROM messages WHERE correlationID = ?
                    UNION ALL
                    SELECT json, createdAt AS at, 1 AS place, rowid FROM events WHERE correlationID = ?
                    ORDER BY place, at, rowid
                    """,
                arguments: [correlationID.uuidString, correlationID.uuidString]
            ).map { try $0.decoded(OrbitEvent.self) }
        }
    }
}

/// Log de decisões. Imutável: toda decisão vira um registro, inclusive as falhas.
public struct DecisionStore: Sendable {
    let queue: DatabaseQueue

    public func append(_ decision: Decision) async throws {
        try await record(decision)
    }

    /// Grava de uma vez a decisão, os eventos que ela produziu e o pedido de aprovação que ela abriu.
    /// É uma transação só: ou fica tudo no log, ou nada, e o evento nunca termina com duas decisões.
    public func record(
        _ decision: Decision, outputs: [OrbitEvent] = [], approval: ApprovalRequest? = nil
    ) async throws {
        let json = try OrbitaJSON.encodeString(decision)
        let rows = try outputs.map(EventStore.row)
        let approvalJSON = try approval.map { try OrbitaJSON.encodeString($0) }
        try await queue.write { db in
            for row in rows { try EventStore.insert(row, in: db) }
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
            if let approval, let approvalJSON {
                try ApprovalStore.insert(approval, json: approvalJSON, in: db)
            }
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

    /// A decisão que publicou este evento (ele está nas saídas dela). Procura só na correlação
    /// do evento, que tem índice e poucas decisões.
    public func producing(_ eventID: OrbitEvent.ID, correlationID: UUID) async throws -> Decision? {
        try await correlated(correlationID).first { $0.outputs.contains(eventID) }
    }

    /// As decisões de uma correlação (uma mensagem e o que descende dela), da mais antiga à mais nova.
    public func correlated(_ correlationID: UUID) async throws -> [Decision] {
        try await queue.read { db in
            try Row.fetchAll(
                db, sql: "SELECT json FROM decisions WHERE correlationID = ? ORDER BY createdAt, rowid",
                arguments: [correlationID.uuidString]
            )
            .map { try $0.decoded(Decision.self) }
        }
    }

    /// Mais recentes primeiro. A busca olha o resumo da decisão e o texto, o remetente e a
    /// conversa da mensagem de origem (enquanto a retenção não a apagou).
    public func query(_ query: DecisionQuery) async throws -> [Decision] {
        guard query.limit > 0 else { return [] }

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
        if let maximum = query.maxConfidence {
            clauses.append("confidence <= ?")
            arguments.append(maximum.rank)
        }
        if query.onlyCorrected {
            // "Estava certo" grava a correção com o mesmo veredito: não conta como corrigida.
            // Contraria a decisão: outro veredito, ou o mesmo em outro projeto (`Correction.contradicts`).
            clauses.append("""
                EXISTS (SELECT 1 FROM corrections c WHERE c.decision = decisions.id
                    AND (c.expected <> decisions.verdict OR json_extract(c.json, '$.taskOverride') IS NOT NULL))
                """)
        }
        if let search = query.search?.trimmingCharacters(in: .whitespacesAndNewlines), !search.isEmpty {
            let escaped = search
                .replacingOccurrences(of: "\\", with: "\\\\")
                .replacingOccurrences(of: "%", with: "\\%")
                .replacingOccurrences(of: "_", with: "\\_")
            let pattern = "%\(escaped)%"
            clauses.append("""
                (summary LIKE ? ESCAPE '\\' OR EXISTS (
                    SELECT 1 FROM messages m WHERE m.correlationID = decisions.correlationID AND (
                        json_extract(m.json, '$.payload.message.text') LIKE ? ESCAPE '\\'
                        OR json_extract(m.json, '$.payload.message.senderName') LIKE ? ESCAPE '\\'
                        OR json_extract(m.json, '$.payload.message.chatName') LIKE ? ESCAPE '\\'
                    )
                ))
                """)
            arguments.append(contentsOf: [pattern, pattern, pattern, pattern])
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

    /// Destes agentes, quais já têm alguma decisão no log. Uma busca curta por agente, pelo índice.
    public func agentsWithDecisions(among agents: [AgentID]) async throws -> Set<AgentID> {
        guard !agents.isEmpty else { return [] }
        return try await queue.read { db in
            var found: Set<AgentID> = []
            for agent in agents {
                let has = try Bool.fetchOne(
                    db, sql: "SELECT EXISTS(SELECT 1 FROM decisions WHERE agent = ?)", arguments: [agent.rawValue]
                ) ?? false
                if has { found.insert(agent) }
            }
            return found
        }
    }

    /// Decisões de um agente num intervalo, mais recentes primeiro (base do "reprocessar parecidas").
    public func decisions(of agent: AgentID, from start: Date, to end: Date) async throws -> [Decision] {
        try await queue.read { db in
            try Row.fetchAll(
                db, sql: """
                    SELECT json FROM decisions WHERE agent = ? AND createdAt >= ? AND createdAt < ?
                    ORDER BY createdAt DESC, rowid DESC
                    """,
                arguments: [agent.rawValue, start.timeIntervalSince1970, end.timeIntervalSince1970]
            ).map { try $0.decoded(Decision.self) }
        }
    }

    /// Quantas decisões existem num intervalo, e quantas produziram alguma saída.
    public func counts(from start: Date, to end: Date) async throws -> (total: Int, actions: Int) {
        try await queue.read { db in
            let row = try Row.fetchOne(
                db, sql: """
                    SELECT COUNT(*) AS total,
                           COALESCE(SUM(CASE WHEN verdict NOT IN ('ignored', 'failed') THEN 1 ELSE 0 END), 0) AS actions
                    FROM decisions WHERE createdAt >= ? AND createdAt < ?
                    """,
                arguments: [start.timeIntervalSince1970, end.timeIntervalSince1970]
            )
            return (row?["total"] ?? 0, row?["actions"] ?? 0)
        }
    }
}

// MARK: Atividade do dia nas ligações

extension DecisionStore {
    /// Decisões do agente, desde `start`, cuja entrada veio do emissor com um destes tipos: é o que
    /// passou por uma trajetória. A mensagem do WhatsApp mora em `messages`; os outros eventos, em `events`.
    public func arrivals(
        at agent: AgentID, from emitter: EmitterID, kinds: Set<PayloadKind>, since start: Date, limit: Int = 20
    ) async throws -> [Decision] {
        let (sql, arguments) = Self.arrivalQuery(select: "d.json", agent: agent, emitter: emitter, kinds: kinds, since: start)
        return try await queue.read { db in
            try Row.fetchAll(db, sql: sql + " ORDER BY d.createdAt DESC, d.rowid DESC LIMIT ?", arguments: arguments + [limit])
                .map { try $0.decoded(Decision.self) }
        }
    }

    public func arrivalCount(at agent: AgentID, from emitter: EmitterID, kinds: Set<PayloadKind>, since start: Date) async throws -> Int {
        let (sql, arguments) = Self.arrivalQuery(select: "COUNT(*)", agent: agent, emitter: emitter, kinds: kinds, since: start)
        return try await queue.read { db in try Int.fetchOne(db, sql: sql, arguments: arguments) ?? 0 }
    }

    private static func arrivalQuery(
        select: String, agent: AgentID, emitter: EmitterID, kinds: Set<PayloadKind>, since start: Date
    ) -> (String, StatementArguments) {
        let names = kinds.map(\.rawValue).sorted()
        var sources = ["EXISTS (SELECT 1 FROM events e WHERE e.id = json_extract(d.json, '$.input') AND e.emitter = ? AND e.kind IN (\(placeholders(max(names.count, 1)))))"]
        var arguments: [any DatabaseValueConvertible] = [agent.rawValue, start.timeIntervalSince1970, emitter.wireValue]
        arguments += names.isEmpty ? [""] : names
        if emitter == .source(.whatsapp), kinds.contains(.message) {
            sources.append("EXISTS (SELECT 1 FROM messages m WHERE m.eventID = json_extract(d.json, '$.input'))")
        }
        let sql = """
            SELECT \(select) FROM decisions d
            WHERE d.agent = ? AND d.createdAt >= ? AND (\(sources.joined(separator: " OR ")))
            """
        return (sql, StatementArguments(arguments))
    }
}

extension EventStore {
    /// Eventos que cada agente publicou desde `start`, por tipo (o que chega às saídas fixas).
    /// Só os que chegaram ao barramento (`markPublished`).
    public func produced(since start: Date) async throws -> [AgentID: [PayloadKind: Int]] {
        try await queue.read { db in
            var result: [AgentID: [PayloadKind: Int]] = [:]
            let rows = try Row.fetchAll(
                db, sql: """
                    SELECT emitter, kind, COUNT(*) AS total FROM events
                    WHERE createdAt >= ? AND emitter LIKE 'agent:%'
                      AND id IN (SELECT eventID FROM published)
                    GROUP BY emitter, kind
                    """,
                arguments: [start.timeIntervalSince1970]
            )
            for row in rows {
                guard case .agent(let agent) = EmitterID(wireValue: row["emitter"]),
                      let kind = PayloadKind(rawValue: row["kind"]) else { continue }
                result[agent, default: [:]][kind] = row["total"]
            }
            return result
        }
    }
}
