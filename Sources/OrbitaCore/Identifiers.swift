import Foundation

/// Nome do planeta em minúsculas, sem acento (`"hypatia"`). Único no sistema.
public struct AgentID: RawRepresentable, Hashable, Codable, Sendable, CodingKeyRepresentable {
    public let rawValue: String
    public init(rawValue: String) { self.rawValue = rawValue }
    public init(_ rawValue: String) { self.rawValue = rawValue }

    /// Deriva o id do nome exibido: "Próxima B" vira "proxima-b".
    public init(planet: String) {
        let folded = planet.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: nil).lowercased()
        var slug = ""
        for character in folded {
            if character.isASCII, character.isLetter || character.isNumber {
                slug.append(character)
            } else if !slug.isEmpty, slug.last != "-" {
                slug.append("-")
            }
        }
        while slug.last == "-" { slug.removeLast() }
        self.rawValue = slug
    }

    public static let lume = AgentID("lume")
}

extension AgentID: CustomStringConvertible {
    public var description: String { rawValue }
}

public struct SourceID: RawRepresentable, Hashable, Codable, Sendable {
    public let rawValue: String
    public init(rawValue: String) { self.rawValue = rawValue }
    public init(_ rawValue: String) { self.rawValue = rawValue }

    public static let whatsapp = SourceID("whatsapp")
    public static let system = SourceID("system")
    /// Os limites do plano do Claude Code (fase 7): publica `metric` a cada leitura.
    public static let claudeCode = SourceID("claude-code")
}

/// JID do WhatsApp: "5511999999999@s.whatsapp.net" (pessoa) ou "...@g.us" (grupo).
public typealias ContactID = String

/// Quem emitiu um evento. Em JSON é uma string: `"source:whatsapp"`, `"agent:proxima"`, `"lume"`, `"user"`.
public enum EmitterID: Hashable, Sendable {
    case source(SourceID)
    case agent(AgentID)
    case lume
    case user
}

extension EmitterID: Codable {
    public init(from decoder: any Decoder) throws {
        let container = try decoder.singleValueContainer()
        let text = try container.decode(String.self)
        guard let value = EmitterID(wireValue: text) else {
            throw DecodingError.dataCorruptedError(in: container, debugDescription: "Emissor inválido: \(text)")
        }
        self = value
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(wireValue)
    }

    public var wireValue: String {
        switch self {
        case .source(let id): "source:\(id.rawValue)"
        case .agent(let id): "agent:\(id.rawValue)"
        case .lume: "lume"
        case .user: "user"
        }
    }

    public init?(wireValue: String) {
        switch wireValue {
        case "lume": self = .lume
        case "user": self = .user
        default:
            if let id = wireValue.strippingPrefix("source:"), !id.isEmpty {
                self = .source(SourceID(id))
            } else if let id = wireValue.strippingPrefix("agent:"), !id.isEmpty {
                self = .agent(AgentID(id))
            } else {
                return nil
            }
        }
    }
}

extension String {
    func strippingPrefix(_ prefix: String) -> String? {
        hasPrefix(prefix) ? String(dropFirst(prefix.count)) : nil
    }
}
