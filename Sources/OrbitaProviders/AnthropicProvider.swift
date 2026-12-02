import Foundation
import OrbitaCore

/// API Messages da Anthropic via `URLSession`, com saída estruturada por JSON Schema
/// (`output_config.format`). A chave vem do Keychain a cada chamada, por `apiKey`.
public struct AnthropicProvider: LLMProvider {
    public let id = ProviderID.anthropic

    static let endpoint = URL(string: "https://api.anthropic.com/v1/messages")!
    static let apiVersion = "2026-10-21"

    private let transport: any HTTPTransport
    private let apiKey: @Sendable () throws -> String?
    private let retry: RetryPolicy
    private let sleep: @Sendable (Duration) async throws -> Void

    public init(
        transport: any HTTPTransport = URLSessionTransport(),
        retry: RetryPolicy = RetryPolicy(),
        sleep: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) },
        apiKey: @escaping @Sendable () throws -> String?
    ) {
        self.transport = transport
        self.apiKey = apiKey
        self.retry = retry
        self.sleep = sleep
    }

    // MARK: Saída estruturada

    public func complete<Output: Decodable & Sendable>(
        _ request: CompletionRequest,
        returning: Output.Type
    ) async throws -> Completion<Output> {
        guard let schemaText = request.schema,
              let schema = try? JSONSerialization.jsonObject(with: Data(schemaText.utf8))
        else {
            throw ProviderError.invalidOutput("o pedido não tem um JSON Schema válido")
        }
        var body = baseBody(request)
        body["output_config"] = ["format": ["type": "json_schema", "schema": schema]]
        let urlRequest = try makeRequest(body: body)

        let clock = ContinuousClock()
        let started = clock.now
        let message = try await sendWithRetry(urlRequest)
        let elapsed = clock.now - started

        switch message.stopReason {
        case "refusal": throw ProviderError.refused(category: message.stopDetails?.category)
        case "max_tokens": throw ProviderError.truncated
        default: break
        }
        guard let text = message.content.first(where: { $0.type == "text" })?.text else {
            throw ProviderError.invalidOutput("a resposta veio sem bloco de texto")
        }
        let output: Output
        do {
            output = try OrbitaJSON.decode(Output.self, from: text)
        } catch {
            throw ProviderError.invalidOutput(Self.describe(error))
        }
        return Completion(
            output: output,
            model: message.model,
            inputTokens: message.usage.inputTokens,
            outputTokens: message.usage.outputTokens,
            latencyMs: Int(elapsed / .milliseconds(1))
        )
    }

    private func sendWithRetry(_ request: URLRequest) async throws -> MessageResponse {
        var attempt = 0
        while true {
            do {
                return try await sendOnce(request)
            } catch let failure as Failure {
                guard failure.error.isTransient, failure.mayRetry, attempt < retry.maxRetries else {
                    throw failure.error
                }
                try await sleep(retry.delay(forAttempt: attempt, retryAfter: failure.retryAfter))
                attempt += 1
            }
        }
    }

    private func sendOnce(_ request: URLRequest) async throws -> MessageResponse {
        let data: Data
        let response: HTTPURLResponse
        do {
            (data, response) = try await transport.send(request)
        } catch let error as CancellationError {
            throw error
        } catch let error as URLError where error.code == .cancelled {
            // A tarefa foi cancelada no meio do pedido: isso não é falha de rede.
            throw CancellationError()
        } catch {
            throw Failure(error: .network(error.localizedDescription))
        }
        guard response.statusCode == 200 else {
            throw Self.failure(status: response.statusCode, data: data, response: response)
        }
        do {
            return try JSONDecoder().decode(MessageResponse.self, from: data)
        } catch {
            throw Failure(error: .invalidOutput("resposta do provedor fora do formato esperado"))
        }
    }

    // MARK: Texto em pedaços

    public func stream(_ request: CompletionRequest) -> AsyncThrowingStream<String, any Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    var body = baseBody(request)
                    body["stream"] = true
                    let urlRequest = try makeRequest(body: body)
                    let (lines, response) = try await transport.lines(urlRequest)
                    guard response.statusCode == 200 else {
                        var collected = Data()
                        for try await line in lines { collected.append(Data(line.utf8)) }
                        throw Self.failure(status: response.statusCode, data: collected, response: response).error
                    }
                    for try await line in lines {
                        guard let payload = line.strippingPrefix("data:") else { continue }
                        let event = try JSONDecoder().decode(StreamEvent.self, from: Data(payload.utf8))
                        switch event.type {
                        case "content_block_delta":
                            if event.delta?.type == "text_delta", let text = event.delta?.text {
                                continuation.yield(text)
                            }
                        case "message_delta":
                            if event.delta?.stopReason == "refusal" { throw ProviderError.refused(category: nil) }
                        case "error":
                            throw ProviderError.http(
                                status: 0, type: event.error?.type,
                                message: event.error?.message ?? "erro durante o streaming"
                            )
                        default:
                            break
                        }
                    }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    // MARK: Pedido

    private func baseBody(_ request: CompletionRequest) -> [String: Any] {
        [
            "model": request.model,
            "max_tokens": request.maxTokens,
            "system": request.system,
            "messages": [["role": "user", "content": request.user]],
        ]
    }

    private func makeRequest(body: [String: Any]) throws -> URLRequest {
        guard let key = try apiKey()?.trimmingCharacters(in: .whitespacesAndNewlines), !key.isEmpty else {
            throw ProviderError.missingKey(.anthropic)
        }
        var request = URLRequest(url: Self.endpoint)
        request.httpMethod = "POST"
        request.timeoutInterval = 300
        request.setValue("application/json", forHTTPHeaderField: "content-type")
        request.setValue(key, forHTTPHeaderField: "x-api-key")
        request.setValue(Self.apiVersion, forHTTPHeaderField: "anthropic-version")
        request.httpBody = try JSONSerialization.data(withJSONObject: body, options: [.sortedKeys])
        return request
    }

    // MARK: Erros

    /// Erro de uma tentativa, com o que o servidor disse sobre tentar de novo.
    private struct Failure: Error {
        var error: ProviderError
        var retryAfter: Duration?
        var mayRetry = true
    }

    private static func failure(status: Int, data: Data, response: HTTPURLResponse) -> Failure {
        let envelope = try? JSONDecoder().decode(ErrorEnvelope.self, from: data)
        let retryAfter = response.value(forHTTPHeaderField: "retry-after")
            .flatMap(Double.init)
            .map { Duration.milliseconds(Int($0 * 1000)) }
        return Failure(
            error: .http(
                status: status,
                type: envelope?.error.type,
                message: envelope?.error.message ?? HTTPURLResponse.localizedString(forStatusCode: status)
            ),
            retryAfter: retryAfter,
            mayRetry: response.value(forHTTPHeaderField: "x-should-retry") != "false"
        )
    }

    private static func describe(_ error: any Error) -> String {
        switch error {
        case DecodingError.keyNotFound(let key, _):
            return "falta o campo “\(key.stringValue)”"
        case DecodingError.typeMismatch(_, let context), DecodingError.valueNotFound(_, let context),
             DecodingError.dataCorrupted(let context):
            let path = context.codingPath.map(\.stringValue).joined(separator: ".")
            return path.isEmpty ? context.debugDescription : "\(path): \(context.debugDescription)"
        default:
            return error.localizedDescription
        }
    }
}

// MARK: Formato da API

private struct MessageResponse: Decodable {
    struct Block: Decodable {
        let type: String
        let text: String?
    }
    struct Usage: Decodable {
        let inputTokens: Int
        let outputTokens: Int
        enum CodingKeys: String, CodingKey {
            case inputTokens = "input_tokens"
            case outputTokens = "output_tokens"
        }
    }
    struct StopDetails: Decodable {
        let category: String?
    }

    let model: String
    let content: [Block]
    let stopReason: String?
    let stopDetails: StopDetails?
    let usage: Usage

    enum CodingKeys: String, CodingKey {
        case model, content, usage
        case stopReason = "stop_reason"
        case stopDetails = "stop_details"
    }
}

private struct ErrorEnvelope: Decodable {
    struct Body: Decodable {
        let type: String?
        let message: String
    }
    let error: Body
}

private struct StreamEvent: Decodable {
    struct Delta: Decodable {
        let type: String?
        let text: String?
        let stopReason: String?
        enum CodingKeys: String, CodingKey {
            case type, text
            case stopReason = "stop_reason"
        }
    }
    let type: String
    let delta: Delta?
    let error: ErrorEnvelope.Body?
}

private extension String {
    func strippingPrefix(_ prefix: String) -> String? {
        hasPrefix(prefix) ? String(dropFirst(prefix.count)).trimmingCharacters(in: .whitespaces) : nil
    }
}
