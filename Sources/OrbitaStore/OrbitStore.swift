import Foundation
import GRDB
import OrbitaCore

/// A lista de órbitas, no banco da original.
public struct OrbitStore: Sendable {
    let queue: DatabaseQueue

    /// Por criação; a original é sempre a mais antiga.
    public func all() async throws -> [Orbit] {
        try await queue.read { db in
            try Row.fetchAll(db, sql: "SELECT json FROM orbits ORDER BY createdAt, id").map { try $0.decoded(Orbit.self) }
        }
    }

    public func upsert(_ orbit: Orbit) async throws {
        let json = try OrbitaJSON.encodeString(orbit)
        try await queue.write { db in
            try db.execute(
                sql: "INSERT INTO orbits (id, createdAt, json) VALUES (?, ?, ?) ON CONFLICT(id) DO UPDATE SET json = excluded.json",
                arguments: [orbit.id.rawValue, orbit.createdAt.timeIntervalSince1970, json]
            )
        }
    }

    public func delete(_ id: OrbitID) async throws {
        try await queue.write { db in
            try db.execute(sql: "DELETE FROM orbits WHERE id = ?", arguments: [id.rawValue])
        }
    }
}
