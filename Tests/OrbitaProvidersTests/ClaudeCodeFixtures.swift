import Foundation
import Testing

/// Resultados de `claude -p --output-format json` (fase 8). Os quatro primeiros são os da etapa 0
/// (Claude Code 2.1.336, 04/12/2026), inteiros, com os ids de sessão trocados por zeros. Os outros
/// erros não dá para provocar sem estragar o uso do plano: `failure` monta cada um sobre o resultado
/// real de "sem login", trocando só o tipo (`api_error`, os valores que o binário declara), o código,
/// o texto e o consumo.
enum ClaudeCodeFixtures {
    /// Sucesso, saída 0. Pedido no Haiku com o schema `{resposta, viu_graphify}`.
    static let success = #"""
    {"duration_api_ms":3471,"stop_reason":"tool_use","session_id":"00000000-0000-4000-8000-000000000000","total_cost_usd":0.00018135999999999998,"usage":{"input_tokens":2,"cache_creation_input_tokens":376,"cache_read_input_tokens":896,"output_tokens":194,"output_tokens_details":{"thinking_tokens":113},"server_tool_use":{"web_search_requests":0,"web_fetch_requests":0},"service_tier":"standard","cache_creation":{"ephemeral_1h_input_tokens":376,"ephemeral_5m_input_tokens":0},"inference_geo":"global","iterations":[{"input_tokens":2,"output_tokens":194,"cache_read_input_tokens":896,"cache_creation_input_tokens":376,"cache_creation":{"ephemeral_5m_input_tokens":0,"ephemeral_1h_input_tokens":376},"type":"message"}],"speed":"standard","fallback_credit":null},"modelUsage":{"claude-haiku-5-5":{"inputTokens":2,"outputTokens":194,"cacheReadInputTokens":896,"cacheCreationInputTokens":376,"webSearchRequests":0,"costUSD":0.00018135999999999998,"contextWindow":1000000,"maxOutputTokens":128000,"thinkingTokens":113,"cacheCreationEphemeral5mInputTokens":0,"cacheCreationEphemeral1hInputTokens":376,"canonicalModel":"claude-haiku-5-5","provider":"firstParty","costBasis":"list"}},"permission_denials":[],"terminal_reason":"completed","fast_mode_state":"off","fast_mode_disabled_reason":"sdk_opt_in_required","subagent_stats":{"spawned":0,"requested":{"background":0,"foreground":0,"unset":0},"started_in_background":0,"max_depth":0,"spawned_by_subagents":0,"completed":0,"failed":0,"killed":{"parent":0,"user":0,"system":0},"refused":{"depth_limit":0,"concurrency_limit":0,"budget":0},"by_type":{}},"safety_stops":0,"is_error":false,"num_turns":2,"subtype":"success","api_error_status":null,"result":"{\"resposta\":\"ok\",\"viu_graphify\":false}","structured_output":{"resposta":"ok","viu_graphify":false},"ttft_ms":3535,"type":"result","duration_ms":3717,"uuid":"00000000-0000-4000-8000-000000000000","ttft_stream_ms":2979,"time_to_request_ms":246,"first_content_frame_ms":2979,"queued_turn_count":0,"result_index":0,"credential_expires_at":"2026-12-21T18:18:32.825Z"}
    """#

    /// Sem login, saída 1 (com um `CLAUDE_CONFIG_DIR` vazio). O `subtype` continua `success`.
    static let signedOut = #"""
    {"duration_api_ms":0,"stop_reason":"stop_sequence","session_id":"00000000-0000-4000-8000-000000000000","total_cost_usd":0,"usage":{"output_tokens_details":{"thinking_tokens":0},"input_tokens":0,"cache_creation_input_tokens":0,"cache_read_input_tokens":0,"output_tokens":0,"server_tool_use":{"web_search_requests":0,"web_fetch_requests":0},"service_tier":"standard","cache_creation":{"ephemeral_1h_input_tokens":0,"ephemeral_5m_input_tokens":0},"inference_geo":"","iterations":[],"speed":"standard","fallback_credit":null},"modelUsage":{},"permission_denials":[],"terminal_reason":"api_error","fast_mode_state":"off","fast_mode_disabled_reason":"sdk_opt_in_required","subagent_stats":{"spawned":0,"requested":{"background":0,"foreground":0,"unset":0},"started_in_background":0,"max_depth":0,"spawned_by_subagents":0,"completed":0,"failed":0,"killed":{"parent":0,"user":0,"system":0},"refused":{"depth_limit":0,"concurrency_limit":0,"budget":0},"by_type":{}},"safety_stops":0,"is_error":true,"num_turns":1,"subtype":"success","api_error_status":null,"api_error":"no_credential","result":"Not logged in · Please run /login","type":"result","duration_ms":46,"uuid":"00000000-0000-4000-8000-000000000000","queued_turn_count":0,"result_index":0}
    """#

    /// Modelo que não existe, saída 1 (no stderr: `[claude-code:unrecognized_model]`).
    static let modelNotFound = #"""
    {"duration_api_ms":0,"stop_reason":"stop_sequence","session_id":"00000000-0000-4000-8000-000000000000","total_cost_usd":0,"usage":{"output_tokens_details":{"thinking_tokens":0},"input_tokens":0,"cache_creation_input_tokens":0,"cache_read_input_tokens":0,"output_tokens":0,"server_tool_use":{"web_search_requests":0,"web_fetch_requests":0},"service_tier":"standard","cache_creation":{"ephemeral_1h_input_tokens":0,"ephemeral_5m_input_tokens":0},"inference_geo":"","iterations":[],"speed":"standard","fallback_credit":null},"modelUsage":{},"permission_denials":[],"terminal_reason":"api_error","fast_mode_state":"off","fast_mode_disabled_reason":"sdk_opt_in_required","subagent_stats":{"spawned":0,"requested":{"background":0,"foreground":0,"unset":0},"started_in_background":0,"max_depth":0,"spawned_by_subagents":0,"completed":0,"failed":0,"killed":{"parent":0,"user":0,"system":0},"refused":{"depth_limit":0,"concurrency_limit":0,"budget":0},"by_type":{}},"safety_stops":0,"is_error":true,"num_turns":1,"subtype":"success","api_error_status":404,"api_error_type":"not_found_error","result":"There's an issue with the selected model (claude-modelo-inexistente-9). It may not exist or you may not have access to it. Run --model to pick a different model.","type":"result","duration_ms":784,"uuid":"00000000-0000-4000-8000-000000000000","queued_turn_count":0,"result_index":0,"credential_expires_at":"2026-12-21T18:18:32.825Z"}
    """#

    /// Teto de saída (`CLAUDE_CODE_MAX_OUTPUT_TOKENS=64`), saída 1. O Claude Code tentou 4 vezes antes
    /// de desistir, e o `usage` soma as quatro.
    static let outputCap = #"""
    {"duration_api_ms":6542,"stop_reason":"stop_sequence","session_id":"00000000-0000-4000-8000-000000000000","total_cost_usd":0.00068767,"usage":{"input_tokens":8,"cache_creation_input_tokens":2649,"cache_read_input_tokens":2907,"output_tokens":256,"output_tokens_details":{"thinking_tokens":256},"server_tool_use":{"web_search_requests":0,"web_fetch_requests":0},"service_tier":"standard","cache_creation":{"ephemeral_1h_input_tokens":2649,"ephemeral_5m_input_tokens":0},"inference_geo":"global","iterations":[{"input_tokens":2,"output_tokens":64,"cache_read_input_tokens":545,"cache_creation_input_tokens":961,"cache_creation":{"ephemeral_5m_input_tokens":0,"ephemeral_1h_input_tokens":961},"type":"message"}],"speed":"standard","fallback_credit":null},"modelUsage":{"claude-haiku-5-5":{"inputTokens":8,"outputTokens":256,"cacheReadInputTokens":2907,"cacheCreationInputTokens":2649,"webSearchRequests":0,"costUSD":0.00068767,"contextWindow":1000000,"maxOutputTokens":128000,"thinkingTokens":256,"cacheCreationEphemeral5mInputTokens":0,"cacheCreationEphemeral1hInputTokens":2649,"canonicalModel":"claude-haiku-5-5","provider":"firstParty","costBasis":"list"}},"permission_denials":[],"terminal_reason":"api_error","fast_mode_state":"off","fast_mode_disabled_reason":"sdk_opt_in_required","subagent_stats":{"spawned":0,"requested":{"background":0,"foreground":0,"unset":0},"started_in_background":0,"max_depth":0,"spawned_by_subagents":0,"completed":0,"failed":0,"killed":{"parent":0,"user":0,"system":0},"refused":{"depth_limit":0,"concurrency_limit":0,"budget":0},"by_type":{}},"safety_stops":0,"is_error":true,"num_turns":4,"subtype":"success","api_error_status":null,"api_error":"max_output_tokens","result":"API Error: Claude's response exceeded the 64 output token maximum. To configure this behavior, set the CLAUDE_CODE_MAX_OUTPUT_TOKENS environment variable.","type":"result","duration_ms":6903,"uuid":"00000000-0000-4000-8000-000000000000","queued_turn_count":0,"result_index":0,"credential_expires_at":"2026-12-21T18:18:32.825Z"}
    """#

    /// Sexta, 04/12/2026, 15:00 em São Paulo (18:00 UTC), em segundos desde 1970.
    static let resetsAt: Double = 1_796_407_200

    /// Um erro com a forma do resultado real de "sem login". `nil` tira o campo, como o Claude Code
    /// faz quando não há o que dizer; o código sem valor vai como `null`, como nos reais.
    static func failure(
        apiError: String?, status: Int? = nil, type: String? = nil, text: String?,
        resetsAt: Any? = nil, usage: [String: Int]? = nil, subtype: String = "success"
    ) throws -> Data {
        var object = try #require(try JSONSerialization.jsonObject(with: Data(signedOut.utf8)) as? [String: Any])
        object["api_error"] = apiError
        object["api_error_status"] = status ?? NSNull()
        object["api_error_type"] = type
        object["result"] = text
        object["subtype"] = subtype
        if let resetsAt {
            object["api_error_params"] = [
                "rate_limit_info": ["status": "rejected", "resetsAt": resetsAt, "rateLimitType": "five_hour", "utilization": 1],
            ]
        }
        if let usage {
            var current = try #require(object["usage"] as? [String: Any])
            usage.forEach { current[$0.key] = $0.value }
            object["usage"] = current
        }
        return try JSONSerialization.data(withJSONObject: object)
    }

    /// O resultado de sucesso com campos trocados (`nil` tira o campo).
    static func success(replacing fields: [String: Any?]) throws -> Data {
        var object = try #require(try JSONSerialization.jsonObject(with: Data(success.utf8)) as? [String: Any])
        for (key, value) in fields { object[key] = value }
        return try JSONSerialization.data(withJSONObject: object)
    }
}
