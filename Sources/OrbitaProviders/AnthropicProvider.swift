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
        var config = body["output_config"] as? [String: Any] ?? [:]
        config["format"] = ["type": "json_schema", "schema": schema]
        body["output_config"] = config
        let urlRequest = try makeRequest(body: body)

        let clock = ContinuousClock()
        let started = clock.now
        let message = try Self.decodeMessage(try await sendWithRetry(urlRequest))
        let elapsed = clock.now - started

        let output: Output
        do {
            switch message.stopReason {
            case "refusal": throw ProviderError.refused(category: message.stopDetails?.category)
            case "max_tokens": throw ProviderError.truncated
            default: break
            }
            guard let text = message.content.first(where: { $0.type == "text" })?.text else {
                throw ProviderError.invalidOutput("a resposta veio sem bloco de texto")
            }
            do {
                output = try OrbitaJSON.decode(Output.self, from: text)
            } catch {
                throw ProviderError.invalidOutput(Self.describe(error))
            }
        } catch {
            // A resposta chegou e foi cobrada, mesmo sem servir: quem mede o orçamento fica sabendo.
            BilledUsage.current?.add(UsageTotals(
                calls: 1, inputTokens: message.usage.inputTokens,
                cacheReadTokens: message.usage.cacheReadTokens ?? 0,
                cacheWriteTokens: message.usage.cacheWriteTokens ?? 0, outputTokens: message.usage.outputTokens
            ))
            throw error
        }
        return Completion(
            output: output,
            model: message.model,
            inputTokens: message.usage.inputTokens,
            outputTokens: message.usage.outputTokens,
            latencyMs: Int(elapsed / .milliseconds(1)),
            cacheReadTokens: message.usage.cacheReadTokens ?? 0,
            cacheWriteTokens: message.usage.cacheWriteTokens ?? 0
        )
    }

    private static func decodeMessage(_ data: Data) throws -> MessageResponse {
        do {
            return try JSONDecoder().decode(MessageResponse.self, from: data)
        } catch {
            throw ProviderError.invalidOutput("resposta do provedor fora do formato esperado")
        }
    }

    private func sendWithRetry(_ request: URLRequest) async throws -> Data {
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

    private func sendOnce(_ request: URLRequest) async throws -> Data {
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
        return data
    }

    // MARK: Busca na web

    /// Quantas vezes um turno pausado pelo servidor (`pause_turn`) é retomado.
    static let maxContinuations = 3

    /// Ferramenta de busca do servidor, chamada direto pelo modelo (sem o filtro dinâmico, que
    /// traria blocos de execução de código). A resposta é lida bloco a bloco, sem saída estruturada:
    /// a API não aceita citações junto com ela, e a busca sempre cita.
    /// A ferramenta de busca do modelo. `web_search_20260209` (com o filtro dinâmico desligado por
    /// `allowed_callers`) só existe em Fable, Opus e Sonnet; o Haiku usa a versão básica, que busca
    /// do mesmo jeito sem o filtro.
    static func webSearchTool(for request: WebSearchRequest) -> [String: Any] {
        var tool: [String: Any] = [
            "name": "web_search", "max_uses": request.maxUses, "allowed_domains": request.allowedDomains,
        ]
        if request.model.contains("haiku") {
            tool["type"] = "web_search_20250305"
        } else {
            tool["type"] = "web_search_20260209"
            tool["allowed_callers"] = ["direct"]
        }
        return tool
    }

    public func searchWeb(_ request: WebSearchRequest) async throws -> WebSearchResult {
        var messages: [[String: Any]] = [["role": "user", "content": request.user]]
        var hits: [WebSearchResult.Hit] = []
        var citations: [WebSearchResult.Citation] = []
        var text = ""
        var errors: [String] = []
        var inputTokens = 0
        var outputTokens = 0
        for _ in 0...Self.maxContinuations {
            var body: [String: Any] = [
                "model": request.model,
                "max_tokens": request.maxTokens,
                "system": request.system,
                "messages": messages,
                "tools": [Self.webSearchTool(for: request)],
            ]
            if let effort = request.effort { body["output_config"] = ["effort": effort.rawValue] }
            let data = try await sendWithRetry(try makeRequest(body: body))
            guard let message = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let content = message["content"] as? [[String: Any]]
            else {
                throw ProviderError.invalidOutput("resposta do provedor fora do formato esperado")
            }
            Self.collect(content, hits: &hits, citations: &citations, text: &text, errors: &errors)
            if let usage = message["usage"] as? [String: Any] {
                // Cada retomada é uma chamada cobrada. O prompt inteiro conta, venha do cache ou não.
                inputTokens += ["input_tokens", "cache_read_input_tokens", "cache_creation_input_tokens"]
                    .reduce(0) { $0 + (usage[$1] as? Int ?? 0) }
                outputTokens += usage["output_tokens"] as? Int ?? 0
            }
            switch message["stop_reason"] as? String {
            case "refusal":
                // As chamadas até aqui foram cobradas, inclusive a que recusou.
                BilledUsage.current?.add(UsageTotals(calls: 1, inputTokens: inputTokens, outputTokens: outputTokens))
                throw ProviderError.refused(category: (message["stop_details"] as? [String: Any])?["category"] as? String)
            case "pause_turn":
                // O servidor continua de onde parou com a mensagem pausada devolvida sem mudança.
                messages.append(["role": "assistant", "content": content])
                continue
            default:
                break
            }
            break
        }
        return WebSearchResult(
            hits: hits, citations: citations, text: text,
            failure: hits.isEmpty ? errors.first : nil,
            inputTokens: inputTokens, outputTokens: outputTokens
        )
    }

    private static func collect(
        _ content: [[String: Any]], hits: inout [WebSearchResult.Hit], citations: inout [WebSearchResult.Citation],
        text: inout String, errors: inout [String]
    ) {
        for block in content {
            switch block["type"] as? String {
            case "web_search_tool_result":
                if let results = block["content"] as? [[String: Any]] {
                    for result in results where result["type"] as? String == "web_search_result" {
                        guard let link = (result["url"] as? String).flatMap(URL.init(string:)) else { continue }
                        if !hits.contains(where: { $0.url == link }) {
                            hits.append(.init(url: link, title: result["title"] as? String ?? ""))
                        }
                    }
                } else if let failure = block["content"] as? [String: Any], let code = failure["error_code"] as? String {
                    // Erro da busca vem dentro de uma resposta 200.
                    errors.append(code)
                }
            case "text":
                text += block["text"] as? String ?? ""
                for citation in block["citations"] as? [[String: Any]] ?? []
                where citation["type"] as? String == "web_search_result_location" {
                    guard let link = (citation["url"] as? String).flatMap(URL.init(string:)) else { continue }
                    citations.append(.init(
                        url: link, title: citation["title"] as? String ?? "",
                        text: citation["cited_text"] as? String ?? ""
                    ))
                }
            default:
                break
            }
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
        var body: [String: Any] = [
            "model": request.model,
            "max_tokens": request.maxTokens,
            "messages": [["role": "user", "content": request.user]],
        ]
        if request.cachesSystem {
            // A marca fecha o trecho que se repete. O que vem depois dela (a condição da
            // trajetória) muda de pedido para pedido e fica fora do cache.
            var blocks: [[String: Any]] = [
                ["type": "text", "text": request.system, "cache_control": ["type": "ephemeral"]],
            ]
            if let suffix = request.systemSuffix, !suffix.isEmpty {
                blocks.append(["type": "text", "text": suffix])
            }
            body["system"] = blocks
        } else {
            body["system"] = request.fullSystem
        }
        if let effort = request.effort { body["output_config"] = ["effort": effort.rawValue] }
        return body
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
        /// Só o que não passou pelo cache: o prompt inteiro é a soma dos três campos de entrada.
        let inputTokens: Int
        let outputTokens: Int
        let cacheReadTokens: Int?
        let cacheWriteTokens: Int?
        enum CodingKeys: String, CodingKey {
            case inputTokens = "input_tokens"
            case outputTokens = "output_tokens"
            case cacheReadTokens = "cache_read_input_tokens"
            case cacheWriteTokens = "cache_creation_input_tokens"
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
