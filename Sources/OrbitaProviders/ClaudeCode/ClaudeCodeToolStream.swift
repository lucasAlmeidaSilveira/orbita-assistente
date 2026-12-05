import Foundation
import OrbitaCore

/// A saída de `claude -p --output-format stream-json --verbose` de uma execução com ferramentas: uma
/// linha JSON por evento. Daqui saem as chamadas de ferramenta (o que o modelo pediu, e se deu certo,
/// falhou ou foi negado) e o resultado, que é a última linha `result` e tem o formato do `json`.
struct ClaudeCodeToolStream: Sendable {
    var result: ClaudeCodeResult
    var uses: [ToolUse]
    var turns: Int

    /// O alvo mostrado no log tem no máximo isto.
    static let targetLimit = 200

    init(stdout: Data) throws {
        var calls: [(id: String, tool: String, target: String)] = []
        var failed: Set<String> = []
        var final: [String: Any]?
        for line in stdout.split(separator: UInt8(ascii: "\n")) where !line.isEmpty {
            guard let object = (try? JSONSerialization.jsonObject(with: Data(line))) as? [String: Any] else { continue }
            switch object["type"] as? String {
            case "assistant":
                for block in Self.content(of: object) where block["type"] as? String == "tool_use" {
                    guard let id = block["id"] as? String, let tool = block["name"] as? String,
                          tool != "StructuredOutput" else { continue }
                    calls.append((id, tool, Self.target(of: tool, input: block["input"] as? [String: Any] ?? [:])))
                }
            case "user":
                for block in Self.content(of: object) where block["type"] as? String == "tool_result" {
                    if block["is_error"] as? Bool == true, let id = block["tool_use_id"] as? String { failed.insert(id) }
                }
            case "result":
                final = object
            default:
                continue
            }
        }
        guard let final else { throw ClaudeCodeResult.unreadable }
        result = try ClaudeCodeResult(object: final)
        let denied = Set((final["permission_denials"] as? [[String: Any]] ?? []).compactMap { $0["tool_use_id"] as? String })
        uses = calls.map { call in
            let outcome: ToolUse.Outcome = denied.contains(call.id) ? .denied : failed.contains(call.id) ? .failed : .ok
            return ToolUse(tool: call.tool, target: call.target, outcome: outcome)
        }
        turns = final["num_turns"] as? Int ?? 0
    }

    private static func content(of object: [String: Any]) -> [[String: Any]] {
        (object["message"] as? [String: Any])?["content"] as? [[String: Any]] ?? []
    }

    /// O campo que diz o que a ferramenta fez, numa linha.
    static func target(of tool: String, input: [String: Any]) -> String {
        let key = switch tool {
        case "Read", "Write", "Edit": "file_path"
        case "Glob", "Grep": "pattern"
        case "WebSearch": "query"
        case "WebFetch": "url"
        case "Bash": "command"
        default: ""
        }
        let value = (input[key] as? String ?? "")
            .split(whereSeparator: \.isNewline).joined(separator: " ")
            .trimmingCharacters(in: .whitespaces)
        return value.count > targetLimit ? String(value.prefix(targetLimit)) + "…" : value
    }
}
