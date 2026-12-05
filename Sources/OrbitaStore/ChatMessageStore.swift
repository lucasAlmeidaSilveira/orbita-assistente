import Foundation
import GRDB
import OrbitaCore

/// As mensagens do WhatsApp que a empresa guarda: só as que passaram no filtro de escuta. Saem
/// pela retenção, pelo teto e quando a sessão do WhatsApp termina.
public struct ChatMessageStore: Sendable {
    let queue: DatabaseQueue

    /// Quantas mensagens ficam, no máximo.
    public static let defaultCap = 20_000
    /// Quanto do texto de uma mensagem é guardado.
    public static let maxText = 8_000

    public struct Stored: Sendable, Hashable {
        public let message: IncomingMessage
        public let isMine: Bool
        public let arrivedAt: Date
    }

    private static func stored(_ row: Row) throws -> Stored {
        let arrivedAt: Double = row["arrivedAt"]
        return Stored(
            message: try row.decoded(IncomingMessage.self), isMine: row["isMine"],
            arrivedAt: Date(timeIntervalSince1970: arrivedAt)
        )
    }

    /// Grava a mensagem. `false`: o bridge repetiu uma que já estava guardada (reconexão).
    /// A mensagem minha já entra assentada: ela é contexto, e não acorda ninguém.
    @discardableResult
    public func insert(_ message: IncomingMessage, isMine: Bool, arrivedAt: Date) async throws -> Bool {
        let kept = message.text.count > Self.maxText ? message.replacingText(String(message.text.prefix(Self.maxText)) + "…") : message
        let json = try OrbitaJSON.encodeString(kept)
        return try await queue.write { db in
            try db.execute(
                sql: """
                    INSERT OR IGNORE INTO chat_messages (id, chat, sentAt, arrivedAt, isMine, settledAt, json)
                    VALUES (?, ?, ?, ?, ?, ?, ?)
                    """,
                arguments: [
                    message.id, message.chat, message.sentAt.timeIntervalSince1970, arrivedAt.timeIntervalSince1970,
                    isMine, isMine ? arrivedAt.timeIntervalSince1970 : nil, json,
                ]
            )
            return db.changesCount > 0
        }
    }

    /// As que ainda estão guardadas entre estas, da mais antiga para a mais nova.
    public func messages(_ ids: [String]) async throws -> [Stored] {
        guard !ids.isEmpty else { return [] }
        let marks = Array(repeating: "?", count: ids.count).joined(separator: ", ")
        return try await queue.read { db in
            try Row.fetchAll(
                db, sql: "SELECT json, isMine, arrivedAt FROM chat_messages WHERE id IN (\(marks)) ORDER BY sentAt, rowid",
                arguments: StatementArguments(ids)
            ).map(Self.stored)
        }
    }

    /// As últimas de uma conversa antes de `date`, da mais antiga para a mais nova: o que o agente
    /// lê para entender as novas.
    public func earlier(in chat: ContactID, before date: Date, excluding ids: [String] = [], limit: Int) async throws -> [Stored] {
        try await queue.read { db in
            try Row.fetchAll(
                db, sql: "SELECT id, json, isMine, arrivedAt FROM chat_messages WHERE chat = ? AND sentAt <= ? ORDER BY sentAt DESC, rowid DESC LIMIT ?",
                arguments: [chat, date.timeIntervalSince1970, limit + ids.count]
            )
            .filter { row in !ids.contains(row["id"] as String) }
            .prefix(limit).reversed().map(Self.stored)
        }
    }

    /// As que ainda não viraram pendência (a conversa não tinha parado), por ordem de chegada.
    public func unsettled(in chat: ContactID? = nil) async throws -> [Stored] {
        try await queue.read { db in
            if let chat {
                return try Row.fetchAll(
                    db, sql: "SELECT json, isMine, arrivedAt FROM chat_messages WHERE settledAt IS NULL AND chat = ? ORDER BY arrivedAt, rowid",
                    arguments: [chat]
                ).map(Self.stored)
            }
            return try Row.fetchAll(
                db, sql: "SELECT json, isMine, arrivedAt FROM chat_messages WHERE settledAt IS NULL ORDER BY arrivedAt, rowid"
            ).map(Self.stored)
        }
    }

    public func settle(_ ids: [String], at date: Date) async throws {
        guard !ids.isEmpty else { return }
        let marks = Array(repeating: "?", count: ids.count).joined(separator: ", ")
        try await queue.write { db in
            try db.execute(
                sql: "UPDATE chat_messages SET settledAt = ? WHERE settledAt IS NULL AND id IN (\(marks))",
                arguments: StatementArguments([date.timeIntervalSince1970]) + StatementArguments(ids)
            )
        }
    }

    @discardableResult
    public func purge(olderThan date: Date) async throws -> Int {
        try await queue.write { db in
            try db.execute(sql: "DELETE FROM chat_messages WHERE sentAt < ?", arguments: [date.timeIntervalSince1970])
            return db.changesCount
        }
    }

    /// Apaga o que foi lido de uma conversa (ela entrou em "Nunca ler").
    @discardableResult
    public func purge(chats: [ContactID]) async throws -> Int {
        guard !chats.isEmpty else { return 0 }
        let marks = Array(repeating: "?", count: chats.count).joined(separator: ", ")
        return try await queue.write { db in
            try db.execute(sql: "DELETE FROM chat_messages WHERE chat IN (\(marks))", arguments: StatementArguments(chats))
            return db.changesCount
        }
    }

    /// Mantém as `cap` mais novas.
    @discardableResult
    public func enforceCap(_ cap: Int = ChatMessageStore.defaultCap) async throws -> Int {
        try await queue.write { db in
            try db.execute(
                sql: "DELETE FROM chat_messages WHERE rowid NOT IN (SELECT rowid FROM chat_messages ORDER BY sentAt DESC, rowid DESC LIMIT ?)",
                arguments: [cap]
            )
            return db.changesCount
        }
    }

    @discardableResult
    public func purgeAll() async throws -> Int {
        try await queue.write { db in
            try db.execute(sql: "DELETE FROM chat_messages")
            return db.changesCount
        }
    }

    public func count() async throws -> Int {
        try await queue.read { db in try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM chat_messages") ?? 0 }
    }
}
