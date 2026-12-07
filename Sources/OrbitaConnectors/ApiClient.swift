import Foundation
import OrbitaCore

/// Uma chamada pronta para sair, já com a chave no cabeçalho. Só existe na memória do Helper,
/// durante a chamada: não é `Codable` para não ir parar no banco, num log nem no XPC.
public struct ApiRequest: Sendable, Hashable {
    public var method: ApiMethod
    public var url: URL
    public var headers: [String: String]
    public var body: Data?

    public init(method: ApiMethod, url: URL, headers: [String: String] = [:], body: Data? = nil) {
        self.method = method
        self.url = url
        self.headers = headers
        self.body = body
    }
}

/// O que a API respondeu: o código HTTP e o corpo, cortado em `ApiLimits.maxResponse`.
public struct ApiResponse: Sendable, Hashable {
    public var status: Int
    public var contentType: String?
    public var body: Data
    public var truncated: Bool

    public init(status: Int, contentType: String? = nil, body: Data = Data(), truncated: Bool = false) {
        self.status = status
        self.contentType = contentType
        self.body = body
        self.truncated = truncated
    }
}

/// Por que a chamada não aconteceu. O texto nunca traz a chave.
public struct ApiProblem: Error, LocalizedError, Sendable, Hashable {
    public let text: String
    public init(_ text: String) { self.text = text }
    public var errorDescription: String? { text }
}

/// Quem faz a chamada. Nos testes, uma API de mentira.
public protocol ApiCalling: Sendable {
    func call(_ request: ApiRequest) async throws -> ApiResponse
}

/// O cliente HTTP do Helper para as rotas de API: uma sessão efêmera, sem cookie, cache nem
/// credencial guardada, que não segue redirecionamento (a chave vai só ao endereço cadastrado).
public struct ApiHTTPClient: ApiCalling {
    public typealias Send = @Sendable (URLRequest) async throws -> ApiResponse

    private let send: Send

    public init(send: @escaping Send = ApiHTTPClient.ephemeralSend()) {
        self.send = send
    }

    public func call(_ request: ApiRequest) async throws -> ApiResponse {
        var urlRequest = URLRequest(url: request.url, timeoutInterval: ApiLimits.timeout)
        urlRequest.httpMethod = request.method.rawValue
        for (name, value) in request.headers { urlRequest.setValue(value, forHTTPHeaderField: name) }
        urlRequest.setValue("application/json", forHTTPHeaderField: "Accept")
        urlRequest.setValue("Orbita", forHTTPHeaderField: "User-Agent")
        if let body = request.body {
            urlRequest.setValue("application/json", forHTTPHeaderField: "Content-Type")
            urlRequest.httpBody = body
        }
        do {
            return try await send(urlRequest)
        } catch let problem as ApiProblem {
            throw problem
        } catch let error as URLError {
            throw ApiProblem(Self.text(of: error))
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            throw ApiProblem("a API não respondeu.")
        }
    }

    static func text(of error: URLError) -> String {
        switch error.code {
        case .timedOut: "a API não respondeu a tempo."
        case .cannotFindHost, .dnsLookupFailed: "o endereço da API não foi achado."
        case .cannotConnectToHost: "a API não aceitou a conexão."
        case .notConnectedToInternet, .networkConnectionLost: "sem internet."
        case .serverCertificateUntrusted, .serverCertificateHasBadDate, .serverCertificateNotYetValid, .serverCertificateHasUnknownRoot,
             .secureConnectionFailed:
            "o certificado da API não é confiável."
        default: "a API não respondeu (\(error.code.rawValue))."
        }
    }

    /// A sessão do Helper: efêmera, com o prazo de `ApiLimits.timeout`, sem seguir redirecionamento,
    /// e lendo a resposta só até `ApiLimits.maxResponse`.
    public static func ephemeralSend() -> Send {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpCookieStorage = nil
        configuration.httpShouldSetCookies = false
        configuration.urlCache = nil
        configuration.urlCredentialStorage = nil
        configuration.timeoutIntervalForRequest = ApiLimits.timeout
        configuration.timeoutIntervalForResource = ApiLimits.timeout
        configuration.waitsForConnectivity = false
        let session = URLSession(configuration: configuration, delegate: StaysOnAddress(), delegateQueue: nil)
        return { request in
            let (bytes, response) = try await session.bytes(for: request)
            guard let http = response as? HTTPURLResponse else { throw URLError(.badServerResponse) }
            var body = Data()
            var truncated = false
            for try await byte in bytes {
                guard body.count < ApiLimits.maxResponse else {
                    truncated = true
                    break
                }
                body.append(byte)
            }
            bytes.task.cancel()
            return ApiResponse(status: http.statusCode, contentType: http.value(forHTTPHeaderField: "Content-Type"), body: body, truncated: truncated)
        }
    }
}

/// Recusa todo redirecionamento: a resposta 3xx volta como está.
private final class StaysOnAddress: NSObject, URLSessionTaskDelegate, Sendable {
    func urlSession(
        _ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest
    ) async -> URLRequest? {
        nil
    }
}
