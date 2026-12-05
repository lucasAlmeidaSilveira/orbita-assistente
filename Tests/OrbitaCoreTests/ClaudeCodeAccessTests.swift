import Foundation
import Testing
@testable import OrbitaCore

/// O estado do Claude Code, como o Helper lê e as telas mostram.
@Suite("Claude Code · estado")
struct ClaudeCodeAccessTests {
    private func json<Value: Encodable>(_ value: Value) throws -> String {
        try OrbitaJSON.encodeString(value)
    }

    private let connected = ClaudeCodeStatus(
        state: .connected, version: "2.1.336", authMethod: "claude.ai", plan: "max",
        loginExpiresAt: Date(timeIntervalSince1970: 1_797_877_112)
    )

    @Test("Cada estado do Claude Code diz se está instalado, logado e pronto")
    func statusFlags() {
        let expected: [ClaudeCodeStatus.State: (installed: Bool, loggedIn: Bool, ready: Bool)] = [
            .notInstalled: (false, false, false),
            .signedOut: (true, false, false),
            .loginExpired: (true, false, false),
            .otherCredential: (true, true, false),
            .connected: (true, true, true),
        ]
        #expect(Set(expected.keys) == Set(ClaudeCodeStatus.State.allCases))
        for (state, flags) in expected {
            let status = ClaudeCodeStatus(state: state)
            #expect(status.isInstalled == flags.installed, "instalado em \(state)")
            #expect(status.isLoggedIn == flags.loggedIn, "logado em \(state)")
            #expect(status.isReady == flags.ready, "pronto em \(state)")
        }
        // Outra credencial só fica pronta depois do "Usar assim mesmo"; aceitar não vale para os outros estados.
        #expect(ClaudeCodeStatus(state: .otherCredential, authMethod: "api_key", isOtherCredentialAccepted: true).isReady)
        #expect(!ClaudeCodeStatus(state: .signedOut, isOtherCredentialAccepted: true).isReady)
        #expect(ClaudeCodeStatus.planAuthMethod == "claude.ai")
    }

    @Test("O estado do Claude Code vai e volta e nunca tem e-mail nem organização")
    func statusJSON() throws {
        var status = connected
        status.lastError = "Limite do plano do Claude Code até 15:00"
        let text = try json(status)
        #expect(try OrbitaJSON.decode(ClaudeCodeStatus.self, from: text) == status)

        let object = try #require(try JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any])
        #expect(Set(object.keys) == [
            "state", "version", "authMethod", "plan", "loginExpiresAt", "isOtherCredentialAccepted", "lastError",
        ])
        let lowered = text.lowercased()
        for word in ["email", "mail", "org", "account", "token", "uuid"] {
            #expect(!lowered.contains(word), "o estado não pode levar \(word)")
        }
    }

    @Test("Ler o estado cabe no prazo que o app espera, e o Lume tem mais tempo que as decisões")
    func timeouts() {
        #expect(ClaudeCodeTimeouts.read == ClaudeCodeTimeouts.shellLookup + 2 * ClaudeCodeTimeouts.probe)
        #expect(ClaudeCodeTimeouts.call == 120)
        #expect(ClaudeCodeTimeouts.lume == 180)
        #expect(ClaudeCodeTimeouts.terminateGrace == 3)
    }

    @Test("O nome do modelo para o texto sai do catálogo")
    func modelLabel() {
        #expect(ModelCatalog.label(of: "claude-fable-5-2") == "Fable 5.2")
        #expect(ModelCatalog.label(of: "claude-haiku-5-5") == "Haiku 5.5")
        #expect(ModelCatalog.label(of: "claude-desconhecido-1") == nil)
    }
}
