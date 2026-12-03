import Foundation
import Testing
import OrbitaCore
@testable import OrbitaProviders

/// Respostas no formato da documentação da ferramenta de busca (`web_search_20260209`).
private func searchMessage(_ blocks: String, stopReason: String = "end_turn") -> String {
    """
    {"id":"msg_02","type":"message","role":"assistant","model":"claude-fable-5-2",
     "content":[\(blocks)],
     "stop_reason":"\(stopReason)",
     "usage":{"input_tokens":900,"output_tokens":120,"server_tool_use":{"web_search_requests":1}}}
    """
}

private let toolUse = #"{"type":"server_tool_use","id":"srvtoolu_01","name":"web_search","input":{"query":"exoplanet named after music"}}"#

private func results(_ items: [(String, String)], id: String = "srvtoolu_01") -> String {
    let list = items.map { #"{"type":"web_search_result","url":"\#($0.0)","title":"\#($0.1)","encrypted_content":"Eqg...","page_age":"2025"}"# }
    return #"{"type":"web_search_tool_result","tool_use_id":"\#(id)","content":[\#(list.joined(separator: ","))]}"#
}

private let cited = #"{"type":"text","text":"Arion é um exoplaneta","citations":[{"type":"web_search_result_location","url":"https://pt.wikipedia.org/wiki/Arion","title":"Arion","encrypted_index":"Eo8...","cited_text":"Arion, músico da mitologia grega"}]}"#

private let search = WebSearchRequest(
    model: "claude-fable-5-2", system: "Pesquise nomes.", user: "música", allowedDomains: PlanetNames.allowedDomains
)

@Suite("AnthropicProvider · busca na web")
struct WebSearchTests {
    private func provider(_ transport: FixtureTransport) -> AnthropicProvider {
        AnthropicProvider(transport: transport, sleep: { _ in }, apiKey: { "sk-ant-test" })
    }

    @Test("No Haiku a busca usa a versão básica da ferramenta, sem allowed_callers")
    func haikuUsesBasicTool() {
        var request = search
        request.model = "claude-haiku-5-5"
        let tool = AnthropicProvider.webSearchTool(for: request)
        #expect(tool["type"] as? String == "web_search_20250305")
        #expect(tool["allowed_callers"] == nil)
        #expect(tool["allowed_domains"] as? [String] == PlanetNames.allowedDomains)
    }

    @Test("Pede a busca restrita aos domínios, chamada direto e sem saída estruturada")
    func requestShape() async throws {
        let transport = FixtureTransport([.init(body: searchMessage([toolUse, results([]), #"{"type":"text","text":"nada"}"#].joined(separator: ",")))])
        _ = try await provider(transport).searchWeb(search)
        let sent = try #require(transport.requests.first?.httpBody)
        let body = try #require(try JSONSerialization.jsonObject(with: sent) as? [String: Any])
        let tool = try #require((body["tools"] as? [[String: Any]])?.first)
        #expect(tool["type"] as? String == "web_search_20260209")
        #expect(tool["name"] as? String == "web_search")
        #expect(tool["max_uses"] as? Int == 2)
        #expect(tool["allowed_domains"] as? [String] == PlanetNames.allowedDomains)
        #expect(tool["allowed_callers"] as? [String] == ["direct"])
        #expect(body["output_config"] == nil)
        #expect(body["blocked_domains"] == nil)
    }

    @Test("Junta páginas sem repetir, citações e texto")
    func parsesResults() async throws {
        let blocks = [
            toolUse,
            results([("https://pt.wikipedia.org/wiki/Arion", "Arion"), ("https://exoplanet.eu/catalog/arion/", "Arion b")]),
            results([("https://pt.wikipedia.org/wiki/Arion", "Arion")], id: "srvtoolu_02"),
            cited,
        ].joined(separator: ",")
        let result = try await provider(FixtureTransport([.init(body: searchMessage(blocks))])).searchWeb(search)
        #expect(result.hits.map(\.url.absoluteString) == ["https://pt.wikipedia.org/wiki/Arion", "https://exoplanet.eu/catalog/arion/"])
        #expect(result.citations.first?.text == "Arion, músico da mitologia grega")
        #expect(result.text == "Arion é um exoplaneta")
        #expect(result.failure == nil)
    }

    @Test("Turno pausado é retomado com a mensagem devolvida sem mudança")
    func resumesPausedTurn() async throws {
        let transport = FixtureTransport([
            .init(body: searchMessage([toolUse, results([("https://exoplanet.eu/a", "A")])].joined(separator: ","), stopReason: "pause_turn")),
            .init(body: searchMessage([results([("https://exoplanet.eu/b", "B")], id: "srvtoolu_02"), cited].joined(separator: ","))),
        ])
        let result = try await provider(transport).searchWeb(search)
        #expect(result.hits.count == 2)
        #expect(transport.requestCount == 2)
        let resent = try #require(transport.requests.last?.httpBody)
        let second = try #require(try JSONSerialization.jsonObject(with: resent) as? [String: Any])
        let messages = try #require(second["messages"] as? [[String: Any]])
        #expect(messages.map { $0["role"] as? String } == ["user", "assistant"])
        let replayed = try #require(messages[1]["content"] as? [[String: Any]])
        #expect(replayed.count == 2)
        #expect(((replayed[1]["content"] as? [[String: Any]])?.first?["encrypted_content"] as? String) == "Eqg...")
    }

    @Test("Erro da busca vem numa resposta 200 e volta como falha sem páginas")
    func searchError() async throws {
        let failed = #"{"type":"web_search_tool_result","tool_use_id":"srvtoolu_01","content":{"type":"web_search_tool_result_error","error_code":"unavailable"}}"#
        let result = try await provider(FixtureTransport([.init(body: searchMessage([toolUse, failed].joined(separator: ",")))])).searchWeb(search)
        #expect(result.hits.isEmpty)
        #expect(result.failure == "unavailable")
    }

    @Test("Sem rede vira erro de rede, que quem chama trata como busca indisponível")
    func offline() async throws {
        let transport = FixtureTransport(Array(repeating: .init(body: "", error: URLError(.notConnectedToInternet)), count: 3))
        await #expect(throws: ProviderError.self) { try await provider(transport).searchWeb(search) }
    }
}
