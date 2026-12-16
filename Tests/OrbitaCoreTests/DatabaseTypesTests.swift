import Foundation
import Testing
@testable import OrbitaCore

/// A habilidade Banco de dados nos tipos: o banco na ficha, a conexão lida do `.env` e as
/// consultas na saída do turno.
@Suite("Banco de dados: tipos")
struct DatabaseTypesTests {
    private static let date = Date(timeIntervalSince1970: 1_796_212_800)

    /// Um `.env` como o de um projeto Laravel: produção e só leitura ativos, o local comentado.
    static let env = """
        APP_NAME=Loja
        DB_CONNECTION=mysql
        #DB Produção
        DB_HOST=loja.cluster-abc.us-east-1.rds.amazonaws.com
        DB_PORT=3306
        DB_DATABASE=loja
        DB_USERNAME=escritor
        DB_PASSWORD="senha#de=producao"

        #DB Read Only
        DB_HOST=loja.cluster-ro-abc.us-east-1.rds.amazonaws.com
        DB_PORT=3307
        DB_DATABASE=loja_leitura
        DB_USERNAME=leitor
        DB_PASSWORD='só leitura $1'

        #DB Local
        # DB_HOST=127.0.0.1
        # DB_PASSWORD=password
        REDIS_CACHE_DB=1
        """

    private static func agent(skills: Set<Skill> = [.database], databases: [AgentDatabase] = []) -> Agent {
        Agent(
            id: AgentID("netuno"), planet: "Netuno", role: "Banco de dados", context: "Você é o Netuno.", skills: skills,
            databases: databases, createdAt: date
        )
    }

    @Test("Cada DB_HOST abre um bloco, e a conexão é a do host escolhido; linha comentada não conta")
    func blocks() throws {
        #expect(EnvDatabases.hosts(in: Self.env) == [
            "loja.cluster-abc.us-east-1.rds.amazonaws.com", "loja.cluster-ro-abc.us-east-1.rds.amazonaws.com",
        ])
        let reader = try EnvDatabases.endpoint(in: Self.env, host: "LOJA.cluster-ro-abc.us-east-1.rds.amazonaws.com")
        #expect(reader == DatabaseEndpoint(
            host: "loja.cluster-ro-abc.us-east-1.rds.amazonaws.com", port: 3307, database: "loja_leitura", user: "leitor",
            password: "só leitura $1"
        ))
        // O bloco de produção tem a senha dele, e o de leitura não a herda.
        let writer = try EnvDatabases.endpoint(in: Self.env, host: "loja.cluster-abc.us-east-1.rds.amazonaws.com")
        #expect(writer.user == "escritor" && writer.password == "senha#de=producao" && writer.database == "loja")
    }

    @Test("Aspas, comentário no fim da linha, export e porta que falta")
    func values() throws {
        let env = """
            export DB_HOST = db.local   # o de casa
            DB_DATABASE="minha \\"loja\\""
            DB_USERNAME=root
            DB_PASSWORD=
            """
        let endpoint = try EnvDatabases.endpoint(in: env, host: "db.local")
        #expect(endpoint == DatabaseEndpoint(host: "db.local", port: 3306, database: "minha \"loja\"", user: "root", password: ""))
    }

    @Test("O que não dá uma conexão volta com o motivo, sem usuário nem senha")
    func problems() {
        func problem(_ env: String, host: String = "db.local") -> String {
            do {
                _ = try EnvDatabases.endpoint(in: env, host: host)
                return ""
            } catch {
                return (error as? EnvDatabaseProblem)?.text ?? "outro erro"
            }
        }
        #expect(problem(Self.env, host: "outro.host").contains("não tem mais um DB_HOST=outro.host"))
        #expect(problem("DB_HOST=db.local\nDB_PASSWORD=segredo").contains("faltam DB_DATABASE e DB_USERNAME"))
        #expect(problem("DB_HOST=db.local\nDB_DATABASE=a\nDB_USERNAME=b\nDB_PORT=muitas").contains("não é uma porta"))
        #expect(problem("DB_CONNECTION=pgsql\nDB_HOST=db.local\nDB_DATABASE=a\nDB_USERNAME=b").contains("só consulta MySQL"))
        #expect(problem("DB_HOST=db.local\nDB_DATABASE=a\nDB_USERNAME=b\nDB_HOST=db.local\nDB_DATABASE=c\nDB_USERNAME=d").contains("mais de um bloco"))
        for text in [problem("DB_HOST=db.local\nDB_PASSWORD=segredo"), problem(Self.env, host: "outro.host")] {
            #expect(!text.contains("segredo") && !text.contains("leitor") && !text.contains("producao"))
        }
        // O arquivo que não existe.
        #expect(throws: EnvDatabaseProblem.self) {
            try EnvDatabases.endpoint(of: AgentDatabase(name: "loja", envFile: "/nao/existe/.env", host: "db.local"))
        }
    }

    @Test("A ficha gravada antes da habilidade abre sem bancos, e a com bancos volta igual do JSON")
    func ficha() throws {
        let database = AgentDatabase(name: "loja", envFile: "/Users/x/Dev/loja/.env", host: "db.local")
        let agent = Self.agent(databases: [database])
        #expect(try OrbitaJSON.decode(Agent.self, from: try OrbitaJSON.encode(agent)) == agent)

        // A ficha de antes: o mesmo JSON, sem o campo.
        var fields = try #require(JSONSerialization.jsonObject(with: try OrbitaJSON.encode(Self.agent(skills: [.code]))) as? [String: Any])
        #expect(fields.removeValue(forKey: "databases") != nil)
        let back = try OrbitaJSON.decode(Agent.self, from: try JSONSerialization.data(withJSONObject: fields))
        #expect(back.databases.isEmpty && back.skills == [.code])
        #expect(Skill(rawValue: "database") == .database)
        #expect(Skill.allCases.sorted() == [.coordinate, .readWhatsApp, .web, .code, .review, .database, .api, .connectors, .prompts])
    }

    @Test("Banco na ficha pede a habilidade, nome único, caminho absoluto e o host escolhido")
    func validation() {
        let validator = AgentValidator()
        let good = AgentDatabase(name: "loja", envFile: "/Users/x/Dev/loja/.env", host: "db.local")
        #expect(validator.validate(Self.agent(databases: [good]), existing: [], mode: .create).isEmpty)
        func fields(_ agent: Agent) -> [String] { validator.validate(agent, existing: [], mode: .create).map(\.field) }
        #expect(fields(Self.agent(skills: [], databases: [good])) == ["databases"])
        #expect(fields(Self.agent(databases: [AgentDatabase(name: "", envFile: "loja/.env", host: "")])) == ["databases", "databases", "databases"])
        #expect(fields(Self.agent(databases: [good, AgentDatabase(name: "LOJA", envFile: "/b/.env", host: "x")])) == ["databases"])
        let many = (1...5).map { AgentDatabase(name: "b\($0)", envFile: "/b\($0)/.env", host: "h") }
        #expect(fields(Self.agent(databases: many)) == ["databases"])
        // Sem o host, a mensagem manda escolher.
        let issue = validator.validate(Self.agent(databases: [AgentDatabase(name: "loja", envFile: "/a/.env", host: " ")]), existing: [], mode: .create).first
        #expect(issue?.message == "Escolha qual host do .env vale para “loja”.")
    }

    @Test("A ficha proposta em texto não traz bancos: os de agora ficam, e saem com a habilidade")
    func draft() {
        let current = Self.agent(databases: [AgentDatabase(name: "loja", envFile: "/a/.env", host: "db.local")])
        let kept = AgentDraft(planet: "Netuno", role: "Banco", context: "Novo.", skills: [.database, .web]).applied(to: current)
        #expect(kept.databases == current.databases)
        let dropped = AgentDraft(planet: "Netuno", role: "Banco", context: "Novo.", skills: [.web]).applied(to: current)
        #expect(dropped.databases.isEmpty)
    }

    @Test("A saída do turno traz as consultas; sem o campo, nenhuma; a vazia sai")
    func queries() throws {
        let output = try OrbitaJSON.decode(TurnOutput.self, from: #"""
            {"messages":[],"queries":[{"database":"loja","sql":"SELECT 1"},{"database":"loja","sql":"  "}],
             "memory":{"update":false,"text":""}}
            """#)
        #expect(output.queries == [TurnOutput.Query(database: "loja", sql: "SELECT 1")])
        let none = try OrbitaJSON.decode(TurnOutput.self, from: #"{"messages":[],"memory":{"update":false,"text":""}}"#)
        #expect(none.queries.isEmpty)
        #expect(TurnOutput.jsonSchema.contains(#""queries":{"items":{"additionalProperties":false,"properties":{"database":{"type":"string"},"sql":{"type":"string"}}"#))
        // O Lume e os agentes com Prompts podem dar a habilidade.
        #expect(TurnOutput.jsonSchema.contains(#""database""#) && ReceptionTurn.jsonSchema.contains(#""database""#))
    }
}
