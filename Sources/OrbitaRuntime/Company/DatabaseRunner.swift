import Foundation
import OrbitaCore

/// O que cabe no resultado de uma consulta. Não é limite de consumo: é o que impede uma tabela
/// inteira de virar prompt.
public struct DatabaseQueryLimits: Sendable, Hashable {
    /// Linhas por consulta; a que passar é cortada e o agente fica sabendo.
    public var maxRows = 200
    /// Caracteres por célula.
    public var maxCellChars = 300
    /// Caracteres por resultado, somando as células.
    public var maxChars = 12_000
    /// Prazo de uma consulta no banco, em segundos.
    public var statementTimeout: TimeInterval = 30
    /// Prazo para conectar, em segundos.
    public var connectTimeout: TimeInterval = 10

    public init() {}

    public static let standard = DatabaseQueryLimits()
}

/// O que o banco devolveu a uma consulta: as linhas, com as células em texto, ou o erro dele.
public enum DatabaseQueryOutcome: Sendable, Hashable {
    case rows(columns: [String], rows: [[String?]], truncated: Bool)
    case failed(String)
}

/// Roda consultas já conferidas num banco, só para ler. Os testes trocam por um de mentira.
public protocol DatabaseQuerying: Sendable {
    /// Uma resposta por consulta, na ordem.
    func run(_ statements: [String], on endpoint: DatabaseEndpoint, limits: DatabaseQueryLimits) async throws -> [DatabaseQueryOutcome]
}

/// O conector de verdade: o `Sidecars/db-query`, um processo do Node que vive só durante as
/// consultas. A conexão (com a senha) vai pela entrada padrão, nunca por argumento nem por
/// variável de ambiente, e não é gravada em lugar nenhum.
public struct NodeDatabaseRunner: DatabaseQuerying {
    /// Onde o conector mora dentro do pacote: `Contents/Resources/Sidecars/db-query`.
    public struct Installation: Sendable, Hashable {
        public let node: URL
        public let script: URL

        /// `nil` quando o pacote foi montado sem o conector ou o Node não está mais no lugar.
        public static func find(in resources: URL, fileManager: FileManager = .default) -> Installation? {
            let sidecars = resources.appendingPathComponent("Sidecars", isDirectory: true)
            let script = sidecars.appendingPathComponent("db-query/dist/main.js")
            guard fileManager.fileExists(atPath: script.path) else { return nil }
            let recorded = (try? String(contentsOf: sidecars.appendingPathComponent("node-path"), encoding: .utf8))?
                .trimmingCharacters(in: .whitespacesAndNewlines)
            let candidates = [recorded, "/opt/homebrew/bin/node", "/usr/local/bin/node"].compactMap { $0 }
            guard let node = candidates.first(where: { !$0.isEmpty && fileManager.isExecutableFile(atPath: $0) }) else {
                return nil
            }
            return Installation(node: URL(fileURLWithPath: node), script: script)
        }
    }

    /// Quanto da resposta do conector o Helper lê.
    static let outputLimit = 2_000_000

    let installation: Installation
    let runner = SystemCommandRunner()

    public init(_ installation: Installation) {
        self.installation = installation
    }

    private struct Response: Decodable {
        struct Item: Decodable {
            let columns: [String]?
            let rows: [[String?]]?
            let truncated: Bool?
            let error: String?
        }

        let results: [Item]
    }

    /// O pedido ao conector, em JSON (`docs/CONTRACTS.md`, seção 9).
    static func request(_ statements: [String], on endpoint: DatabaseEndpoint, limits: DatabaseQueryLimits) throws -> Data {
        let body: [String: Any] = [
            "host": endpoint.host, "port": endpoint.port, "database": endpoint.database,
            "user": endpoint.user, "password": endpoint.password,
            "statements": statements,
            "maxRows": limits.maxRows, "maxCellChars": limits.maxCellChars, "maxChars": limits.maxChars,
            "statementTimeoutMs": Int(limits.statementTimeout * 1_000), "connectTimeoutMs": Int(limits.connectTimeout * 1_000),
        ]
        return try JSONSerialization.data(withJSONObject: body)
    }

    static func outcomes(from output: String, count: Int) throws -> [DatabaseQueryOutcome] {
        guard let response = try? JSONDecoder().decode(Response.self, from: Data(output.utf8)), response.results.count == count else {
            throw CommandFailure("O conector de banco de dados respondeu fora do formato.")
        }
        return response.results.map { item in
            if let error = item.error { return .failed(error) }
            return .rows(columns: item.columns ?? [], rows: item.rows ?? [], truncated: item.truncated ?? false)
        }
    }

    public func run(
        _ statements: [String], on endpoint: DatabaseEndpoint, limits: DatabaseQueryLimits
    ) async throws -> [DatabaseQueryOutcome] {
        guard !statements.isEmpty else { return [] }
        let input = try Self.request(statements, on: endpoint, limits: limits)
        // Cada consulta abre a conexão dela: o prazo é o de todas, com folga.
        let timeout = Double(statements.count) * (limits.connectTimeout + limits.statementTimeout + 5) + 10
        let result = try await runner.run(
            installation.node.path, [installation.script.path], in: nil, timeout: timeout, input: input,
            outputLimit: Self.outputLimit
        )
        guard result.succeeded else {
            throw CommandFailure("O conector de banco de dados falhou: \(result.reason)")
        }
        return try Self.outcomes(from: result.output, count: statements.count)
    }
}
