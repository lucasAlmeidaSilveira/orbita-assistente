import Foundation

/// Codificação JSON única do Órbita: datas em ISO 8601 com fuso, chaves ordenadas.
public enum OrbitaJSON {
    public static func encode<Value: Encodable>(_ value: Value, pretty: Bool = false) throws -> Data {
        try encode(value, formatting: pretty ? [.sortedKeys, .prettyPrinted, .withoutEscapingSlashes] : [.sortedKeys])
    }

    /// JSON para ir num prompt: uma linha só e sem barra escapada. Indentação e `\/` não dizem
    /// nada ao modelo e são cobrados como tokens.
    public static func promptString<Value: Encodable>(_ value: Value) throws -> String {
        String(decoding: try encode(value, formatting: [.sortedKeys, .withoutEscapingSlashes]), as: UTF8.self)
    }

    private static func encode<Value: Encodable>(_ value: Value, formatting: JSONEncoder.OutputFormatting) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = formatting
        encoder.dateEncodingStrategy = .custom { date, encoder in
            var container = encoder.singleValueContainer()
            try container.encode(date.formatted(fractional))
        }
        return try encoder.encode(value)
    }

    public static func decode<Value: Decodable>(_ type: Value.Type, from data: Data) throws -> Value {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .custom { decoder in
            let container = try decoder.singleValueContainer()
            let text = try container.decode(String.self)
            guard let date = parseDate(text) else {
                throw DecodingError.dataCorruptedError(
                    in: container, debugDescription: "Data fora do formato ISO 8601: \(text)"
                )
            }
            return date
        }
        return try decoder.decode(type, from: data)
    }

    public static func encodeString<Value: Encodable>(_ value: Value) throws -> String {
        String(decoding: try encode(value), as: UTF8.self)
    }

    public static func decode<Value: Decodable>(_ type: Value.Type, from text: String) throws -> Value {
        try decode(type, from: Data(text.utf8))
    }

    /// Aceita ISO 8601 com ou sem fração de segundo, com `Z` ou deslocamento (`-03:00`).
    public static func parseDate(_ text: String) -> Date? {
        (try? fractional.parse(text)) ?? (try? whole.parse(text))
    }

    private static let fractional = Date.ISO8601FormatStyle(includingFractionalSeconds: true)
    private static let whole = Date.ISO8601FormatStyle(includingFractionalSeconds: false)
}
