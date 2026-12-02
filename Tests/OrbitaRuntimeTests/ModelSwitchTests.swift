import Foundation
import Testing
import OrbitaCore
import func OrbitaTestSupport.wireMessage
import let OrbitaTestSupport.ana
@testable import OrbitaRuntime

/// Fase 5, decisão 16: trocar o modelo de um agente vale a partir do próximo evento, sem reiniciar.
@Suite("Modelo por agente")
struct ModelSwitchTests {
    @Test("Trocar o modelo por upsertManifest: o evento em andamento termina com o antigo, o seguinte usa o novo")
    func switchWithoutRestart() async throws {
        let latch = Latch()
        let harness = try WhatsAppHarness([.json(Outputs.ignored), .json(Outputs.ignored)], latch: latch)
        let listener = WhatsAppHarness.listener()
        let old = listener.model
        let new = try #require(ModelCatalog.entries.map(\.model).first { $0 != old })
        try await harness.start([listener])

        // A primeira mensagem chega ao provedor e fica esperando a resposta.
        harness.bridge.emit(wireMessage("M1", chat: ana, text: "Consegue me mandar o orçamento?"))
        try await eventually { harness.provider.requests.count == 1 }

        var changed = try #require(await harness.snapshot().agents.first)
        changed.model = new
        #expect(isOK(await harness.service.handle(.upsertManifest(changed))))
        #expect(await harness.snapshot().agents.first?.model == new)

        await latch.open()
        let first = try await harness.waitForDecisions(1)
        #expect(first[0].usage.model == old)

        harness.bridge.emit(wireMessage("M2", chat: ana, text: "E a nota fiscal?"))
        let both = try await harness.waitForDecisions(2)
        #expect(both[1].usage.model == new)
        #expect(harness.provider.requests.map(\.model) == [old.model, new.model])
        await harness.stop()
    }
}
