import Foundation
import Testing
import OrbitaCore
import OrbitaProviders
import OrbitaStore
@testable import OrbitaRuntime

/// O executor das ações aprovadas: o arquivo não sai da pasta, nem por link, e o comando roda no
/// sandbox do macOS, escrevendo só na pasta e sem ler as pastas protegidas.
@Suite("Ações aprovadas: o executor")
struct ActionExecutorTests {
    private let base = FileManager.default.temporaryDirectory.appendingPathComponent("orbita-acao-\(UUID().uuidString)", isDirectory: true)

    private var folder: URL { base.appendingPathComponent("site", isDirectory: true) }
    private var outside: URL { base.appendingPathComponent("fora", isDirectory: true) }
    private var home: URL { base.appendingPathComponent("casa", isDirectory: true) }

    private func prepare() throws -> ActionExecutor {
        let temporary = base.appendingPathComponent("tmp", isDirectory: true)
        for url in [folder, outside, temporary, home.appendingPathComponent(".ssh")] {
            try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        }
        try Data("segredo".utf8).write(to: home.appendingPathComponent(".ssh/id"))
        // A temporária do comando é outra pasta: a de verdade contém a do teste, e o sandbox a libera.
        return ActionExecutor(home: home.path, temporaryDirectory: temporary.path)
    }

    private func cleanUp() {
        try? FileManager.default.removeItem(at: base)
    }

    private func write(_ path: String, _ content: String = "oi") -> AgentAction {
        AgentAction(kind: .writeFile, folder: folder.path, path: path, content: content)
    }

    @Test("Cria e atualiza o arquivo dentro da pasta, com as pastas do caminho")
    func writes() async throws {
        let executor = try prepare()
        defer { cleanUp() }
        let created = await executor.run(write("notas/hoje.md", "primeira"))
        #expect(created.done)
        #expect(created.summary == "Criou notas/hoje.md em site.")
        let updated = await executor.run(write("notas/hoje.md", "segunda"))
        #expect(updated.summary == "Atualizou notas/hoje.md em site.")
        #expect(try String(contentsOf: folder.appendingPathComponent("notas/hoje.md"), encoding: .utf8) == "segunda")
    }

    @Test("Um link dentro da pasta não leva o arquivo para fora")
    func symlinks() async throws {
        let executor = try prepare()
        defer { cleanUp() }
        try FileManager.default.createSymbolicLink(at: folder.appendingPathComponent("atalho"), withDestinationURL: outside)
        let throughFolder = await executor.run(write("atalho/x.md"))
        #expect(!throughFolder.done)
        #expect(throughFolder.summary.hasSuffix("o caminho sai da pasta."))
        let target = outside.appendingPathComponent("alvo.md")
        try Data("original".utf8).write(to: target)
        try FileManager.default.createSymbolicLink(at: folder.appendingPathComponent("link.md"), withDestinationURL: target)
        let throughFile = await executor.run(write("link.md", "trocado"))
        #expect(!throughFile.done)
        #expect(throughFile.summary.hasSuffix("o arquivo é um link."))
        #expect(try String(contentsOf: target, encoding: .utf8) == "original")
        #expect(!FileManager.default.fileExists(atPath: outside.appendingPathComponent("x.md").path))
    }

    @Test("O comando roda na pasta, escreve nela e é barrado fora dela e nas pastas protegidas")
    func commandInSandbox() async throws {
        let executor = try prepare()
        defer { cleanUp() }
        let action = AgentAction(
            kind: .runCommand, folder: folder.path,
            command: "echo dentro > a.txt; echo fora > ../fora/b.txt; cat \(home.path)/.ssh/id"
        )
        let outcome = await executor.run(action, timeout: 30)
        #expect(outcome.done)
        #expect(outcome.summary.hasSuffix("em site (com erro)."))
        #expect(try String(contentsOf: folder.appendingPathComponent("a.txt"), encoding: .utf8) == "dentro\n")
        #expect(!FileManager.default.fileExists(atPath: outside.appendingPathComponent("b.txt").path))
        let text = outcome.steps.map(\.text).joined(separator: "\n")
        #expect(text.contains("Operation not permitted") || text.contains("operation not permitted"))
        #expect(!text.contains("segredo"))
        #expect(outcome.steps.last == ReasoningStep(kind: .warning, text: "Saiu com o código 1."))
    }

    @Test("O comando que passa do prazo é encerrado")
    func timeout() async throws {
        let executor = try prepare()
        defer { cleanUp() }
        let outcome = await executor.run(AgentAction(kind: .runCommand, folder: folder.path, command: "sleep 30"), timeout: 0.5)
        #expect(outcome.summary.hasSuffix("mas passou do prazo."))
    }

    @Test("O perfil do sandbox nega escrita fora, rede e leitura das protegidas, com os caminhos só em parâmetros")
    func profile() {
        let profile = ActionExecutor.profile(protectedCount: 2)
        #expect(profile.contains("(deny file-write*)"))
        #expect(profile.contains("(deny network*)"))
        #expect(profile.contains(#"(deny file-read* (subpath (param "P0")) (subpath (param "P1")))"#))
        #expect(!profile.contains("/Users"))
    }
}

/// A ação que chega ao barramento, pelo `RuntimeService`: confere de novo com o manifesto de agora
/// e grava o resultado no log do agente, sem tokens.
@Suite("Ações aprovadas: no runtime")
struct ActionRuntimeTests {
    @Test("A ação roda e vira decisão “agiu”; sem a escrita na pasta, vira falha sem rodar")
    func performsAndRecords() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("orbita-acao-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let site = root.appendingPathComponent("site", isDirectory: true)
        try FileManager.default.createDirectory(at: site, withIntermediateDirectories: true)
        var manifest = makeManifest("vega", trigger: .manual, permissions: [.writeFiles, .createNotes], outputs: [.summary])
        manifest.tools = AgentTools(folders: [FolderGrant(path: site.path, canWrite: true)])
        let harness = try FlowHarness()
        try await harness.database.manifests.insert([manifest])
        try await harness.service.start()

        let action = AgentAction(kind: .writeFile, folder: site.path, path: "nota.md", content: "oi")
        let event = OrbitEvent(emitter: .agent(AgentID("vega")), payload: .action(action), createdAt: testDate)
        try await harness.database.events.append([event])
        await harness.service.perform(action, from: event)
        try await eventually { (try? await harness.database.decisions.query(DecisionQuery(agents: [AgentID("vega")])).count) == 1 }
        let done = try #require(try await harness.database.decisions.query(DecisionQuery(agents: [AgentID("vega")])).first)
        #expect(done.verdict == .acted)
        #expect(done.summary == "Criou nota.md em site.")
        #expect(done.input == event.id)
        #expect(done.usage.inputTokens == 0)
        #expect(FileManager.default.fileExists(atPath: site.appendingPathComponent("nota.md").path))

        // A pasta perdeu a escrita depois do pedido: o guarda recusa na hora de executar.
        manifest.tools = AgentTools(folders: [FolderGrant(path: site.path)])
        try await harness.database.manifests.upsert(manifest)
        try await harness.service.start()
        let again = AgentAction(kind: .writeFile, folder: site.path, path: "outra.md", content: "oi")
        await harness.service.perform(again, from: OrbitEvent(emitter: .agent(AgentID("vega")), payload: .action(again), createdAt: testDate))
        try await eventually { (try? await harness.database.decisions.query(DecisionQuery(agents: [AgentID("vega")])).count) == 2 }
        let blocked = try #require(try await harness.database.decisions.query(DecisionQuery(agents: [AgentID("vega")])).first)
        #expect(blocked.verdict == .failed)
        #expect(blocked.summary.contains("não é uma pasta com escrita"))
        #expect(!FileManager.default.fileExists(atPath: site.appendingPathComponent("outra.md").path))
    }

    @Test("O planeta com ferramentas usa o Claude Code do roteador, mesmo com a chave escolhida")
    func toolPlanetsUseClaudeCode() async throws {
        let key = FixtureProvider([])
        let code = FixtureProvider([])
        let router = AnthropicAccessProvider(
            apiKey: key, claudeCode: code,
            connection: ClaudeCodeConnection(workspace: ClaudeCodeWorkspace(
                folder: FileManager.default.temporaryDirectory.appendingPathComponent("orbita-roteador-\(UUID().uuidString)")
            )),
            access: .apiKey
        )
        let service = RuntimeService(
            database: try OrbitaDatabase.inMemory(), providers: [router], keyring: ProviderKeyring(store: InMemorySecretStore()),
            assembler: testAssembler, now: { testDate }
        )
        var tools = makeManifest("vega", trigger: .manual, permissions: [.createNotes], outputs: [.summary])
        tools.tools = AgentTools()
        #expect(await service.provider(for: tools) as? FixtureProvider === code)
        #expect(await service.provider(for: makeManifest()) as? AnthropicAccessProvider === router)
    }
}

@Suite("Ações aprovadas: o aviso do pedido")
struct ActionNoticeTests {
    @Test("O aviso diz o comando inteiro numa linha, cortado em 200 caracteres, e o arquivo com o tamanho")
    func notice() {
        #expect(RuntimeService.actionNotice(AgentAction(kind: .runCommand, folder: "/Users/x/Dev/site", command: "npm ci\nnpm run build")) == "Roda “npm ci ⏎ npm run build” em site.")
        let long = String(repeating: "a", count: 250)
        #expect(RuntimeService.actionNotice(AgentAction(kind: .runCommand, folder: "/x/site", command: long)) == "Roda “\(String(repeating: "a", count: 200))…” em site.")
        #expect(RuntimeService.actionNotice(AgentAction(kind: .writeFile, folder: "/x/site", path: "notas/hoje.md", content: String(repeating: "b", count: 1234))) == "Grava notas/hoje.md em site (1.234 caracteres).")
    }
}
