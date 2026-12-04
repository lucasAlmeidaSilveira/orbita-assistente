import Foundation
import Testing
import OrbitaCore
@testable import OrbitaProviders

/// O schema da etapa 0.
private struct Answer: Decodable, Sendable, Equatable {
    let resposta: String
    let viu_graphify: Bool
}

/// Outro formato, para a saída que não segue o schema.
private struct Other: Decodable, Sendable, Equatable {
    let ok: Bool
}

private let haiku = "claude-haiku-5-5"

private func result(_ text: String) throws -> ClaudeCodeResult {
    try ClaudeCodeResult(stdout: Data(text.utf8))
}

private func result(_ data: Data) throws -> ClaudeCodeResult {
    try ClaudeCodeResult(stdout: data)
}

/// Roda a leitura com um coletor de consumo ligado, como o `MeteredProvider` faz.
private func billed<Output: Decodable & Sendable>(
    _ result: ClaudeCodeResult, model: String = haiku, as type: Output.Type
) -> (Result<Completion<Output>, any Error>, UsageTotals) {
    let collector = BilledUsage()
    let outcome = BilledUsage.$current.withValue(collector) {
        Result { try result.completion(model: model, latencyMs: 3_900, returning: type) }
    }
    return (outcome, collector.totals)
}

/// O resultado do `claude -p` (fase 8, etapa 2), com as respostas reais da etapa 0.
@Suite("Acesso pelo Claude Code · o resultado")
struct ClaudeCodeResultTests {
    @Test("Sucesso: a saída estruturada passa pelo OrbitaJSON e os tokens vão para a Completion")
    func success() throws {
        let (outcome, charged) = billed(try result(ClaudeCodeFixtures.success), as: Answer.self)
        let completion = try outcome.get()
        #expect(completion.output == Answer(resposta: "ok", viu_graphify: false))
        #expect(completion.model == haiku)
        #expect(completion.inputTokens == 2)
        #expect(completion.cacheWriteTokens == 376)
        #expect(completion.cacheReadTokens == 896)
        #expect(completion.outputTokens == 194)
        #expect(completion.latencyMs == 3_900)
        // A resposta que deu certo traz o consumo nela mesma.
        #expect(charged == UsageTotals())
    }

    @Test("O custo que o Claude Code estima não entra em nada")
    func costIgnored() throws {
        let original = try result(ClaudeCodeFixtures.success)
        let otherCost = try result(try ClaudeCodeFixtures.success(replacing: ["total_cost_usd": 999.0]))
        #expect(original == otherCost)
        let completion = try otherCost.completion(model: haiku, latencyMs: 1, returning: Answer.self)
        #expect(completion.promptTokens == 2 + 376 + 896 && completion.outputTokens == 194)
    }

    @Test("Saída fora do schema vira invalidOutput, sem conserto, e o consumo vai para o orçamento")
    func outOfSchema() throws {
        let (outcome, charged) = billed(try result(ClaudeCodeFixtures.success), as: Other.self)
        #expect(throws: ProviderError.invalidOutput("falta o campo “ok”")) { try outcome.get() }
        #expect(charged == UsageTotals(calls: 1, inputTokens: 2, cacheReadTokens: 896, cacheWriteTokens: 376, outputTokens: 194))
    }

    @Test("Resposta sem structured_output (numa recusa, por exemplo) é erro, e o consumo vai para o orçamento")
    func missingStructuredOutput() throws {
        for value: Any? in [nil, NSNull()] {
            let data = try ClaudeCodeFixtures.success(replacing: [
                "structured_output": value, "result": "Não posso ajudar com isso.",
            ])
            let (outcome, charged) = billed(try result(data), as: Answer.self)
            #expect(throws: ProviderError.invalidOutput("a resposta do Claude Code veio sem a saída estruturada")) {
                try outcome.get()
            }
            #expect(charged.tokens == 2 + 376 + 896 + 194)
            // O texto do modelo não vai para o erro: ele pode repetir a mensagem.
            if case .failure(let error) = outcome {
                #expect(!error.localizedDescription.contains("Não posso ajudar"))
            }
        }
    }

    @Test("Cada erro do Claude Code vira o erro certo, e só rede e 5xx são transitórios")
    func errorTable() throws {
        let reset = Date(timeIntervalSince1970: ClaudeCodeFixtures.resetsAt)
        let fable = "claude-fable-5-2"
        let cases: [(String, Data, ProviderError)] = [
            ("sem login (real)", Data(ClaudeCodeFixtures.signedOut.utf8), .claudeCodeSignedOut),
            ("modelo inexistente (real)", Data(ClaudeCodeFixtures.modelNotFound.utf8), .modelNotInPlan(fable)),
            ("teto de saída (real)", Data(ClaudeCodeFixtures.outputCap.utf8), .truncated),
            ("plano esgotado", try ClaudeCodeFixtures.failure(
                apiError: "usage_limit_reached", status: 429, type: "rate_limit_error",
                text: "You've hit your limit · resets 3pm", resetsAt: ClaudeCodeFixtures.resetsAt
            ), .planExhausted(resetsAt: reset)),
            ("plano esgotado, hora em milissegundos", try ClaudeCodeFixtures.failure(
                apiError: "usage_limit_reached", text: "You've hit your limit", resetsAt: ClaudeCodeFixtures.resetsAt * 1_000
            ), .planExhausted(resetsAt: reset)),
            ("plano esgotado, hora em ISO 8601", try ClaudeCodeFixtures.failure(
                apiError: "usage_limit_reached", text: "You've hit your limit", resetsAt: "2026-12-04T18:00:00Z"
            ), .planExhausted(resetsAt: reset)),
            ("plano esgotado sem hora", try ClaudeCodeFixtures.failure(
                apiError: "usage_limit_reached", text: "You've hit your limit"
            ), .planExhausted(resetsAt: nil)),
            ("plano esgotado só pelo texto", try ClaudeCodeFixtures.failure(
                apiError: nil, text: "You've hit your limit · resets 3pm"
            ), .planExhausted(resetsAt: nil)),
            ("429 que não diz ser o plano", try ClaudeCodeFixtures.failure(
                apiError: nil, status: 429, type: "rate_limit_error", text: "API Error: 429 rate limited"
            ), .planExhausted(resetsAt: nil)),
            ("login revogado", try ClaudeCodeFixtures.failure(
                apiError: "token_revoked", status: 401, text: "OAuth token revoked · Please run /login"
            ), .claudeCodeLoginExpired),
            ("login guardado recusado", try ClaudeCodeFixtures.failure(
                apiError: "stored_login_refused", text: "Stored login refused · Please run /login"
            ), .claudeCodeLoginExpired),
            ("401 sem tipo", try ClaudeCodeFixtures.failure(
                apiError: nil, status: 401, type: "authentication_error", text: "API Error: 401 invalid credentials"
            ), .claudeCodeLoginExpired),
            ("sessão vencida só pelo texto", try ClaudeCodeFixtures.failure(
                apiError: nil, text: "OAuth session expired · Please run /login"
            ), .claudeCodeLoginExpired),
            ("sem login só pelo texto", try ClaudeCodeFixtures.failure(
                apiError: nil, text: "Not logged in · Please run /login"
            ), .claudeCodeSignedOut),
            ("modelo fora do plano", try ClaudeCodeFixtures.failure(
                apiError: "model_requires_usage_credits", status: 400, text: "This model requires usage credits."
            ), .modelNotInPlan(fable)),
            ("versão velha", try ClaudeCodeFixtures.failure(
                apiError: "claude_code_version_too_old", text: "Claude Code is out of date."
            ), .claudeCodeOutdated),
            ("bloqueio de segurança", try ClaudeCodeFixtures.failure(
                apiError: "safety_monitor_blocked", text: "Blocked."
            ), .refused(category: nil)),
            ("sobrecarga 529", try ClaudeCodeFixtures.failure(
                apiError: nil, status: 529, type: "overloaded_error", text: "API Error: Repeated 529 Overloaded errors"
            ), .http(status: 529, type: "overloaded_error", message: "API Error: Repeated 529 Overloaded errors")),
            ("erro 500", try ClaudeCodeFixtures.failure(
                apiError: nil, status: 500, type: "api_error", text: "API Error: 500 Internal server error"
            ), .http(status: 500, type: "api_error", message: "API Error: 500 Internal server error")),
            ("pedido recusado 400", try ClaudeCodeFixtures.failure(
                apiError: "prompt_too_long", status: 400, type: "invalid_request_error", text: "Prompt is too long"
            ), .http(status: 400, type: "invalid_request_error", message: "Prompt is too long")),
            ("tipo desconhecido sem código", try ClaudeCodeFixtures.failure(
                apiError: "empty_completion", text: "API Error: empty response"
            ), .claudeCodeFailed("API Error: empty response")),
            ("rodadas esgotadas: o schema recusou todas as respostas", try ClaudeCodeFixtures.failure(
                apiError: nil, text: nil, subtype: "error_max_turns"
            ), .invalidOutput("nenhuma das 3 respostas pelo Claude Code passou no schema")),
        ]
        for network in ["connection_failed", "request_timeout", "stream_idle_timeout", "no_response", "network_edge_blocked"] {
            let data = try ClaudeCodeFixtures.failure(apiError: network, text: "API Error: Connection error.")
            let error = try #require(try result(data).failure(model: fable))
            #expect(error == .network("o Claude Code não alcançou a Anthropic (\(network))"))
            #expect(error.isTransient)
        }
        for (name, data, expected) in cases {
            let read = try result(data)
            #expect(read.failure(model: fable) == expected, "\(name)")
            #expect(throws: expected, "\(name)") {
                try read.completion(model: fable, latencyMs: 0, returning: Answer.self)
            }
            let transient: Bool = if case .http(let status, _, _) = expected { status >= 500 } else { false }
            #expect(expected.isTransient == transient, "\(name)")
        }
    }

    @Test("O consumo de uma resposta que terminou em erro chega ao orçamento; o erro sem consumo não conta chamada")
    func billedOnError() throws {
        let (capped, charged) = billed(try result(ClaudeCodeFixtures.outputCap), as: Answer.self)
        #expect(throws: ProviderError.truncated) { try capped.get() }
        // As quatro tentativas que o Claude Code fez sozinho, somadas.
        #expect(charged == UsageTotals(calls: 1, inputTokens: 8, cacheReadTokens: 2_907, cacheWriteTokens: 2_649, outputTokens: 256))

        let (signedOut, nothing) = billed(try result(ClaudeCodeFixtures.signedOut), as: Answer.self)
        #expect(throws: ProviderError.claudeCodeSignedOut) { try signedOut.get() }
        #expect(nothing == UsageTotals())
    }

    @Test("O que não é o JSON do resultado vira invalidOutput")
    func unreadable() {
        let outputs = [
            "", "Error: unknown option '--safe-mode'", "{}", #"{"type":"system","subtype":"init"}"#, "[1, 2]",
            "aviso\n" + ClaudeCodeFixtures.success,
        ]
        for output in outputs {
            #expect(throws: ClaudeCodeResult.unreadable, "\(output.prefix(30))") { try result(output) }
        }
        #expect(ClaudeCodeResult.unreadable == .invalidOutput("a resposta do Claude Code veio fora do formato esperado"))
    }

    @Test("O modelo que respondeu sai do modelUsage")
    func answeringModel() throws {
        let read = try result(ClaudeCodeFixtures.success)
        #expect(read.answeringModel(requested: haiku) == haiku)
        #expect(read.answeringModel(requested: "claude-sonnet-5-5") == haiku)
        var other = read
        other.outputByModel = [:]
        #expect(other.answeringModel(requested: "claude-sonnet-5-5") == "claude-sonnet-5-5")
        other.outputByModel = ["claude-haiku-5-5": 10, "claude-sonnet-5-5": 300]
        #expect(other.answeringModel(requested: "claude-fable-5-2") == "claude-sonnet-5-5")
    }

    @Test("A mensagem do erro é a primeira linha, com até 200 caracteres")
    func detail() throws {
        let long = String(repeating: "a", count: 300)
        #expect(try result(try ClaudeCodeFixtures.failure(apiError: "x", text: long)).detail == String(repeating: "a", count: 200) + "…")
        #expect(try result(try ClaudeCodeFixtures.failure(apiError: "x", text: "primeira\nsegunda")).detail == "primeira")
        #expect(try result(try ClaudeCodeFixtures.failure(apiError: "x", text: nil)).detail == "x")
    }
}
