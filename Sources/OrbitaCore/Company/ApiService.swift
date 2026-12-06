import Foundation

/// O método HTTP de uma rota.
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

/// Uma rota que o usuário cadastrou numa API: o método, o caminho e para que serve. Um trecho do
/// caminho entre chaves (`/tasks/{id}`) é preenchido pelo agente na hora da chamada.
public struct ApiRoute: Codable, Sendable, Hashable, Identifiable, Comparable {
    public var method: ApiMethod
    /// O caminho a partir do endereço da API, começando por `/`.
    public var path: String
    /// Para que serve, nas palavras do usuário. Entra no prompt de quem tem a rota marcada.
    public var summary: String

    /// "PATCH /api/tasks/{id}": é por ele que a ficha marca a rota.
    public var id: String { "\(method.rawValue) \(path)" }

    public init(method: ApiMethod, path: String, summary: String = "") {
        self.method = method
        self.path = path
        self.summary = summary
    }

    public static func < (left: ApiRoute, right: ApiRoute) -> Bool {
        (left.path, left.method) < (right.path, right.method)
    }

    public static let maxPath = 300
    public static let maxSummary = 300

    /// Os trechos do caminho. `nil` quando o caminho não serve: começa por `/`, sem trecho vazio,
    /// `.` ou `..`, sem `?` nem `#`, e cada trecho é texto de URL ou um nome entre chaves.
    public static func segments(of path: String) -> [Segment]? {
        guard path.hasPrefix("/"), path.count <= maxPath else { return nil }
        if path == "/" { return [] }
        var segments: [Segment] = []
        for part in path.dropFirst().split(separator: "/", omittingEmptySubsequences: false) {
            let text = String(part)
            if let name = text.wholeMatch(of: /\{([A-Za-z_][A-Za-z0-9_]{0,31})\}/)?.1 {
                segments.append(.parameter(String(name)))
            } else if isSegment(text) {
                segments.append(.literal(text))
            } else {
                return nil
            }
        }
        return segments
    }

    /// Um trecho de URL: letras, dígitos e os sinais que não precisam de escape, sem ser `.` nem `..`.
    public static func isSegment(_ text: String) -> Bool {
        guard !text.isEmpty, text != ".", text != ".." else { return false }
        return text.wholeMatch(of: /[A-Za-z0-9\-._~!$&'()*+,;=:@%]+/) != nil
    }

    public enum Segment: Sendable, Hashable {
        case literal(String)
        case parameter(String)
    }

    /// Se o caminho de uma chamada é desta rota: os trechos fixos iguais, e cada trecho entre
    /// chaves preenchido por um trecho de URL.
    public func matches(_ concrete: String) -> Bool {
        guard let template = Self.segments(of: path), concrete.hasPrefix("/"), concrete.count <= Self.maxPath else { return false }
        let parts = concrete == "/" ? [] : concrete.dropFirst().split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        guard parts.count == template.count else { return false }
        for (segment, part) in zip(template, parts) {
            guard Self.isSegment(part) else { return false }
            if case .literal(let text) = segment, text != part { return false }
        }
        return true
    }
}

/// Uma API que o usuário cadastrou nos Ajustes: o endereço, como a chave vai no pedido e as rotas
/// que os agentes podem chamar.
///
/// A chave não está aqui: fica no Keychain (`keychainAccount`) e só é lida pelo Helper, na hora
/// de cada chamada.
public struct ApiService: Codable, Sendable, Hashable, Identifiable {
    /// O nome curto: é por ele que a ficha marca as rotas e que o agente pede a chamada.
    public var name: String
    /// O endereço base (`https://painel.exemplo.com`); o caminho de cada rota vem depois dele.
    public var url: String
    /// O cabeçalho que leva a chave ("Authorization"). Vazio: a API não pede chave.
    public var keyHeader: String
    /// O que vem antes da chave no cabeçalho ("Bearer ").
    public var keyPrefix: String
    /// Há uma chave guardada no Keychain para ela.
    public var hasKey: Bool
    /// As rotas, em ordem de caminho e método.
    public var routes: [ApiRoute]
    public var createdAt: Date

    public var id: String { name }

    public init(
        name: String, url: String, keyHeader: String = ApiService.defaultKeyHeader, keyPrefix: String = ApiService.defaultKeyPrefix,
        hasKey: Bool = false, routes: [ApiRoute] = [], createdAt: Date = Date()
    ) {
        self.name = name
        self.url = url
        self.keyHeader = keyHeader
        self.keyPrefix = keyPrefix
        self.hasKey = hasKey
        self.routes = routes
        self.createdAt = createdAt
    }

    public static let defaultKeyHeader = "Authorization"
    public static let defaultKeyPrefix = "Bearer "
    /// Quantas APIs ficam cadastradas.
    public static let maxServices = 10
    /// Quantas rotas uma API tem.
    public static let maxRoutes = 40
    /// O tamanho máximo de uma chave.
    public static let maxKey = 4_096

    /// A conta da chave dela no Keychain.
    public var keychainAccount: String { Self.keychainAccount(name) }

    public static func keychainAccount(_ name: String) -> String { "api.\(name)" }

    public func route(_ id: String) -> ApiRoute? {
        routes.first { $0.id == id }
    }

    // MARK: Regras

    /// Letras minúsculas, dígitos e `-`, começando por letra ou dígito.
    public static func isName(_ text: String) -> Bool {
        text.wholeMatch(of: /[a-z0-9][a-z0-9-]{0,31}/) != nil
    }

    /// `https://`, ou `http://` só neste Mac (localhost), sem usuário, senha, `?` nem `#`: a chave
    /// não viaja aberta pela rede, e o caminho de cada rota vem depois.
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
    public var routes: [ApiRoute]

    public init(
        name: String, url: String, keyHeader: String = ApiService.defaultKeyHeader, keyPrefix: String = ApiService.defaultKeyPrefix,
        key: String? = nil, routes: [ApiRoute] = []
    ) {
        self.name = name
        self.url = url
        self.keyHeader = keyHeader
        self.keyPrefix = keyPrefix
        self.key = key
        self.routes = routes
    }

    /// Sem espaço nas pontas, com o nome em minúsculas, o endereço sem a barra do fim e as rotas em ordem.
    public var normalized: ApiServiceDraft {
        var draft = self
        draft.name = name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        draft.url = url.trimmingCharacters(in: .whitespacesAndNewlines)
        while draft.url.hasSuffix("/") { draft.url.removeLast() }
        draft.keyHeader = keyHeader.trimmingCharacters(in: .whitespacesAndNewlines)
        draft.key = key?.trimmingCharacters(in: .whitespacesAndNewlines)
        draft.routes = routes.map { route in
            ApiRoute(
                method: route.method, path: route.path.trimmingCharacters(in: .whitespacesAndNewlines),
                summary: PromptLine.oneLine(route.summary)
            )
        }.sorted()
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
        if routes.isEmpty {
            problems.append("Cadastre pelo menos uma rota.")
        }
        if routes.count > ApiService.maxRoutes {
            problems.append("Uma API tem no máximo \(ApiService.maxRoutes) rotas.")
        }
        for route in routes where ApiRoute.segments(of: route.path) == nil {
            problems.append(
                "O caminho “\(route.path)” não serve: comece por /, sem ? nem #, e ponha entre chaves o que o agente preenche ({id})."
            )
        }
        for route in routes where route.summary.count > ApiRoute.maxSummary {
            problems.append("A descrição de \(route.id) passa de \(ApiRoute.maxSummary) caracteres.")
        }
        if Set(routes.map(\.id)).count != routes.count {
            problems.append("A mesma rota está duas vezes.")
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

/// Uma rota marcada na ficha: a API e a rota nela (`ApiRoute.id`).
public struct AgentApiRoute: Codable, Sendable, Hashable, Comparable {
    public var api: String
    public var route: String

    public init(api: String, route: String) {
        self.api = api
        self.route = route
    }

    public static func < (left: AgentApiRoute, right: AgentApiRoute) -> Bool {
        (left.api, left.route) < (right.api, right.route)
    }

    /// Quantas rotas uma ficha marca.
    public static let maxRoutes = 40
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

/// Uma linha só, sem espaço nas pontas: a descrição de uma rota.
enum PromptLine {
    static func oneLine(_ text: String) -> String {
        text.components(separatedBy: .newlines).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
            .joined(separator: " ")
    }
}
