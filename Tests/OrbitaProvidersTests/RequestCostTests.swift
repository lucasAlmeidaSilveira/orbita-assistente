import Foundation
import Testing
import OrbitaCore
@testable import OrbitaProviders

private struct Answer: Decodable, Sendable, Equatable {
    let ok: Bool
}

private let schema = #"{"type":"object","additionalProperties":false,"required":["ok"],"properties":{"ok":{"type":"boolean"}}}"#

private func reply(usage: String = #"{"input_tokens":321,"output_tokens":45}"#) -> FixtureTransport.Reply {
    .init(body: """
    {"id":"msg_01","type":"message","role":"assistant","model":"claude-haiku-5-5",
     "content":[{"type":"text","text":"{\\"ok\\":true}"}],"stop_reason":"end_turn","usage":\(usage)}
    """)
}

private func provider(_ transport: FixtureTransport) -> AnthropicProvider {
    AnthropicProvider(transport: transport, sleep: { _ in }, apiKey: { "sk-ant-test" })
}

private func body(of transport: FixtureTransport) throws -> [String: Any] {
    let data = try #require(transport.requests.first?.httpBody)
    return try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
}

/// O que cada pedido custa: esforço de raciocínio, cache de prompt e a conta dos tokens.
@Suite("AnthropicProvider · custo do pedido")
struct RequestCostTests {
    @Test("O esforço vai em output_config, junto do formato da saída")
    func effortGoesWithFormat() async throws {
        let transport = FixtureTransport([reply()])
        let request = CompletionRequest(
            model: "claude-haiku-5-5", system: "Você decide.", user: "<contexto/>", schema: schema,
            maxTokens: 4_000, effort: .low
        )
        _ = try await provider(transport).complete(request, returning: Answer.self)

        let sent = try body(of: transport)
        let config = try #require(sent["output_config"] as? [String: Any])
        #expect(config["effort"] as? String == "low")
        #expect((config["format"] as? [String: Any])?["type"] as? String == "json_schema")
        #expect(sent["max_tokens"] as? Int == 4_000)
        // O esforço controla o raciocínio; nada de parâmetro de raciocínio que algum modelo recusa.
        #expect(sent["thinking"] == nil)
    }

    @Test("Sem esforço pedido, o campo não vai")
    func noEffortByDefault() async throws {
        let transport = FixtureTransport([reply()])
        _ = try await provider(transport).complete(
            CompletionRequest(model: "claude-haiku-5-5", system: "Você decide.", user: "<contexto/>", schema: schema),
            returning: Answer.self
        )
        let config = try #require(try body(of: transport)["output_config"] as? [String: Any])
        #expect(config["effort"] == nil)
    }

    @Test("Sem cache o SYSTEM vai como um texto só, com o trecho que muda no fim")
    func plainSystem() async throws {
        let transport = FixtureTransport([reply()])
        let request = CompletionRequest(
            model: "claude-haiku-5-5", system: "Regras fixas.", systemSuffix: "Condição deste evento.",
            user: "<contexto/>", schema: schema
        )
        _ = try await provider(transport).complete(request, returning: Answer.self)
        #expect(try body(of: transport)["system"] as? String == "Regras fixas.\n\nCondição deste evento.")
    }

    @Test("Com cache o SYSTEM vai em blocos e a marca fecha só o trecho que se repete")
    func cachedSystem() async throws {
        let transport = FixtureTransport([reply(), reply()])
        var request = CompletionRequest(
            model: "claude-haiku-5-5", system: "Regras fixas.", systemSuffix: "Condição deste evento.",
            user: "<contexto/>", schema: schema, cachesSystem: true
        )
        _ = try await provider(transport).complete(request, returning: Answer.self)

        let blocks = try #require(try body(of: transport)["system"] as? [[String: Any]])
        #expect(blocks.count == 2)
        #expect(blocks[0]["text"] as? String == "Regras fixas.")
        #expect((blocks[0]["cache_control"] as? [String: Any])?["type"] as? String == "ephemeral")
        #expect(blocks[1]["text"] as? String == "Condição deste evento.")
        #expect(blocks[1]["cache_control"] == nil)

        // Sem trecho variável, um bloco só.
        request.systemSuffix = nil
        _ = try await provider(transport).complete(request, returning: Answer.self)
        let data = try #require(transport.requests.last?.httpBody)
        let second = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        #expect((second["system"] as? [[String: Any]])?.count == 1)
    }

    @Test("O uso separa o que foi lido e gravado no cache; o prompt inteiro é a soma")
    func usageWithCache() async throws {
        let read = FixtureTransport([reply(usage: #"{"input_tokens":120,"output_tokens":45,"cache_read_input_tokens":900,"cache_creation_input_tokens":0}"#)])
        let request = CompletionRequest(model: "claude-haiku-5-5", system: "Regras.", user: "<contexto/>", schema: schema, cachesSystem: true)
        let fromCache = try await provider(read).complete(request, returning: Answer.self)
        #expect(fromCache.inputTokens == 120)
        #expect(fromCache.cacheReadTokens == 900)
        #expect(fromCache.cacheWriteTokens == 0)
        #expect(fromCache.promptTokens == 1_020)

        let write = FixtureTransport([reply(usage: #"{"input_tokens":120,"output_tokens":45,"cache_read_input_tokens":0,"cache_creation_input_tokens":900}"#)])
        let written = try await provider(write).complete(request, returning: Answer.self)
        #expect(written.cacheWriteTokens == 900)
        #expect(written.promptTokens == 1_020)

        // Resposta sem os campos de cache (prompt abaixo do mínimo, ou pedido sem marca): zero.
        let plain = try await provider(FixtureTransport([reply()])).complete(request, returning: Answer.self)
        #expect(plain.cacheReadTokens == 0 && plain.cacheWriteTokens == 0)
        #expect(plain.promptTokens == 321)
    }

    @Test("A busca na web leva o esforço e, por padrão, até 2 buscas")
    func webSearchEffort() async throws {
        let transport = FixtureTransport([.init(body: """
        {"id":"msg_01","type":"message","role":"assistant","model":"claude-haiku-5-5",
         "content":[{"type":"text","text":"nada"}],"stop_reason":"end_turn","usage":{"input_tokens":10,"output_tokens":5}}
        """)])
        _ = try await provider(transport).searchWeb(WebSearchRequest(
            model: "claude-haiku-5-5", system: "Pesquise.", user: "Ideia: música", allowedDomains: ["wikipedia.org"], effort: .low
        ))
        let sent = try body(of: transport)
        #expect((sent["output_config"] as? [String: Any])?["effort"] as? String == "low")
        #expect((sent["tools"] as? [[String: Any]])?.first?["max_uses"] as? Int == 2)
    }
}
