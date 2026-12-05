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

/// JID do WhatsApp: "5511999999999@s.whatsapp.net" (pessoa) ou "...@g.us" (grupo).
public typealias ContactID = String
