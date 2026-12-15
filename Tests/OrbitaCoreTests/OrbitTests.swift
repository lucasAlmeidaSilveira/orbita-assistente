import Foundation
import Testing
@testable import OrbitaCore

@Suite("Órbitas: regras")
struct OrbitTests {
    private static let work = Orbit(id: .origin, name: "Trabalho", createdAt: Date(timeIntervalSince1970: 0))

    @Test("O nome é obrigatório, cabe no limite e não repete, nem com outra caixa, acento ou espaço")
    func names() {
        #expect(OrbitDraft(name: "  \n").problem(among: [])?.field == .name)
        #expect(OrbitDraft(name: String(repeating: "a", count: Orbit.maxName)).problem(among: []) == nil)
        #expect(OrbitDraft(name: String(repeating: "a", count: Orbit.maxName + 1)).problem(among: [])?.field == .name)
        #expect(OrbitDraft(name: " trabálho ").problem(among: [Self.work])?.message == "Já existe uma órbita com esse nome.")
        // Editar sem mudar o nome não esbarra nela mesma.
        #expect(OrbitDraft(name: "Trabalho").problem(among: [Self.work], editing: .origin) == nil)
        #expect(OrbitDraft(name: " Casa \n e  jardim ", purpose: " x ").normalized == OrbitDraft(name: "Casa e jardim", purpose: "x"))
    }

    @Test("A descrição tem limite")
    func purpose() {
        let long = String(repeating: "a", count: Orbit.maxPurpose + 1)
        #expect(OrbitDraft(name: "Casa", purpose: long).problem(among: [])?.field == .purpose)
    }

    @Test("Os pedidos, as respostas e os avisos vão e voltam em JSON com a órbita")
    func json() throws {
        let id = OrbitID.new()
        #expect(id != OrbitID.new())
        guard case .company(id, .setShift(true)) = try OrbitaJSON.decode(
            HelperRequest.self, from: OrbitaJSON.encode(HelperRequest.company(id, .setShift(true)))
        ) else { Issue.record("o pedido perdeu a órbita"); return }
        let state = OrbitsState(orbits: [Self.work], problems: [id: "não abriu"])
        guard case .created(id, state) = try OrbitaJSON.decode(
            HelperResponse.self, from: OrbitaJSON.encode(HelperResponse.created(id, state))
        ) else { Issue.record("a resposta mudou no caminho"); return }
        guard case .orbits(state) = try OrbitaJSON.decode(HelperUpdate.self, from: OrbitaJSON.encode(HelperUpdate.orbits(state))) else {
            Issue.record("o aviso mudou no caminho"); return
        }
    }
}
