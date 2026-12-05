import Foundation
import OrbitaCore

/// O resultado de `claude -p --output-format json`, lido da saída padrão (fase 8). Vale o JSON, não
/// o código de saída: uma falha dentro da rodada (sem login, por exemplo) também sai como resultado.
/// Só os campos abaixo são lidos; o resto (custo estimado, sessão, estatísticas) é ignorado.
struct ClaudeCodeResult: Sendable, Equatable {
    var isError: Bool
    /// `success`, `error_max_turns`, `error_during_execution`…
    var subtype: String?
    /// A resposta em texto, ou a mensagem de erro do Claude Code.
    var text: String?
    /// O tipo do erro (`no_credential`, `usage_limit_reached`…). É um campo interno do Claude Code:
    /// um valor que esta versão não conhece vale como ausente, e a leitura cai no código e no texto.
    var apiError: String?
    var apiErrorStatus: Int?
    var apiErrorType: String?
    /// Quando o limite do plano volta (`api_error_params.rate_limit_info.resetsAt`).
    var resetsAt: Date?
    /// O consumo da chamada inteira, com as novas tentativas que o Claude Code fez sozinho.
    var usage: UsageTotals?
    /// Tokens de saída por modelo (`modelUsage`): diz qual modelo respondeu.
    var outputByModel: [String: Int]
    /// A saída estruturada, como JSON. `nil` quando não veio.
    var structuredOutput: Data?
}

extension ClaudeCodeResult {
    static let unreadable = ProviderError.invalidOutput("a resposta do Claude Code veio fora do formato esperado")
    static let offSchema = ProviderError.invalidOutput(
        "nenhuma das \(ClaudeCodeInvocation.maxTurns) respostas pelo Claude Code passou no schema"
    )

    /// Lê a saída padrão inteira. O que não for o JSON do resultado vira `unreadable`.
    init(stdout: Data) throws {
        guard let object = (try? JSONSerialization.jsonObject(with: stdout)) as? [String: Any] else {
            throw Self.unreadable
        }
        try self.init(object: object)
    }

    /// O objeto do resultado: a saída inteira em `json`, a última linha em `stream-json`.
    init(object: [String: Any]) throws {
        guard object["type"] as? String == "result" else { throw Self.unreadable }
        subtype = object["subtype"] as? String
        isError = (object["is_error"] as? Bool ?? false) || (subtype?.hasPrefix("error") ?? false)
        text = object["result"] as? String
        apiError = object["api_error"] as? String
        apiErrorStatus = object["api_error_status"] as? Int
        apiErrorType = object["api_error_type"] as? String
        let params = object["api_error_params"] as? [String: Any]
        resetsAt = Self.date((params?["rate_limit_info"] as? [String: Any])?["resetsAt"])
        if let usage = object["usage"] as? [String: Any] {
            let count = { (key: String) in usage[key] as? Int ?? 0 }
            self.usage = UsageTotals(
                calls: 1, inputTokens: count("input_tokens"), cacheReadTokens: count("cache_read_input_tokens"),
                cacheWriteTokens: count("cache_creation_input_tokens"), outputTokens: count("output_tokens")
            )
        }
        let models = object["modelUsage"] as? [String: Any] ?? [:]
        outputByModel = models.mapValues { (($0 as? [String: Any])?["outputTokens"] as? Int) ?? 0 }
        if let value = object["structured_output"], !(value is NSNull) {
            structuredOutput = try? JSONSerialization.data(withJSONObject: value, options: [.fragmentsAllowed])
        }
    }

    /// Segundos desde 1970, como o Claude Code manda; um número grande demais são milissegundos.
    private static func date(_ value: Any?) -> Date? {
        if let text = value as? String { return OrbitaJSON.parseDate(text) }
        guard let seconds = value as? Double, seconds > 0 else { return nil }
        return Date(timeIntervalSince1970: seconds > 100_000_000_000 ? seconds / 1_000 : seconds)
    }

    /// A resposta decodificada para `Output` pelo `OrbitaJSON.decode`, sem conserto. Um erro do
    /// resultado vira `ProviderError`; se a resposta chegou e gastou tokens mesmo assim, o consumo
    /// vai para `BilledUsage.current`, como no `AnthropicProvider`.
    func completion<Output: Decodable & Sendable>(
        model: String, latencyMs: Int, returning: Output.Type
    ) throws -> Completion<Output> {
        do {
            if let failure = failure(model: model) { throw failure }
            guard let structuredOutput else {
                throw ProviderError.invalidOutput("a resposta do Claude Code veio sem a saída estruturada")
            }
            let output: Output
            do {
                output = try OrbitaJSON.decode(Output.self, from: structuredOutput)
            } catch {
                throw ProviderError.invalidOutput(ProviderError.decodingDetail(error))
            }
            let usage = usage ?? UsageTotals()
            return Completion(
                output: output, model: answeringModel(requested: model),
                inputTokens: usage.inputTokens, outputTokens: usage.outputTokens, latencyMs: latencyMs,
                cacheReadTokens: usage.cacheReadTokens, cacheWriteTokens: usage.cacheWriteTokens
            )
        } catch {
            if let usage, usage.tokens > 0 { BilledUsage.current?.add(usage) }
            throw error
        }
    }

    /// O modelo que respondeu: o pedido, se o `modelUsage` o traz (ou vem vazio); senão o que mais
    /// escreveu.
    func answeringModel(requested: String) -> String {
        guard outputByModel[requested] == nil, !outputByModel.isEmpty else { return requested }
        return outputByModel.sorted { ($0.value, $1.key) > ($1.value, $0.key) }.first?.key ?? requested
    }

    /// O erro que o resultado diz, no vocabulário do Órbita; `nil` se a chamada deu certo. Vale o
    /// `api_error`; sem um que esta versão conheça, o código HTTP; sem código, o texto.
    func failure(model: String) -> ProviderError? {
        guard isError else { return nil }
        if let apiError, let known = Self.failure(apiError: apiError, model: model, resetsAt: resetsAt) {
            return known
        }
        if let status = apiErrorStatus {
            switch status {
            case 401: return .claudeCodeLoginExpired
            case 404 where (text ?? "").lowercased().contains("model"): return .modelNotInPlan(model)
            // Um 429 que não diz ser o plano também para: insistir só gasta o que sobrou.
            case 429: return .planExhausted(resetsAt: resetsAt)
            default: return .http(status: status, type: apiErrorType, message: detail)
            }
        }
        // Sem ferramentas, as rodadas só acabam com respostas que o schema recusou.
        if subtype == "error_max_turns" { return Self.offSchema }
        let lowered = (text ?? "").lowercased()
        if lowered.contains("not logged in") { return .claudeCodeSignedOut }
        if lowered.contains("oauth session expired") || lowered.contains("token has expired")
            || lowered.contains("token revoked") {
            return .claudeCodeLoginExpired
        }
        if lowered.contains("hit your limit") { return .planExhausted(resetsAt: resetsAt) }
        return .claudeCodeFailed(detail)
    }

    private static func failure(apiError: String, model: String, resetsAt: Date?) -> ProviderError? {
        switch apiError {
        case "no_credential": .claudeCodeSignedOut
        case "token_revoked", "stored_login_refused": .claudeCodeLoginExpired
        case "usage_limit_reached": .planExhausted(resetsAt: resetsAt)
        case "model_requires_usage_credits": .modelNotInPlan(model)
        case "claude_code_version_too_old": .claudeCodeOutdated
        case "max_output_tokens": .truncated
        case "safety_monitor_blocked": .refused(category: nil)
        case "connection_failed", "request_timeout", "stream_idle_timeout", "no_response", "network_edge_blocked":
            .network("o Claude Code não alcançou a Anthropic (\(apiError))")
        default: nil
        }
    }

    /// A mensagem do Claude Code para o erro, na primeira linha e com até 200 caracteres: é ela que
    /// o agente mostra.
    var detail: String {
        let line = (text ?? "").split(whereSeparator: \.isNewline).first
            .map { $0.trimmingCharacters(in: .whitespaces) } ?? ""
        let base = line.isEmpty ? (apiError ?? subtype ?? "sem detalhe") : line
        return base.count > 200 ? String(base.prefix(200)) + "…" : base
    }
}
