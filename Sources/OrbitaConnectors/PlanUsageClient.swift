import Foundation
import OrbitaCore

// Leitura do uso do plano (fase 7). Veio do Orbita antigo (`../orbita`, commit 88f558e, licença
// MIT em `LICENSES/orbita-MIT.txt`): `AnthropicUsageClient`. Um GET por leitura; nada é gravado.

/// Lê os limites da conta no mesmo endereço que o `/usage` do Claude Code usa. O endereço não é
/// documentado: uma resposta que mudou vira `invalidResponse`, nunca uma queda.
public struct PlanUsageClient: Sendable {
    /// Manda um pedido e devolve a resposta. No Helper, uma `URLSession` efêmera
    /// (`ephemeralSend()`); nos testes, uma resposta pronta.
    public typealias Send = @Sendable (URLRequest) async throws -> (Data, HTTPURLResponse)

    public struct Configuration: Sendable {
        public var endpoint: URL
        public var userAgent: String
        public var oauthBeta: String

        public init(
            endpoint: URL = URL(string: "https://api.anthropic.com/api/oauth/usage")!,
            userAgent: String,
            oauthBeta: String = "oauth-2025-04-20"
        ) {
            self.endpoint = endpoint
            self.userAgent = userAgent
            self.oauthBeta = oauthBeta
        }
    }

    private let credentials: any ClaudeCodeCredentialReading
    private let configuration: Configuration
    private let send: Send
    private let now: @Sendable () -> Date

    public init(
        credentials: any ClaudeCodeCredentialReading,
        configuration: Configuration,
        send: @escaping Send,
        now: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.credentials = credentials
        self.configuration = configuration
        self.send = send
        self.now = now
    }

    /// Lê o login, pede o uso e devolve a leitura. O token só existe dentro desta chamada.
    public func fetch() async throws(PlanUsageError) -> PlanUsage {
        let credential = try await credentials.read()
        // Token vencido seria recusado com certeza: o pedido nem sai do Mac.
        guard !credential.isExpired(at: now()) else { throw .sessionExpired }

        var request = URLRequest(url: configuration.endpoint)
        request.httpMethod = "GET"
        request.setValue("Bearer \(credential.accessToken)", forHTTPHeaderField: "Authorization")
        request.setValue(configuration.oauthBeta, forHTTPHeaderField: "anthropic-beta")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue(configuration.userAgent, forHTTPHeaderField: "User-Agent")

        let data: Data
        let response: HTTPURLResponse
        do {
            (data, response) = try await send(request)
        } catch {
            throw .network
        }

        switch response.statusCode {
        case 200:
            break
        case 401:
            throw .sessionExpired
        case 403:
            throw .unauthorized
        case 429:
            let retryAfter = response.value(forHTTPHeaderField: "Retry-After").flatMap(TimeInterval.init)
            throw .rateLimited(retryAfter: retryAfter)
        default:
            throw .server(status: response.statusCode)
        }

        do {
            return PlanUsage(response: try PlanUsageResponse.decode(data), plan: credential.plan, fetchedAt: now())
        } catch {
            throw .invalidResponse
        }
    }

    /// `URLSession` efêmera: sem cookies, sem cache e sem credencial guardada; até 20 s pelo pedido
    /// inteiro (`PlanUsageTimeouts.request`). Não segue redirecionamento: o token só vai ao
    /// endereço do uso.
    public static func ephemeralSend() -> Send {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpCookieStorage = nil
        configuration.httpShouldSetCookies = false
        configuration.urlCache = nil
        configuration.urlCredentialStorage = nil
        configuration.timeoutIntervalForRequest = PlanUsageTimeouts.request
        configuration.timeoutIntervalForResource = PlanUsageTimeouts.request
        configuration.waitsForConnectivity = false
        let session = URLSession(configuration: configuration, delegate: RefusesRedirects(), delegateQueue: nil)
        return { request in
            let (data, response) = try await session.data(for: request)
            guard let http = response as? HTTPURLResponse else { throw URLError(.badServerResponse) }
            return (data, http)
        }
    }

    /// `Orbita/<versão> (macOS)`. Sem acento, porque cabeçalho HTTP é ASCII, e sem nada que
    /// identifique quem usa.
    public static func userAgent(version: String) -> String {
        let safe = version.unicodeScalars.allSatisfy { $0.isASCII && !CharacterSet.whitespacesAndNewlines.contains($0) } && !version.isEmpty
        return "Orbita/\(safe ? version : "dev") (macOS)"
    }
}

/// Recusa todo redirecionamento: a resposta 3xx volta como está (e vira `server`), e o pedido com
/// o token nunca sai para outro endereço.
final class RefusesRedirects: NSObject, URLSessionTaskDelegate, Sendable {
    func urlSession(
        _ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest
    ) async -> URLRequest? {
        nil
    }
}

/// Quem lê o uso do plano. No Helper, o `PlanUsageClient`; nos testes, uma leitura de mentira.
public protocol PlanUsageFetching: Sendable {
    func fetch() async throws(PlanUsageError) -> PlanUsage
}

extension PlanUsageClient: PlanUsageFetching {}
