import Foundation
import Testing
import OrbitaCore
@testable import OrbitaStore

@Suite("Órbitas: banco")
struct OrbitStoreTests {
    @Test("As órbitas voltam na ordem de criação, com a original na frente; gravar de novo troca, e apagar tira")
    func roundTrip() async throws {
        let database = try OrbitaDatabase.inMemory()
        let date = Date(timeIntervalSince1970: 1_796_212_800)
        let study = Orbit(id: OrbitID("b"), name: "Estudos", color: .amber, symbol: .study, createdAt: date.addingTimeInterval(60))
        var home = Orbit(id: OrbitID("a"), name: "Casa", purpose: "As contas.", color: .violet, symbol: .home, createdAt: date)
        let origin = Orbit(id: .origin, name: "Trabalho", createdAt: Date(timeIntervalSince1970: 0))
        for orbit in [study, home, origin] { try await database.orbits.upsert(orbit) }
        #expect(try await database.orbits.all() == [origin, home, study])

        home.name = "Projetos pessoais"
        try await database.orbits.upsert(home)
        #expect(try await database.orbits.all()[1] == home)

        try await database.orbits.delete(study.id)
        #expect(try await database.orbits.all().map(\.id) == [.origin, home.id])
    }
}
