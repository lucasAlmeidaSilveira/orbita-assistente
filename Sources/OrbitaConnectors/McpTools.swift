import Foundation
import OrbitaCore

/// Lê o que o servidor diz das ferramentas e o que elas devolvem.
enum McpTools {
    /// A ferramenta como o Órbita a guarda. `nil` quando o nome não serve, ou quando ela pede um
    /// cabeçalho fora das regras do protocolo (que manda deixá-la de fora).
    static func tool(_ object: [String: Any]) -> ConnectorTool? {
        guard let name = object["name"] as? String, ConnectorTool.isName(name) else { return nil }
        let schema = object["inputSchema"] as? [String: Any] ?? [:]
        guard let headers = headers(of: schema) else { return nil }
        let notes = object["annotations"] as? [String: Any] ?? [:]
        let title = object["title"] as? String ?? notes["title"] as? String ?? ""
        let summary = object["description"] as? String ?? title
        return ConnectorTool(
            name: name, summary: oneLine(summary, limit: ConnectorLimits.maxSummary), isRead: notes["readOnlyHint"] as? Bool ?? false,
            arguments: arguments(of: schema), headers: headers
        )
    }

    // MARK: Argumentos

    /// Os argumentos, um por linha: `- query (string, obrigatório): The SQL query`. Curto o bastante
    /// para o prompt, sem perder o tipo: o schema inteiro custaria várias vezes mais.
    static func arguments(of schema: [String: Any]) -> String {
        let properties = schema["properties"] as? [String: Any] ?? [:]
        let required = Set(schema["required"] as? [String] ?? [])
        let names = properties.keys.sorted { (required.contains($0) ? 0 : 1, $0) < (required.contains($1) ? 0 : 1, $1) }
        func lines(withNotes: Bool) -> String {
            names.map { name in
                let property = properties[name] as? [String: Any] ?? [:]
                var line = "- \(oneLine(name, limit: 80)) (\(type(of: property, root: schema)), \(required.contains(name) ? "obrigatório" : "opcional"))"
                if withNotes, let note = property["description"] as? String, !note.isEmpty { line += ": " + oneLine(note, limit: 200) }
                return line
            }.joined(separator: "\n")
        }
        let full = lines(withNotes: true)
        if full.count <= ConnectorLimits.maxSignature { return full }
        let short = lines(withNotes: false)
        return short.count <= ConnectorLimits.maxSignature ? short : String(short.prefix(ConnectorLimits.maxSignature)) + "…"
    }

    /// O tipo, como no TypeScript: `string[]`, `"asc" | "desc"`, `{ id: string, limit?: integer }`.
    static func type(of schema: [String: Any], root: [String: Any], depth: Int = 0) -> String {
        guard depth < 5 else { return "object" }
        func inner(_ schema: Any?) -> String { type(of: schema as? [String: Any] ?? [:], root: root, depth: depth + 1) }
        if let reference = schema["$ref"] as? String { return inner(resolve(reference, in: root)) }
        if let value = schema["const"] { return literal(value) }
        if let values = schema["enum"] as? [Any] {
            return values.prefix(20).map(literal).joined(separator: " | ") + (values.count > 20 ? " | …" : "")
        }
        if let options = (schema["anyOf"] ?? schema["oneOf"]) as? [Any] {
            var seen: Set<String> = []
            return options.map(inner).filter { seen.insert($0).inserted }.joined(separator: " | ")
        }
        if let types = schema["type"] as? [String] { return types.joined(separator: " | ") }
        switch schema["type"] as? String {
        case "array":
            let item = inner(schema["items"])
            return (item.contains(" | ") ? "(\(item))" : item) + "[]"
        case "object", nil:
            guard let properties = schema["properties"] as? [String: Any], !properties.isEmpty else {
                return schema["type"] == nil ? "any" : "object"
            }
            let required = Set(schema["required"] as? [String] ?? [])
            let fields = properties.keys.sorted().map { "\(oneLine($0, limit: 80))\(required.contains($0) ? "" : "?"): \(inner(properties[$0]))" }
            return "{ \(fields.joined(separator: ", ")) }"
        case let name?:
            return oneLine(name, limit: 40)
        }
    }

    private static func resolve(_ reference: String, in root: [String: Any]) -> Any? {
        guard reference.hasPrefix("#/") else { return nil }
        return reference.dropFirst(2).split(separator: "/").reduce(root as Any?) { node, part in (node as? [String: Any])?[String(part)] }
    }

    private static func literal(_ value: Any) -> String {
        if value is NSNull { return "null" }
        if let text = value as? String { return "\"\(oneLine(text, limit: 80))\"" }
        return "\(value)"
    }

    // MARK: Cabeçalhos

    /// Os argumentos que o servidor quer repetidos num cabeçalho (`x-mcp-header`). `nil` quando
    /// algum está fora das regras: nome que não é de cabeçalho, repetido, ou argumento que não é
    /// texto, inteiro nem booleano.
    static func headers(of schema: [String: Any]) -> [ConnectorTool.Header]? {
        var found: [ConnectorTool.Header] = []
        func walk(_ schema: [String: Any], path: [String]) -> Bool {
            for (name, value) in (schema["properties"] as? [String: Any] ?? [:]).sorted(by: { $0.key < $1.key }) {
                guard let property = value as? [String: Any] else { continue }
                let path = path + [name]
                if let header = property["x-mcp-header"] {
                    guard let header = header as? String, header.wholeMatch(of: /[A-Za-z0-9!#$%&'*+.^_`|~-]+/) != nil,
                          let type = property["type"] as? String, ["string", "integer", "boolean"].contains(type),
                          !found.contains(where: { $0.name.lowercased() == header.lowercased() }) else { return false }
                    found.append(ConnectorTool.Header(name: header, path: path))
                }
                guard walk(property, path: path) else { return false }
            }
            return true
        }
        return walk(schema, path: []) ? found : nil
    }

    static func headerValue(at path: [String], in arguments: [String: Any]) -> String? {
        let value = path.reduce(arguments as Any?) { node, name in (node as? [String: Any])?[name] }
        switch value {
        case let text as String:
            return encoded(text)
        case let number as NSNumber:
            return CFGetTypeID(number) == CFBooleanGetTypeID() ? (number.boolValue ? "true" : "false") : number.stringValue
        default:
            return nil
        }
    }

    /// O valor de um cabeçalho: como está, ou em Base64 com a marca do protocolo quando tem algo que
    /// um cabeçalho não leva. Assim nenhum argumento vira outro cabeçalho.
    static func encoded(_ text: String) -> String {
        let isPlain = text.utf8.allSatisfy { (0x20...0x7E).contains($0) || $0 == 0x09 }
            && text.trimmingCharacters(in: .whitespaces) == text && !(text.hasPrefix("=?base64?") && text.hasSuffix("?="))
        return isPlain ? text : "=?base64?\(Data(text.utf8).base64EncodedString())?="
    }

    // MARK: Resultado

    /// O que a ferramenta devolveu, em texto. Imagem, áudio e arquivo ficam só ditos.
    static func text(of result: [String: Any]) -> String {
        let parts = (result["content"] as? [[String: Any]] ?? []).map { item -> String in
            switch item["type"] as? String {
            case "text":
                return item["text"] as? String ?? ""
            case "resource_link":
                return "[recurso: \(item["name"] as? String ?? "sem nome") \(item["uri"] as? String ?? "")]"
            case "resource":
                let resource = item["resource"] as? [String: Any] ?? [:]
                return resource["text"] as? String ?? "[recurso que não é texto: \(resource["uri"] as? String ?? "")]"
            case let kind?:
                return "[\(kind) \(item["mimeType"] as? String ?? ""), que o Órbita não mostra]"
            case nil:
                return ""
            }
        }.filter { !$0.isEmpty }
        if !parts.isEmpty { return parts.joined(separator: "\n") }
        guard let structured = result["structuredContent"], !(structured is NSNull),
              let data = try? JSONSerialization.data(withJSONObject: structured, options: [.fragmentsAllowed, .sortedKeys, .withoutEscapingSlashes])
        else { return "" }
        return String(decoding: data, as: UTF8.self)
    }

    static func oneLine(_ text: String, limit: Int) -> String {
        let line = text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        return line.count <= limit ? line : String(line.prefix(limit)) + "…"
    }
}
