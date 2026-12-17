import Foundation
import OrbitaCore

/// Para onde vão os pedidos ao notebook. O token vai só no cabeçalho `Authorization`: nunca em log,
/// erro, banco, argumento de processo nem no que o `claude` recebe.
struct OllamaEndpoint: Sendable, CustomStringConvertible, CustomDebugStringConvertible {
    var address: String
    var token: String
    var model: String

    var description: String { "OllamaEndpoint(\(address), \(model))" }
    var debugDescription: String { description }

    func request(_ path: String, body: Data? = nil, timeout: TimeInterval) throws -> URLRequest {
        guard let url = URL(string: address + path) else { throw OllamaProblem("o endereço do notebook não serve") }
        var request = URLRequest(url: url, timeoutInterval: timeout)
        request.httpMethod = body == nil ? "GET" : "POST"
        request.httpBody = body
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        return request
    }
}

/// O notebook não atendeu. O texto é uma frase curta, sem ponto final, e nunca leva o token.
struct OllamaProblem: Error, Sendable, Equatable {
    var text: String
    /// Vale tentar de novo: o túnel ou o Ollama tropeçou, e não a configuração.
    var isPassing: Bool

    init(_ text: String, isPassing: Bool = false) {
        self.text = text
        self.isPassing = isPassing
    }
}

/// Quem fala com o Ollama do notebook; os testes põem um de mentira no lugar.
protocol OllamaServing: Sendable {
    /// Os modelos que o notebook tem.
    func models(at endpoint: OllamaEndpoint) async throws -> [String]
    /// Uma resposta de `/api/chat`, lida aos poucos e devolvida inteira.
    func chat(_ body: Data, at endpoint: OllamaEndpoint) async throws -> OllamaAnswer
}

/// O Ollama por HTTP, com o token no cabeçalho. Sem cache, sem cookies e sem seguir redirecionamento:
/// o token não vai a outro endereço. A resposta vem em linhas (NDJSON): assim o túnel da Cloudflare, que
/// corta o pedido sem resposta por uns 100 s, vê movimento, e o SSE, que ele não passa, não é preciso.
final class OllamaClient: OllamaServing {
    private final class StaysPut: NSObject, URLSessionTaskDelegate, Sendable {
        func urlSession(
            _ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest
        ) async -> URLRequest? { nil }
    }

    /// O que uma resposta pode ter, em bytes: muito acima do que cabe na janela do modelo.
    private static let maxAnswer = 4_000_000
    private let session: URLSession

    init() {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.waitsForConnectivity = false
        configuration.urlCache = nil
        configuration.httpShouldSetCookies = false
        session = URLSession(configuration: configuration, delegate: StaysPut(), delegateQueue: nil)
    }

    deinit { session.invalidateAndCancel() }

    func models(at endpoint: OllamaEndpoint) async throws -> [String] {
        let request = try endpoint.request("/api/tags", timeout: KaggleTimeouts.check)
        let (data, response) = try await reaching { try await self.session.data(for: request) }
        try Self.check(response, body: data)
        struct Tags: Decodable { struct Model: Decodable { let name: String }; let models: [Model] }
        guard let tags = try? JSONDecoder().decode(Tags.self, from: data) else { throw OllamaProblem("o endereço respondeu, mas não é o Ollama do notebook") }
        return tags.models.map(\.name)
    }

    func chat(_ body: Data, at endpoint: OllamaEndpoint) async throws -> OllamaAnswer {
        let request = try endpoint.request("/api/chat", body: body, timeout: KaggleTimeouts.silence)
        return try await reaching {
            let (bytes, response) = try await self.session.bytes(for: request)
            var answer = OllamaAnswer(content: "", doneReason: "", promptTokens: 0, outputTokens: 0)
            var line = Data()
            var total = 0
            let isGood = (response as? HTTPURLResponse)?.statusCode == 200
            for try await byte in bytes {
                total += 1
                guard total <= Self.maxAnswer else { throw OllamaProblem("a resposta do notebook passou do tamanho máximo") }
                // Só a quebra de linha separa os pedaços: o texto do modelo pode ter outras no meio.
                guard byte == UInt8(ascii: "\n"), isGood else { line.append(byte); continue }
                if try Self.add(line, to: &answer) { return answer }
                line.removeAll(keepingCapacity: true)
            }
            try Self.check(response, body: line)
            if try Self.add(line, to: &answer) { return answer }
            throw OllamaProblem("a resposta do notebook parou no meio", isPassing: true)
        }
    }

    /// Soma um pedaço da resposta. `true`: era o último.
    static func add(_ line: Data, to answer: inout OllamaAnswer) throws -> Bool {
        struct Chunk: Decodable {
            struct Message: Decodable { let content: String? }
            let message: Message?
            let done: Bool?
            let done_reason: String?
            let prompt_eval_count: Int?
            let eval_count: Int?
            let error: String?
        }
        guard !line.allSatisfy({ $0 == 0x20 || $0 == 0x0D }) else { return false }
        guard let chunk = try? JSONDecoder().decode(Chunk.self, from: line) else { throw OllamaProblem("o notebook mandou uma resposta que não é do Ollama") }
        if let error = chunk.error { throw OllamaProblem("o Ollama parou: \(short(error))", isPassing: true) }
        answer.content += chunk.message?.content ?? ""
        guard chunk.done == true else { return false }
        answer.doneReason = chunk.done_reason ?? "stop"
        answer.promptTokens = chunk.prompt_eval_count ?? 0
        answer.outputTokens = chunk.eval_count ?? 0
        return true
    }

    /// O que um código de erro quer dizer, no vocabulário do notebook.
    static func check(_ response: URLResponse, body: Data) throws {
        guard let status = (response as? HTTPURLResponse)?.statusCode else { throw OllamaProblem("o endereço não respondeu como um servidor") }
        guard status != 200 else { return }
        struct Detail: Decodable { let error: String? }
        let detail = (try? JSONDecoder().decode(Detail.self, from: body))?.error
        switch status {
        case 401, 403: throw OllamaProblem("o notebook recusou o token: confira se ele é igual à secret OLLAMA_TOKEN")
        case 404: throw OllamaProblem(detail.map { "o Ollama respondeu: \(short($0))" } ?? "o endereço respondeu, mas não é o Ollama do notebook")
        case 524: throw OllamaProblem("o modelo passou de 100 s sem começar a responder, e a Cloudflare cortou", isPassing: true)
        case 502, 503, 504, 520...523: throw OllamaProblem("o túnel está no ar, mas o proxy ou o Ollama do notebook não respondeu", isPassing: true)
        case 530: throw OllamaProblem("o túnel não está no ar: a sessão do Kaggle acabou ou mudou de endereço")
        case 300..<400: throw OllamaProblem("o endereço manda para outro lugar: confira se é o do túnel")
        default: throw OllamaProblem("o notebook respondeu \(status)\(detail.map { ": \(short($0))" } ?? "")", isPassing: status >= 500)
        }
    }

    private static func short(_ text: String) -> String {
        let line = text.split(whereSeparator: \.isNewline).first.map(String.init) ?? ""
        return line.count > 160 ? String(line.prefix(160)) + "…" : line
    }

    private func reaching<Value: Sendable>(_ body: @Sendable () async throws -> Value) async throws -> Value {
        do {
            return try await body()
        } catch let error as URLError {
            switch error.code {
            case .cancelled: throw CancellationError()
            case .cannotFindHost, .dnsLookupFailed:
                throw OllamaProblem("o endereço não foi achado: a sessão do Kaggle acabou, mudou de endereço ou acabou de subir")
            case .timedOut: throw OllamaProblem("o notebook não respondeu a tempo", isPassing: true)
            case .notConnectedToInternet: throw OllamaProblem("este Mac está sem internet")
            case .networkConnectionLost: throw OllamaProblem("a conexão com o notebook caiu no meio", isPassing: true)
            default: throw OllamaProblem("não deu para falar com o notebook (\(error.code.rawValue))")
            }
        }
    }
}
