import Foundation
import GRDB
import OrbitaCore

/// Os agentes da empresa.
public struct AgentStore: Sendable {
    let queue: DatabaseQueue

    public func all() async throws -> [Agent] {
        try await queue.read { db in
            try Row.fetchAll(db, sql: "SELECT json FROM agents ORDER BY createdAt, id").map { try $0.decoded(Agent.self) }
        }
    }

    public func upsert(_ agent: Agent) async throws {
        let json = try OrbitaJSON.encodeString(agent)
        try await queue.write { db in
            try db.execute(
                sql: """
                    INSERT INTO agents (id, createdAt, json) VALUES (?, ?, ?)
                    ON CONFLICT(id) DO UPDATE SET json = excluded.json
                    """,
                arguments: [agent.id.rawValue, agent.createdAt.timeIntervalSince1970, json]
            )
        }
    }

    /// Apaga o agente com o que é só dele: a conversa direta (e as mensagens e propostas dela) e
    /// as pendências. Os turnos e as conversas de equipe ficam, como registro.
    @discardableResult
    public func delete(_ id: AgentID) async throws -> Bool {
        try await queue.write { db in
            let conversations = try String.fetchAll(
                db, sql: "SELECT id FROM conversations WHERE kind = 'direct' AND agent = ?", arguments: [id.rawValue]
            )
            for conversation in conversations {
                try db.execute(sql: "DELETE FROM conversation_messages WHERE conversation = ?", arguments: [conversation])
                try db.execute(sql: "DELETE FROM proposals WHERE conversation = ?", arguments: [conversation])
                try db.execute(sql: "DELETE FROM conversations WHERE id = ?", arguments: [conversation])
            }
            try db.execute(sql: "DELETE FROM pendings WHERE agent = ?", arguments: [id.rawValue])
            try db.execute(sql: "DELETE FROM agents WHERE id = ?", arguments: [id.rawValue])
            return db.changesCount > 0
        }
    }
}

/// As conversas e as mensagens delas.
public struct ConversationStore: Sendable {
    let queue: DatabaseQueue

    private static let columns = "json, state, updatedAt, general"

    private static func conversation(_ row: Row) throws -> Conversation {
        var conversation = try row.decoded(Conversation.self)
        // O estado, a hora da última mensagem e se é a Geral valem pela coluna.
        let state: String = row["state"]
        conversation.state = Conversation.State(rawValue: state) ?? .open
        conversation.updatedAt = Date(timeIntervalSince1970: row["updatedAt"])
        conversation.isGeneral = row["general"]
        return conversation
    }

    /// Todas, da mais recente para a mais antiga.
    public func all() async throws -> [Conversation] {
        try await queue.read { db in
            try Row.fetchAll(db, sql: "SELECT \(Self.columns) FROM conversations ORDER BY updatedAt DESC, number DESC")
                .map(Self.conversation)
        }
    }

    public func get(_ id: UUID) async throws -> Conversation? {
        try await queue.read { db in
            try Row.fetchOne(db, sql: "SELECT \(Self.columns) FROM conversations WHERE id = ?", arguments: [id.uuidString])
                .map(Self.conversation)
        }
    }

    /// A conversa desse tipo, criada na primeira vez: a do Lume é uma só, e a direta é a Geral do
    /// agente, uma por agente. O número é o seguinte ao maior, na mesma transação.
    public func open(_ kind: Conversation.Kind, now: Date) async throws -> Conversation {
        let (name, agent) = Self.key(kind)
        return try await queue.write { db in
            if let row = try Row.fetchOne(
                db, sql: "SELECT \(Self.columns) FROM conversations WHERE kind = ? AND IFNULL(agent, '') = ? AND (kind = 'lume' OR general = 1)",
                arguments: [name, agent ?? ""]
            ) {
                return try Self.conversation(row)
            }
            return try Self.insert(Conversation(kind: kind, createdAt: now), in: db)
        }
    }

    static func key(_ kind: Conversation.Kind) -> (String, String?) {
        switch kind {
        case .lume: ("lume", nil)
        case .direct(let agent): ("direct", agent.rawValue)
        case .team: ("team", nil)
        }
    }

    /// Grava uma conversa nova com o número seguinte ao maior. Serve às de equipe e às diretas de
    /// assunto, que são muitas; a do Lume e a Geral de cada agente nascem em `open`.
    static func insert(_ conversation: Conversation, in db: Database) throws -> Conversation {
        var created = conversation
        created.number = (try Int.fetchOne(db, sql: "SELECT MAX(number) FROM conversations") ?? 0) + 1
        let (name, agent) = key(created.kind)
        try db.execute(
            sql: "INSERT INTO conversations (id, number, kind, agent, state, updatedAt, general, json) VALUES (?, ?, ?, ?, ?, ?, ?, ?)",
            arguments: [
                created.id.uuidString, created.number, name, agent, created.state.rawValue,
                created.updatedAt.timeIntervalSince1970, created.isGeneral, try OrbitaJSON.encodeString(created),
            ]
        )
        return created
    }

    public func create(_ conversation: Conversation) async throws -> Conversation {
        try await queue.write { db in try Self.insert(conversation, in: db) }
    }

    /// Regrava o que muda numa conversa de equipe: os participantes, a contagem da trava e o estado.
    /// A hora da última mensagem continua valendo pela coluna.
    public func update(_ conversation: Conversation) async throws {
        let json = try OrbitaJSON.encodeString(conversation)
        try await queue.write { db in
            try db.execute(
                sql: "UPDATE conversations SET state = ?, json = ? WHERE id = ?",
                arguments: [conversation.state.rawValue, json, conversation.id.uuidString]
            )
        }
    }

    /// Troca o título de uma conversa; `nil` tira. Lê e grava na mesma transação: o título não pisa
    /// no que outro pedido mudou no JSON. Devolve a conversa como ficou, ou `nil` se ela não existe.
    @discardableResult
    public func setTitle(_ title: String?, of id: UUID) async throws -> Conversation? {
        try await queue.write { db in
            guard let row = try Row.fetchOne(db, sql: "SELECT \(Self.columns) FROM conversations WHERE id = ?", arguments: [id.uuidString])
            else { return nil }
            var conversation = try Self.conversation(row)
            conversation.title = title
            try db.execute(
                sql: "UPDATE conversations SET json = ? WHERE id = ?",
                arguments: [try OrbitaJSON.encodeString(conversation), id.uuidString]
            )
            return conversation
        }
    }

    /// Grava o resumo da conversa, se ele cobre mais do que o de agora (dois turnos podem resumir a
    /// mesma conversa ao mesmo tempo: vale o que foi mais longe). Lê e grava na mesma transação,
    /// como o título. Devolve a conversa como ficou; `nil` se nada mudou.
    @discardableResult
    public func setDigest(_ digest: ConversationDigest, of id: UUID) async throws -> Conversation? {
        try await queue.write { db in
            guard let row = try Row.fetchOne(db, sql: "SELECT \(Self.columns) FROM conversations WHERE id = ?", arguments: [id.uuidString])
            else { return nil }
            var conversation = try Self.conversation(row)
            guard digest.covered > (conversation.digest?.covered ?? 0) else { return nil }
            conversation.digest = digest
            try db.execute(
                sql: "UPDATE conversations SET json = ? WHERE id = ?",
                arguments: [try OrbitaJSON.encodeString(conversation), id.uuidString]
            )
            return conversation
        }
    }

    /// Sem as mensagens, o resumo delas não vale mais.
    private static func dropDigest(of id: UUID, in db: Database) throws {
        guard let row = try Row.fetchOne(db, sql: "SELECT \(Self.columns) FROM conversations WHERE id = ?", arguments: [id.uuidString])
        else { return }
        var conversation = try Self.conversation(row)
        guard conversation.digest != nil else { return }
        conversation.digest = nil
        try db.execute(
            sql: "UPDATE conversations SET json = ? WHERE id = ?",
            arguments: [try OrbitaJSON.encodeString(conversation), id.uuidString]
        )
    }

    /// Tira as mensagens, as propostas e as pendências que ainda esperavam por uma conversa, na
    /// mesma transação. Com `keeping`, a conversa fica, vazia, e as pendências que não citam nada
    /// dela (`Pending.outlivesClearing`) continuam; sem, ela sai inteira. Devolve as pendências tiradas.
    public func remove(_ id: UUID, keeping: Bool) async throws -> [Pending] {
        try await queue.write { db in
            let waiting = try Row.fetchAll(db, sql: "SELECT json FROM pendings WHERE turn IS NULL")
                .map { try $0.decoded(Pending.self) }
                .filter { $0.conversationID == id && !(keeping && $0.outlivesClearing) }
            for pending in waiting {
                try db.execute(sql: "DELETE FROM pendings WHERE id = ?", arguments: [pending.id.uuidString])
            }
            try db.execute(sql: "DELETE FROM conversation_messages WHERE conversation = ?", arguments: [id.uuidString])
            try db.execute(sql: "DELETE FROM proposals WHERE conversation = ?", arguments: [id.uuidString])
            if keeping {
                try Self.dropDigest(of: id, in: db)
            } else {
                try db.execute(sql: "DELETE FROM conversations WHERE id = ?", arguments: [id.uuidString])
            }
            return waiting
        }
    }

    /// As conversas pausadas pela trava.
    public func paused() async throws -> [UUID] {
        try await queue.read { db in
            try String.fetchAll(db, sql: "SELECT id FROM conversations WHERE state = 'paused'").compactMap(UUID.init(uuidString:))
        }
    }

    public func setState(_ state: Conversation.State, of id: UUID) async throws {
        try await queue.write { db in
            try db.execute(sql: "UPDATE conversations SET state = ? WHERE id = ?", arguments: [state.rawValue, id.uuidString])
        }
    }

    /// Grava a mensagem e leva a conversa para o alto da lista, na mesma transação.
    public func append(_ message: ConversationMessage) async throws {
        let json = try OrbitaJSON.encodeString(message)
        try await queue.write { db in
            try db.execute(
                sql: "INSERT INTO conversation_messages (id, conversation, createdAt, json) VALUES (?, ?, ?, ?)",
                arguments: [message.id.uuidString, message.conversationID.uuidString, message.createdAt.timeIntervalSince1970, json]
            )
            try db.execute(
                sql: "UPDATE conversations SET updatedAt = MAX(updatedAt, ?) WHERE id = ?",
                arguments: [message.createdAt.timeIntervalSince1970, message.conversationID.uuidString]
            )
        }
    }

    /// As últimas `limit` mensagens, da mais antiga para a mais nova.
    public func messages(of conversation: UUID, limit: Int) async throws -> [ConversationMessage] {
        try await queue.read { db in
            try Row.fetchAll(
                db, sql: "SELECT json FROM conversation_messages WHERE conversation = ? ORDER BY rowid DESC LIMIT ?",
                arguments: [conversation.uuidString, limit]
            ).map { try $0.decoded(ConversationMessage.self) }.reversed()
        }
    }

    /// As últimas `limit` mensagens e quantas a conversa tem ao todo, lidas no mesmo instante.
    public func tail(of conversation: UUID, limit: Int) async throws -> (messages: [ConversationMessage], total: Int) {
        try await queue.read { db in
            let messages = try Row.fetchAll(
                db, sql: "SELECT json FROM conversation_messages WHERE conversation = ? ORDER BY rowid DESC LIMIT ?",
                arguments: [conversation.uuidString, limit]
            ).map { try $0.decoded(ConversationMessage.self) }
            let total = try Int.fetchOne(
                db, sql: "SELECT COUNT(*) FROM conversation_messages WHERE conversation = ?", arguments: [conversation.uuidString]
            ) ?? messages.count
            return (messages.reversed(), total)
        }
    }

    /// `limit` mensagens a partir da de posição `offset` (a primeira da conversa é a 0), em ordem.
    public func messages(of conversation: UUID, from offset: Int, limit: Int) async throws -> [ConversationMessage] {
        try await queue.read { db in
            try Row.fetchAll(
                db, sql: "SELECT json FROM conversation_messages WHERE conversation = ? ORDER BY rowid ASC LIMIT ? OFFSET ?",
                arguments: [conversation.uuidString, limit, max(0, offset)]
            ).map { try $0.decoded(ConversationMessage.self) }
        }
    }

    /// A última mensagem de cada conversa, para a lista.
    public func lastMessages() async throws -> [UUID: ConversationMessage] {
        try await queue.read { db in
            let rows = try Row.fetchAll(db, sql: """
                SELECT json FROM conversation_messages
                WHERE rowid IN (SELECT MAX(rowid) FROM conversation_messages GROUP BY conversation)
                """)
            var last: [UUID: ConversationMessage] = [:]
            for row in rows {
                let message = try row.decoded(ConversationMessage.self)
                last[message.conversationID] = message
            }
            return last
        }
    }

    /// Quem escreveu cada uma destas mensagens. A que não existe mais fica de fora.
    public func authors(of messages: [UUID]) async throws -> [UUID: Author] {
        guard !messages.isEmpty else { return [:] }
        return try await queue.read { db in
            let marks = Array(repeating: "?", count: messages.count).joined(separator: ", ")
            let rows = try Row.fetchAll(
                db, sql: "SELECT json FROM conversation_messages WHERE id IN (\(marks))",
                arguments: StatementArguments(messages.map(\.uuidString))
            )
            var authors: [UUID: Author] = [:]
            for row in rows {
                let message = try row.decoded(ConversationMessage.self)
                authors[message.id] = message.author
            }
            return authors
        }
    }

    /// Apaga as mensagens e as propostas de uma conversa, que continua existindo ("Nova conversa").
    public func clear(_ id: UUID) async throws {
        try await queue.write { db in
            try db.execute(sql: "DELETE FROM conversation_messages WHERE conversation = ?", arguments: [id.uuidString])
            try db.execute(sql: "DELETE FROM proposals WHERE conversation = ?", arguments: [id.uuidString])
            try Self.dropDigest(of: id, in: db)
        }
    }
}

/// As propostas: o que espera o clique do usuário e o que já foi respondido.
public struct ProposalStore: Sendable {
    let queue: DatabaseQueue

    private static let columns = "json, state, note, resolvedAt, automatic"

    private static func proposal(_ row: Row) throws -> Proposal {
        var proposal = try row.decoded(Proposal.self)
        // O estado, o motivo, a hora da resposta e quem respondeu valem pela coluna.
        let state: String = row["state"]
        proposal.state = Proposal.State(rawValue: state) ?? .expired
        proposal.note = row["note"]
        let resolvedAt: Double? = row["resolvedAt"]
        proposal.resolvedAt = resolvedAt.map(Date.init(timeIntervalSince1970:))
        proposal.isAutomatic = row["automatic"]
        return proposal
    }

    public func insert(_ proposal: Proposal) async throws {
        let json = try OrbitaJSON.encodeString(proposal)
        try await queue.write { db in
            try db.execute(
                sql: """
                    INSERT INTO proposals (id, conversation, state, note, createdAt, resolvedAt, automatic, json)
                    VALUES (?, ?, ?, ?, ?, ?, ?, ?)
                    """,
                arguments: [
                    proposal.id.uuidString, proposal.conversationID.uuidString, proposal.state.rawValue, proposal.note,
                    proposal.createdAt.timeIntervalSince1970, proposal.resolvedAt?.timeIntervalSince1970, proposal.isAutomatic, json,
                ]
            )
        }
    }

    public func get(_ id: UUID) async throws -> Proposal? {
        try await queue.read { db in
            try Row.fetchOne(db, sql: "SELECT \(Self.columns) FROM proposals WHERE id = ?", arguments: [id.uuidString])
                .map(Self.proposal)
        }
    }

    /// As últimas `limit`, respondidas ou não, da mais nova para a mais antiga.
    public func recent(limit: Int) async throws -> [Proposal] {
        try await queue.read { db in
            try Row.fetchAll(db, sql: "SELECT \(Self.columns) FROM proposals ORDER BY createdAt DESC, rowid DESC LIMIT ?", arguments: [limit])
                .map(Self.proposal)
        }
    }

    /// As que esperam resposta, da mais antiga para a mais nova.
    public func pending() async throws -> [Proposal] {
        try await queue.read { db in
            try Row.fetchAll(db, sql: "SELECT \(Self.columns) FROM proposals WHERE state = 'pending' ORDER BY createdAt, rowid")
                .map(Self.proposal)
        }
    }

    public func all(of conversation: UUID) async throws -> [Proposal] {
        try await queue.read { db in
            try Row.fetchAll(
                db, sql: "SELECT \(Self.columns) FROM proposals WHERE conversation = ? ORDER BY createdAt, rowid",
                arguments: [conversation.uuidString]
            ).map(Self.proposal)
        }
    }

    /// Fecha uma proposta pendente. Devolve como ela ficou; `nil` se não existe ou já estava fechada.
    /// `automatic`: quem respondeu foi o Órbita, e não o usuário.
    @discardableResult
    public func resolve(
        _ id: UUID, as state: Proposal.State, note: String? = nil, automatic: Bool = false, at date: Date
    ) async throws -> Proposal? {
        try await queue.write { db in
            try db.execute(
                sql: "UPDATE proposals SET state = ?, note = ?, resolvedAt = ?, automatic = ? WHERE id = ? AND state = 'pending'",
                arguments: [state.rawValue, note, date.timeIntervalSince1970, automatic, id.uuidString]
            )
            guard db.changesCount > 0 else { return nil }
            return try Row.fetchOne(db, sql: "SELECT \(Self.columns) FROM proposals WHERE id = ?", arguments: [id.uuidString])
                .map(Self.proposal)
        }
    }
}

/// As pendências dos agentes: o que espera cada um.
public struct PendingStore: Sendable {
    let queue: DatabaseQueue

    public func insert(_ pending: Pending) async throws {
        let json = try OrbitaJSON.encodeString(pending)
        try await queue.write { db in
            try db.execute(
                sql: "INSERT INTO pendings (id, agent, turn, createdAt, json) VALUES (?, ?, ?, ?, ?)",
                arguments: [
                    pending.id.uuidString, pending.agent.rawValue, pending.turnID?.uuidString,
                    pending.createdAt.timeIntervalSince1970, json,
                ]
            )
        }
    }

    /// As que ainda esperam, da mais antiga para a mais nova. Com `agent`, só as dele.
    public func waiting(for agent: AgentID? = nil) async throws -> [Pending] {
        try await queue.read { db in
            let rows = if let agent {
                try Row.fetchAll(
                    db, sql: "SELECT json FROM pendings WHERE turn IS NULL AND agent = ? ORDER BY createdAt, rowid",
                    arguments: [agent.rawValue]
                )
            } else {
                try Row.fetchAll(db, sql: "SELECT json FROM pendings WHERE turn IS NULL ORDER BY createdAt, rowid")
            }
            return try rows.map { try $0.decoded(Pending.self) }
        }
    }

    /// Quando a demanda foi retomada pelo Órbita, da primeira vez para a última (as consumidas também).
    public func resumes(of demand: UUID) async throws -> [Date] {
        try await queue.read { db in
            try Double.fetchAll(
                db, sql: "SELECT createdAt FROM pendings WHERE json_extract(json, '$.reason.resume.demand') = ? ORDER BY createdAt",
                arguments: [demand.uuidString]
            ).map { Date(timeIntervalSince1970: $0) }
        }
    }

    /// Dos turnos dados, os que o banco ainda conhece pelas pendências que consumiram, e entre eles
    /// os que consumiram mensagens do WhatsApp.
    public func turns(_ ids: [UUID]) async throws -> (known: Set<UUID>, outside: Set<UUID>) {
        guard !ids.isEmpty else { return ([], []) }
        return try await queue.read { db in
            var known: Set<UUID> = []
            var outside: Set<UUID> = []
            let rows = try Row.fetchAll(
                db, sql: "SELECT turn, json FROM pendings WHERE turn IN (\(placeholders(ids.count)))",
                arguments: StatementArguments(ids.map(\.uuidString))
            )
            for row in rows {
                // Quem consumiu vale pela coluna.
                let text: String = row["turn"]
                guard let turn = UUID(uuidString: text) else { continue }
                let pending = try row.decoded(Pending.self)
                known.insert(turn)
                if case .whatsapp = pending.reason { outside.insert(turn) }
            }
            return (known, outside)
        }
    }

    /// Marca as pendências como consumidas pelo turno.
    public func consume(_ ids: [UUID], by turn: UUID) async throws {
        guard !ids.isEmpty else { return }
        try await queue.write { db in
            try db.execute(
                sql: "UPDATE pendings SET turn = ? WHERE turn IS NULL AND id IN (\(placeholders(ids.count)))",
                arguments: StatementArguments([turn.uuidString] + ids.map(\.uuidString))
            )
        }
    }

    /// Apaga as consumidas há mais tempo que `date`: já serviram, e o turno guarda o que elas eram.
    public func prune(before date: Date) async throws {
        try await queue.write { db in
            try db.execute(sql: "DELETE FROM pendings WHERE turn IS NOT NULL AND createdAt < ?", arguments: [date.timeIntervalSince1970])
        }
    }
}

/// Os turnos dos agentes, como registro do que rodou.
public struct TurnStore: Sendable {
    let queue: DatabaseQueue

    public func insert(_ turn: AgentTurn) async throws {
        let json = try OrbitaJSON.encodeString(turn)
        try await queue.write { db in
            try db.execute(
                sql: "INSERT INTO turns (id, agent, startedAt, json) VALUES (?, ?, ?, ?)",
                arguments: [turn.id.uuidString, turn.agent.rawValue, turn.startedAt.timeIntervalSince1970, json]
            )
        }
    }

    /// Os últimos turnos de um agente, do mais novo para o mais antigo.
    public func recent(of agent: AgentID, limit: Int) async throws -> [AgentTurn] {
        try await queue.read { db in
            try Row.fetchAll(
                db, sql: "SELECT json FROM turns WHERE agent = ? ORDER BY startedAt DESC, rowid DESC LIMIT ?",
                arguments: [agent.rawValue, limit]
            ).map { try $0.decoded(AgentTurn.self) }
        }
    }

    /// O que os turnos registrados gastaram com cada demanda: os tokens, as chamadas e quantos
    /// turnos. O turno de mais de uma demanda divide o consumo por igual entre elas.
    public func spending() async throws -> [UUID: (tokens: Int, calls: Int, turns: Int)] {
        try await queue.read { db in
            let turns = try Row.fetchAll(db, sql: "SELECT json FROM turns WHERE json_array_length(json, '$.demands') > 0")
                .map { try $0.decoded(AgentTurn.self) }
            var spent: [UUID: (tokens: Int, calls: Int, turns: Int)] = [:]
            for turn in turns {
                let demands = Set(turn.demands)
                for demand in demands {
                    var line = spent[demand] ?? (0, 0, 0)
                    line.tokens += turn.usage.tokens / demands.count
                    line.calls += turn.usage.calls
                    line.turns += 1
                    spent[demand] = line
                }
            }
            return spent
        }
    }

    /// O que os turnos de cada agente gastaram desde `date`: os tokens, as chamadas e quantos turnos.
    public func spending(since date: Date) async throws -> [AgentID: (tokens: Int, calls: Int, turns: Int)] {
        try await queue.read { db in
            let turns = try Row.fetchAll(db, sql: "SELECT json FROM turns WHERE startedAt >= ?", arguments: [date.timeIntervalSince1970])
                .map { try $0.decoded(AgentTurn.self) }
            var spent: [AgentID: (tokens: Int, calls: Int, turns: Int)] = [:]
            for turn in turns {
                var line = spent[turn.agent] ?? (0, 0, 0)
                line.tokens += turn.usage.tokens
                line.calls += turn.usage.calls
                line.turns += 1
                spent[turn.agent] = line
            }
            return spent
        }
    }

    /// Apaga os turnos de antes de `date`.
    public func prune(before date: Date) async throws {
        try await queue.write { db in
            try db.execute(sql: "DELETE FROM turns WHERE startedAt < ?", arguments: [date.timeIntervalSince1970])
        }
    }
}

/// O que a gravação de uma demanda recusa.
public enum DemandStoreError: Error, Equatable {
    /// A conversa que a demanda adotaria já é de outra demanda (ou não é de equipe).
    case conversationTaken
}

/// As demandas: o quadro de trabalho da empresa.
public struct DemandStore: Sendable {
    let queue: DatabaseQueue

    private static let columns = "json, state"

    private static func demand(_ row: Row) throws -> Demand {
        try row.decoded(Demand.self)
    }

    /// Grava a demanda nova com a conversa dela, na mesma transação. Os números são os seguintes
    /// aos maiores; devolve as duas como ficaram.
    public func create(_ demand: Demand, conversation: Conversation) async throws -> (Demand, Conversation) {
        try await queue.write { db in
            let created = try ConversationStore.insert(conversation, in: db)
            var demand = demand
            demand.number = (try Int.fetchOne(db, sql: "SELECT MAX(number) FROM demands") ?? 0) + 1
            try db.execute(
                sql: "INSERT INTO demands (id, number, state, assignee, conversation, createdAt, json) VALUES (?, ?, ?, ?, ?, ?, ?)",
                arguments: [
                    demand.id.uuidString, demand.number, demand.state.rawValue, demand.assignee?.rawValue,
                    demand.conversationID.uuidString, demand.createdAt.timeIntervalSince1970, try OrbitaJSON.encodeString(demand),
                ]
            )
            return (demand, created)
        }
    }

    /// Grava a demanda nova numa conversa de equipe que já existe e passa a ser a dela, na mesma
    /// transação. Lança `DemandStoreError.conversationTaken` se a conversa já tem demanda.
    public func create(_ demand: Demand, adopting conversation: Conversation) async throws -> (Demand, Conversation) {
        try await queue.write { db in
            guard let row = try Row.fetchOne(db, sql: "SELECT json FROM conversations WHERE id = ?", arguments: [conversation.id.uuidString]),
                  let stored = try? row.decoded(Conversation.self), stored.demandID == nil, stored.isTeam else {
                throw DemandStoreError.conversationTaken
            }
            var adopted = stored
            adopted.demandID = demand.id
            adopted.participants = conversation.participants
            try db.execute(
                sql: "UPDATE conversations SET json = ? WHERE id = ?",
                arguments: [try OrbitaJSON.encodeString(adopted), adopted.id.uuidString]
            )
            var demand = demand
            demand.number = (try Int.fetchOne(db, sql: "SELECT MAX(number) FROM demands") ?? 0) + 1
            try db.execute(
                sql: "INSERT INTO demands (id, number, state, assignee, conversation, createdAt, json) VALUES (?, ?, ?, ?, ?, ?, ?)",
                arguments: [
                    demand.id.uuidString, demand.number, demand.state.rawValue, demand.assignee?.rawValue,
                    demand.conversationID.uuidString, demand.createdAt.timeIntervalSince1970, try OrbitaJSON.encodeString(demand),
                ]
            )
            return (demand, adopted)
        }
    }

    /// As demandas que já foram para a revisão de um colega, abertas ou não.
    public func reviewed() async throws -> [Demand] {
        try await queue.read { db in
            try Row.fetchAll(db, sql: "SELECT \(Self.columns) FROM demands WHERE json_extract(json, '$.review') IS NOT NULL")
                .map(Self.demand)
        }
    }

    public func update(_ demand: Demand) async throws {
        let json = try OrbitaJSON.encodeString(demand)
        try await queue.write { db in
            try db.execute(
                sql: "UPDATE demands SET state = ?, assignee = ?, json = ? WHERE id = ?",
                arguments: [demand.state.rawValue, demand.assignee?.rawValue, json, demand.id.uuidString]
            )
        }
    }

    public func get(_ id: UUID) async throws -> Demand? {
        try await queue.read { db in
            try Row.fetchOne(db, sql: "SELECT \(Self.columns) FROM demands WHERE id = ?", arguments: [id.uuidString]).map(Self.demand)
        }
    }

    public func get(number: Int) async throws -> Demand? {
        try await queue.read { db in
            try Row.fetchOne(db, sql: "SELECT \(Self.columns) FROM demands WHERE number = ?", arguments: [number]).map(Self.demand)
        }
    }

    /// O número de cada demanda, abertas ou não, pelo id: só as duas colunas, sem o JSON.
    public func numbers() async throws -> [UUID: Int] {
        try await queue.read { db in
            var numbers: [UUID: Int] = [:]
            for row in try Row.fetchAll(db, sql: "SELECT id, number FROM demands") {
                if let id = UUID(uuidString: row["id"]) { numbers[id] = row["number"] }
            }
            return numbers
        }
    }

    /// As abertas, na ordem do quadro.
    public func open() async throws -> [Demand] {
        try await queue.read { db in
            try Row.fetchAll(db, sql: "SELECT \(Self.columns) FROM demands WHERE state NOT IN ('done', 'discarded')")
                .map(Self.demand).sorted(by: Demand.boardOrder)
        }
    }

    /// As que nasceram de uma mensagem destas conversas do WhatsApp, menos as descartadas, da mais
    /// nova para a mais antiga.
    public func quoting(chats: [ContactID]) async throws -> [Demand] {
        guard !chats.isEmpty else { return [] }
        return try await queue.read { db in
            try Row.fetchAll(
                db,
                sql: """
                    SELECT \(Self.columns) FROM demands
                    WHERE state != 'discarded' AND json_extract(json, '$.quote.chat') IN (\(placeholders(chats.count)))
                    ORDER BY number DESC
                    """,
                arguments: StatementArguments(chats)
            ).map(Self.demand)
        }
    }

    /// As que têm deploy de PR sendo acompanhado, abertas ou já concluídas.
    public func watchingDeploy() async throws -> [Demand] {
        try await queue.read { db in
            try Row.fetchAll(
                db,
                sql: """
                    SELECT \(Self.columns) FROM demands
                    WHERE EXISTS (SELECT 1 FROM json_each(demands.json, '$.pullRequests')
                                  WHERE json_extract(value, '$.deploy.state') IN ('waiting', 'running'))
                    """
            ).map(Self.demand)
        }
    }

    /// As últimas `limit`, abertas e fechadas, da mais nova para a mais antiga.
    public func recent(limit: Int) async throws -> [Demand] {
        try await queue.read { db in
            try Row.fetchAll(db, sql: "SELECT \(Self.columns) FROM demands ORDER BY number DESC LIMIT ?", arguments: [limit])
                .map(Self.demand)
        }
    }
}

/// As liberações de código (`CodeGrant`). Uma liberação nunca é apagada: quando termina, ganha a
/// hora do fim e fica como registro do que foi liberado.
public struct CodeGrantStore: Sendable {
    let queue: DatabaseQueue

    private static let columns = "json, endedAt"

    private static func grant(_ row: Row) throws -> CodeGrant {
        var grant = try row.decoded(CodeGrant.self)
        let endedAt: Double? = row["endedAt"]
        grant.endedAt = endedAt.map(Date.init(timeIntervalSince1970:))
        return grant
    }

    public func insert(_ grant: CodeGrant) async throws {
        let json = try OrbitaJSON.encodeString(grant)
        try await queue.write { db in
            try db.execute(
                sql: "INSERT INTO code_grants (id, demand, agent, createdAt, endedAt, json) VALUES (?, ?, ?, ?, ?, ?)",
                arguments: [
                    grant.id.uuidString, grant.demandID.uuidString, grant.agentID.rawValue,
                    grant.createdAt.timeIntervalSince1970, grant.endedAt?.timeIntervalSince1970, json,
                ]
            )
        }
    }

    /// As ativas, da mais antiga para a mais nova.
    public func active() async throws -> [CodeGrant] {
        try await queue.read { db in
            try Row.fetchAll(db, sql: "SELECT \(Self.columns) FROM code_grants WHERE endedAt IS NULL ORDER BY createdAt, rowid")
                .map(Self.grant)
        }
    }

    /// As liberações ativas de uma demanda, uma por repositório, da mais antiga para a mais nova.
    public func active(of demand: UUID) async throws -> [CodeGrant] {
        try await queue.read { db in
            try Row.fetchAll(
                db, sql: "SELECT \(Self.columns) FROM code_grants WHERE demand = ? AND endedAt IS NULL ORDER BY createdAt, rowid",
                arguments: [demand.uuidString]
            ).map(Self.grant)
        }
    }

    /// Todas as de uma demanda, ativas ou não, da mais antiga para a mais nova.
    public func all(of demand: UUID) async throws -> [CodeGrant] {
        try await queue.read { db in
            try Row.fetchAll(
                db, sql: "SELECT \(Self.columns) FROM code_grants WHERE demand = ? ORDER BY createdAt, rowid",
                arguments: [demand.uuidString]
            ).map(Self.grant)
        }
    }

    /// Encerra a liberação. A que já terminou fica com a hora de antes.
    public func end(_ id: UUID, at date: Date) async throws {
        try await queue.write { db in
            try db.execute(
                sql: "UPDATE code_grants SET endedAt = ? WHERE id = ? AND endedAt IS NULL",
                arguments: [date.timeIntervalSince1970, id.uuidString]
            )
        }
    }
}

/// As APIs cadastradas (`ApiService`), com as rotas. A chave não está aqui: fica no Keychain.
public struct ApiServiceStore: Sendable {
    let queue: DatabaseQueue

    /// Em ordem de nome.
    public func all() async throws -> [ApiService] {
        try await queue.read { db in
            try Row.fetchAll(db, sql: "SELECT json FROM api_services ORDER BY name").map { try $0.decoded(ApiService.self) }
        }
    }

    public func upsert(_ service: ApiService) async throws {
        let json = try OrbitaJSON.encodeString(service)
        try await queue.write { db in
            try db.execute(
                sql: """
                    INSERT INTO api_services (name, json) VALUES (?, ?)
                    ON CONFLICT(name) DO UPDATE SET json = excluded.json
                    """,
                arguments: [service.name, json]
            )
        }
    }

    @discardableResult
    public func delete(_ name: String) async throws -> Bool {
        try await queue.write { db in
            try db.execute(sql: "DELETE FROM api_services WHERE name = ?", arguments: [name])
            return db.changesCount > 0
        }
    }
}

/// Os conectores cadastrados (`Connector`). O login e a chave não estão aqui: ficam no Keychain.
public struct ConnectorStore: Sendable {
    let queue: DatabaseQueue

    /// Em ordem de nome.
    public func all() async throws -> [Connector] {
        try await queue.read { db in
            try Row.fetchAll(db, sql: "SELECT json FROM connectors ORDER BY name").map { try $0.decoded(Connector.self) }
        }
    }

    public func upsert(_ connector: Connector) async throws {
        let json = try OrbitaJSON.encodeString(connector)
        try await queue.write { db in
            try db.execute(
                sql: """
                    INSERT INTO connectors (name, json) VALUES (?, ?)
                    ON CONFLICT(name) DO UPDATE SET json = excluded.json
                    """,
                arguments: [connector.name, json]
            )
        }
    }

    @discardableResult
    public func delete(_ name: String) async throws -> Bool {
        try await queue.write { db in
            try db.execute(sql: "DELETE FROM connectors WHERE name = ?", arguments: [name])
            return db.changesCount > 0
        }
    }
}

/// Os aprendizados da equipe (`Lesson`).
public struct LessonStore: Sendable {
    let queue: DatabaseQueue

    /// Do mais novo para o mais antigo.
    public func all() async throws -> [Lesson] {
        try await queue.read { db in
            try Row.fetchAll(db, sql: "SELECT json FROM lessons ORDER BY number DESC").map { try $0.decoded(Lesson.self) }
        }
    }

    /// Grava o aprendizado novo com o número seguinte ao maior e o devolve como ficou.
    public func create(_ lesson: Lesson) async throws -> Lesson {
        try await queue.write { db in
            var lesson = lesson
            lesson.number = (try Int.fetchOne(db, sql: "SELECT MAX(number) FROM lessons") ?? 0) + 1
            try db.execute(
                sql: "INSERT INTO lessons (id, number, updatedAt, json) VALUES (?, ?, ?, ?)",
                arguments: [lesson.id.uuidString, lesson.number, lesson.updatedAt.timeIntervalSince1970, try OrbitaJSON.encodeString(lesson)]
            )
            return lesson
        }
    }

    public func update(_ lesson: Lesson) async throws {
        let json = try OrbitaJSON.encodeString(lesson)
        try await queue.write { db in
            try db.execute(
                sql: "UPDATE lessons SET updatedAt = ?, json = ? WHERE id = ?",
                arguments: [lesson.updatedAt.timeIntervalSince1970, json, lesson.id.uuidString]
            )
        }
    }

    @discardableResult
    public func delete(_ id: UUID) async throws -> Bool {
        try await queue.write { db in
            try db.execute(sql: "DELETE FROM lessons WHERE id = ?", arguments: [id.uuidString])
            return db.changesCount > 0
        }
    }
}

/// As skills do skills.sh instaladas (`SkillPack`), com o texto que entra no prompt.
public struct SkillPackStore: Sendable {
    let queue: DatabaseQueue

    /// Em ordem de nome.
    public func all() async throws -> [SkillPack] {
        try await queue.read { db in
            try Row.fetchAll(db, sql: "SELECT json FROM skill_packs ORDER BY name").map { try $0.decoded(SkillPack.self) }
        }
    }

    /// O texto de cada skill pedida, pelo nome. A que não está instalada fica de fora.
    public func bodies(of names: [String]) async throws -> [String: String] {
        guard !names.isEmpty else { return [:] }
        return try await queue.read { db in
            var bodies: [String: String] = [:]
            for name in names {
                if let body = try String.fetchOne(db, sql: "SELECT body FROM skill_packs WHERE name = ?", arguments: [name]) {
                    bodies[name] = body
                }
            }
            return bodies
        }
    }

    public func upsert(_ pack: SkillPack, body: String) async throws {
        let json = try OrbitaJSON.encodeString(pack)
        try await queue.write { db in
            try db.execute(
                sql: """
                    INSERT INTO skill_packs (name, json, body) VALUES (?, ?, ?)
                    ON CONFLICT(name) DO UPDATE SET json = excluded.json, body = excluded.body
                    """,
                arguments: [pack.name, json, body]
            )
        }
    }

    @discardableResult
    public func delete(_ name: String) async throws -> Bool {
        try await queue.write { db in
            try db.execute(sql: "DELETE FROM skill_packs WHERE name = ?", arguments: [name])
            return db.changesCount > 0
        }
    }
}
