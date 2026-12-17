import Foundation

/// Um JSON que guarda a ordem dos campos. O Ollama transforma o schema numa gramática, e o modelo
/// escreve os campos na ordem dela: o `JSONSerialization` embaralharia a ordem, e um modelo pequeno
/// escolhe melhor a ferramenta quando escreve antes o que falta e só depois a ação.
enum OrderedJSON: Sendable, Equatable {
    struct Member: Sendable, Equatable {
        var key: String
        var value: OrderedJSON
    }

    case null
    case bool(Bool)
    /// O número como veio escrito.
    case number(String)
    case string(String)
    case array([OrderedJSON])
    case object([Member])

    struct Unreadable: Error, Sendable, Equatable {}

    static func object(_ members: KeyValuePairs<String, OrderedJSON>) -> OrderedJSON {
        .object(members.map { Member(key: $0.key, value: $0.value) })
    }

    // MARK: Leitura

    init(_ data: Data) throws {
        var parser = Parser(bytes: [UInt8](data))
        self = try parser.document()
    }

    init(text: String) throws { try self.init(Data(text.utf8)) }

    subscript(key: String) -> OrderedJSON? {
        guard case .object(let members) = self else { return nil }
        return members.last { $0.key == key }?.value
    }

    var text: String? { if case .string(let text) = self { text } else { nil } }
    var items: [OrderedJSON]? { if case .array(let items) = self { items } else { nil } }
    var members: [Member]? { if case .object(let members) = self { members } else { nil } }
    var isTrue: Bool { self == .bool(true) }

    // MARK: Escrita

    var encoded: String {
        var out = ""
        write(into: &out)
        return out
    }

    private func write(into out: inout String) {
        switch self {
        case .null: out += "null"
        case .bool(let value): out += value ? "true" : "false"
        case .number(let text): out += text
        case .string(let text): Self.quote(text, into: &out)
        case .array(let items):
            out += "["
            for (index, item) in items.enumerated() {
                if index > 0 { out += "," }
                item.write(into: &out)
            }
            out += "]"
        case .object(let members):
            out += "{"
            for (index, member) in members.enumerated() {
                if index > 0 { out += "," }
                Self.quote(member.key, into: &out)
                out += ":"
                member.value.write(into: &out)
            }
            out += "}"
        }
    }

    private static func quote(_ text: String, into out: inout String) {
        out += "\""
        for scalar in text.unicodeScalars {
            switch scalar {
            case "\"": out += "\\\""
            case "\\": out += "\\\\"
            case "\n": out += "\\n"
            case "\r": out += "\\r"
            case "\t": out += "\\t"
            default:
                if scalar.value < 0x20 {
                    out += String(format: "\\u%04x", scalar.value)
                } else {
                    out.unicodeScalars.append(scalar)
                }
            }
        }
        out += "\""
    }

    // MARK: O leitor

    private struct Parser {
        let bytes: [UInt8]
        var index = 0
        /// Um JSON mais fundo que isto não é de ninguém que fala com a portaria.
        private static let maxDepth = 128

        init(bytes: [UInt8]) { self.bytes = bytes }

        mutating func document() throws -> OrderedJSON {
            let value = try value(depth: 0)
            space()
            guard index == bytes.count else { throw Unreadable() }
            return value
        }

        private mutating func space() {
            while index < bytes.count, [0x20, 0x0A, 0x0D, 0x09].contains(bytes[index]) { index += 1 }
        }

        private mutating func take(_ byte: Character) throws {
            guard index < bytes.count, bytes[index] == byte.asciiValue else { throw Unreadable() }
            index += 1
        }

        private mutating func word(_ word: String, _ value: OrderedJSON) throws -> OrderedJSON {
            let expected = Array(word.utf8)
            guard index + expected.count <= bytes.count, Array(bytes[index..<index + expected.count]) == expected else { throw Unreadable() }
            index += expected.count
            return value
        }

        private mutating func value(depth: Int) throws -> OrderedJSON {
            guard depth < Self.maxDepth else { throw Unreadable() }
            space()
            guard index < bytes.count else { throw Unreadable() }
            switch bytes[index] {
            case UInt8(ascii: "{"): return try object(depth: depth)
            case UInt8(ascii: "["): return try array(depth: depth)
            case UInt8(ascii: "\""): return .string(try string())
            case UInt8(ascii: "t"): return try word("true", .bool(true))
            case UInt8(ascii: "f"): return try word("false", .bool(false))
            case UInt8(ascii: "n"): return try word("null", .null)
            default: return try number()
            }
        }

        private mutating func object(depth: Int) throws -> OrderedJSON {
            try take("{")
            var members: [Member] = []
            space()
            if index < bytes.count, bytes[index] == UInt8(ascii: "}") { index += 1; return .object([]) }
            while true {
                space()
                let key = try string()
                space()
                try take(":")
                members.append(Member(key: key, value: try value(depth: depth + 1)))
                space()
                guard index < bytes.count else { throw Unreadable() }
                if bytes[index] == UInt8(ascii: ",") { index += 1; continue }
                try take("}")
                return .object(members)
            }
        }

        private mutating func array(depth: Int) throws -> OrderedJSON {
            try take("[")
            var items: [OrderedJSON] = []
            space()
            if index < bytes.count, bytes[index] == UInt8(ascii: "]") { index += 1; return .array([]) }
            while true {
                items.append(try value(depth: depth + 1))
                space()
                guard index < bytes.count else { throw Unreadable() }
                if bytes[index] == UInt8(ascii: ",") { index += 1; continue }
                try take("]")
                return .array(items)
            }
        }

        private mutating func number() throws -> OrderedJSON {
            let start = index
            while index < bytes.count, bytes[index] == UInt8(ascii: "-") || bytes[index] == UInt8(ascii: "+")
                || bytes[index] == UInt8(ascii: ".") || bytes[index] == UInt8(ascii: "e") || bytes[index] == UInt8(ascii: "E")
                || (bytes[index] >= 0x30 && bytes[index] <= 0x39) { index += 1 }
            let text = String(decoding: bytes[start..<index], as: UTF8.self)
            // Como o JSON manda: sem zero à esquerda nem ponto solto, que o `Double` aceita.
            guard text.wholeMatch(of: /-?(0|[1-9][0-9]*)(\.[0-9]+)?([eE][+-]?[0-9]+)?/) != nil else { throw Unreadable() }
            return .number(text)
        }

        private mutating func string() throws -> String {
            try take("\"")
            var out: [UInt8] = []
            while index < bytes.count {
                let byte = bytes[index]
                index += 1
                switch byte {
                case UInt8(ascii: "\""):
                    guard let text = String(bytes: out, encoding: .utf8) else { throw Unreadable() }
                    return text
                case UInt8(ascii: "\\"):
                    guard index < bytes.count else { throw Unreadable() }
                    let escape = bytes[index]
                    index += 1
                    switch escape {
                    case UInt8(ascii: "n"): out.append(0x0A)
                    case UInt8(ascii: "r"): out.append(0x0D)
                    case UInt8(ascii: "t"): out.append(0x09)
                    case UInt8(ascii: "b"): out.append(0x08)
                    case UInt8(ascii: "f"): out.append(0x0C)
                    case UInt8(ascii: "\""), UInt8(ascii: "\\"), UInt8(ascii: "/"): out.append(escape)
                    case UInt8(ascii: "u"): out += Array(String(try scalar()).utf8)
                    default: throw Unreadable()
                    }
                case 0..<0x20: throw Unreadable()
                default: out.append(byte)
                }
            }
            throw Unreadable()
        }

        private mutating func unit() throws -> UInt32 {
            guard index + 4 <= bytes.count, let value = UInt32(String(decoding: bytes[index..<index + 4], as: UTF8.self), radix: 16) else {
                throw Unreadable()
            }
            index += 4
            return value
        }

        /// Um `\u`, ou o par de `\u` de um caractere fora do plano básico. A metade solta vira o
        /// caractere de substituição, como o JavaScript faz ao escrever.
        private mutating func scalar() throws -> Character {
            let first = try unit()
            if (0xD800..<0xDC00).contains(first), index + 1 < bytes.count,
               bytes[index] == UInt8(ascii: "\\"), bytes[index + 1] == UInt8(ascii: "u") {
                let back = index
                index += 2
                let second = try unit()
                if (0xDC00..<0xE000).contains(second), let scalar = Unicode.Scalar(0x10000 + ((first - 0xD800) << 10) + (second - 0xDC00)) {
                    return Character(scalar)
                }
                index = back
            }
            return Character(Unicode.Scalar(first) ?? "\u{FFFD}")
        }
    }
}
