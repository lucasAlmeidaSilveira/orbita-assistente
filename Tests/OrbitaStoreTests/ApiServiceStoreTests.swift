import Foundation
import Testing
import OrbitaCore
@testable import OrbitaStore

@Suite("APIs: banco")
struct ApiServiceStoreTests {
    @Test("As APIs voltam em ordem de nome, com as notas; gravar de novo troca, e remover apaga")
    func roundTrip() async throws {
        let database = try OrbitaDatabase.inMemory()
        let date = Date(timeIntervalSince1970: 1_796_212_800)
        let painel = ApiService(
            name: "painel", url: "https://painel.exemplo.com", hasKey: true, notes: "GET /api/tasks lista.\nPATCH /api/tasks/{id} muda.",
            createdAt: date
        )
        try await database.apiServices.upsert(painel)
        try await database.apiServices.upsert(ApiService(name: "agenda", url: "https://agenda.exemplo.com", createdAt: date))
        #expect(try await database.apiServices.all().map(\.name) == ["agenda", "painel"])
        #expect(try await database.apiServices.all().last == painel)

        var updated = painel
        updated.notes = ""
        try await database.apiServices.upsert(updated)
        #expect(try await database.apiServices.all().last?.notes == "")

        #expect(try await database.apiServices.delete("painel"))
        #expect(try await database.apiServices.delete("painel") == false)
        #expect(try await database.apiServices.all().map(\.name) == ["agenda"])
    }
}
