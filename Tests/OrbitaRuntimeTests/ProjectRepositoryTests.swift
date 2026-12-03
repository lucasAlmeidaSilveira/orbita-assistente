import Foundation
import Testing
import OrbitaCore
import OrbitaProviders
import OrbitaStore
import class OrbitaTestSupport.TemporaryRepository
@testable import OrbitaRuntime

/// Runtime sem WhatsApp, com provedor de fixture: o bastante para projetos, Kepler e Galileo.
struct FlowHarness {
    let database: OrbitaDatabase
    let provider: FixtureProvider
    let service: RuntimeService
    let terminal = FakeTerminal()
    let handoff: TemporaryRepository

    /// - Parameter others: provedores a mais, de outro `ProviderID`, para um agente responder em separado.
    init(
        _ replies: [FixtureProvider.Reply] = [], route: (@Sendable (CompletionRequest) -> FixtureProvider.Reply?)? = nil,
        others: [FixtureProvider] = []
    ) throws {
        database = try OrbitaDatabase.inMemory()
        provider = FixtureProvider(replies, route: route)
        handoff = try TemporaryRepository()
        service = RuntimeService(
            database: database, providers: [provider] + others, keyring: ProviderKeyring(store: InMemorySecretStore()),
            assembler: testAssembler, handoff: ClaudeCodeHandoff(folder: handoff.root.appendingPathComponent("handoff")),
            terminal: terminal, now: { testDate }
        )
    }

    func projects() async -> [Project] {
        guard case .projects(let list) = await service.handle(.projects) else { return [] }
        return list
    }
}

/// Guarda os scripts que seriam abertos no Terminal.
final class FakeTerminal: TerminalLauncher, @unchecked Sendable {
    private let lock = NSLock()
    private var opened: [URL] = []
    var failure: (any Error)?

    var scripts: [URL] { lock.withLock { opened } }

    func open(script: URL) throws {
        if let failure { throw failure }
        lock.withLock { opened.append(script) }
    }
}

@Suite("Projetos com repositório")
struct ProjectRepositoryTests {
    @Test("Salvar com repositório detecta a stack e guarda o caminho com ~ quando dá")
    func detectsStackOnSave() async throws {
        let harness = try FlowHarness()
        let repo = try TemporaryRepository()
        try repo.write(#"{"dependencies":{"next":"15"},"devDependencies":{"tailwindcss":"4"}}"#, to: "package.json")

        let loja = Project(name: "Loja", repositoryPath: "  \(repo.path)/  ")
        #expect(isOK(await harness.service.handle(.upsertProject(loja))))
        let saved = try #require(await harness.projects().first)
        #expect(saved.stack == "Next.js + Tailwind")
        #expect(saved.repositoryPath == (repo.path as NSString).abbreviatingWithTildeInPath)
    }

    @Test("Stack digitada vale; apagar o campo detecta de novo")
    func typedStackWins() async throws {
        let harness = try FlowHarness()
        let repo = try TemporaryRepository()
        try repo.write("", to: "Package.swift")

        var loja = Project(name: "Loja", repositoryPath: repo.path, stack: " SwiftUI + GRDB ")
        #expect(isOK(await harness.service.handle(.upsertProject(loja))))
        #expect(await harness.projects().first?.stack == "SwiftUI + GRDB")

        loja.stack = "  "
        #expect(isOK(await harness.service.handle(.upsertProject(loja))))
        #expect(await harness.projects().first?.stack == "Swift (SwiftPM)")
    }

    @Test("Pasta que não existe é recusada e nada é gravado")
    func refusesMissingFolder() async throws {
        let harness = try FlowHarness()
        let loja = Project(name: "Loja", repositoryPath: "/pasta/que/nao/existe")
        let message = try #require(failureMessage(await harness.service.handle(.upsertProject(loja))))
        #expect(message.contains("/pasta/que/nao/existe"))
        #expect(await harness.projects().isEmpty)
    }

    @Test("Sem repositório, o caminho em branco vira nulo e a stack digitada fica")
    func withoutRepository() async throws {
        let harness = try FlowHarness()
        #expect(isOK(await harness.service.handle(.upsertProject(Project(name: "Loja", repositoryPath: " ", stack: "Shopify")))))
        let saved = try #require(await harness.projects().first)
        #expect(saved.repositoryPath == nil)
        #expect(saved.stack == "Shopify")
    }
}
