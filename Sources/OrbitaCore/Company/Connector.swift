import Foundation

/// Como o Órbita entra no servidor de um conector.
public enum ConnectorAuth: String, Codable, Sendable, CaseIterable {
    /// Com a conta do usuário, pelo navegador (OAuth).
    case login
    /// Com uma chave (token) que o usuário cola: vai em `Authorization: Bearer`.
    case key
    /// O servidor não pede nada.
    case none
}

/// Uma ferramenta que o servidor de um conector oferece. O nome e os textos são escritos por quem
/// faz o servidor: entram no prompt como dado não confiável.
public struct ConnectorTool: Codable, Sendable, Hashable, Identifiable {
    /// Um argumento que o protocolo manda repetir num cabeçalho (`Mcp-Param-<nome>`).
    public struct Header: Codable, Sendable, Hashable {
        public var name: String
        /// Os nomes até o argumento, a partir da raiz.
        public var path: [String]

        public init(name: String, path: [String]) {
            self.name = name
            self.path = path
        }
    }

    public var name: String
    public var summary: String
    /// O servidor diz que ela só lê (`readOnlyHint`). Sem essa marca, conta como das que mudam dados.
    public var isRead: Bool
    /// Os argumentos, um por linha, já em texto para o prompt; vazio quando não tem.
    public var arguments: String
    public var headers: [Header]

    public var id: String { name }

    public init(name: String, summary: String = "", isRead: Bool = false, arguments: String = "", headers: [Header] = []) {
        self.name = name
        self.summary = summary
        self.isRead = isRead
        self.arguments = arguments
        self.headers = headers
    }

    /// O que serve de nome de ferramenta no prompt e num cabeçalho.
    public static func isName(_ text: String) -> Bool {
        text.wholeMatch(of: /[A-Za-z0-9_.\/-]{1,128}/) != nil
    }
}

/// Um conector que o usuário cadastrou nos Ajustes: um servidor MCP pela internet (o do Supabase,
/// por exemplo), com as ferramentas que ele oferece.
///
/// O login e a chave não estão aqui: ficam no Keychain (`keychainAccount`) e só são lidos pelo
/// Helper, na hora de cada uso.
public struct Connector: Codable, Sendable, Hashable, Identifiable {
    /// O nome curto: é por ele que a ficha marca o conector e que o agente o pede.
    public var name: String
    /// O endereço do servidor. A consulta (`?read_only=true`) faz parte dele.
    public var url: String
    public var auth: ConnectorAuth
    /// O Órbita entrou e leu as ferramentas.
    public var isConnected: Bool
    /// Por que não está conectado, para os Ajustes; `nil` quando está, ou quando ninguém tentou.
    public var problem: String?
    public var tools: [ConnectorTool]
    /// O que o usuário conta aos agentes sobre ele (para que serve, qual projeto é). Pode ficar vazio.
    public var notes: String
    public var createdAt: Date

    public var id: String { name }

    public init(
        name: String, url: String, auth: ConnectorAuth = .login, isConnected: Bool = false, problem: String? = nil,
        tools: [ConnectorTool] = [], notes: String = "", createdAt: Date = Date()
    ) {
        self.name = name
        self.url = url
        self.auth = auth
        self.isConnected = isConnected
        self.problem = problem
        self.tools = tools
        self.notes = notes
        self.createdAt = createdAt
    }

    /// Quantos conectores ficam cadastrados.
    public static let maxConnectors = 10
    public static let maxKey = 4_096
    public static let maxNotes = 2_000

    /// A conta do login (ou da chave) dele no Keychain.
    public var keychainAccount: String { Self.keychainAccount(name) }

    public static func keychainAccount(_ name: String) -> String { "mcp.\(name)" }

    public func tool(_ name: String) -> ConnectorTool? {
        tools.first { $0.name == name }
    }

    // MARK: Regras

    /// `https://`, ou `http://` só neste Mac, sem usuário, senha nem `#`: o login não viaja aberto
    /// pela rede. A consulta é permitida: é nela que o Supabase recebe o projeto e o só leitura.
    public static func isAddress(_ text: String) -> Bool {
        guard var parts = URLComponents(string: text), parts.fragment == nil, parts.url != nil else { return false }
        parts.query = nil
        return parts.string.map(ApiService.isAddress) ?? false
    }

    /// O servidor, sem a consulta: a chave guardada vale só para ele.
    public static func server(of address: String) -> String {
        guard var parts = URLComponents(string: address) else { return address }
        parts.query = nil
        parts.fragment = nil
        parts.scheme = parts.scheme?.lowercased()
        parts.host = parts.host?.lowercased()
        return parts.string ?? address
    }
}

/// O conector como o usuário o escreve nos Ajustes. Vai ao Helper, que confere e guarda (a chave no Keychain).
public struct ConnectorDraft: Codable, Sendable, Hashable {
    public var name: String
    public var url: String
    public var auth: ConnectorAuth
    /// Só com `auth == .key`: a chave nova. `nil` mantém a que está guardada.
    public var key: String?
    public var notes: String

    public init(name: String, url: String, auth: ConnectorAuth = .login, key: String? = nil, notes: String = "") {
        self.name = name
        self.url = url
        self.auth = auth
        self.key = key
        self.notes = notes
    }

    /// Sem espaço nas pontas e com o nome em minúsculas. O endereço fica como foi escrito: a barra
    /// do fim pode fazer diferença no servidor.
    public var normalized: ConnectorDraft {
        var draft = self
        draft.name = name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        draft.url = url.trimmingCharacters(in: .whitespacesAndNewlines)
        let typed = key?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        draft.key = auth == .key && !typed.isEmpty ? typed : nil
        draft.notes = notes.trimmingCharacters(in: .whitespacesAndNewlines)
        return draft
    }

    /// O que não serve no conector escrito; vazio quando serve.
    public var problems: [String] {
        var problems: [String] = []
        if !ApiService.isName(name) {
            problems.append("O nome precisa ter de 1 a 32 letras minúsculas, dígitos ou traços, começando por letra ou dígito.")
        }
        if !Connector.isAddress(url) {
            problems.append("O endereço precisa começar com https:// (http:// só para localhost), sem usuário, senha nem #.")
        }
        if let key, key.count > Connector.maxKey || !ApiService.isHeaderValue(key) {
            problems.append("A chave tem no máximo \(Connector.maxKey) caracteres, sem quebra de linha.")
        }
        if notes.count > Connector.maxNotes {
            problems.append("As notas têm no máximo \(Connector.maxNotes) caracteres.")
        }
        return problems
    }
}

/// O endereço do servidor MCP do Supabase, montado das duas escolhas do formulário.
public enum SupabaseConnector {
    public static let server = "https://mcp.supabase.com/mcp"

    /// O código do projeto (o `project ref` da URL do painel): letras minúsculas e dígitos.
    public static func isProject(_ text: String) -> Bool {
        text.wholeMatch(of: /[a-z0-9]{1,40}/) != nil
    }

    /// Só leitura: o servidor roda o SQL com um usuário que só lê e recusa o que muda o projeto.
    /// Sem projeto, o conector alcança todos os da conta.
    public static func address(project: String, readOnly: Bool) -> String {
        var items: [String] = []
        let project = project.trimmingCharacters(in: .whitespacesAndNewlines)
        if !project.isEmpty { items.append("project_ref=\(project)") }
        if readOnly { items.append("read_only=true") }
        return server + (items.isEmpty ? "" : "?" + items.joined(separator: "&"))
    }
}

/// Um conector marcado na ficha de um agente, com o que ele pode fazer por ali.
public struct AgentConnector: Codable, Sendable, Hashable {
    /// `Connector.name`.
    public var name: String
    /// `false`: só as ferramentas que o servidor diz que só leem. `true`: todas.
    public var canChange: Bool

    public init(name: String, canChange: Bool = false) {
        self.name = name
        self.canChange = canChange
    }
}

/// Os conectores cadastrados, em ordem de nome.
public struct ConnectorState: Codable, Sendable, Hashable {
    public var connectors: [Connector]
    /// Os que esperam o usuário entrar com a conta no navegador.
    public var waiting: [String]

    public init(connectors: [Connector] = [], waiting: [String] = []) {
        self.connectors = connectors
        self.waiting = waiting
    }

    public static let empty = ConnectorState()

    public func connector(_ name: String) -> Connector? {
        connectors.first { $0.name == name }
    }
}

/// Quanto um uso de conector pode levar e trazer.
public enum ConnectorLimits {
    /// Cada pedido ao servidor: uma consulta SQL demora mais que uma rota de API.
    public static let timeout: TimeInterval = 60
    /// Os argumentos que o agente manda.
    public static let maxArguments = 20_000
    /// O que o Helper lê da resposta; o que passa disso é falha, porque um JSON cortado não se lê.
    public static let maxResponse = 2_000_000
    /// O que da resposta entra no prompt.
    public static let maxShown = 12_000
    /// Quantas ferramentas de um servidor o Órbita guarda.
    public static let maxTools = 200
    /// A descrição de uma ferramenta.
    public static let maxSummary = 400
    /// A lista de argumentos de uma ferramenta.
    public static let maxSignature = 1_500
    /// O que as descrições das ferramentas somam num turno; as que não cabem vão só pelo nome.
    public static let maxCatalog = 14_000
    /// Quanto entrar e ler as ferramentas pelos Ajustes esperam pelo servidor, do começo ao fim: são
    /// vários pedidos, e a tela espera por eles.
    public static let setupTimeout: TimeInterval = 45
    /// Quanto tempo o navegador tem para voltar do login.
    public static let loginTimeout: TimeInterval = 300
}
