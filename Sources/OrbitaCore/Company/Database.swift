import Foundation

/// Um banco de dados que o agente com a habilidade Banco de dados consulta, só para ler.
///
/// A ficha não guarda usuário nem senha: guarda o arquivo `.env` que o usuário apontou e o host
/// que vale nele. O Helper lê as credenciais desse bloco na hora de cada consulta.
public struct AgentDatabase: Codable, Sendable, Hashable {
    /// O nome curto, que vai no prompt e na consulta ("3print").
    public var name: String
    /// Caminho absoluto do `.env`.
    public var envFile: String
    /// O `DB_HOST` do bloco que vale. Um `.env` pode ter mais de um (produção, só leitura, local).
    public var host: String

    public init(name: String, envFile: String, host: String) {
        self.name = name
        self.envFile = envFile
        self.host = host
    }

    /// Quantos bancos cabem numa ficha.
    public static let maxDatabases = 4
}

/// A conexão lida do `.env`. Só existe na memória do Helper, durante a consulta: não é `Codable`
/// para não ir parar no banco, num log nem no XPC por engano.
public struct DatabaseEndpoint: Sendable, Hashable {
    public var host: String
    public var port: Int
    public var database: String
    public var user: String
    public var password: String

    public init(host: String, port: Int = EnvDatabases.defaultPort, database: String, user: String, password: String) {
        self.host = host
        self.port = port
        self.database = database
        self.user = user
        self.password = password
    }
}

/// Por que o `.env` não deu uma conexão. O texto nunca traz usuário nem senha.
public struct EnvDatabaseProblem: Error, LocalizedError, Sendable, Hashable {
    public let text: String
    public init(_ text: String) { self.text = text }
    public var errorDescription: String? { text }
}

/// As conexões de banco de um `.env` no formato do Laravel: `DB_HOST`, `DB_PORT`, `DB_DATABASE`,
/// `DB_USERNAME` e `DB_PASSWORD`.
///
/// Um arquivo pode repetir essas variáveis (um bloco de produção, outro só de leitura). Cada
/// `DB_HOST` abre um bloco, e as outras variáveis que vêm depois dele, até o próximo `DB_HOST`,
/// são desse bloco. Linha comentada não conta.
public enum EnvDatabases {
    public static let defaultPort = 3306
    /// Os bancos que o Órbita consulta: o valor de `DB_CONNECTION`, quando o arquivo tem um.
    public static let engines: Set<String> = ["mysql", "mariadb"]

    struct Block {
        var host: String
        var values: [String: String] = [:]
    }

    /// As variáveis do arquivo, na ordem, sem as linhas vazias e as comentadas.
    static func assignments(in text: String) -> [(key: String, value: String)] {
        var found: [(String, String)] = []
        for raw in text.split(whereSeparator: \.isNewline) {
            var line = raw.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("export ") { line = String(line.dropFirst(7)).trimmingCharacters(in: .whitespaces) }
            guard !line.isEmpty, !line.hasPrefix("#"), let equals = line.firstIndex(of: "=") else { continue }
            let key = line[..<equals].trimmingCharacters(in: .whitespaces)
            guard !key.isEmpty, key.allSatisfy({ $0.isLetter || $0.isNumber || $0 == "_" }) else { continue }
            found.append((key, value(String(line[line.index(after: equals)...]))))
        }
        return found
    }

    /// O valor de uma linha: entre aspas vale o que está dentro; sem aspas, até o ` #` do comentário.
    static func value(_ raw: String) -> String {
        let text = raw.trimmingCharacters(in: .whitespaces)
        guard let quote = text.first, quote == "\"" || quote == "'" else {
            if let comment = text.range(of: " #") { return text[..<comment.lowerBound].trimmingCharacters(in: .whitespaces) }
            return text
        }
        var result = ""
        var isEscaped = false
        for character in text.dropFirst() {
            if isEscaped {
                switch character {
                case "n" where quote == "\"": result.append("\n")
                case "\"", "\\", "$": result.append(character)
                default: result += "\\" + String(character)
                }
                isEscaped = false
            } else if character == "\\", quote == "\"" {
                isEscaped = true
            } else if character == quote {
                return result
            } else {
                result.append(character)
            }
        }
        // Aspa que não fecha: vale o texto como veio.
        return text
    }

    static func blocks(in text: String) -> [Block] {
        var blocks: [Block] = []
        for (key, value) in assignments(in: text) {
            if key == "DB_HOST" {
                blocks.append(Block(host: value))
            } else if key.hasPrefix("DB_"), !blocks.isEmpty, blocks[blocks.count - 1].values[key] == nil {
                blocks[blocks.count - 1].values[key] = value
            }
        }
        return blocks.filter { !$0.host.isEmpty }
    }

    /// Os hosts do arquivo, na ordem em que aparecem, sem repetir. É o que a ficha mostra para escolher.
    public static func hosts(in text: String) -> [String] {
        var seen: Set<String> = []
        return blocks(in: text).map(\.host).filter { seen.insert($0.lowercased()).inserted }
    }

    /// A conexão do bloco desse host.
    public static func endpoint(in text: String, host: String) throws -> DatabaseEndpoint {
        let wanted = host.trimmingCharacters(in: .whitespaces).lowercased()
        let assignments = assignments(in: text)
        if let engine = assignments.first(where: { $0.key == "DB_CONNECTION" })?.value.lowercased(), !engines.contains(engine) {
            throw EnvDatabaseProblem("o arquivo aponta um banco “\(engine)”, e o Órbita só consulta MySQL.")
        }
        let matching = blocks(in: text).filter { $0.host.lowercased() == wanted }
        guard let block = matching.first else {
            throw EnvDatabaseProblem("o arquivo não tem mais um DB_HOST=\(host). Escolha o host de novo na ficha.")
        }
        guard matching.count == 1 else {
            throw EnvDatabaseProblem("o arquivo tem mais de um bloco com DB_HOST=\(host): deixe um só.")
        }
        guard let database = block.values["DB_DATABASE"], !database.isEmpty,
              let user = block.values["DB_USERNAME"], !user.isEmpty else {
            throw EnvDatabaseProblem("faltam DB_DATABASE e DB_USERNAME depois de DB_HOST=\(host).")
        }
        var port = defaultPort
        if let raw = block.values["DB_PORT"], !raw.isEmpty {
            guard let number = Int(raw), (1...65_535).contains(number) else {
                throw EnvDatabaseProblem("o DB_PORT de \(host) não é uma porta.")
            }
            port = number
        }
        return DatabaseEndpoint(
            host: block.host, port: port, database: database, user: user, password: block.values["DB_PASSWORD"] ?? ""
        )
    }

    /// A conexão lida do arquivo, na hora.
    public static func endpoint(of database: AgentDatabase) throws -> DatabaseEndpoint {
        guard let text = try? String(contentsOfFile: database.envFile, encoding: .utf8) else {
            throw EnvDatabaseProblem("o arquivo \(database.envFile) não pôde ser lido.")
        }
        return try endpoint(in: text, host: database.host)
    }
}
