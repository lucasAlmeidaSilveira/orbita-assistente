import Foundation

/// O método HTTP de uma chamada.
public enum ApiMethod: String, Codable, Sendable, CaseIterable, Comparable {
    case get = "GET"
    case post = "POST"
    case put = "PUT"
    case patch = "PATCH"
    case delete = "DELETE"

    /// Só lê: as outras mudam algo no sistema de fora.
    public var isRead: Bool { self == .get }

    public static func < (left: ApiMethod, right: ApiMethod) -> Bool {
        let order = allCases
        return order.firstIndex(of: left)! < order.firstIndex(of: right)!
    }
}

/// O caminho de uma chamada. O agente chama qualquer rota de uma API da ficha: o Helper só confere
/// que o caminho é um caminho de URL que fica debaixo do endereço da API.
public enum ApiPath {
    public static let maxLength = 500

    /// Começa por `/`; cada trecho é texto de URL, sem ser `.` nem `..`; sem trecho vazio, a não ser
    /// a barra do fim (`/api/tasks/`); sem `?` (a consulta vai à parte) nem `#`.
    public static func isValid(_ path: String) -> Bool {
        guard path.hasPrefix("/"), path.count <= maxLength else { return false }
        if path == "/" { return true }
        var parts = path.dropFirst().split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        if parts.count > 1, parts.last == "" { parts.removeLast() }
        return parts.allSatisfy(isSegment)
    }

    /// Um trecho de URL: letras, dígitos e os sinais que não precisam de escape, sem ser `.` nem `..`.
    public static func isSegment(_ text: String) -> Bool {
        guard !text.isEmpty, text != ".", text != ".." else { return false }
        return text.wholeMatch(of: /[A-Za-z0-9\-._~!$&'()*+,;=:@%]+/) != nil
    }
}

/// Uma API que o usuário cadastrou nos Ajustes: o endereço, como a chave vai no pedido e as notas
/// para os agentes. Quem a tem na ficha chama qualquer rota dela.
///
/// A chave não está aqui: fica no Keychain (`keychainAccount`) e só é lida pelo Helper, na hora
/// de cada chamada.
public struct ApiService: Codable, Sendable, Hashable, Identifiable {
    /// O nome curto: é por ele que a ficha marca a API e que o agente pede a chamada.
    public var name: String
    /// O endereço base (`https://painel.exemplo.com`); o caminho de cada chamada vem depois dele.
    public var url: String
    /// O cabeçalho que leva a chave ("Authorization"). Vazio: a API não pede chave.
    public var keyHeader: String
    /// O que vem antes da chave no cabeçalho ("Bearer ").
    public var keyPrefix: String
    /// Há uma chave guardada no Keychain para ela.
    public var hasKey: Bool
    /// O que o usuário conta aos agentes sobre ela: o que faz, as rotas principais, onde está a
    /// documentação. Entra no prompt de quem a tem na ficha. Pode ficar vazio.
    public var notes: String
    public var createdAt: Date

    public var id: String { name }

    public init(
        name: String, url: String, keyHeader: String = ApiService.defaultKeyHeader, keyPrefix: String = ApiService.defaultKeyPrefix,
        hasKey: Bool = false, notes: String = "", createdAt: Date = Date()
    ) {
        self.name = name
        self.url = url
        self.keyHeader = keyHeader
        self.keyPrefix = keyPrefix
        self.hasKey = hasKey
        self.notes = notes
        self.createdAt = createdAt
    }

    /// A API gravada pelo primeiro build das Rotas de API tem a lista de rotas e não tem notas: as
    /// rotas viram as notas, uma por linha.
    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        name = try container.decode(String.self, forKey: .name)
        url = try container.decode(String.self, forKey: .url)
        keyHeader = try container.decode(String.self, forKey: .keyHeader)
        keyPrefix = try container.decode(String.self, forKey: .keyPrefix)
        hasKey = try container.decode(Bool.self, forKey: .hasKey)
        createdAt = try container.decode(Date.self, forKey: .createdAt)
        if let notes = try container.decodeIfPresent(String.self, forKey: .notes) {
            self.notes = notes
        } else {
            let legacy = try decoder.container(keyedBy: LegacyKeys.self)
            let routes = try legacy.decodeIfPresent([LegacyRoute].self, forKey: .routes) ?? []
            notes = routes.map { $0.method + " " + $0.path + ($0.summary.isEmpty ? "" : " — " + $0.summary) }.joined(separator: "\n")
        }
    }

    private enum CodingKeys: String, CodingKey {
        case name, url, keyHeader, keyPrefix, hasKey, notes, createdAt
    }

    private enum LegacyKeys: String, CodingKey {
        case routes
    }

    private struct LegacyRoute: Decodable {
        var method: String
        var path: String
        var summary: String
    }

    public static let defaultKeyHeader = "Authorization"
    public static let defaultKeyPrefix = "Bearer "
    /// Quantas APIs ficam cadastradas.
    public static let maxServices = 10
    /// O tamanho máximo de uma chave.
    public static let maxKey = 4_096
    /// O tamanho máximo das notas.
    public static let maxNotes = 4_000

    /// A conta da chave dela no Keychain.
    public var keychainAccount: String { Self.keychainAccount(name) }

    public static func keychainAccount(_ name: String) -> String { "api.\(name)" }

    // MARK: Regras

    /// Letras minúsculas, dígitos e `-`, começando por letra ou dígito.
    public static func isName(_ text: String) -> Bool {
        text.wholeMatch(of: /[a-z0-9][a-z0-9-]{0,31}/) != nil
    }

    /// `https://`, ou `http://` só neste Mac (localhost), sem usuário, senha, `?` nem `#`: a chave
    /// não viaja aberta pela rede, e o caminho de cada chamada vem depois.
    public static func isAddress(_ text: String) -> Bool {
        guard let url = URL(string: text), let scheme = url.scheme?.lowercased(), let host = url.host, !host.isEmpty,
              url.user == nil, url.password == nil, url.query == nil, url.fragment == nil else { return false }
        if scheme == "https" { return true }
        return scheme == "http" && ["localhost", "127.0.0.1", "::1", "[::1]"].contains(host.lowercased())
    }

    /// Um nome de cabeçalho HTTP.
    public static func isHeader(_ text: String) -> Bool {
        text.wholeMatch(of: /[A-Za-z0-9-]{1,64}/) != nil
    }

    /// Sem quebra de linha nem caractere de controle: não pode virar outro cabeçalho.
    public static func isHeaderValue(_ text: String) -> Bool {
        !text.unicodeScalars.contains { $0.properties.generalCategory == .control }
    }
}

/// A API como o usuário a escreve nos Ajustes. Vai ao Helper, que confere e guarda (a chave no Keychain).
public struct ApiServiceDraft: Codable, Sendable, Hashable {
    public var name: String
    public var url: String
    public var keyHeader: String
    public var keyPrefix: String
    /// A chave nova. `nil` mantém a que está guardada; vazia tira.
    public var key: String?
    public var notes: String

    public init(
        name: String, url: String, keyHeader: String = ApiService.defaultKeyHeader, keyPrefix: String = ApiService.defaultKeyPrefix,
        key: String? = nil, notes: String = ""
    ) {
        self.name = name
        self.url = url
        self.keyHeader = keyHeader
        self.keyPrefix = keyPrefix
        self.key = key
        self.notes = notes
    }

    /// Sem espaço nas pontas, com o nome em minúsculas e o endereço sem a barra do fim.
    public var normalized: ApiServiceDraft {
        var draft = self
        draft.name = name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        draft.url = url.trimmingCharacters(in: .whitespacesAndNewlines)
        while draft.url.hasSuffix("/") { draft.url.removeLast() }
        draft.keyHeader = keyHeader.trimmingCharacters(in: .whitespacesAndNewlines)
        draft.key = key?.trimmingCharacters(in: .whitespacesAndNewlines)
        draft.notes = notes.trimmingCharacters(in: .whitespacesAndNewlines)
        return draft
    }

    /// O que não serve na API escrita; vazio quando serve.
    public var problems: [String] {
        var problems: [String] = []
        if !ApiService.isName(name) {
            problems.append("O nome precisa ter de 1 a 32 letras minúsculas, dígitos ou traços, começando por letra ou dígito.")
        }
        if !ApiService.isAddress(url) {
            problems.append("O endereço precisa começar com https:// (http:// só para localhost), sem ? nem #.")
        }
        if !keyHeader.isEmpty, !ApiService.isHeader(keyHeader) {
            problems.append("O cabeçalho da chave só tem letras, dígitos e traços.")
        }
        if keyPrefix.count > 32 || !ApiService.isHeaderValue(keyPrefix) {
            problems.append("O que vem antes da chave tem no máximo 32 caracteres, sem quebra de linha.")
        }
        if let key, key.count > ApiService.maxKey || !ApiService.isHeaderValue(key) {
            problems.append("A chave tem no máximo \(ApiService.maxKey) caracteres, sem quebra de linha.")
        }
        if notes.count > ApiService.maxNotes {
            problems.append("As notas têm no máximo \(ApiService.maxNotes) caracteres.")
        }
        return problems
    }
}

/// As APIs cadastradas, em ordem de nome.
public struct ApiState: Codable, Sendable, Hashable {
    public var services: [ApiService]

    public init(services: [ApiService] = []) {
        self.services = services
    }

    public static let empty = ApiState()

    public func service(_ name: String) -> ApiService? {
        services.first { $0.name == name }
    }
}

/// Quanto uma chamada pode levar e trazer.
public enum ApiLimits {
    /// Cada chamada.
    public static let timeout: TimeInterval = 20
    /// O corpo que o agente manda.
    public static let maxBody = 8_000
    /// A consulta (`a=1&b=2`) que o agente manda.
    public static let maxQuery = 1_000
    /// O que o Helper lê da resposta; o resto é descartado.
    public static let maxResponse = 1_000_000
    /// O que da resposta entra no prompt.
    public static let maxShown = 8_000
}
