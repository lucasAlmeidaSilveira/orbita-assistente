import Foundation
import GRDB
import OrbitaCore

/// Mensagens do WhatsApp que passaram no filtro de escuta. É a única parte do histórico com
/// retenção: sai pelo prazo configurado, pelo teto de quantidade e quando o WhatsApp é desconectado.
///
/// O que não passou no filtro nunca chega aqui.
public struct MessageStore: Sendable {
    let queue: DatabaseQueue

    /// Texto maior que isto é cortado antes de gravar.
    public static let maxText = 4_000
    /// Teto de mensagens guardadas, para o banco não crescer sem limite.
    public static let defaultCap = 20_000

    /// Grava a mensagem como evento e devolve o que ficou gravado (com o texto já cortado).
    /// Devolve `nil` se a mesma mensagem do WhatsApp já estava gravada (o bridge pode entregar
    /// de novo depois de reconectar): ela não deve virar outra decisão.
    /// - Parameter isMine: enviada pelo próprio usuário; entra só como contexto.
    @discardableResult
    public func insert(_ event: OrbitEvent, isMine: Bool = false) async throws -> OrbitEvent? {
        guard case .message(let message) = event.payload else { return nil }
        let trimmed = Self.trimmed(event, message: message)
        let json = try OrbitaJSON.encodeString(trimmed)
        return try await queue.write { db in
            try Self.insert(trimmed, message: message, json: json, isMine: isMine, in: db)
            return db.changesCount > 0 ? trimmed : nil
        }
    }

    static func insert(_ event: OrbitEvent, message: IncomingMessage, json: String, isMine: Bool = false, in db: Database) throws {
        try db.execute(
            sql: """
                INSERT OR IGNORE INTO messages (eventID, messageID, chat, sender, correlationID, sentAt, json, mine, receivedAt)
                VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?)
                """,
            arguments: [
                event.id.uuidString, message.id, message.chat, message.sender,
                event.correlationID.uuidString, message.sentAt.timeIntervalSince1970, json, isMine,
                // O evento nasce quando a mensagem chega ao Helper: é a hora de chegada.
                event.createdAt.timeIntervalSince1970,
            ]
        )
    }

    /// Só as colunas que existiam até a migração v8, sem a hora de chegada: é como o teste da v9
    /// grava num banco antigo.
    func insertRowBeforeArrival(_ event: OrbitEvent) async throws {
        guard case .message(let message) = event.payload else { return }
        let json = try OrbitaJSON.encodeString(event)
        try await queue.write { db in
            try db.execute(
                sql: "INSERT INTO messages (eventID, messageID, chat, sender, correlationID, sentAt, json) VALUES (?, ?, ?, ?, ?, ?, ?)",
                arguments: [
                    event.id.uuidString, message.id, message.chat, message.sender,
                    event.correlationID.uuidString, message.sentAt.timeIntervalSince1970, json,
                ]
            )
        }
    }

    /// A mensagem deste evento ainda está guardada (não saiu pela retenção nem ao desconectar).
    public func holds(_ event: OrbitEvent.ID) async throws -> Bool {
        try await queue.read { db in
            try Bool.fetchOne(db, sql: "SELECT EXISTS(SELECT 1 FROM messages WHERE eventID = ?)", arguments: [event.uuidString]) ?? false
        }
    }

    static func trimmed(_ event: OrbitEvent, message: IncomingMessage) -> OrbitEvent {
        guard message.text.count > maxText else { return event }
        let short = IncomingMessage(
            id: message.id, chat: message.chat, chatName: message.chatName, isGroup: message.isGroup,
            sender: message.sender, senderName: message.senderName, text: String(message.text.prefix(maxText)),
            mentionsMe: message.mentionsMe, quoted: message.quoted, attachments: message.attachments, sentAt: message.sentAt
        )
        return OrbitEvent(
            id: event.id, emitter: event.emitter, payload: .message(short),
            correlationID: event.correlationID, createdAt: event.createdAt
        )
    }

    /// A mensagem que deu origem a uma cadeia de decisões.
    public func origin(of correlationID: UUID) async throws -> IncomingMessage? {
        try await origins(of: [correlationID])[correlationID]
    }

    public func origins(of correlationIDs: [UUID]) async throws -> [UUID: IncomingMessage] {
        guard !correlationIDs.isEmpty else { return [:] }
        let arguments = StatementArguments(correlationIDs.map(\.uuidString))
        let events = try await queue.read { db in
            try Row.fetchAll(
                db, sql: "SELECT json FROM messages WHERE correlationID IN (\(placeholders(correlationIDs.count)))",
                arguments: arguments
            ).map { try $0.decoded(OrbitEvent.self) }
        }
        var found: [UUID: IncomingMessage] = [:]
        for event in events {
            if case .message(let message) = event.payload { found[event.correlationID] = message }
        }
        return found
    }

    /// Uma mensagem guardada e se foi o próprio usuário que a enviou.
    public struct Stored: Sendable, Hashable {
        public let message: IncomingMessage
        public let isMine: Bool

        public init(message: IncomingMessage, isMine: Bool = false) {
            self.message = message
            self.isMine = isMine
        }
    }

    /// As mensagens anteriores da mesma conversa, da mais antiga para a mais nova.
    public func context(chat: ContactID, before date: Date, excluding messageID: String? = nil, limit: Int = 5) async throws -> [Stored] {
        guard limit > 0 else { return [] }
        let found = try await queue.read { db in
            try Row.fetchAll(
                db, sql: """
                    SELECT json, mine FROM messages WHERE chat = ? AND sentAt <= ? AND messageID <> ?
                    ORDER BY sentAt DESC, rowid DESC LIMIT ?
                    """,
                arguments: [chat, date.timeIntervalSince1970, messageID ?? "", limit]
            ).map(Self.stored)
        }
        return found.reversed().compactMap { $0 }
    }

    /// Mensagens das conversas dadas que chegaram ao Mac a partir de uma data, na ordem de envio.
    /// É o período de um agente agendado. Vale a hora de chegada, e não a de envio: a mensagem
    /// entregue com atraso (bridge fora do ar, celular sem rede) tem hora de envio anterior ao
    /// último resumo e ficaria fora dele e do seguinte.
    public func messages(in chats: [ContactID], arrivedSince date: Date, limit: Int = 200) async throws -> [Stored] {
        try await messages(in: chats, where: "receivedAt", from: date, limit: limit)
    }

    /// Mensagens das conversas dadas enviadas a partir de uma data, em ordem.
    public func messages(in chats: [ContactID], since date: Date, limit: Int = 200) async throws -> [Stored] {
        try await messages(in: chats, where: "sentAt", from: date, limit: limit)
    }

    /// - Parameter column: `sentAt` ou `receivedAt`. Nunca texto de fora: entra direto no SQL.
    private func messages(in chats: [ContactID], where column: String, from date: Date, limit: Int) async throws -> [Stored] {
        guard !chats.isEmpty, limit > 0 else { return [] }
        var arguments: [(any DatabaseValueConvertible)?] = chats
        arguments.append(date.timeIntervalSince1970)
        arguments.append(limit)
        let statementArguments = StatementArguments(arguments)
        let found = try await queue.read { db in
            try Row.fetchAll(
                db, sql: """
                    SELECT json, mine FROM messages WHERE chat IN (\(placeholders(chats.count))) AND \(column) >= ?
                    ORDER BY sentAt DESC, rowid DESC LIMIT ?
                    """,
                arguments: statementArguments
            ).map(Self.stored)
        }
        return found.reversed().compactMap { $0 }
    }

    /// Conversas com mensagem guardada, da mais recente para a mais antiga, com o nome da última
    /// mensagem. É o que o Lume conhece quando o bridge não está no ar.
    public func knownChats(limit: Int = 50) async throws -> [ChatSummary] {
        try await queue.read { db in
            try Row.fetchAll(
                db, sql: """
                    SELECT json FROM messages WHERE rowid IN (SELECT MAX(rowid) FROM messages GROUP BY chat)
                    ORDER BY sentAt DESC LIMIT ?
                    """,
                arguments: [limit]
            ).compactMap { row -> ChatSummary? in
                guard let message = Self.message(try row.decoded(OrbitEvent.self)) else { return nil }
                return ChatSummary(
                    id: message.chat, name: message.chatName, isGroup: message.isGroup,
                    participantCount: nil, lastMessageAt: message.sentAt
                )
            }
        }
    }

    private static func stored(_ row: Row) throws -> Stored? {
        guard let message = message(try row.decoded(OrbitEvent.self)) else { return nil }
        return Stored(message: message, isMine: row["mine"])
    }

    /// Apaga o que é mais antigo que `date`. Devolve quantas saíram.
    @discardableResult
    public func purge(olderThan date: Date) async throws -> Int {
        try await queue.write { db in
            try db.execute(sql: "DELETE FROM messages WHERE sentAt < ?", arguments: [date.timeIntervalSince1970])
            return db.changesCount
        }
    }

    /// Mantém no máximo `cap` mensagens, tirando as mais antigas.
    @discardableResult
    public func enforceCap(_ cap: Int = MessageStore.defaultCap) async throws -> Int {
        try await queue.write { db in
            try db.execute(
                sql: """
                    DELETE FROM messages WHERE eventID IN (
                        SELECT eventID FROM messages ORDER BY sentAt DESC, rowid DESC LIMIT -1 OFFSET ?
                    )
                    """,
                arguments: [max(cap, 0)]
            )
            return db.changesCount
        }
    }

    /// "Desconectar apaga a sessão e o histórico."
    @discardableResult
    public func purgeAll() async throws -> Int {
        try await queue.write { db in
            try db.execute(sql: "DELETE FROM messages")
            return db.changesCount
        }
    }

    public func count() async throws -> Int {
        try await queue.read { db in try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM messages") ?? 0 }
    }

    private static func message(_ event: OrbitEvent) -> IncomingMessage? {
        if case .message(let message) = event.payload { return message }
        return nil
    }
}

/// Projetos: nome, pessoas e sinais (repositório e stack chegam na fase 3).
public struct ProjectStore: Sendable {
    let queue: DatabaseQueue

    public func all() async throws -> [Project] {
        try await queue.read { db in
            try Row.fetchAll(db, sql: "SELECT json FROM projects ORDER BY name COLLATE NOCASE, rowid")
                .map { try $0.decoded(Project.self) }
        }
    }

    public func upsert(_ project: Project) async throws {
        let json = try OrbitaJSON.encodeString(project)
        try await queue.write { db in
            try db.execute(
                sql: """
                    INSERT INTO projects (id, name, json) VALUES (?, ?, ?)
                    ON CONFLICT(id) DO UPDATE SET name = excluded.name, json = excluded.json
                    """,
                arguments: [project.id.uuidString, project.name, json]
            )
        }
    }

    /// Apaga o projeto e devolve as tarefas dele, já movidas para a Caixa geral.
    @discardableResult
    public func delete(_ id: Project.ID) async throws -> [TaskItem] {
        try await queue.write { db in
            try db.execute(sql: "DELETE FROM projects WHERE id = ?", arguments: [id.uuidString])
            let orphans = try Row.fetchAll(db, sql: "SELECT json FROM tasks WHERE project = ?", arguments: [id.uuidString])
                .map { try $0.decoded(TaskItem.self) }
            return try orphans.map { task in
                var moved = task
                moved.project = nil
                try db.execute(
                    sql: "UPDATE tasks SET project = NULL, json = ? WHERE id = ?",
                    arguments: [try OrbitaJSON.encodeString(moved), moved.id.uuidString]
                )
                return moved
            }
        }
    }
}

/// Correções feitas no log. Ficam ao lado da decisão, que continua imutável.
public struct CorrectionStore: Sendable {
    let queue: DatabaseQueue

    public func insert(_ correction: Correction) async throws {
        let json = try OrbitaJSON.encodeString(correction)
        try await queue.write { db in
            try db.execute(
                sql: "INSERT INTO corrections (id, decision, expected, createdAt, json) VALUES (?, ?, ?, ?, ?)",
                arguments: [
                    correction.id.uuidString, correction.decision.uuidString, correction.expected.rawValue,
                    correction.createdAt.timeIntervalSince1970, json,
                ]
            )
        }
    }

    /// A correção mais recente de cada decisão.
    public func latest(for decisions: [Decision.ID]) async throws -> [Decision.ID: Correction] {
        guard !decisions.isEmpty else { return [:] }
        let arguments = StatementArguments(decisions.map(\.uuidString))
        let rows = try await queue.read { db in
            try Row.fetchAll(
                db, sql: """
                    SELECT json FROM corrections WHERE decision IN (\(placeholders(decisions.count)))
                    ORDER BY createdAt, rowid
                    """,
                arguments: arguments
            ).map { try $0.decoded(Correction.self) }
        }
        var found: [Decision.ID: Correction] = [:]
        for correction in rows { found[correction.decision] = correction }
        return found
    }

    /// As correções mais recentes das decisões de um agente, com a decisão corrigida.
    /// Viram os `<exemplos>` do prompt.
    public func recent(for agent: AgentID, limit: Int = 5) async throws -> [(correction: Correction, decision: Decision)] {
        guard limit > 0 else { return [] }
        return try await queue.read { db in
            try Row.fetchAll(
                db, sql: """
                    SELECT c.json AS correction, d.json AS decision
                    FROM corrections c JOIN decisions d ON d.id = c.decision
                    WHERE d.agent = ? ORDER BY c.createdAt DESC, c.rowid DESC LIMIT ?
                    """,
                arguments: [agent.rawValue, limit]
            ).map { row in
                let correction: String = row["correction"]
                let decision: String = row["decision"]
                return (try OrbitaJSON.decode(Correction.self, from: correction), try OrbitaJSON.decode(Decision.self, from: decision))
            }
        }
    }

    public func count(from start: Date, to end: Date) async throws -> Int {
        try await queue.read { db in
            try Int.fetchOne(
                db, sql: "SELECT COUNT(*) FROM corrections WHERE createdAt >= ? AND createdAt < ?",
                arguments: [start.timeIntervalSince1970, end.timeIntervalSince1970]
            ) ?? 0
        }
    }
}
