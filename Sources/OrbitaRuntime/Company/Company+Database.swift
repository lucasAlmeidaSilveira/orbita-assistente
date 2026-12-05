import Foundation
import OrbitaCore

/// As consultas a banco de dados (`docs/ARCHITECTURE.md`, "Banco de dados, passo a passo"). Quem
/// tem a habilidade pede as consultas na saída do turno; o Helper confere que cada uma é só de
/// leitura, lê a conexão do `.env` apontado na ficha, roda pelo conector e chama o agente de novo,
/// no mesmo turno, com o resultado. O modelo nunca vê usuário nem senha, e nada grava no banco.
extension Company {
    /// Em quantas rodadas de um turno o agente pode pedir consultas: o turno tem até uma chamada a
    /// mais do que isso. Não é limite de consumo: é o que impede o turno de andar em círculo.
    static let queryRounds = 3
    /// Consultas por rodada.
    static let queriesPerRound = 5

    /// O que o turno pode com banco: `nil` para quem não tem a habilidade.
    func databaseContext(for agent: Agent, readings: [TurnAssembler.QueryReading], round: Int) -> TurnAssembler.DatabaseContext? {
        guard agent.skills.contains(.database) else { return nil }
        return TurnAssembler.DatabaseContext(
            names: agent.databases.map(\.name), readings: readings, roundsLeft: max(0, Self.queryRounds + 1 - round)
        )
    }

    /// Roda as consultas de uma rodada. Cada uma é conferida antes: o banco é da ficha do agente e
    /// a instrução é só de leitura. A que não passa volta recusada, com o motivo; as outras seguem.
    func runQueries(_ queries: [TurnOutput.Query], of agent: Agent) async -> [TurnAssembler.QueryReading] {
        var readings: [TurnAssembler.QueryReading] = []
        /// As que passaram, por banco: o índice em `readings` e a consulta pronta.
        var accepted: [String: [(index: Int, sql: String)]] = [:]
        for (index, query) in queries.enumerated() {
            let name = query.database.trimmingCharacters(in: .whitespacesAndNewlines)
            var reading = TurnAssembler.QueryReading(database: name, sql: query.sql, result: .refused(""))
            if index >= Self.queriesPerRound {
                reading.result = .refused("só \(Self.queriesPerRound) consultas por rodada: esta ficou de fora.")
            } else if let database = agent.databases.first(where: { $0.name.lowercased() == name.lowercased() }) {
                switch ReadOnlySQL.check(query.sql) {
                case .success(let sql):
                    reading.database = database.name
                    accepted[database.name, default: []].append((index, sql))
                case .failure(let refusal):
                    reading.result = .refused(refusal.text)
                }
            } else {
                let names = agent.databases.map(\.name).joined(separator: ", ")
                reading.result = .refused("“\(name)” não está nos seus bancos" + (names.isEmpty ? "." : " (\(names))."))
            }
            readings.append(reading)
        }

        for database in agent.databases {
            guard let items = accepted[database.name] else { continue }
            var outcomes: [DatabaseQueryOutcome]
            do {
                guard let databaseRunner else {
                    throw CommandFailure("O conector de banco de dados não está instalado nesta cópia do app.")
                }
                // A conexão é lida do .env agora e só existe durante a consulta.
                let endpoint = try EnvDatabases.endpoint(of: database)
                outcomes = try await databaseRunner.run(items.map(\.sql), on: endpoint, limits: .standard)
                guard outcomes.count == items.count else { throw CommandFailure("O conector de banco de dados respondeu fora do formato.") }
            } catch let problem as EnvDatabaseProblem {
                outcomes = items.map { _ in .failed("A conexão de “\(database.name)” não foi lida: \(problem.text)") }
            } catch {
                outcomes = items.map { _ in .failed(Self.text(of: error)) }
            }
            for (item, outcome) in zip(items, outcomes) {
                switch outcome {
                case .rows(let columns, let rows, let truncated):
                    readings[item.index].result = .rows(columns: columns, rows: rows, truncated: truncated)
                case .failed(let reason):
                    readings[item.index].result = .failed(reason)
                }
            }
        }
        return readings
    }

    /// O aviso da conversa: o que o agente consultou no turno, para o usuário ver.
    static func querySummary(_ readings: [TurnAssembler.QueryReading], by planet: String) -> String {
        let lines = readings.map { reading -> String in
            let outcome: String
            switch reading.result {
            case .rows(_, let rows, let truncated):
                outcome = (rows.count == 1 ? "1 linha" : "\(rows.count) linhas") + (truncated ? ", cortado" : "")
            case .refused(let reason):
                outcome = "recusada: \(PromptText.oneLine(reason, limit: 200))"
            case .failed(let reason):
                outcome = "não rodou: \(PromptText.oneLine(reason, limit: 200))"
            }
            return "- \(reading.database): \(PromptText.oneLine(reading.sql, limit: 240)) → \(outcome)"
        }
        return "\(planet) consultou o banco de dados neste turno, só para ler:\n" + lines.joined(separator: "\n")
    }

    /// Por que um banco novo da ficha não serve; `nil` quando todos servem. Só os que mudaram são
    /// conferidos: o arquivo precisa existir e ter a conexão desse host.
    func databaseProblem(in edited: Agent, from current: Agent) -> AgentIssue? {
        for database in edited.databases where !current.databases.contains(database) {
            do {
                _ = try EnvDatabases.endpoint(of: database)
            } catch {
                let reason = (error as? EnvDatabaseProblem)?.text ?? "o arquivo não pôde ser lido."
                return AgentIssue(field: "databases", message: "Banco “\(database.name)”: \(reason)")
            }
        }
        return nil
    }
}
