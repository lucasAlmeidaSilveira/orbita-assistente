import Foundation
import Testing
import OrbitaCore
@testable import OrbitaProviders

/// Transporte de fixtures: devolve respostas prontas em ordem e guarda os pedidos. Sem rede.
final class FixtureTransport: HTTPTransport, @unchecked Sendable {
    struct Reply {
        var status = 200
        var body: String
        var headers: [String: String] = [:]
        var error: URLError?
    }

    private let lock = NSLock()
    private var replies: [Reply]
    private(set) var requests: [URLRequest] = []

    init(_ replies: [Reply]) { self.replies = replies }

    private func next(_ request: URLRequest) throws -> (Reply, HTTPURLResponse) {
        let reply = try lock.withLock {
            requests.append(request)
            guard !replies.isEmpty else { throw URLError(.resourceUnavailable) }
            return replies.removeFirst()
        }
        if let error = reply.error { throw error }
        let response = HTTPURLResponse(url: request.url!, statusCode: reply.status, httpVersion: nil, headerFields: reply.headers)!
        return (reply, response)
    }

    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let (reply, response) = try next(request)
        return (Data(reply.body.utf8), response)
    }

    func lines(_ request: URLRequest) async throws -> (AsyncThrowingStream<String, any Error>, HTTPURLResponse) {
        let (reply, response) = try next(request)
        let lines = reply.body.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        return (AsyncThrowingStream { continuation in
            lines.forEach { continuation.yield($0) }
            continuation.finish()
        }, response)
    }

    var requestCount: Int { lock.withLock { requests.count } }
}

/// Guarda as esperas pedidas pela retentativa, sem dormir de verdade.
final class SleepRecorder: @unchecked Sendable {
    private let lock = NSLock()
    private var values: [Duration] = []
    var durations: [Duration] { lock.withLock { values } }
    func sleep(_ duration: Duration) { lock.withLock { values.append(duration) } }
}

private struct Verdict: Decodable, Sendable, Equatable {
    let verdict: String
    let score: Int
}

private let schema = #"{"type":"object","additionalProperties":false,"required":["verdict","score"],"properties":{"verdict":{"type":"string"},"score":{"type":"integer"}}}"#

private func message(text: String, stopReason: String = "end_turn", extra: String = "") -> String {
    let escaped = String(decoding: try! JSONEncoder().encode(text), as: UTF8.self)
    return """
    {"id":"msg_01","type":"message","role":"assistant","model":"claude-sonnet-5-5",
     "content":[{"type":"thinking","thinking":"","signature":"abc"},{"type":"text","text":\(escaped)}],
     "stop_reason":"\(stopReason)"\(extra),
     "usage":{"input_tokens":321,"output_tokens":45}}
    """
}

private let overloaded = #"{"type":"error","error":{"type":"overloaded_error","message":"Overloaded"},"request_id":"req_1"}"#

private func provider(
    _ transport: FixtureTransport, key: String? = "sk-ant-test", sleeps: SleepRecorder = SleepRecorder()
) -> AnthropicProvider {
    AnthropicProvider(transport: transport, sleep: { sleeps.sleep($0) }, apiKey: { key })
}

private let request = CompletionRequest(model: "claude-sonnet-5-5", system: "Você é um agente.", user: "<contexto/>", schema: schema)

@Suite("AnthropicProvider com fixtures")
struct AnthropicProviderTests {
    @Test("Monta o pedido com chave, versão e schema e devolve saída e uso")
    func completes() async throws {
        let transport = FixtureTransport([.init(body: message(text: #"{"verdict":"task","score":7}"#))])
        let completion = try await provider(transport).complete(request, returning: Verdict.self)

        #expect(completion.output == Verdict(verdict: "task", score: 7))
        #expect(completion.model == "claude-sonnet-5-5")
        #expect(completion.inputTokens == 321)
        #expect(completion.outputTokens == 45)
        #expect(completion.latencyMs >= 0)

        let sent = try #require(transport.requests.first)
        #expect(sent.url?.absoluteString == "https://api.anthropic.com/v1/messages")
        #expect(sent.httpMethod == "POST")
        #expect(sent.value(forHTTPHeaderField: "x-api-key") == "sk-ant-test")
        #expect(sent.value(forHTTPHeaderField: "anthropic-version") == "2026-10-21")
        #expect(sent.value(forHTTPHeaderField: "content-type") == "application/json")

        let sentBody = try #require(sent.httpBody)
        let body = try #require(try JSONSerialization.jsonObject(with: sentBody) as? [String: Any])
        #expect(body["model"] as? String == "claude-sonnet-5-5")
        #expect(body["max_tokens"] as? Int == 16_000)
        #expect(body["system"] as? String == "Você é um agente.")
        let messages = try #require(body["messages"] as? [[String: Any]])
        #expect(messages.count == 1)
        #expect(messages[0]["role"] as? String == "user")
        #expect(messages[0]["content"] as? String == "<contexto/>")
        let format = try #require((body["output_config"] as? [String: Any])?["format"] as? [String: Any])
        #expect(format["type"] as? String == "json_schema")
        #expect((format["schema"] as? [String: Any])?["additionalProperties"] as? Bool == false)
        // Nada de parâmetros que os modelos atuais recusam.
        #expect(body["temperature"] == nil)
        #expect(body["thinking"] == nil)
        #expect(body["tool_choice"] == nil)
    }

    @Test("Sem chave não chama a rede")
    func missingKey() async {
        for key in [nil, "", "   "] as [String?] {
            let transport = FixtureTransport([])
            await #expect(throws: ProviderError.missingKey(.anthropic)) {
                try await provider(transport, key: key).complete(request, returning: Verdict.self)
            }
            #expect(transport.requestCount == 0)
        }
    }

    @Test("Saída fora do schema vira erro, sem conserto")
    func invalidOutput() async {
        let transport = FixtureTransport([.init(body: message(text: #"{"verdict":"task"}"#))])
        do {
            _ = try await provider(transport).complete(request, returning: Verdict.self)
            Issue.record("deveria falhar")
        } catch let error as ProviderError {
            guard case .invalidOutput(let detail) = error else {
                Issue.record("erro inesperado: \(error)")
                return
            }
            #expect(detail.contains("score"))
        } catch {
            Issue.record("erro inesperado: \(error)")
        }
        #expect(transport.requestCount == 1)
    }

    @Test("Recusa e corte por tokens são erros próprios")
    func refusalAndTruncation() async {
        let refused = FixtureTransport([.init(body: message(
            text: "", stopReason: "refusal", extra: #","stop_details":{"type":"refusal","category":"cyber","explanation":"x"}"#
        ))])
        await #expect(throws: ProviderError.refused(category: "cyber")) {
            try await provider(refused).complete(request, returning: Verdict.self)
        }
        let truncated = FixtureTransport([.init(body: message(text: #"{"verdict":"ta"#, stopReason: "max_tokens"))])
        await #expect(throws: ProviderError.truncated) {
            try await provider(truncated).complete(request, returning: Verdict.self)
        }
    }

    @Test("429 e 529 são repetidos com backoff; retry-after do servidor vence")
    func retriesTransientErrors() async throws {
        let sleeps = SleepRecorder()
        let transport = FixtureTransport([
            .init(status: 429, body: #"{"type":"error","error":{"type":"rate_limit_error","message":"devagar"}}"#, headers: ["retry-after": "3"]),
            .init(status: 529, body: overloaded),
            .init(body: message(text: #"{"verdict":"ignored","score":1}"#)),
        ])
        let completion = try await provider(transport, sleeps: sleeps).complete(request, returning: Verdict.self)
        #expect(completion.output.verdict == "ignored")
        #expect(transport.requestCount == 3)
        #expect(sleeps.durations == [.seconds(3), .seconds(1)])
    }

    @Test("Falha de rede é repetida e, esgotadas as tentativas, vira erro de rede")
    func networkFailure() async {
        let sleeps = SleepRecorder()
        let transport = FixtureTransport(Array(repeating: .init(body: "", error: URLError(.notConnectedToInternet)), count: 3))
        do {
            _ = try await provider(transport, sleeps: sleeps).complete(request, returning: Verdict.self)
            Issue.record("deveria falhar")
        } catch let error as ProviderError {
            guard case .network = error else {
                Issue.record("erro inesperado: \(error)")
                return
            }
        } catch {
            Issue.record("erro inesperado: \(error)")
        }
        #expect(transport.requestCount == 3)
        #expect(sleeps.durations == [.milliseconds(500), .seconds(1)])
    }

    @Test("Erros que não são transitórios não são repetidos", arguments: [400, 401, 403, 404])
    func permanentErrors(status: Int) async {
        let transport = FixtureTransport([.init(status: status, body: #"{"type":"error","error":{"type":"authentication_error","message":"invalid x-api-key"}}"#)])
        await #expect(throws: ProviderError.http(status: status, type: "authentication_error", message: "invalid x-api-key")) {
            try await provider(transport).complete(request, returning: Verdict.self)
        }
        #expect(transport.requestCount == 1)
    }

    @Test("x-should-retry: false impede a retentativa")
    func shouldRetryHeader() async {
        let transport = FixtureTransport([.init(status: 429, body: overloaded, headers: ["x-should-retry": "false"])])
        await #expect(throws: ProviderError.self) {
            try await provider(transport).complete(request, returning: Verdict.self)
        }
        #expect(transport.requestCount == 1)
    }

    @Test("Streaming entrega só os pedaços de texto")
    func streams() async throws {
        let sse = """
        event: message_start
        data: {"type":"message_start","message":{"id":"msg_1","type":"message"}}

        event: content_block_start
        data: {"type":"content_block_start","index":0,"content_block":{"type":"text","text":""}}

        event: content_block_delta
        data: {"type":"content_block_delta","index":0,"delta":{"type":"text_delta","text":"Olá"}}

        event: content_block_delta
        data: {"type":"content_block_delta","index":0,"delta":{"type":"text_delta","text":", Lucas"}}

        event: message_delta
        data: {"type":"message_delta","delta":{"stop_reason":"end_turn"},"usage":{"output_tokens":12}}

        event: message_stop
        data: {"type":"message_stop"}
        """
        let transport = FixtureTransport([.init(body: sse)])
        var pieces: [String] = []
        for try await piece in provider(transport).stream(request) { pieces.append(piece) }
        #expect(pieces == ["Olá", ", Lucas"])

        let sentBody = try #require(transport.requests.first?.httpBody)
        let body = try #require(try JSONSerialization.jsonObject(with: sentBody) as? [String: Any])
        #expect(body["stream"] as? Bool == true)
        #expect(body["output_config"] == nil)
    }

    @Test("Streaming com erro HTTP falha com o erro do provedor")
    func streamError() async {
        let transport = FixtureTransport([.init(status: 401, body: #"{"type":"error","error":{"type":"authentication_error","message":"invalid x-api-key"}}"#)])
        await #expect(throws: ProviderError.http(status: 401, type: "authentication_error", message: "invalid x-api-key")) {
            for try await _ in provider(transport).stream(request) {}
        }
    }
}

@Suite("Chaves dos provedores")
struct ProviderKeyringTests {
    @Test("Grava, lê, informa e remove sem expor a chave no estado")
    func keyring() throws {
        let store = InMemorySecretStore()
        let keyring = ProviderKeyring(store: store)
        #expect(!keyring.hasKey(for: .anthropic))
        #expect(try keyring.key(for: .anthropic) == nil)

        try keyring.setKey("  sk-ant-abc \n", for: .anthropic)
        #expect(keyring.hasKey(for: .anthropic))
        #expect(try keyring.key(for: .anthropic) == "sk-ant-abc")
        #expect(try store.secret(for: "provider.anthropic") == "sk-ant-abc")
        #expect(!keyring.hasKey(for: .openai))

        try keyring.setKey("", for: .anthropic)
        #expect(!keyring.hasKey(for: .anthropic))
        #expect(try store.secret(for: "provider.anthropic") == nil)
    }

    @Test("Chave já lida não volta ao cofre")
    func cachesKey() throws {
        let store = InMemorySecretStore(["provider.anthropic": "sk-1"])
        let keyring = ProviderKeyring(store: store)
        #expect(try keyring.key(for: .anthropic) == "sk-1")
        try store.setSecret("sk-2", for: "provider.anthropic") // mudou por fora
        #expect(try keyring.key(for: .anthropic) == "sk-1")
        try keyring.setKey("sk-3", for: .anthropic)
        #expect(try keyring.key(for: .anthropic) == "sk-3")
    }
}
