import Foundation
import Testing
import OrbitaCore
@testable import OrbitaConnectors

@Suite("Preferências do Orbita antigo: a leitura do domínio dele")
struct LegacyOrbitaPreferencesTests {
    /// Um domínio só deste teste, apagado no fim: o do app antigo de verdade nunca é tocado.
    private func withDomain(_ values: [String: Any], _ body: (String) throws -> Void) rethrows {
        let domain = "io.github.orbita-tests.legacy-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: domain)!
        for (key, value) in values { defaults.set(value, forKey: key) }
        defer { defaults.removePersistentDomain(forName: domain) }
        try body(domain)
    }

    @Test("Lê as quatro chaves como o app antigo as gravou")
    func readsTheFourKeys() throws {
        try withDomain([
            "isConnected": true, "refreshIntervalSeconds": 300, "menuBarMetric": "weekly", "showsPercentInMenuBar": false,
            "outraChave": "fica de fora",
        ]) { domain in
            let read = try #require(LegacyOrbitaPreferences.read(domain: domain))
            #expect(read == LegacyPlanSettings(isConnected: true, refreshIntervalSeconds: 300, menuBarMetric: "weekly", showsPercentInMenuBar: false))
        }
    }

    @Test("Tipo trocado vira nil (e depois o padrão); sem nenhuma das chaves, não há domínio")
    func wrongTypesAndNoDomain() throws {
        try withDomain([
            "isConnected": 1, "refreshIntervalSeconds": "120", "menuBarMetric": 3, "showsPercentInMenuBar": "sim",
        ]) { domain in
            let read = try #require(LegacyOrbitaPreferences.read(domain: domain))
            #expect(read == LegacyPlanSettings())
            #expect(read.preferences == .standard)
        }
        try withDomain(["refreshIntervalSeconds": true]) { domain in
            #expect(LegacyOrbitaPreferences.read(domain: domain)?.refreshIntervalSeconds == nil)
        }
        try withDomain(["outraChave": 1]) { domain in
            #expect(LegacyOrbitaPreferences.read(domain: domain) == nil)
        }
        #expect(LegacyOrbitaPreferences.read(domain: "io.github.orbita-tests.nunca-existiu-\(UUID().uuidString)") == nil)
    }
}
