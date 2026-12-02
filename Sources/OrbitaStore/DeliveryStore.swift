import Foundation
import GRDB
import OrbitaCore

/// Eventos que esperam a entrega agrupada de uma trajetória (`Delivery.batched`).
///
/// Uma mensagem do WhatsApp à espera tem texto: sai pela retenção e ao desconectar, como em `messages`.
public struct DeliveryStore: Sendable {
    let queue: DatabaseQueue

    public struct Pending: Sendable, Hashable {
        public let trajectory: Trajectory.ID
        public let count: Int
        /// Quando chegou o mais antigo: a entrega é a primeira marca do relógio depois dele.
        public let oldest: Date
    }

    public func hold(_ event: OrbitEvent, trajectory: Trajectory.ID, at date: Date) async throws {
        let json = try OrbitaJSON.encodeString(event)
        try await queue.write { db in
            try db.execute(
                sql: "INSERT INTO deliveries (trajectory, kind, heldAt, json) VALUES (?, ?, ?, ?)",
                arguments: [trajectory.uuidString, event.kind.rawValue, date.timeIntervalSince1970, json]
            )
        }
    }

    public func pending() async throws -> [Pending] {
        try await queue.read { db in
            try Row.fetchAll(
                db, sql: """
                    SELECT trajectory, COUNT(*) AS total, MIN(heldAt) AS oldest FROM deliveries
                    GROUP BY trajectory ORDER BY oldest
                    """
            ).compactMap { row in
                guard let id = UUID(uuidString: row["trajectory"]) else { return nil }
                return Pending(trajectory: id, count: row["total"], oldest: Date(timeIntervalSince1970: row["oldest"]))
            }
        }
    }

    /// Tira da fila tudo o que a trajetória segurava, na ordem de chegada.
    public func take(_ trajectory: Trajectory.ID) async throws -> [OrbitEvent] {
        try await queue.write { db in
            let rows = try Row.fetchAll(
                db, sql: "SELECT json FROM deliveries WHERE trajectory = ? ORDER BY seq", arguments: [trajectory.uuidString]
            )
            try db.execute(sql: "DELETE FROM deliveries WHERE trajectory = ?", arguments: [trajectory.uuidString])
            return try rows.map { try $0.decoded(OrbitEvent.self) }
        }
    }

    /// Trajetória removida (ou o agente dela): a fila vai junto.
    public func discard(keeping trajectories: Set<Trajectory.ID>) async throws {
        let kept = trajectories.map(\.uuidString)
        try await queue.write { db in
            if kept.isEmpty {
                try db.execute(sql: "DELETE FROM deliveries")
            } else {
                try db.execute(
                    sql: "DELETE FROM deliveries WHERE trajectory NOT IN (\(placeholders(kept.count)))",
                    arguments: StatementArguments(kept)
                )
            }
        }
    }

    /// Retenção: o que espera há mais tempo que o prazo das mensagens sai.
    public func discard(heldBefore date: Date) async throws {
        try await queue.write { db in
            try db.execute(sql: "DELETE FROM deliveries WHERE heldAt < ?", arguments: [date.timeIntervalSince1970])
        }
    }

    /// Desconectar o WhatsApp leva junto as mensagens que esperavam entrega.
    public func discardMessages() async throws {
        try await queue.write { db in
            try db.execute(sql: "DELETE FROM deliveries WHERE kind = ?", arguments: [PayloadKind.message.rawValue])
        }
    }
}
