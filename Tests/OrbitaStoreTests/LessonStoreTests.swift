import Foundation
import Testing
import OrbitaCore
@testable import OrbitaStore

@Suite("Aprendizados: banco")
struct LessonStoreTests {
    @Test("O aprendizado novo ganha o número seguinte; a lista vem do mais novo para o mais antigo; corrigir troca e apagar tira")
    func roundTrip() async throws {
        let database = try OrbitaDatabase.inMemory()
        let date = Date(timeIntervalSince1970: 1_796_212_800)
        let first = try await database.lessons.create(Lesson(title: "Recriar pedido como V2", text: "Pela rota X.", author: .user, createdAt: date))
        let second = try await database.lessons.create(
            Lesson(title: "Relatório da semana", text: "GET /vendas.", author: .agent(AgentID("io")), demand: 4, createdAt: date)
        )
        #expect(first.number == 1 && second.number == 2 && second.ref == "ap2")
        #expect(try await database.lessons.all() == [second, first])

        var fixed = first
        fixed.text = "Pela rota X, com o order_uuid."
        fixed.updatedAt = date.addingTimeInterval(60)
        try await database.lessons.update(fixed)
        #expect(try await database.lessons.all().last == fixed)

        #expect(try await database.lessons.delete(second.id))
        #expect(try await database.lessons.delete(second.id) == false)
        // O número de um apagado não volta enquanto houver um maior; a lista segue em ordem.
        let third = try await database.lessons.create(Lesson(title: "Outro", text: "Texto.", author: .user, createdAt: date))
        #expect(third.number == 2)
        #expect(try await database.lessons.all().map(\.number) == [2, 1])
    }
}
