import Foundation
import GRDB
import Testing
import OrbitaCore
@testable import OrbitaStore

@Suite("Banco: preferências, arquivo em disco e a saída do modelo antigo")
struct StoreTests {
    private static func folder() throws -> URL {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("orbita-store-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder
    }

    private static func tables(_ queue: DatabaseQueue) throws -> Set<String> {
        try queue.read { db in
            Set(try String.fetchAll(db, sql: "SELECT name FROM sqlite_master WHERE type = 'table' AND name NOT LIKE 'sqlite_%'"))
        }
    }

    @Test("As preferências gravam, trocam o valor e voltam; o que não existe é nil")
    func settings() async throws {
        let db = try OrbitaDatabase.inMemory()
        #expect(try await db.settings.value(for: "manual") == nil)
        try await db.settings.set("primeiro", for: "manual")
        try await db.settings.set("segundo", for: "manual")
        #expect(try await db.settings.value(for: "manual") == "segundo")
    }

    @Test("Banco em disco persiste entre aberturas e fica restrito ao usuário; sem modelo antigo, não há cópia")
    func onDisk() async throws {
        let folder = try Self.folder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = folder.appendingPathComponent("orbita.sqlite")
        do {
            let db = try OrbitaDatabase(url: url)
            try await db.settings.set("ligado", for: "expediente")
        }
        let reopened = try OrbitaDatabase(url: url)
        #expect(try await reopened.settings.value(for: "expediente") == "ligado")
        let permissions = try FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions] as? Int
        #expect(permissions == 0o600)
        // Um banco que nasceu na empresa nunca teve as tabelas antigas à vista: nada a guardar.
        #expect(!FileManager.default.fileExists(atPath: folder.appendingPathComponent(OrbitaDatabase.oldModelCopyName).path))
        #expect(try Self.tables(reopened.queue).isDisjoint(with: OrbitaDatabase.oldModelTables))
    }

    @Test("O banco do sistema de planetas é copiado uma vez, sem as mensagens do WhatsApp, e as tabelas antigas saem; a equipe e as preferências ficam")
    func leavesTheOldModel() async throws {
        let folder = try Self.folder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = folder.appendingPathComponent("orbita.sqlite")
        let agent = Agent(id: AgentID("io"), planet: "Io", role: "Desenvolvimento", context: "Você é o Io.")
        do {
            // Como estava antes da limpeza: as tabelas antigas com dados, ao lado das da empresa.
            let old = try OrbitaDatabase(url: url, upTo: "empresa-4")
            try await old.settings.set("Respostas curtas.", for: "manual")
            try await old.settings.set("claudeCode", for: "anthropic.access")
            try await old.agents.upsert(agent)
            try await old.queue.write { db in
                try db.execute(sql: "INSERT INTO manifests (id, createdAt, json) VALUES ('proxima', 0, '{\"planet\":\"Proxima\"}')")
                try db.execute(sql: "INSERT INTO tasks (id, status, needsCode, createdAt, json) VALUES ('t1', 'open', 0, 0, '{}')")
                try db.execute(sql: """
                    INSERT INTO messages (eventID, messageID, chat, sender, correlationID, sentAt, json, mine, receivedAt)
                    VALUES ('e1', 'm1', 'ana', 'ana', 'c1', 0, '{"text":"segredo da Ana"}', 0, 0)
                    """)
                try db.execute(sql: "INSERT INTO deliveries (trajectory, kind, heldAt, json) VALUES ('t', 'message', 0, '{\"text\":\"segredo\"}')")
                // A tabela de uma branch que não entrou no `main`, que alguns bancos têm.
                try db.execute(sql: "CREATE TABLE exchanges (id TEXT PRIMARY KEY NOT NULL, messages TEXT NOT NULL)")
            }
        }

        let current = try OrbitaDatabase(url: url)
        // No banco em uso: sem as tabelas antigas, com a equipe e as preferências.
        let now = try Self.tables(current.queue)
        #expect(now.isDisjoint(with: OrbitaDatabase.oldModelTables))
        #expect(now.isSuperset(of: ["settings", "usage", "agents", "conversations", "demands", "chat_messages"]))
        #expect(try await current.settings.value(for: "manual") == "Respostas curtas.")
        #expect(try await current.settings.value(for: "anthropic.access") == nil)
        #expect(try await current.agents.all().map(\.id) == [agent.id])

        // Na cópia: o sistema de planetas como estava, sem as mensagens, só para o usuário.
        let copy = folder.appendingPathComponent(OrbitaDatabase.oldModelCopyName)
        #expect(try FileManager.default.attributesOfItem(atPath: copy.path)[.posixPermissions] as? Int == 0o600)
        let kept = try DatabaseQueue(path: copy.path)
        let before = try Self.tables(kept)
        #expect(before.isSuperset(of: ["manifests", "tasks", "decisions", "events", "exchanges"]))
        #expect(before.isDisjoint(with: OrbitaDatabase.oldMessageTables))
        #expect(try await kept.read { db in try String.fetchAll(db, sql: "SELECT id FROM manifests") } == ["proxima"])
        // O texto da mensagem não ficou nem nas páginas livres do arquivo.
        #expect(try Data(contentsOf: copy).range(of: Data("segredo".utf8)) == nil)
        try kept.close()

        // Abrir de novo não refaz a cópia.
        let stamp = try FileManager.default.attributesOfItem(atPath: copy.path)[.modificationDate] as? Date
        _ = try OrbitaDatabase(url: url)
        #expect(try FileManager.default.attributesOfItem(atPath: copy.path)[.modificationDate] as? Date == stamp)
    }
}
