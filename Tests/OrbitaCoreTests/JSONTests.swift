import Foundation
import Testing
@testable import OrbitaCore

@Suite("JSON dos contratos")
struct JSONTests {
    @Test("Datas aceitam fuso e fração de segundo")
    func dates() throws {
        let expected = Date(timeIntervalSince1970: 1_796_331_600) // 2026-12-03T21:00:00Z
        #expect(OrbitaJSON.parseDate("2026-12-03T18:00:00-03:00") == expected)
        #expect(OrbitaJSON.parseDate("2026-12-03T21:00:00Z") == expected)
        #expect(OrbitaJSON.parseDate("2026-12-03T21:00:00.000Z") == expected)
        #expect(OrbitaJSON.parseDate("amanhã") == nil)
        let encoded = try OrbitaJSON.encodeString([expected])
        #expect(encoded.contains("2026-12-03T21:00:00"))
        #expect(try OrbitaJSON.decode([Date].self, from: encoded) == [expected])
    }

    @Test("Id do agente sai do nome do planeta")
    func agentIDFromPlanet() {
        #expect(AgentID(planet: "Proxima") == AgentID("proxima"))
        #expect(AgentID(planet: "Mercúrio") == AgentID("mercurio"))
        #expect(AgentID(planet: " 55 Cancri e ") == AgentID("55-cancri-e"))
    }
}
