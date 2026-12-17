import Foundation
import Testing
import OrbitaCore
@testable import OrbitaProviders

/// O caminho inteiro do Kaggle com o `claude` instalado e um notebook de mentira. Não gasta o plano nem
/// usa a rede (só o teste da página): o `claude` fala com a portaria deste Mac. Roda a pedido, porque
/// depende da versão instalada:
///
///     ORBITA_KAGGLE_CLAUDE=1 Scripts/test.sh --filter KaggleClaudeTests
@Suite("Kaggle com o claude instalado", .enabled(if: ProcessInfo.processInfo.environment["ORBITA_KAGGLE_CLAUDE"] != nil), .serialized)
struct KaggleClaudeTests {
    struct Report: Decodable, Sendable, Equatable { var ok: Bool; var text: String }
    static let schema = #"{"type":"object","additionalProperties":false,"required":["text","ok"],"properties":{"text":{"type":"string"},"ok":{"type":"boolean"}}}"#

    private static func claude() throws -> URL {
        let path = ProcessInfo.processInfo.environment["ORBITA_CLAUDE_PATH"] ?? NSHomeDirectory() + "/.local/bin/claude"
        try #require(FileManager.default.isExecutableFile(atPath: path))
        return URL(fileURLWithPath: path)
    }

    private struct Desk {
        let root: URL
        let start: URL
        let work: URL

        init() throws {
            root = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent("orbita-kaggle-\(UUID().uuidString)", isDirectory: true)
            start = root.appendingPathComponent("inicio", isDirectory: true)
            work = root.appendingPathComponent("trabalho", isDirectory: true)
            for folder in [start, work] { try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true) }
        }

        func clean() { try? FileManager.default.removeItem(at: root) }
    }

    private static func provider(_ ollama: FakeOllama, _ desk: Desk) throws -> ClaudeCodeProvider {
        let claude = try claude()
        return ClaudeCodeProvider(
            workspace: ClaudeCodeWorkspace(folder: desk.root.appendingPathComponent("claude", isDirectory: true)),
            executable: { throw ProviderError.claudeCodeSignedOut }, user: { .current }, installed: { claude }, kaggle: ollama.connection()
        )
    }

    private static func request(_ desk: Desk, access: ToolRunAccess, timeout: TimeInterval = 120) -> ToolRunRequest {
        ToolRunRequest(
            model: KaggleStatus.modelID("qwen2.5-coder:14b"), system: "Você é Titã.", user: "Faça o pedido.", schema: schema,
            workingDirectory: desk.start, access: access, timeout: timeout, maxTurns: 20
        )
    }

    @Test("Ler, editar, rodar um comando e entregar: o claude roda cada passo do modelo do Kaggle", .timeLimit(.minutes(3)))
    func steps() async throws {
        let desk = try Desk()
        defer { desk.clean() }
        let file = desk.work.appendingPathComponent("soma.js").path
        try "module.exports = (a, b) => a - b;\n".write(toFile: file, atomically: true, encoding: .utf8)
        let ollama = try await FakeOllama.start { call in
            switch call.messages.filter({ $0.role == "assistant" }).count {
            case 0: .step("Read", .object(["file_path": .string(file)]))
            case 1: .step("Edit", .object(["file_path": .string(file), "old_string": .string("a - b"), "new_string": .string("a + b")]))
            case 2: .step("Bash", .object(["command": .string("cd \(desk.work.path) && cat soma.js")]))
            default: .step("entregar", .object(["text": .string("corrigido"), "ok": .bool(true)]))
            }
        }
        let run: ToolRun<Report> = try await Self.provider(ollama, desk).runTools(
            Self.request(desk, access: ToolRunAccess(writeFolders: [desk.work.path], edits: true, commands: true)), returning: Report.self
        )
        #expect(run.completion.output == Report(ok: true, text: "corrigido"))
        #expect(run.completion.model == "kaggle:qwen2.5-coder:14b")
        #expect(run.uses.map(\.tool) == ["Read", "Edit", "Bash"])
        #expect(run.uses.allSatisfy { $0.outcome == .ok })
        #expect(try String(contentsOfFile: file, encoding: .utf8).contains("a + b"))
        let last = try #require(ollama.chats.last)
        #expect(last.messages.first?.role == "system")
        #expect(last.messages.map(\.role).dropFirst() == ["user", "assistant", "user", "assistant", "user", "assistant", "user"])
        #expect(last.messages.contains { $0.role == "user" && $0.text.contains("a + b") })
        // Nada do Claude Code chega ao modelo.
        let all = last.messages.map(\.text).joined()
        #expect(!all.contains("system-reminder") && !all.contains("Claude") && !all.contains("Anthropic"))
        #expect(Set(last.tools) == ["Read", "Glob", "Grep", "Edit", "Write", "Bash", "entregar"])
    }

    @Test("O sandbox e as permissões seguem valendo: escrever fora da pasta de trabalho é negado", .timeLimit(.minutes(3)))
    func sandbox() async throws {
        let desk = try Desk()
        defer { desk.clean() }
        let outside = NSHomeDirectory() + "/orbita-kaggle-nao-pode-\(UUID().uuidString).txt"
        let ollama = try await FakeOllama.start { call in
            switch call.messages.filter({ $0.role == "assistant" }).count {
            case 0: .step("Bash", .object(["command": .string("echo oi > \(outside)")]))
            case 1: .step("Write", .object(["file_path": .string(outside), "content": .string("oi")]))
            default: .step("entregar", .object(["text": .string("negado"), "ok": .bool(false)]))
            }
        }
        let run: ToolRun<Report> = try await Self.provider(ollama, desk).runTools(
            Self.request(desk, access: ToolRunAccess(writeFolders: [desk.work.path], edits: true, commands: true)), returning: Report.self
        )
        #expect(run.completion.output.text == "negado")
        #expect(!FileManager.default.fileExists(atPath: outside))
        #expect(run.uses.allSatisfy { $0.outcome != .ok })
    }

    @Test("Uma resposta do Lume: sem ferramentas, o modelo escreve direto a saída", .timeLimit(.minutes(3)))
    func completion() async throws {
        let desk = try Desk()
        defer { desk.clean() }
        let ollama = try await FakeOllama.start { _ in .chat(#"{"text":"olá","ok":true}"#) }
        let completion: Completion<Report> = try await Self.provider(ollama, desk).complete(
            CompletionRequest(model: KaggleStatus.modelID("qwen2.5-coder:14b"), system: "Você é o Lume.", user: "Oi.", schema: Self.schema), returning: Report.self
        )
        #expect(completion.output == Report(ok: true, text: "olá"))
        #expect(completion.inputTokens == 1200 && completion.outputTokens == 34)
        #expect(ollama.chats.count == 1)
    }

    @Test("Uma resposta que demora minutos não derruba o claude nem é pedida de novo", .timeLimit(.minutes(7)), arguments: [(90, 0), (0, 110), (0, 330)])
    func slow(silence: Double, writing: Double) async throws {
        let desk = try Desk()
        defer { desk.clean() }
        let ollama = try await FakeOllama.start { _ in
            var reply = FakeOllama.Reply.chat(#"{"text":"tarde","ok":true}"#)
            reply.delay = silence
            reply.spread = writing
            return reply
        }
        let completion: Completion<Report> = try await Self.provider(ollama, desk).complete(
            CompletionRequest(model: KaggleStatus.modelID("qwen2.5-coder:14b"), system: "S", user: "U", schema: Self.schema, timeout: 400), returning: Report.self
        )
        #expect(completion.output.text == "tarde")
        #expect(ollama.chats.count == 1)
    }

    @Test("O notebook que cai no meio vira o motivo do Kaggle, e não um erro do claude", .timeLimit(.minutes(3)))
    func drops() async throws {
        let desk = try Desk()
        defer { desk.clean() }
        let ollama = try await FakeOllama.start { call in
            call.messages.contains { $0.role == "assistant" } ? .status(530, "error 1033") : .step("Glob", .object(["pattern": .string("*")]))
        }
        await #expect(throws: ProviderError.kaggleUnavailable("o túnel não está no ar: a sessão do Kaggle acabou ou mudou de endereço")) {
            let _: ToolRun<Report> = try await Self.provider(ollama, desk).runTools(
                Self.request(desk, access: ToolRunAccess(readFolders: [desk.work.path])), returning: Report.self
            )
        }
    }

    @Test("Abrir uma página: o claude a busca, e o modelo do Kaggle responde sobre ela (usa a rede)", .timeLimit(.minutes(3)))
    func page() async throws {
        let desk = try Desk()
        defer { desk.clean() }
        let ollama = try await FakeOllama.start { call in
            guard !call.tools.isEmpty else { return .chat("A página é um exemplo de domínio.") }
            return call.messages.contains { $0.role == "assistant" }
                ? .step("entregar", .object(["text": .string(call.messages.last?.text ?? ""), "ok": .bool(true)]))
                : .step("WebFetch", .object(["url": .string("https://example.com"), "prompt": .string("O que é?")]))
        }
        let run: ToolRun<Report> = try await Self.provider(ollama, desk).runTools(
            Self.request(desk, access: ToolRunAccess(web: true, fetchesAnySite: true)), returning: Report.self
        )
        #expect(run.completion.output.text.contains("exemplo de domínio"))
        #expect(run.uses.map(\.tool) == ["WebFetch"])
        let first = try #require(ollama.chats.first)
        #expect(Set(first.tools) == ["Read", "Glob", "Grep", "WebFetch", "entregar"])
    }
}
