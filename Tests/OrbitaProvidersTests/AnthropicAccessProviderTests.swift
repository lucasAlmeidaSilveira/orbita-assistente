import Foundation
import Testing
import OrbitaCore
@testable import OrbitaProviders

private struct Reply: Decodable, Sendable {
    let resposta: String
}

private func request() -> CompletionRequest {
    CompletionRequest(model: "claude-haiku-5-5", system: "Você decide.", user: "uma mensagem", schema: "{}", maxTokens: 4_000)
}

/// Segura uma chamada até o teste liberar.
private actor Gate {
    private var isOpen = false
    private var waiters: [CheckedContinuation<Void, Never>] = []

    func wait() async {
        guard !isOpen else { return }
        await withCheckedContinuation { waiters.append($0) }
    }

    func open() {
        isOpen = true
        waiters.forEach { $0.resume() }
        waiters.removeAll()
    }
}

/// Um lado do roteador: responde o próprio nome, anota as chamadas e os encerramentos.
private final class Side: LLMProvider, @unchecked Sendable {
    let id = ProviderID.anthropic
    let name: String
    private let gate: Gate?
    private let lock = NSLock()
    private var callCount = 0
    private var shutdownCount = 0
    private var currentPause: ProviderPause?

    init(_ name: String, gate: Gate? = nil) {
        self.name = name
        self.gate = gate
    }

    var calls: Int { lock.withLock { callCount } }
    var shutdowns: Int { lock.withLock { shutdownCount } }

    func setPause(_ pause: ProviderPause?) {
        lock.withLock { currentPause = pause }
    }

    var pause: ProviderPause? { lock.withLock { currentPause } }

    func complete<Output: Decodable & Sendable>(_ request: CompletionRequest, returning: Output.Type) async throws -> Completion<Output> {
        lock.withLock { callCount += 1 }
        await gate?.wait()
        let output = try OrbitaJSON.decode(Output.self, from: #"{"resposta":"\#(name)"}"#)
        return Completion(output: output, model: request.model, inputTokens: 1, outputTokens: 1, latencyMs: 1)
    }

    func stream(_ request: CompletionRequest) -> AsyncThrowingStream<String, any Error> {
        let name = name
        return AsyncThrowingStream { continuation in
            continuation.yield(name)
            continuation.finish()
        }
    }

    func searchWeb(_ request: WebSearchRequest) async throws -> WebSearchResult {
        throw ProviderError.network(name)
    }

    func runTools<Output: Decodable & Sendable>(_ request: ToolRunRequest, returning: Output.Type) async throws -> ToolRun<Output> {
        let output = try OrbitaJSON.decode(Output.self, from: #"{"resposta":"\#(name)"}"#)
        return ToolRun(completion: Completion(output: output, model: request.model, inputTokens: 1, outputTokens: 1, latencyMs: 1), uses: [], turns: 1)
    }

    func shutdown() async {
        lock.withLock { shutdownCount += 1 }
    }
}

/// O roteador entre a chave e o Claude Code (fase 8, etapa 6).
@Suite("Acesso pelo Claude Code · o roteador")
struct AnthropicAccessProviderTests {
    private let connection = ClaudeCodeConnection(workspace: ClaudeCodeWorkspace(
        folder: FileManager.default.temporaryDirectory.appendingPathComponent("orbita-roteador-\(UUID().uuidString)")
    ))

    @Test("Começa na chave; cada chamada vai ao acesso de agora, e a que já começou termina onde começou")
    func routesEachCall() async throws {
        let gate = Gate()
        let key = Side("chave", gate: gate)
        let code = Side("claude")
        let router = AnthropicAccessProvider(apiKey: key, claudeCode: code, connection: connection)
        #expect(router.access == .apiKey)
        #expect(router.id == .anthropic)

        let first = Task { try await router.complete(request(), returning: Reply.self).output.resposta }
        while key.calls == 0 { try await Task.sleep(for: .milliseconds(5)) }
        router.setAccess(.claudeCode)
        #expect(try await router.complete(request(), returning: Reply.self).output.resposta == "claude")
        await gate.open()
        #expect(try await first.value == "chave")
        #expect(key.calls == 1)
        #expect(code.calls == 1)

        router.setAccess(.apiKey)
        #expect(try await router.complete(request(), returning: Reply.self).output.resposta == "chave")
        #expect(code.calls == 1)
    }

    @Test("A parada, a busca e o stream seguem o acesso de agora; o encerramento vai aos dois")
    func forwardsTheRest() async throws {
        let key = Side("chave")
        let code = Side("claude")
        let router = AnthropicAccessProvider(apiKey: key, claudeCode: code, connection: connection, access: .claudeCode)
        let until = Date(timeIntervalSince1970: 1_796_407_200)
        let pause = ProviderPause(error: .planExhausted(resetsAt: until), until: until)
        code.setPause(pause)
        #expect(router.pause == pause)
        await #expect(throws: ProviderError.network("claude")) {
            try await router.searchWeb(WebSearchRequest(model: "claude-haiku-5-5", system: "", user: "", allowedDomains: []))
        }
        var streamed: [String] = []
        for try await piece in router.stream(request()) { streamed.append(piece) }
        #expect(streamed == ["claude"])

        // Pela chave, o plano esgotado do Claude Code não segura nada.
        router.setAccess(.apiKey)
        #expect(router.pause == nil)
        await #expect(throws: ProviderError.network("chave")) {
            try await router.searchWeb(WebSearchRequest(model: "claude-haiku-5-5", system: "", user: "", allowedDomains: []))
        }

        await router.shutdown()
        #expect(key.shutdowns == 1)
        #expect(code.shutdowns == 1)
    }

    @Test("O planeta com ferramentas roda sempre pelo Claude Code, mesmo com o acesso na chave")
    func toolRunsGoToClaudeCode() async throws {
        let key = Side("chave")
        let code = Side("claude")
        let router = AnthropicAccessProvider(apiKey: key, claudeCode: code, connection: connection, access: .apiKey)
        let request = ToolRunRequest(
            model: "claude-sonnet-5-5", system: "", user: "", schema: "{}",
            workingDirectory: FileManager.default.temporaryDirectory, access: ToolRunAccess(), timeout: 60
        )
        #expect(try await router.runTools(request, returning: Reply.self).completion.output.resposta == "claude")
        #expect(router.toolRunner as? Side === code)
        // A parada que vale para ele é a do Claude Code, não a do acesso de agora.
        code.setPause(ProviderPause(error: .planExhausted(resetsAt: nil), until: Date(timeIntervalSince1970: 1_796_407_200)))
        #expect(router.pause == nil)
        #expect(router.toolRunner.pause != nil)
    }

    @Test("Pelo Claude Code de verdade, a busca é indisponível com o motivo, sem rodar nada")
    func claudeCodeHasNoSearch() async throws {
        let ran = Flag()
        let code = ClaudeCodeProvider(workspace: connection.workspace, executable: {
            ran.set()
            throw ProviderError.claudeCodeMissing
        })
        let router = AnthropicAccessProvider(apiKey: Side("chave"), claudeCode: code, connection: connection, access: .claudeCode)
        let error = await #expect(throws: ClaudeCodeSearchUnavailable.self) {
            try await router.searchWeb(WebSearchRequest(model: "claude-haiku-5-5", system: "", user: "", allowedDomains: []))
        }
        #expect(error?.localizedDescription == "a busca de nomes não funciona pelo Claude Code")
        #expect(!ran.isSet)
    }
}

private final class Flag: @unchecked Sendable {
    private let lock = NSLock()
    private var value = false

    var isSet: Bool { lock.withLock { value } }
    func set() { lock.withLock { value = true } }
}
