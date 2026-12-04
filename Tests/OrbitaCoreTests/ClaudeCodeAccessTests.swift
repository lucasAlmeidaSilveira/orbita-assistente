import Foundation
import Testing
@testable import OrbitaCore

/// Os tipos do acesso pelo Claude Code (fase 8, etapa 1).
@Suite("Acesso pelo Claude Code · domínio e contrato")
struct ClaudeCodeAccessTests {
    private func json<Value: Encodable>(_ value: Value) throws -> String {
        try OrbitaJSON.encodeString(value)
    }

    private let connected = ClaudeCodeStatus(
        state: .connected, version: "2.1.336", authMethod: "claude.ai", plan: "max",
        loginExpiresAt: Date(timeIntervalSince1970: 1_797_877_112)
    )

    @Test("O acesso vai como o nome do caso, e o padrão é a chave")
    func accessJSON() throws {
        #expect(try json(AnthropicAccess.apiKey) == #""apiKey""#)
        #expect(try json(AnthropicAccess.claudeCode) == #""claudeCode""#)
        for access in AnthropicAccess.allCases {
            #expect(try OrbitaJSON.decode(AnthropicAccess.self, from: try json(access)) == access)
            // É assim que ele fica em `settings` (`anthropic.access`).
            #expect(AnthropicAccess(rawValue: access.rawValue) == access)
        }
        #expect(AnthropicAccess.standard == .apiKey)
        #expect(throws: DecodingError.self) { try OrbitaJSON.decode(AnthropicAccess.self, from: #""plano""#) }
    }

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

    @Test("Pronto segue o acesso escolhido: a chave com a chave, o Claude Code com o estado dele")
    func providerReadiness() {
        let anthropic = { (hasKey: Bool, access: AnthropicAccess?, status: ClaudeCodeStatus?) in
            ProviderStatus(provider: .anthropic, isAvailable: true, hasKey: hasKey, access: access, claudeCode: status)
        }
        #expect(anthropic(true, .apiKey, nil).isReady)
        #expect(!anthropic(false, .apiKey, connected).isReady)
        // Com o Claude Code escolhido, a chave salva não basta, e falta de chave não atrapalha.
        #expect(!anthropic(true, .claudeCode, nil).isReady)
        #expect(!anthropic(true, .claudeCode, ClaudeCodeStatus(state: .signedOut)).isReady)
        #expect(anthropic(false, .claudeCode, connected).isReady)
        // Sem escolha (os outros provedores), vale a chave, e só com adaptador.
        #expect(ProviderStatus(provider: .openai, isAvailable: true, hasKey: true).isReady)
        #expect(!ProviderStatus(provider: .openai, isAvailable: false, hasKey: true).isReady)
        #expect(!ProviderStatus(provider: .anthropic, isAvailable: false, hasKey: false, access: .claudeCode, claudeCode: connected).isReady)
    }

    @Test("Os pedidos e o aviso do acesso vão e voltam pelo XPC")
    func runtimeMessages() throws {
        for access in AnthropicAccess.allCases {
            guard case .setAnthropicAccess(let back) = try OrbitaJSON.decode(RuntimeRequest.self, from: try json(RuntimeRequest.setAnthropicAccess(access))) else {
                Issue.record("pedido decodificado para outro caso"); return
            }
            #expect(back == access)
        }
        guard case .refreshClaudeCode = try OrbitaJSON.decode(RuntimeRequest.self, from: try json(RuntimeRequest.refreshClaudeCode)),
              case .confirmClaudeCodeAuth = try OrbitaJSON.decode(RuntimeRequest.self, from: try json(RuntimeRequest.confirmClaudeCodeAuth)),
              case .claudeCodeLogin = try OrbitaJSON.decode(RuntimeRequest.self, from: try json(RuntimeRequest.claudeCodeLogin))
        else {
            Issue.record("pedido decodificado para outro caso"); return
        }

        let list = [
            ProviderStatus(provider: .anthropic, isAvailable: true, hasKey: true, access: .claudeCode, claudeCode: connected),
            ProviderStatus(provider: .openai, isAvailable: false, hasKey: false),
        ]
        guard case .providers(let response) = try OrbitaJSON.decode(RuntimeResponse.self, from: try json(RuntimeResponse.providers(list))) else {
            Issue.record("resposta decodificada para outro caso"); return
        }
        #expect(response == list)
        #expect(response.first?.isReady == true)
        guard case .providers(let update) = try OrbitaJSON.decode(RuntimeUpdate.self, from: try json(RuntimeUpdate.providers(list))) else {
            Issue.record("aviso decodificado para outro caso"); return
        }
        #expect(update == list)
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
