import Foundation
import Testing
import OrbitaCore
@testable import OrbitaStore

@Suite("Skills do skills.sh: banco")
struct SkillPackStoreTests {
    @Test("As skills voltam em ordem de nome com o texto delas; instalar de novo troca os dois, e remover apaga")
    func roundTrip() async throws {
        let database = try OrbitaDatabase.inMemory()
        let date = Date(timeIntervalSince1970: 1_796_212_800)
        let review = SkillPack(
            name: "revisao", summary: "Revisa.", source: "a/b", commit: "abc1234",
            audit: SkillAudit(isFlagged: true, summary: "Snyk: high", details: "https://skills.sh/a/b"),
            characters: 5, files: ["REF.md"], installedAt: date
        )
        try await database.skillPacks.upsert(review, body: "Texto")
        try await database.skillPacks.upsert(SkillPack(name: "pdf", title: "PDF Tools", source: "c/d", characters: 3, installedAt: date), body: "PDF")
        #expect(try await database.skillPacks.all().map(\.name) == ["pdf", "revisao"])
        #expect(try await database.skillPacks.all().last == review)
        #expect(try await database.skillPacks.bodies(of: ["revisao", "pdf", "outra"]) == ["revisao": "Texto", "pdf": "PDF"])
        #expect(try await database.skillPacks.bodies(of: []).isEmpty)

        var updated = review
        updated.commit = "def5678"
        try await database.skillPacks.upsert(updated, body: "Texto novo")
        #expect(try await database.skillPacks.all().last?.commit == "def5678")
        #expect(try await database.skillPacks.bodies(of: ["revisao"]) == ["revisao": "Texto novo"])

        #expect(try await database.skillPacks.delete("revisao"))
        #expect(try await database.skillPacks.delete("revisao") == false)
        #expect(try await database.skillPacks.all().map(\.name) == ["pdf"])
    }
}
