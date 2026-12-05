import Foundation
import GRDB
import OrbitaCore

/// Pares chave/valor do Helper: o manual, o expediente, a privacidade, as preferências.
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
