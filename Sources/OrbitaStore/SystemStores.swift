import Foundation
import GRDB
import OrbitaCore

/// Manifestos dos agentes.
public struct ManifestStore: Sendable {
    let queue: DatabaseQueue

    public func all() async throws -> [AgentManifest] {
        try await queue.read { db in
            try Row.fetchAll(db, sql: "SELECT json FROM manifests ORDER BY createdAt, id")
                .map { try $0.decoded(AgentManifest.self) }
        }
    }

    public func get(_ id: AgentID) async throws -> AgentManifest? {
        try await queue.read { db in
            try Row.fetchOne(db, sql: "SELECT json FROM manifests WHERE id = ?", arguments: [id.rawValue])?
                .decoded(AgentManifest.self)
        }
    }

    public func upsert(_ manifest: AgentManifest) async throws {
        let json = try OrbitaJSON.encodeString(manifest)
        try await queue.write { db in
            try db.execute(
                sql: """
                    INSERT INTO manifests (id, createdAt, json) VALUES (?, ?, ?)
                    ON CONFLICT(id) DO UPDATE SET json = excluded.json
                    """,
                arguments: [manifest.id.rawValue, manifest.createdAt.timeIntervalSince1970, json]
            )
        }
    }

    /// Insere vários manifestos de uma vez (carga inicial).
    public func insert(_ manifests: [AgentManifest]) async throws {
        let rows = try manifests.map { ($0.id.rawValue, $0.createdAt.timeIntervalSince1970, try OrbitaJSON.encodeString($0)) }
        try await queue.write { db in
            for row in rows {
                try db.execute(
                    sql: "INSERT OR IGNORE INTO manifests (id, createdAt, json) VALUES (?, ?, ?)",
                    arguments: [row.0, row.1, row.2]
                )
            }
        }
    }

    @discardableResult
    public func delete(_ id: AgentID) async throws -> Bool {
        try await queue.write { db in
            try db.execute(sql: "DELETE FROM manifests WHERE id = ?", arguments: [id.rawValue])
            return db.changesCount > 0
        }
    }

    public func isEmpty() async throws -> Bool {
        try await queue.read { db in
            try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM manifests") == 0
        }
    }
}

/// Trajetórias (arestas do grafo), sempre gravadas como um conjunto.
public struct TrajectoryStore: Sendable {
    let queue: DatabaseQueue

    public func all() async throws -> [Trajectory] {
        try await queue.read { db in
            try Row.fetchAll(db, sql: "SELECT json FROM trajectories ORDER BY position")
                .map { try $0.decoded(Trajectory.self) }
        }
    }

    public func replaceAll(_ trajectories: [Trajectory]) async throws {
        let rows = try trajectories.map { ($0.id.uuidString, try OrbitaJSON.encodeString($0)) }
        try await queue.write { db in
            try db.execute(sql: "DELETE FROM trajectories")
            for (position, row) in rows.enumerated() {
                try db.execute(
                    sql: "INSERT INTO trajectories (id, position, json) VALUES (?, ?, ?)",
                    arguments: [row.0, position, row.1]
                )
            }
        }
    }
}

/// Tarefas.
public struct TaskStore: Sendable {
    let queue: DatabaseQueue

    public func get(_ id: TaskItem.ID) async throws -> TaskItem? {
        try await queue.read { db in
            try Row.fetchOne(db, sql: "SELECT json FROM tasks WHERE id = ?", arguments: [id.uuidString])?
                .decoded(TaskItem.self)
        }
    }

    public func upsert(_ task: TaskItem) async throws {
        let json = try OrbitaJSON.encodeString(task)
        try await queue.write { db in
            try db.execute(
                sql: """
                    INSERT INTO tasks (id, status, needsCode, project, createdAt, json) VALUES (?, ?, ?, ?, ?, ?)
                    ON CONFLICT(id) DO UPDATE SET
                        status = excluded.status, needsCode = excluded.needsCode,
                        project = excluded.project, json = excluded.json
                    """,
                arguments: [
                    task.id.uuidString, task.status.rawValue, task.needsCode,
                    task.project?.uuidString, task.createdAt.timeIntervalSince1970, json,
                ]
            )
        }
    }

    @discardableResult
    public func delete(_ id: TaskItem.ID) async throws -> Bool {
        try await queue.write { db in
            try db.execute(sql: "DELETE FROM tasks WHERE id = ?", arguments: [id.uuidString])
            return db.changesCount > 0
        }
    }

    /// Tarefas que nasceram da mesma mensagem.
    public func tasks(for correlationID: UUID) async throws -> [TaskItem] {
        try await queue.read { db in
            try Row.fetchAll(
                db, sql: "SELECT json FROM tasks WHERE json_extract(json, '$.correlationID') = ? ORDER BY createdAt",
                arguments: [correlationID.uuidString]
            ).map { try $0.decoded(TaskItem.self) }
        }
    }

    /// Títulos das tarefas ainda não concluídas, mais recentes primeiro.
    public func openTitles(limit: Int = 20) async throws -> [String] {
        guard limit > 0 else { return [] }
        return try await queue.read { db in
            try String.fetchAll(
                db, sql: "SELECT json_extract(json, '$.title') FROM tasks WHERE status <> ? ORDER BY createdAt DESC LIMIT ?",
                arguments: [TaskStatus.done.rawValue, limit]
            )
        }
    }

    public func query(_ query: TaskQuery) async throws -> [TaskItem] {
        var clauses: [String] = []
        var arguments: [(any DatabaseValueConvertible)?] = []
        if let status = query.status {
            guard !status.isEmpty else { return [] }
            clauses.append("status IN (\(placeholders(status.count)))")
            arguments.append(contentsOf: status.map(\.rawValue))
        }
        if let needsCode = query.needsCode {
            clauses.append("needsCode = ?")
            arguments.append(needsCode)
        }
        if let project = query.project {
            clauses.append("project = ?")
            arguments.append(project.uuidString)
        }
        let filter = clauses.isEmpty ? "" : "WHERE " + clauses.joined(separator: " AND ")
        let sql = "SELECT json FROM tasks \(filter) ORDER BY createdAt DESC"
        let statementArguments = StatementArguments(arguments)
        return try await queue.read { db in
            try Row.fetchAll(db, sql: sql, arguments: statementArguments).map { try $0.decoded(TaskItem.self) }
        }
    }
}

/// Fila "Aguardando você".
public struct ApprovalStore: Sendable {
    let queue: DatabaseQueue

    public func insert(_ approval: ApprovalRequest) async throws {
        let json = try OrbitaJSON.encodeString(approval)
        try await queue.write { db in try Self.insert(approval, json: json, in: db) }
    }

    static func insert(_ approval: ApprovalRequest, json: String, in db: Database) throws {
        try db.execute(
            sql: "INSERT INTO approvals (id, agent, status, createdAt, json) VALUES (?, ?, ?, ?, ?)",
            arguments: [
                approval.id.uuidString, approval.agent.rawValue, approval.status.rawValue,
                approval.createdAt.timeIntervalSince1970, json,
            ]
        )
    }

    public func get(_ id: ApprovalRequest.ID) async throws -> ApprovalRequest? {
        try await queue.read { db in
            try Row.fetchOne(db, sql: "SELECT json FROM approvals WHERE id = ?", arguments: [id.uuidString])?
                .decoded(ApprovalRequest.self)
        }
    }

    public func pending() async throws -> [ApprovalRequest] {
        try await queue.read { db in
            try Row.fetchAll(
                db, sql: "SELECT json FROM approvals WHERE status = ? ORDER BY createdAt",
                arguments: [ApprovalRequest.Status.pending.rawValue]
            ).map { try $0.decoded(ApprovalRequest.self) }
        }
    }

    /// Muda o estado de um pedido pendente. Devolve o pedido atualizado, ou `nil` se ele
    /// não existe ou já foi resolvido (um pedido só é resolvido uma vez).
    public func resolve(_ id: ApprovalRequest.ID, as status: ApprovalRequest.Status) async throws -> ApprovalRequest? {
        try await queue.write { db in
            guard var approval = try Row.fetchOne(
                db, sql: "SELECT json FROM approvals WHERE id = ? AND status = ?",
                arguments: [id.uuidString, ApprovalRequest.Status.pending.rawValue]
            )?.decoded(ApprovalRequest.self) else { return nil }
            approval.status = status
            try db.execute(
                sql: "UPDATE approvals SET status = ?, json = ? WHERE id = ?",
                arguments: [status.rawValue, try OrbitaJSON.encodeString(approval), id.uuidString]
            )
            return approval
        }
    }

    /// Expira os pedidos pendentes de um agente (ele foi apagado). Devolve os pedidos expirados.
    public func expirePending(of agent: AgentID) async throws -> [ApprovalRequest] {
        try await queue.write { db in
            let pending = try Row.fetchAll(
                db, sql: "SELECT json FROM approvals WHERE agent = ? AND status = ? ORDER BY createdAt",
                arguments: [agent.rawValue, ApprovalRequest.Status.pending.rawValue]
            ).map { try $0.decoded(ApprovalRequest.self) }
            return try pending.map { request in
                var expired = request
                expired.status = .expired
                try db.execute(
                    sql: "UPDATE approvals SET status = ?, json = ? WHERE id = ?",
                    arguments: [expired.status.rawValue, try OrbitaJSON.encodeString(expired), expired.id.uuidString]
                )
                return expired
            }
        }
    }
}

/// Pares chave/valor do próprio runtime (ex.: se a carga inicial já foi feita).
public struct SettingsStore: Sendable {
    let queue: DatabaseQueue

    public func value(for key: String) async throws -> String? {
        try await queue.read { db in
            try String.fetchOne(db, sql: "SELECT value FROM settings WHERE key = ?", arguments: [key])
        }
    }

    public func set(_ value: String, for key: String) async throws {
        try await queue.write { db in
            try db.execute(
                sql: "INSERT INTO settings (key, value) VALUES (?, ?) ON CONFLICT(key) DO UPDATE SET value = excluded.value",
                arguments: [key, value]
            )
        }
    }
}

func placeholders(_ count: Int) -> String {
    Array(repeating: "?", count: count).joined(separator: ", ")
}
