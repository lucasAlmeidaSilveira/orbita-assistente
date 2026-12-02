import Foundation
import GRDB
import OrbitaCore

/// O banco único do Órbita: um arquivo SQLite aberto só pelo Helper.
///
/// Manifestos, trajetórias, tarefas e aprovações são editáveis. Eventos e decisões são
/// só de inserção, e gatilhos do próprio SQLite recusam qualquer alteração neles.
public final class OrbitaDatabase: Sendable {
    let queue: DatabaseQueue

    public let manifests: ManifestStore
    public let trajectories: TrajectoryStore
    public let tasks: TaskStore
    public let approvals: ApprovalStore
    public let events: EventStore
    public let decisions: DecisionStore
    public let settings: SettingsStore

    /// Abre (ou cria) o banco em disco, visível só para o usuário.
    public convenience init(url: URL) throws {
        let folder = url.deletingLastPathComponent()
        try FileManager.default.createDirectory(
            at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700]
        )
        try self.init(queue: DatabaseQueue(path: url.path))
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }

    /// Banco em memória, para testes e prévias.
    public static func inMemory() throws -> OrbitaDatabase {
        try OrbitaDatabase(queue: DatabaseQueue())
    }

    private init(queue: DatabaseQueue) throws {
        self.queue = queue
        try Self.migrator.migrate(queue)
        self.manifests = ManifestStore(queue: queue)
        self.trajectories = TrajectoryStore(queue: queue)
        self.tasks = TaskStore(queue: queue)
        self.approvals = ApprovalStore(queue: queue)
        self.events = EventStore(queue: queue)
        self.decisions = DecisionStore(queue: queue)
        self.settings = SettingsStore(queue: queue)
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
