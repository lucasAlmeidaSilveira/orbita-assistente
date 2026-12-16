import Foundation
import GRDB
import OrbitaCore

/// O banco único do Órbita: um arquivo SQLite aberto só pelo Helper.
///
/// A equipe, as demandas, as propostas e as preferências são editáveis. As mensagens das conversas
/// e os turnos são só de inserção, e gatilhos do próprio SQLite recusam qualquer alteração neles.
public final class OrbitaDatabase: Sendable {
    let queue: DatabaseQueue

    public let settings: SettingsStore
    public let usage: UsageStore
    // A empresa (`docs/ARCHITECTURE.md`).
    public let agents: AgentStore
    public let conversations: ConversationStore
    public let proposals: ProposalStore
    public let pendings: PendingStore
    public let turns: TurnStore
    public let demands: DemandStore
    public let grants: CodeGrantStore
    public let chatMessages: ChatMessageStore
    public let skillPacks: SkillPackStore
    /// Os arquivos das imagens das mensagens, na pasta `images` ao lado do banco.
    public let images: ImageStore
    public let apiServices: ApiServiceStore
    public let connectors: ConnectorStore
    public let lessons: LessonStore
    /// As órbitas. Só o banco da original tem linhas aqui.
    public let orbits: OrbitStore

    /// Abre (ou cria) o banco em disco, visível só para o usuário.
    public convenience init(url: URL) throws {
        let folder = url.deletingLastPathComponent()
        try FileManager.default.createDirectory(
            at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700]
        )
        let queue = try DatabaseQueue(path: url.path)
        try Self.keepOldModel(of: queue, beside: url)
        try self.init(queue: queue, images: Self.imagesFolder(beside: url))
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }

    /// O nome da cópia que guarda o banco de antes da empresa, na mesma pasta.
    public static let oldModelCopyName = "orbita-antes-da-empresa.sqlite"
    /// As tabelas do sistema de planetas, que a migração `empresa-5` apaga.
    static let oldModelTables = [
        "manifests", "trajectories", "tasks", "approvals", "events", "decisions", "messages", "projects",
        "corrections", "deliveries", "published", "prompt_versions",
        // De uma branch que não entrou no `main` (`v10`), em bancos de desenvolvimento: só ids.
        "exchanges",
    ]
    /// As preferências que só o sistema de planetas lia, apagadas junto com as tabelas dele.
    static let oldModelSettings = [
        "anthropic.access", "lumeBudget", "planUsage.lastSamples", "planUsage.migrated", "seedRevision", "seeded",
    ]
    /// Dessas, as que guardavam mensagens do WhatsApp: têm prazo de retenção e não vão para a cópia.
    static let oldMessageTables = ["messages", "deliveries"]

    /// Antes de a migração `empresa-5` apagar as tabelas do sistema de planetas, o banco que as
    /// tem é copiado para `orbita-antes-da-empresa.sqlite` (uma vez só). A cópia fica sem as
    /// mensagens do WhatsApp, que têm prazo de retenção e saem ao desconectar.
    static func keepOldModel(of queue: DatabaseQueue, beside url: URL) throws {
        let copy = url.deletingLastPathComponent().appendingPathComponent(oldModelCopyName)
        guard !FileManager.default.fileExists(atPath: copy.path) else { return }
        let hasOldModel = try queue.read { db in try db.tableExists("manifests") }
        guard hasOldModel else { return }
        do {
            try queue.writeWithoutTransaction { db in try db.execute(sql: "VACUUM INTO ?", arguments: [copy.path]) }
            try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: copy.path)
            let kept = try DatabaseQueue(path: copy.path)
            try kept.writeWithoutTransaction { db in
                for table in oldMessageTables where try db.tableExists(table) {
                    try db.execute(sql: "DROP TABLE \(table)")
                }
                try db.execute(sql: "VACUUM")
            }
        } catch {
            // Cópia pela metade não fica: a próxima subida tenta de novo, e as tabelas não saem sem ela.
            try? FileManager.default.removeItem(at: copy)
            throw error
        }
    }

    /// Banco em memória, para testes e prévias. As imagens vão para uma pasta temporária só dele.
    public static func inMemory() throws -> OrbitaDatabase {
        let images = FileManager.default.temporaryDirectory
            .appendingPathComponent("orbita-imagens-\(UUID().uuidString)", isDirectory: true)
        return try OrbitaDatabase(queue: DatabaseQueue(), images: images)
    }

    /// Testes de migração: o banco em `url` migrado só até `version`, para gravar dados antigos
    /// antes de abrir de novo com `init(url:)`.
    convenience init(url: URL, upTo version: String) throws {
        try self.init(queue: DatabaseQueue(path: url.path), images: Self.imagesFolder(beside: url), upTo: version)
    }

    /// A pasta das imagens de um banco em disco: `images`, na mesma pasta.
    static func imagesFolder(beside url: URL) -> URL {
        url.deletingLastPathComponent().appendingPathComponent("images", isDirectory: true)
    }

    private init(queue: DatabaseQueue, images: URL, upTo version: String? = nil) throws {
        self.queue = queue
        if let version {
            try Self.migrator.migrate(queue, upTo: version)
        } else {
            try Self.migrator.migrate(queue)
        }
        self.settings = SettingsStore(queue: queue)
        self.usage = UsageStore(queue: queue)
        self.agents = AgentStore(queue: queue)
        self.conversations = ConversationStore(queue: queue)
        self.proposals = ProposalStore(queue: queue)
        self.pendings = PendingStore(queue: queue)
        self.turns = TurnStore(queue: queue)
        self.demands = DemandStore(queue: queue)
        self.grants = CodeGrantStore(queue: queue)
        chatMessages = ChatMessageStore(queue: queue)
        skillPacks = SkillPackStore(queue: queue)
        self.images = ImageStore(queue: queue, directory: images)
        apiServices = ApiServiceStore(queue: queue)
        connectors = ConnectorStore(queue: queue)
        lessons = LessonStore(queue: queue)
        orbits = OrbitStore(queue: queue)
    }

    /// Fecha o arquivo: a órbita foi apagada, e a pasta dela vai para o Lixo.
    public func close() throws {
        try queue.close()
    }

    /// `~/Library/Application Support/Orbita/orbita.sqlite`
    public static var defaultURL: URL {
        URL.applicationSupportDirectory
            .appendingPathComponent("Orbita", isDirectory: true)
            .appendingPathComponent("orbita.sqlite")
    }

    private static var migrator: DatabaseMigrator {
        var migrator = DatabaseMigrator()
        migrator.registerMigration("v1") { db in
            try db.execute(sql: """
                CREATE TABLE settings (
                    key TEXT PRIMARY KEY NOT NULL,
                    value TEXT NOT NULL
                );
                CREATE TABLE manifests (
                    id TEXT PRIMARY KEY NOT NULL,
                    createdAt REAL NOT NULL,
                    json TEXT NOT NULL
                );
                CREATE TABLE trajectories (
                    id TEXT PRIMARY KEY NOT NULL,
                    position INTEGER NOT NULL,
                    json TEXT NOT NULL
                );
                CREATE TABLE tasks (
                    id TEXT PRIMARY KEY NOT NULL,
                    status TEXT NOT NULL,
                    needsCode INTEGER NOT NULL,
                    project TEXT,
                    createdAt REAL NOT NULL,
                    json TEXT NOT NULL
                );
                CREATE TABLE approvals (
                    id TEXT PRIMARY KEY NOT NULL,
                    agent TEXT NOT NULL,
                    status TEXT NOT NULL,
                    createdAt REAL NOT NULL,
                    json TEXT NOT NULL
                );
                CREATE INDEX approvals_status ON approvals(status, createdAt);

                CREATE TABLE events (
                    id TEXT PRIMARY KEY NOT NULL,
                    kind TEXT NOT NULL,
                    emitter TEXT NOT NULL,
                    correlationID TEXT NOT NULL,
                    createdAt REAL NOT NULL,
                    json TEXT NOT NULL
                );
                CREATE INDEX events_correlation ON events(correlationID);

                CREATE TABLE decisions (
                    id TEXT PRIMARY KEY NOT NULL,
                    agent TEXT NOT NULL,
                    verdict TEXT NOT NULL,
                    confidence INTEGER NOT NULL,
                    correlationID TEXT NOT NULL,
                    summary TEXT NOT NULL,
                    createdAt REAL NOT NULL,
                    json TEXT NOT NULL
                );
                CREATE INDEX decisions_created ON decisions(createdAt);
                CREATE INDEX decisions_agent ON decisions(agent, createdAt);

                CREATE TRIGGER events_no_update BEFORE UPDATE ON events
                BEGIN SELECT RAISE(ABORT, 'events é só de inserção'); END;
                CREATE TRIGGER decisions_no_update BEFORE UPDATE ON decisions
                BEGIN SELECT RAISE(ABORT, 'decisions é só de inserção'); END;
                CREATE TRIGGER decisions_no_delete BEFORE DELETE ON decisions
                BEGIN SELECT RAISE(ABORT, 'decisions é só de inserção'); END;
                """)
        }
        migrator.registerMigration("v2") { db in
            // Sem isto dava para apagar um evento e deixar decisões apontando para nada.
            try db.execute(sql: """
                CREATE TRIGGER events_no_delete BEFORE DELETE ON events
                BEGIN SELECT RAISE(ABORT, 'events é só de inserção'); END;
                """)
        }
        migrator.registerMigration("v3") { db in
            try db.execute(sql: """
                -- Mensagens do WhatsApp que passaram no filtro. Fica fora de `events` porque tem
                -- retenção: é apagada pelo prazo configurado e ao desconectar.
                CREATE TABLE messages (
                    eventID TEXT PRIMARY KEY NOT NULL,
                    messageID TEXT NOT NULL,
                    chat TEXT NOT NULL,
                    sender TEXT NOT NULL,
                    correlationID TEXT NOT NULL,
                    sentAt REAL NOT NULL,
                    json TEXT NOT NULL
                );
                CREATE UNIQUE INDEX messages_identity ON messages(chat, messageID);
                CREATE INDEX messages_chat ON messages(chat, sentAt);
                CREATE INDEX messages_correlation ON messages(correlationID);
                CREATE INDEX messages_sent ON messages(sentAt);

                CREATE TABLE projects (
                    id TEXT PRIMARY KEY NOT NULL,
                    name TEXT NOT NULL,
                    json TEXT NOT NULL
                );

                CREATE TABLE corrections (
                    id TEXT PRIMARY KEY NOT NULL,
                    decision TEXT NOT NULL,
                    expected TEXT NOT NULL,
                    createdAt REAL NOT NULL,
                    json TEXT NOT NULL
                );
                CREATE INDEX corrections_decision ON corrections(decision, createdAt);

                CREATE INDEX decisions_correlation ON decisions(correlationID);
                CREATE INDEX tasks_correlation ON tasks(json_extract(json, '$.correlationID'));
                """)
        }
        migrator.registerMigration("v4") { db in
            // Mensagem enviada por mim numa conversa escutada: só contexto. Fica marcada aqui para
            // não depender de o bridge estar no ar para saber quem sou eu.
            try db.execute(sql: "ALTER TABLE messages ADD COLUMN mine INTEGER NOT NULL DEFAULT 0")
        }
        migrator.registerMigration("v5") { db in
            try db.execute(sql: """
                -- Eventos à espera da entrega agrupada de uma trajetória (fase 5, decisão 10). Ficam no
                -- banco para não se perderem se o Helper reiniciar; saem na entrega.
                CREATE TABLE deliveries (
                    seq INTEGER PRIMARY KEY AUTOINCREMENT,
                    trajectory TEXT NOT NULL,
                    kind TEXT NOT NULL,
                    heldAt REAL NOT NULL,
                    json TEXT NOT NULL
                );
                CREATE INDEX deliveries_trajectory ON deliveries(trajectory, seq);

                -- A contagem do dia do Fluxo olha os eventos de hoje.
                CREATE INDEX events_created ON events(createdAt);
                """)
        }
        migrator.registerMigration("v6") { db in
            try db.execute(sql: """
                -- Saídas de agente que chegaram ao barramento. `events` guarda também as que ficaram
                -- num pedido (pendente ou recusado) ou com o agente em Observar.
                CREATE TABLE published (
                    eventID TEXT PRIMARY KEY NOT NULL,
                    publishedAt REAL NOT NULL
                );
                CREATE TRIGGER published_no_update BEFORE UPDATE ON published
                BEGIN SELECT RAISE(ABORT, 'published é só de inserção'); END;

                -- Do que já estava gravado, o que se sabe que saiu: a tarefa tem o id do evento que a
                -- criou, e o pedido aprovado publicou o que propunha.
                INSERT OR IGNORE INTO published (eventID, publishedAt)
                    SELECT e.id, e.createdAt FROM events e JOIN tasks t ON t.id = e.id
                    WHERE e.emitter LIKE 'agent:%';
                INSERT OR IGNORE INTO published (eventID, publishedAt)
                    SELECT json_extract(p.value, '$.id'), a.createdAt
                    FROM approvals a, json_each(a.json, '$.proposed') p
                    WHERE a.status = 'approved' AND json_extract(p.value, '$.id') IS NOT NULL;
                """)
        }
        migrator.registerMigration("v7") { db in
            try db.execute(sql: """
                -- Consumo do modelo por dia (fase 6): uma linha por conta, dia, finalidade e modelo,
                -- somada a cada chamada. A conta é o id do agente, ou "lume". O dia é o do fuso do Mac.
                CREATE TABLE usage (
                    account TEXT NOT NULL,
                    day TEXT NOT NULL,
                    purpose TEXT NOT NULL,
                    model TEXT NOT NULL,
                    calls INTEGER NOT NULL DEFAULT 0,
                    inputTokens INTEGER NOT NULL DEFAULT 0,
                    cacheReadTokens INTEGER NOT NULL DEFAULT 0,
                    cacheWriteTokens INTEGER NOT NULL DEFAULT 0,
                    outputTokens INTEGER NOT NULL DEFAULT 0,
                    PRIMARY KEY (account, day, purpose, model)
                ) WITHOUT ROWID;
                """)
        }
        migrator.registerMigration("v8") { db in
            try db.execute(sql: """
                -- Histórico do prompt de cada tarefa (fase 6): as últimas versões, para voltar a uma.
                -- Não é log: a versão mais antiga sai quando passa do limite, e tudo sai com a tarefa.
                CREATE TABLE prompt_versions (
                    task TEXT NOT NULL,
                    version INTEGER NOT NULL,
                    savedAt REAL,
                    json TEXT NOT NULL,
                    PRIMARY KEY (task, version)
                ) WITHOUT ROWID;

                -- O prompt que cada tarefa já tinha entra sem data: não se sabe quando foi escrito.
                INSERT INTO prompt_versions (task, version, savedAt, json)
                    SELECT id, json_extract(json, '$.prompt.version'), NULL, json_extract(json, '$.prompt')
                    FROM tasks WHERE json_extract(json, '$.prompt.version') IS NOT NULL;
                """)
        }
        migrator.registerMigration("v9") { db in
            try db.execute(sql: """
                -- Quando a mensagem chegou ao Mac (fase 6). `sentAt` é a hora do WhatsApp: mensagem
                -- entregue com atraso tem hora de envio antiga, e o período do resumo agendado, que
                -- olhava a de envio, a deixava fora de dois resumos seguidos. As mensagens que já
                -- estavam guardadas ficam com a hora de envio, que é o que se sabe delas.
                ALTER TABLE messages ADD COLUMN receivedAt REAL NOT NULL DEFAULT 0;
                UPDATE messages SET receivedAt = sentAt;
                CREATE INDEX messages_chat_received ON messages(chat, receivedAt);
                """)
        }
        // A empresa. O nome não segue o `vN` de propósito: uma branch que não
        // entrou no main já usou "v10" em bancos de desenvolvimento.
        migrator.registerMigration("empresa-1") { db in
            try db.execute(sql: """
                CREATE TABLE agents (
                    id TEXT PRIMARY KEY NOT NULL,
                    createdAt REAL NOT NULL,
                    json TEXT NOT NULL
                );

                -- `state` e `updatedAt` valem pela coluna: o JSON guarda o resto.
                CREATE TABLE conversations (
                    id TEXT PRIMARY KEY NOT NULL,
                    number INTEGER NOT NULL UNIQUE,
                    kind TEXT NOT NULL,
                    agent TEXT,
                    state TEXT NOT NULL,
                    updatedAt REAL NOT NULL,
                    json TEXT NOT NULL
                );
                -- Uma conversa com o Lume e uma direta por agente.
                CREATE UNIQUE INDEX conversations_single ON conversations(kind, IFNULL(agent, ''))
                    WHERE kind IN ('lume', 'direct');

                -- A ordem é a de inserção (rowid). Nada altera uma mensagem; apagar só junto com a conversa.
                CREATE TABLE conversation_messages (
                    id TEXT PRIMARY KEY NOT NULL,
                    conversation TEXT NOT NULL,
                    createdAt REAL NOT NULL,
                    json TEXT NOT NULL
                );
                CREATE INDEX conversation_messages_conversation ON conversation_messages(conversation);
                CREATE TRIGGER conversation_messages_no_update BEFORE UPDATE ON conversation_messages
                BEGIN SELECT RAISE(ABORT, 'conversation_messages é só de inserção'); END;

                -- `state`, `note` e `resolvedAt` valem pela coluna.
                CREATE TABLE proposals (
                    id TEXT PRIMARY KEY NOT NULL,
                    conversation TEXT NOT NULL,
                    state TEXT NOT NULL,
                    note TEXT,
                    createdAt REAL NOT NULL,
                    resolvedAt REAL,
                    json TEXT NOT NULL
                );
                CREATE INDEX proposals_state ON proposals(state, createdAt);

                -- `turn` vale pela coluna: NULL enquanto a pendência espera.
                CREATE TABLE pendings (
                    id TEXT PRIMARY KEY NOT NULL,
                    agent TEXT NOT NULL,
                    turn TEXT,
                    createdAt REAL NOT NULL,
                    json TEXT NOT NULL
                );
                CREATE INDEX pendings_agent ON pendings(agent, turn);

                CREATE TABLE turns (
                    id TEXT PRIMARY KEY NOT NULL,
                    agent TEXT NOT NULL,
                    startedAt REAL NOT NULL,
                    json TEXT NOT NULL
                );
                CREATE INDEX turns_agent ON turns(agent, startedAt);
                CREATE TRIGGER turns_no_update BEFORE UPDATE ON turns
                BEGIN SELECT RAISE(ABORT, 'turns é só de inserção'); END;
                """)
        }
        migrator.registerMigration("empresa-2") { db in
            try db.execute(sql: """
                -- `state` e `assignee` repetem o JSON, para filtrar.
                CREATE TABLE demands (
                    id TEXT PRIMARY KEY NOT NULL,
                    number INTEGER NOT NULL UNIQUE,
                    state TEXT NOT NULL,
                    assignee TEXT,
                    conversation TEXT NOT NULL,
                    createdAt REAL NOT NULL,
                    json TEXT NOT NULL
                );
                CREATE INDEX demands_state ON demands(state);
                """)
        }
        migrator.registerMigration("empresa-3") { db in
            try db.execute(sql: """
                -- As liberações de código. `endedAt` vale pela coluna: vazia, a liberação está ativa.
                CREATE TABLE code_grants (
                    id TEXT PRIMARY KEY NOT NULL,
                    demand TEXT NOT NULL,
                    agent TEXT NOT NULL,
                    createdAt REAL NOT NULL,
                    endedAt REAL,
                    json TEXT NOT NULL
                );
                CREATE INDEX code_grants_demand ON code_grants(demand);
                """)
        }
        migrator.registerMigration("empresa-4") { db in
            try db.execute(sql: """
                -- As mensagens do WhatsApp das conversas que algum agente escuta. `settledAt` vazio:
                -- a conversa ainda não parou, e a mensagem não virou pendência de ninguém.
                CREATE TABLE chat_messages (
                    id TEXT PRIMARY KEY NOT NULL,
                    chat TEXT NOT NULL,
                    sentAt REAL NOT NULL,
                    arrivedAt REAL NOT NULL,
                    isMine INTEGER NOT NULL,
                    settledAt REAL,
                    json TEXT NOT NULL
                );
                CREATE INDEX chat_messages_chat ON chat_messages(chat, sentAt);
                """)
        }
        migrator.registerMigration("empresa-5") { db in
            // O sistema de planetas saiu do app. No banco em disco, `keepOldModel` já guardou a cópia.
            for table in oldModelTables where try db.tableExists(table) {
                try db.execute(sql: "DROP TABLE \(table)")
            }
            for key in oldModelSettings {
                try db.execute(sql: "DELETE FROM settings WHERE key = ?", arguments: [key])
            }
        }
        migrator.registerMigration("empresa-6") { db in
            try db.execute(sql: """
                -- As skills do skills.sh instaladas. `body` é o texto que entra no prompt, como o
                -- usuário o instalou: o turno lê daqui, nunca do disco.
                CREATE TABLE skill_packs (
                    name TEXT PRIMARY KEY NOT NULL,
                    json TEXT NOT NULL,
                    body TEXT NOT NULL
                );
                """)
        }
        migrator.registerMigration("empresa-7") { db in
            try db.execute(sql: """
                -- As APIs que o usuário cadastrou, com as rotas. A chave de cada uma fica no Keychain.
                CREATE TABLE api_services (
                    name TEXT PRIMARY KEY NOT NULL,
                    json TEXT NOT NULL
                );
                """)
        }
        migrator.registerMigration("empresa-8") { db in
            try db.execute(sql: """
                -- Cada agente passa a ter várias conversas diretas: a Geral (a que já existia, para
                -- onde vão o Lume, o WhatsApp e a rotina) e as de assunto, que o usuário abre.
                -- `general` vale pela coluna.
                ALTER TABLE conversations ADD COLUMN general INTEGER NOT NULL DEFAULT 0;
                UPDATE conversations SET general = 1 WHERE kind = 'direct';
                DROP INDEX conversations_single;
                CREATE UNIQUE INDEX conversations_single ON conversations(kind, IFNULL(agent, ''))
                    WHERE kind = 'lume' OR (kind = 'direct' AND general = 1);
                """)
        }
        migrator.registerMigration("empresa-9") { db in
            try db.execute(sql: """
                -- O que saiu pela reserva (o login do `ant`, com o plano esgotado), cobrado no crédito
                -- do Console: uma linha por dia e modelo. As mesmas chamadas também estão em `usage`.
                CREATE TABLE usage_reserve (
                    day TEXT NOT NULL,
                    model TEXT NOT NULL,
                    calls INTEGER NOT NULL DEFAULT 0,
                    inputTokens INTEGER NOT NULL DEFAULT 0,
                    cacheReadTokens INTEGER NOT NULL DEFAULT 0,
                    cacheWriteTokens INTEGER NOT NULL DEFAULT 0,
                    outputTokens INTEGER NOT NULL DEFAULT 0,
                    PRIMARY KEY (day, model)
                ) WITHOUT ROWID;
                """)
        }
        migrator.registerMigration("empresa-10") { db in
            try db.execute(sql: """
                -- Os aprendizados da equipe: como se resolve um tipo de pedido, escrito por quem
                -- resolveu. São de todos os agentes; o turno recebe os que combinam com o pedido.
                CREATE TABLE lessons (
                    id TEXT PRIMARY KEY NOT NULL,
                    number INTEGER NOT NULL UNIQUE,
                    updatedAt REAL NOT NULL,
                    json TEXT NOT NULL
                );
                """)
        }
        migrator.registerMigration("empresa-11") { db in
            try db.execute(sql: """
                -- Os conectores (servidores MCP) que o usuário cadastrou, com as ferramentas lidas de
                -- cada um. O login e a chave ficam no Keychain.
                CREATE TABLE connectors (
                    name TEXT PRIMARY KEY NOT NULL,
                    json TEXT NOT NULL
                );
                """)
        }
        migrator.registerMigration("empresa-12") { db in
            try db.execute(sql: """
                -- As órbitas. A empresa de cada uma fica num banco só dela (`orbitas/<id>/orbita.sqlite`);
                -- a lista, só no da original.
                CREATE TABLE orbits (
                    id TEXT PRIMARY KEY NOT NULL,
                    createdAt REAL NOT NULL,
                    json TEXT NOT NULL
                );
                """)
        }
        migrator.registerMigration("empresa-13") { db in
            try db.execute(sql: """
                -- A proposta que o Órbita respondeu sozinho, porque quem propôs a recomendou e o
                -- usuário deixou a aprovação das recomendadas ligada.
                ALTER TABLE proposals ADD COLUMN automatic INTEGER NOT NULL DEFAULT 0;
                """)
        }
        return migrator
    }
}

extension Row {
    /// Decodifica a coluna `json` da linha para um tipo do domínio.
    func decoded<Value: Decodable>(_ type: Value.Type) throws -> Value {
        let text: String = self["json"]
        return try OrbitaJSON.decode(type, from: text)
    }
}
