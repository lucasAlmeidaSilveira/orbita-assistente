import Foundation
import Testing
import OrbitaCore
@testable import OrbitaStore

@Suite("APIs: banco")
struct ApiServiceStoreTests {
    @Test("As APIs voltam em ordem de nome, com as rotas; gravar de novo troca, e remover apaga")
    func roundTrip() async throws {
        let database = try OrbitaDatabase.inMemory()
        let date = Date(timeIntervalSince1970: 1_796_212_800)
        let painel = ApiService(
            name: "painel", url: "https://painel.exemplo.com", hasKey: true,
            routes: [ApiRoute(method: .get, path: "/api/tasks", summary: "Lista."), ApiRoute(method: .patch, path: "/api/tasks/{id}")],
            createdAt: date
        )
        try await database.apiServices.upsert(painel)
        try await database.apiServices.upsert(ApiService(name: "agenda", url: "https://agenda.exemplo.com", createdAt: date))
        #expect(try await database.apiServices.all().map(\.name) == ["agenda", "painel"])
        #expect(try await database.apiServices.all().last == painel)

        var updated = painel
        updated.routes.removeLast()
        try await database.apiServices.upsert(updated)
        #expect(try await database.apiServices.all().last?.routes.count == 1)

        #expect(try await database.apiServices.delete("painel"))
        #expect(try await database.apiServices.delete("painel") == false)
        #expect(try await database.apiServices.all().map(\.name) == ["agenda"])
    }
}
