import Foundation
import Testing
import OrbitaCore
import OrbitaProviders
import OrbitaStore
@testable import OrbitaRuntime

/// A retomada: a demanda aberta que ficou sem ninguém chamado acorda o responsável, sem passar por cima
/// do que espera o usuário, do que ele mandou parar nem de uma falha, e sem chamar para sempre.
@Suite("Empresa: retomar as demandas paradas")
struct CompanyResumeTests {
    private struct Timeout: Error {}

    /// Um relógio que só anda quando o teste manda.
    private final class Clock: @unchecked Sendable {
        private let lock = NSLock()
        private var minutes = 0.0
        var now: Date { lock.withLock { testDate.addingTimeInterval(minutes * 60) } }
        func advance(_ amount: Double) { lock.withLock { minutes += amount } }
    }

    private static let io = AgentID(planet: "Io")
    private static let tita = AgentID(planet: "Titã")

    private static func output(text: String? = nil, proposals: String = "") -> FixtureProvider.Reply {
        let messages = text.map { #"{"conversation":"c1","text":"\#($0)","mentions":[]}"# } ?? ""
        return .json(#"""
            {"messages":[\#(messages)],"newConversations":[],"demandUpdates":[],
             "newDemands":[],"proposals":[\#(proposals)],"memory":{"update":false,"text":""}}
            """#)
    }

    private static func company(
        shift: Bool = true, route: @escaping @Sendable (CompletionRequest) -> FixtureProvider.Reply? = { _ in output() }
    ) async throws -> (Company, FixtureProvider, OrbitaDatabase, Clock) {
        let database = try OrbitaDatabase.inMemory()
        for planet in ["Io", "Titã"] {
            try await database.agents.upsert(Agent(
                id: AgentID(planet: planet), planet: planet, role: "Cargo", context: "Você é \(planet).", createdAt: testDate
            ))
        }
        let clock = Clock()
        let provider = FixtureProvider([], route: route)
        let company = Company(database: database, provider: provider, calendar: Calendar(identifier: .gregorian), now: { clock.now })
        try await company.start()
        if shift { _ = await company.handle(.setShift(true)) }
        return (company, provider, database, clock)
    }

    private static func quiet(_ company: Company) async throws {
        for _ in 0..<2_000 {
            guard case .snapshot(let snapshot) = await company.handle(.snapshot) else { throw Timeout() }
            if !snapshot.activity.values.contains(where: \.isBusy) { return }
            try await Task.sleep(for: .milliseconds(3))
        }
        throw Timeout()
    }

    /// Uma demanda do agente, com o primeiro turno dela já terminado.
    @discardableResult
    private static func demand(_ company: Company, _ title: String, _ assignee: AgentID = io) async throws -> ConversationDetail {
        guard case .conversation(let detail) = await company.handle(.createDemand(DemandDraft(title: title, assignee: assignee))) else {
            throw Timeout()
        }
        try await quiet(company)
        return detail
    }

    private static func round(_ company: Company, _ clock: Clock, after minutes: Double) async throws {
        clock.advance(minutes)
        await company.resumeIdleDemands()
        try await quiet(company)
    }

    private static func resumed(_ provider: FixtureProvider) -> Int {
        provider.requests.filter { $0.user.contains("é sua e está parada") }.count
    }

    @Test("A demanda aberta sem ninguém chamado acorda o responsável depois de um tempo parada, e não antes")
    func resumes() async throws {
        let (company, provider, database, clock) = try await Self.company()
        try await Self.demand(company, "Backend")
        #expect(provider.requests.count == 1)
        try await Self.round(company, clock, after: 9)
        #expect(Self.resumed(provider) == 0)
        try await Self.round(company, clock, after: 1)
        #expect(Self.resumed(provider) == 1)
        #expect(provider.requests.last?.user.contains("- A demanda d1 é sua e está parada (conversa c1)") == true)
        #expect(try await database.pendings.waiting().isEmpty)
    }

    @Test("Dois responsáveis são chamados na mesma ronda; o que tem duas demandas paradas recebe a primeira do quadro")
    func oncePerAgent() async throws {
        let (company, provider, database, clock) = try await Self.company()
        let first = try await Self.demand(company, "Uma do Io")
        try await Self.demand(company, "Outra do Io")
        try await Self.demand(company, "Da Titã", Self.tita)
        try await Self.round(company, clock, after: 10)
        #expect(Self.resumed(provider) == 2)
        let demand = try #require(first.conversation.demandID)
        #expect(try await database.pendings.resumes(of: demand).count == 1)
    }

    @Test("Com o expediente desligado, uma proposta esperando ou a demanda em pede você, nada é retomado")
    func waitsForUser() async throws {
        let (off, offProvider, _, offClock) = try await Self.company(shift: false)
        try await Self.demand(off, "Guardada")
        try await Self.round(off, offClock, after: 60)
        #expect(offProvider.requests.isEmpty)

        let question = #"{"kind":"decision","conversation":"c1","agent":"","planet":"","role":"","context":"","skills":[],"model":"","text":"Posso?"}"#
        let (asking, askingProvider, _, askingClock) = try await Self.company(route: { _ in Self.output(proposals: question) })
        try await Self.demand(asking, "Com pergunta")
        try await Self.round(asking, askingClock, after: 60)
        #expect(askingProvider.requests.count == 1)

        let (company, provider, _, clock) = try await Self.company()
        let detail = try await Self.demand(company, "Do usuário")
        _ = await company.handle(.updateDemand(try #require(detail.conversation.demandID), DemandChange(state: .needsYou)))
        try await Self.quiet(company)
        try await Self.round(company, clock, after: 60)
        #expect(Self.resumed(provider) == 0)
    }

    @Test("O que o usuário mandou parar só volta quando ele fala, e quem falhou não repete sozinho")
    func respectsStopAndFailure() async throws {
        let (company, provider, _, clock) = try await Self.company()
        let detail = try await Self.demand(company, "Parada por mim")
        await company.notice("\(Company.stoppedByUser)Io.", in: detail.conversation.id)
        try await Self.round(company, clock, after: 60)
        #expect(Self.resumed(provider) == 0)
        _ = await company.handle(.send(conversation: detail.conversation.id, text: "Pode seguir."))
        try await Self.quiet(company)
        try await Self.round(company, clock, after: 10)
        #expect(Self.resumed(provider) == 1)

        let (failing, failed, _, failingClock) = try await Self.company(route: { _ in .failure(ProviderError.truncated) })
        try await Self.demand(failing, "Que falha")
        try await Self.round(failing, failingClock, after: 60)
        #expect(failed.requests.count == 1)
    }

    @Test("A espera dobra a cada retomada, para na quarta com um aviso só, e recomeça quando outra demanda fecha")
    func stopsAndRestarts() async throws {
        let (company, provider, database, clock) = try await Self.company()
        let stuck = try await Self.demand(company, "Depende da outra")
        let other = try await Self.demand(company, "A outra", Self.tita)
        _ = await company.handle(.updateDemand(try #require(other.conversation.demandID), DemandChange(state: .needsYou)))
        try await Self.quiet(company)

        for (index, minutes) in [10.0, 20, 40, 80].enumerated() {
            try await Self.round(company, clock, after: minutes - 1)
            #expect(Self.resumed(provider) == index)
            try await Self.round(company, clock, after: 1)
            #expect(Self.resumed(provider) == index + 1)
        }
        for _ in 0..<3 { try await Self.round(company, clock, after: 600) }
        #expect(Self.resumed(provider) == 4)
        let notices = try await database.conversations.messages(of: stuck.conversation.id, limit: 100).filter { $0.text == Company.resumeEnded }
        #expect(notices.count == 1)

        clock.advance(1)
        _ = await company.handle(.updateDemand(try #require(other.conversation.demandID), DemandChange(state: .done)))
        try await Self.quiet(company)
        try await Self.round(company, clock, after: 10)
        #expect(Self.resumed(provider) == 5)
    }

    @Test("A aprovação que o Órbita deu sozinho não passa à frente na fila; a do usuário passa")
    func automaticIsNotTheUser() async throws {
        let (company, _, database, _) = try await Self.company()
        let detail = try await Self.demand(company, "Com propostas")
        for automatic in [true, false] {
            let proposal = Proposal(
                conversationID: detail.conversation.id, demandID: detail.conversation.demandID, author: .agent(Self.io),
                kind: .decision("Sigo?"), title: "Decisão", detail: "", createdAt: testDate
            )
            try await database.proposals.insert(proposal)
            try await database.proposals.resolve(proposal.id, as: .approved, note: nil, automatic: automatic, at: testDate)
            let pending = Pending(
                agent: Self.io, reason: .proposalAnswered(proposal: proposal.id, conversation: detail.conversation.id, inDirect: false),
                createdAt: testDate
            )
            #expect(await company.waitsForUser([pending]) == !automatic)
        }
    }
}

/// Os turnos rodam juntos: o que fala com o `origin` sai um por vez em cada repositório.
@Suite("Código: uma busca por vez em cada repositório")
struct RepositoryTransferTests {
    /// Conta quantos `fetch` de cada repositório rodam ao mesmo tempo.
    private final class CountingRunner: CommandRunning, @unchecked Sendable {
        private let lock = NSLock()
        private var running: [String: Int] = [:]
        private var highest: [String: Int] = [:]
        private var total = 0
        private var together = 0
        var most: [String: Int] { lock.withLock { highest } }
        /// Quantos rodaram juntos, somando os repositórios.
        var mostTogether: Int { lock.withLock { together } }

        func run(_ executable: String, _ arguments: [String], in directory: String?, timeout: TimeInterval) async throws -> CommandResult {
            guard arguments.contains("fetch"), arguments.contains("origin") else { return CommandResult(output: "0") }
            let repository = arguments[1]
            lock.withLock {
                running[repository, default: 0] += 1
                total += 1
                highest[repository] = max(highest[repository] ?? 0, running[repository]!)
                together = max(together, total)
            }
            try await Task.sleep(for: .milliseconds(30))
            lock.withLock { running[repository]! -= 1; total -= 1 }
            return CommandResult()
        }
    }

    @Test("Turnos juntos no mesmo repositório atualizam a base um de cada vez; em repositórios diferentes, ao mesmo tempo")
    func oneAtATime() async throws {
        let runner = CountingRunner()
        let folder = FileManager.default.temporaryDirectory.path
        let repositories = ["/repo-a-\(UUID().uuidString)", "/repo-b-\(UUID().uuidString)"]
        await withTaskGroup(of: Void.self) { group in
            for index in 0..<8 {
                group.addTask {
                    // Cada turno tem o próprio `CodeWorkspace`, como as órbitas.
                    let workspace = CodeWorkspace(tools: CodeTools(runner: runner, gh: nil))
                    _ = await workspace.baseStatus(CodeGrant(
                        demandID: UUID(), agentID: AgentID("io"), repository: "r", repositoryPath: repositories[index % 2],
                        folder: folder, branch: "feat/parte-\(index)", baseBranch: "main", createdAt: testDate
                    ))
                }
            }
        }
        #expect(runner.most == [repositories[0]: 1, repositories[1]: 1])
        #expect(runner.mostTogether == 2)
    }
}
