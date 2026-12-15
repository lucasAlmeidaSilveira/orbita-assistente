import Foundation
import Testing
import OrbitaCore
@testable import OrbitaStore

@Suite("Conectores: banco")
struct ConnectorStoreTests {
    @Test("Os conectores voltam em ordem de nome, com as ferramentas; gravar de novo troca, e remover apaga")
    func roundTrip() async throws {
        let database = try OrbitaDatabase.inMemory()
        let date = Date(timeIntervalSince1970: 1_796_212_800)
        let supabase = Connector(
            name: "supabase", url: "https://mcp.supabase.com/mcp?read_only=true", isConnected: true,
            tools: [ConnectorTool(name: "execute_sql", summary: "Roda SQL.", isRead: true, arguments: "- query (string, obrigatório)")],
            notes: "A loja.", createdAt: date
        )
        try await database.connectors.upsert(supabase)
        try await database.connectors.upsert(Connector(name: "agenda", url: "https://agenda.exemplo.com/mcp", auth: .none, createdAt: date))
        #expect(try await database.connectors.all().map(\.name) == ["agenda", "supabase"])
        #expect(try await database.connectors.all().last == supabase)

        var updated = supabase
        updated.isConnected = false
        updated.problem = "O login venceu. Entre de novo."
        try await database.connectors.upsert(updated)
        #expect(try await database.connectors.all().last == updated)

        #expect(try await database.connectors.delete("supabase"))
        #expect(try await database.connectors.delete("supabase") == false)
        #expect(try await database.connectors.all().map(\.name) == ["agenda"])
    }
}
