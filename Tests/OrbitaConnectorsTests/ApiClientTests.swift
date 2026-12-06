import Foundation
import Testing
import OrbitaCore
@testable import OrbitaConnectors

/// Guarda o pedido que sairia e devolve a resposta do teste. Sem rede.
private final class Recorder: @unchecked Sendable {
    private let lock = NSLock()
    private var recorded: [URLRequest] = []
    var requests: [URLRequest] { lock.withLock { recorded } }
    func add(_ request: URLRequest) { lock.withLock { recorded.append(request) } }
}

@Suite("Rotas de API: o cliente HTTP")
struct ApiClientTests {
    @Test("O pedido sai com o método, a chave, o corpo em JSON e a resposta volta como veio")
    func sends() async throws {
        let recorder = Recorder()
        let client = ApiHTTPClient { request in
            recorder.add(request)
            return ApiResponse(status: 201, contentType: "application/json", body: Data(#"{"id":42}"#.utf8))
        }
        let response = try await client.call(ApiRequest(
            method: .post, url: URL(string: "https://painel.exemplo.com/api/tasks")!, headers: ["Authorization": "Bearer chave"],
            body: Data(#"{"titulo":"x"}"#.utf8)
        ))
        #expect(response.status == 201 && String(decoding: response.body, as: UTF8.self) == #"{"id":42}"#)
        let sent = try #require(recorder.requests.first)
        #expect(sent.httpMethod == "POST" && sent.url?.absoluteString == "https://painel.exemplo.com/api/tasks")
        #expect(sent.value(forHTTPHeaderField: "Authorization") == "Bearer chave")
        #expect(sent.value(forHTTPHeaderField: "Content-Type") == "application/json")
        #expect(sent.value(forHTTPHeaderField: "Accept") == "application/json")
        #expect(sent.httpBody == Data(#"{"titulo":"x"}"#.utf8))
        #expect(sent.timeoutInterval == ApiLimits.timeout)

        _ = try await client.call(ApiRequest(method: .get, url: URL(string: "https://painel.exemplo.com/api/tasks?estado=aberta")!))
        let get = try #require(recorder.requests.last)
        #expect(get.httpMethod == "GET" && get.httpBody == nil && get.value(forHTTPHeaderField: "Content-Type") == nil)
    }

    @Test("Sem resposta, o motivo vem em texto, sem a chave")
    func problems() async throws {
        for (code, reason) in [(URLError.Code.timedOut, "a tempo"), (.cannotFindHost, "não foi achado"), (.serverCertificateUntrusted, "certificado")] {
            let client = ApiHTTPClient { _ in throw URLError(code) }
            do {
                _ = try await client.call(ApiRequest(method: .get, url: URL(string: "https://a.com")!, headers: ["Authorization": "Bearer chave"]))
                Issue.record("respondeu sem rede")
            } catch let problem as ApiProblem {
                #expect(problem.text.contains(reason) && !problem.text.contains("chave"))
            }
        }
    }
}
