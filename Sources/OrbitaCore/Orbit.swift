import Foundation

/// Uma órbita: um ambiente com a equipe, as conversas, as demandas e o manual só dele
/// (`docs/ARCHITECTURE.md`). O id também é o nome da pasta dela: só o Helper cria um.
public struct OrbitID: RawRepresentable, Hashable, Codable, Sendable, CodingKeyRepresentable, CustomStringConvertible {
    public let rawValue: String
    public init(rawValue: String) { self.rawValue = rawValue }
    public init(_ rawValue: String) { self.rawValue = rawValue }

    /// A primeira órbita, que é a empresa de antes de haver várias: fica no banco de sempre, guarda
    /// o que vale para o app inteiro e não pode ser apagada.
    public static let origin = OrbitID("origem")

    public static func new() -> OrbitID { OrbitID(UUID().uuidString.lowercased()) }

    public var description: String { rawValue }
}

/// O símbolo de uma órbita no seletor e nos cartões.
public enum OrbitSymbol: String, Codable, Sendable, CaseIterable {
    case star, work, home, store, code, design, study, health, money, music, travel, lab
}

public struct Orbit: Codable, Sendable, Hashable, Identifiable {
    public let id: OrbitID
    public var name: String
    /// Para que serve, nas palavras do usuário. Vai ao Lume e aos agentes dela.
    public var purpose: String
    public var color: PlanetColor
    public var symbol: OrbitSymbol
    public var createdAt: Date

    public init(
        id: OrbitID, name: String, purpose: String = "", color: PlanetColor = .cyan, symbol: OrbitSymbol = .star,
        createdAt: Date = Date()
    ) {
        self.id = id
        self.name = name
        self.purpose = purpose
        self.color = color
        self.symbol = symbol
        self.createdAt = createdAt
    }

    public var isOrigin: Bool { id == .origin }
    public var draft: OrbitDraft { OrbitDraft(name: name, purpose: purpose, color: color, symbol: symbol) }

    /// O nome da órbita original até o usuário trocar.
    public static let originName = "Minha órbita"
    public static let maxName = 40
    public static let maxPurpose = 300
    /// Cada órbita tem um banco aberto e uma equipe que pode trabalhar ao mesmo tempo no mesmo plano.
    public static let maxCount = 12
}

/// O que o usuário preenche ao criar ou editar uma órbita.
public struct OrbitDraft: Codable, Sendable, Hashable {
    public var name: String
    public var purpose: String
    public var color: PlanetColor
    public var symbol: OrbitSymbol

    public init(name: String = "", purpose: String = "", color: PlanetColor = .violet, symbol: OrbitSymbol = .home) {
        self.name = name
        self.purpose = purpose
        self.color = color
        self.symbol = symbol
    }

    /// Sem espaço nas pontas, e o nome numa linha só.
    public var normalized: OrbitDraft {
        var draft = self
        draft.name = name.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        draft.purpose = purpose.trimmingCharacters(in: .whitespacesAndNewlines)
        return draft
    }

    public enum Field: Sendable, Hashable { case name, purpose }

    /// O que impede de gravar; `nil` se pode. `editing` é a própria órbita, que não conta como repetida.
    public func problem(among orbits: [Orbit], editing: OrbitID? = nil) -> (field: Field, message: String)? {
        let draft = normalized
        if draft.name.isEmpty { return (.name, "Dê um nome à órbita.") }
        if draft.name.count > Orbit.maxName { return (.name, "O nome passa de \(Orbit.maxName) caracteres.") }
        let isTaken = orbits.contains { other in
            other.id != editing && other.name.compare(draft.name, options: [.caseInsensitive, .diacriticInsensitive]) == .orderedSame
        }
        if isTaken { return (.name, "Já existe uma órbita com esse nome.") }
        if draft.purpose.count > Orbit.maxPurpose { return (.purpose, "A descrição passa de \(Orbit.maxPurpose) caracteres.") }
        return nil
    }
}

/// As órbitas, na ordem em que a tela as mostra: a original e depois as outras, por criação.
public struct OrbitsState: Codable, Sendable, Hashable {
    public var orbits: [Orbit]
    /// As que o Helper não conseguiu abrir, com o motivo: continuam na lista e nada nelas responde.
    public var problems: [OrbitID: String]
    /// Sobe a cada mudança, enquanto o Helper viver: a resposta de um pedido e o aviso de outro podem
    /// chegar fora de ordem, e a tela fica com a mais nova.
    public var revision: Int

    public init(orbits: [Orbit] = [], problems: [OrbitID: String] = [:], revision: Int = 0) {
        self.orbits = orbits
        self.problems = problems
        self.revision = revision
    }
}

/// App → Helper (XPC). O pedido de uma empresa vai com a órbita dela.
public enum HelperRequest: Codable, Sendable {
    case orbits
    /// Devolve `created`, com a órbita nova.
    case createOrbit(OrbitDraft)
    case updateOrbit(OrbitID, OrbitDraft)
    /// Encerra a equipe, apaga as chaves e manda a pasta da órbita para o Lixo. A original não sai.
    case deleteOrbit(OrbitID)
    case company(OrbitID, CompanyRequest)
    /// O celular do usuário (o bot do Telegram), que é do Mac e não de uma órbita. Devolve `phone`.
    case phone(PhoneRequest)
}

public enum HelperResponse: Codable, Sendable {
    case orbits(OrbitsState)
    case created(OrbitID, OrbitsState)
    case company(CompanyResponse)
    case failure(message: String)
    case phone(PhoneState)
}

/// Helper → App: o que mudou sem o app pedir.
public enum HelperUpdate: Codable, Sendable {
    case orbits(OrbitsState)
    case company(OrbitID, CompanyUpdate)
    /// O celular mudou: pareou, desconectou ou o Telegram deixou de responder.
    case phone(PhoneState)
}
