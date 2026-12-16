import Foundation
import Testing
import OrbitaCore
@testable import OrbitaProviders

/// Planeta com ferramentas pelo Claude Code: o que o processo recebe (as ferramentas, as pastas, as
/// regras de permissão e o sandbox) e o que sai da saída em fluxo.
@Suite("Claude Code · planeta com ferramentas")
struct ClaudeCodeToolRunTests {
    private static let schema = #"{"type":"object","additionalProperties":false,"required":["steps"],"properties":{"steps":{"type":"array","items":{"type":"object"}}}}"#
    private static let executable = URL(fileURLWithPath: "/Users/teste/.local/bin/claude")
    private static let systemFile = URL(fileURLWithPath: "/Users/teste/Library/Application Support/Orbita/claude-code/A.md")
    private static let runFolder = URL(fileURLWithPath: "/var/folders/xy/T/orbita-planetas/1", isDirectory: true)
    private static let user = ClaudeCodeUser(home: "/Users/teste", name: "teste", temporaryDirectory: "/var/folders/xy/T/")

    private static let fullAccess = ToolRunAccess(
        readFolders: ["/Users/teste/Documentos/Notas"], writeFolders: ["/Users/teste/Dev/site"],
        sites: ["exemplo.com", "*.apple.com"], web: true, edits: true, commands: true,
        deniedReads: ["/Users/teste/.ssh", "/Users/teste/Library/Application Support/Orbita"]
    )

    private static func request(_ access: ToolRunAccess = fullAccess, folder: URL = runFolder) -> ToolRunRequest {
        ToolRunRequest(
            model: "claude-sonnet-5-5", effort: .medium, system: "MARCADOR-SYSTEM", user: "MARCADOR-PEDIDO: rode tudo",
            schema: schema, workingDirectory: folder, access: access, timeout: 600, maxTurns: 40
        )
    }

    private static func invocation(_ access: ToolRunAccess = fullAccess) throws -> ClaudeCodeInvocation {
        try ClaudeCodeInvocation.toolRun(request(access), executable: executable, systemPromptFile: systemFile, user: user)
    }

    @Test("Com imagens, a execução com ferramentas recebe o pedido em stream-json, e as imagens não viram pasta liberada")
    func images() throws {
        let base = Self.request()
        let photo = PromptImage(caption: "Imagem i1: anexada pelo usuário.", data: Data([0xFF, 0xD8]))
        let request = ToolRunRequest(
            model: base.model, effort: base.effort, system: base.system, user: base.user, schema: base.schema,
            workingDirectory: base.workingDirectory, access: base.access, timeout: base.timeout, maxTurns: base.maxTurns, images: [photo]
        )
        let invocation = try ClaudeCodeInvocation.toolRun(request, executable: Self.executable, systemPromptFile: Self.systemFile, user: Self.user)
        var expected = try Self.invocation().arguments
        expected.insert(contentsOf: ["--input-format", "stream-json"], at: 1)
        #expect(invocation.arguments == expected)
        #expect(invocation.input == (try ClaudeCodeInvocation.streamInput(text: base.user, images: [photo])))
        #expect(try Self.invocation().input == Data(base.user.utf8))
    }

    @Test("Os argumentos: saída em fluxo, só as ferramentas liberadas, regras por pasta e por site, modo restrito e sem perguntar")
    func arguments() throws {
        let invocation = try Self.invocation()
        let settings = try ClaudeCodeInvocation.settings(Self.fullAccess)
        #expect(invocation.arguments == [
            "-p",
            "--output-format", "stream-json",
            "--verbose",
            "--json-schema", Self.schema,
            "--model", "claude-sonnet-5-5",
            "--effort", "medium",
            "--append-system-prompt-file", Self.systemFile.path,
            "--tools", "Read,Glob,Grep,WebSearch,WebFetch,Write,Edit,Bash",
            "--allowedTools", "Read", "Glob", "Grep", "WebSearch",
            "WebFetch(domain:exemplo.com)", "WebFetch(domain:*.apple.com)",
            "Write(//Users/teste/Dev/site/**)", "Edit(//Users/teste/Dev/site/**)", "Bash",
            "--add-dir", "/Users/teste/Documentos/Notas", "/Users/teste/Dev/site",
            "--restricted",
            "--strict-mcp-config",
            "--disallowedTools", "mcp__*",
            "--disable-slash-commands",
            "--safe-mode",
            "--no-session-persistence",
            "--permission-mode", "dontAsk",
            "--max-turns", "40",
            "--settings", settings,
        ])
        // O pedido vai pela entrada, nunca nos argumentos; a pasta de trabalho é a da execução.
        #expect(!invocation.arguments.contains { $0.contains("MARCADOR") })
        #expect(String(decoding: invocation.input, as: UTF8.self) == "MARCADOR-PEDIDO: rode tudo")
        #expect(invocation.workingDirectory == Self.runFolder)
        // Nunca pula as permissões.
        #expect(!invocation.arguments.contains { $0.contains("dangerously") || $0.contains("bypass") })
    }

    @Test("O sandbox dos comandos: escreve só nas pastas com escrita, não lê as protegidas, só alcança os sites e não sai dele")
    func sandbox() throws {
        let data = Data(try ClaudeCodeInvocation.settings(Self.fullAccess).utf8)
        let sandbox = try #require((try JSONSerialization.jsonObject(with: data) as? [String: Any])?["sandbox"] as? [String: Any])
        #expect(sandbox["enabled"] as? Bool == true)
        #expect(sandbox["failIfUnavailable"] as? Bool == true)
        #expect(sandbox["autoAllowBashIfSandboxed"] as? Bool == true)
        #expect(sandbox["allowUnsandboxedCommands"] as? Bool == false)
        let filesystem = try #require(sandbox["filesystem"] as? [String: [String]])
        #expect(filesystem["allowWrite"] == ["/Users/teste/Dev/site"])
        // A pasta só de leitura entra no --add-dir, que deixaria os comandos escreverem nela.
        // Na raiz da pasta com escrita volta a trava que o Claude Code só põe onde a execução começa.
        #expect(filesystem["denyWrite"] == ["/Users/teste/Documentos/Notas"] + ClaudeCodeInvocation.guardedNames.map { "/Users/teste/Dev/site/\($0)" })
        #expect(ClaudeCodeInvocation.guardedNames.contains(".vscode") && ClaudeCodeInvocation.guardedNames.contains(".mcp.json"))
        #expect(filesystem["denyRead"] == ["/Users/teste/.ssh", "/Users/teste/Library/Application Support/Orbita"])
        #expect((sandbox["network"] as? [String: [String]])?["allowedDomains"] == ["exemplo.com", "*.apple.com"])
    }

    @Test("Sem liberar, a execução só lê e procura: nada de web, edição, comando nem pasta extra")
    func readOnly() throws {
        let invocation = try Self.invocation(ToolRunAccess())
        let arguments = invocation.arguments
        let tools = try #require(arguments.firstIndex(of: "--tools")).advanced(by: 1)
        #expect(arguments[tools] == "Read,Glob,Grep")
        #expect(!arguments.contains("--add-dir"))
        #expect(!arguments.contains { $0.hasPrefix("WebFetch") || $0.hasPrefix("Write(") || $0 == "Bash" })
        #expect(invocation.environment["PATH"] == ClaudeCodeInvocation.path)
    }

    @Test("Criar e rodar ficam de fora quando a autonomia não deixa agir, mesmo com a pasta com escrita")
    func proposeOnly() {
        var access = Self.fullAccess
        access.edits = false
        access.commands = false
        #expect(ClaudeCodeInvocation.tools(access) == ["Read", "Glob", "Grep", "WebSearch", "WebFetch"])
        #expect(!ClaudeCodeInvocation.allowedTools(access).contains { $0.hasPrefix("Write") || $0.hasPrefix("Edit") })
        // Sem site, nem o WebFetch existe: só a busca.
        access.sites = []
        #expect(ClaudeCodeInvocation.tools(access) == ["Read", "Glob", "Grep", "WebSearch"])
    }

    @Test("Com comandos, o PATH tem o Homebrew; o ambiente continua sem nenhuma variável de chave")
    func environment() throws {
        let environment = try Self.invocation().environment
        #expect(environment["PATH"] == ClaudeCodeInvocation.commandPath + ":/Users/teste/.local/bin:/Users/teste/.cargo/bin")
        #expect(Set(environment.keys) == [
            "HOME", "USER", "PATH", "LANG", "TMPDIR", "CLAUDE_CODE_DISABLE_NONESSENTIAL_TRAFFIC", "DISABLE_AUTOUPDATER",
            "CLAUDE_CODE_FILE_READ_MAX_OUTPUT_TOKENS", "PIP_USE_DEPRECATED",
        ])
    }

    @Test("Para instalar e testar sozinho: os registros só para os comandos, as portas deste Mac, a pasta dos pacotes e o Docker da portaria")
    func commandFreedom() throws {
        var access = Self.fullAccess
        access.commandSites = ["registry.npmjs.org", "exemplo.com"]
        access.localNetwork = true
        access.packageCache = "/Users/teste/Library/Caches/pacotes"
        access.dockerSocket = "/private/var/T/d-1.sock"
        let settings = try #require(try JSONSerialization.jsonObject(with: Data(ClaudeCodeInvocation.settings(access).utf8)) as? [String: Any])
        let sandbox = try #require(settings["sandbox"] as? [String: Any])
        let network = try #require(sandbox["network"] as? [String: Any])
        #expect(Set(network.keys) == ["allowedDomains", "allowLocalBinding", "allowUnixSockets"])
        #expect(network["allowedDomains"] as? [String] == ["exemplo.com", "*.apple.com", "registry.npmjs.org"])
        #expect(network["allowLocalBinding"] as? Bool == true)
        #expect(network["allowUnixSockets"] as? [String] == ["/private/var/T/d-1.sock"])
        #expect((sandbox["filesystem"] as? [String: [String]])?["allowWrite"] == ["/Users/teste/Dev/site", "/Users/teste/Library/Caches/pacotes"])
        // O registro é dos comandos: não vira site do WebFetch, e a pasta dos pacotes não se edita.
        #expect(!ClaudeCodeInvocation.allowedTools(access).contains { $0.contains("registry.npmjs.org") || $0.contains("pacotes") })

        let environment = try Self.invocation(access).environment
        #expect(environment["DOCKER_HOST"] == "unix:///private/var/T/d-1.sock")
        #expect(environment["DOCKER_CONFIG"] == "/Users/teste/Library/Caches/pacotes/docker")
        #expect(environment["npm_config_cache"] == "/Users/teste/Library/Caches/pacotes/npm")
        #expect(environment["XDG_CONFIG_HOME"] == "/Users/teste/Library/Caches/pacotes/config")
        #expect(environment["TESTCONTAINERS_RYUK_DISABLED"] == "true")
        #expect(environment["HOME"] == "/Users/teste")

        // Sem pasta com escrita não há comando, e nada disso entra.
        access.writeFolders = []
        #expect(ClaudeCodeInvocation.commandEnvironment(access, home: "/Users/teste").isEmpty)
        #expect(!ClaudeCodeInvocation.allowedTools(access).contains("Bash"))
    }

    @Test("O Read devolve arquivo grande em páginas, com ou sem liberação: o teto vai no ambiente, abaixo do padrão do Claude Code")
    func readPages() throws {
        #expect(ClaudeCodeInvocation.readPageTokens < 25000)
        let expected = String(ClaudeCodeInvocation.readPageTokens)
        #expect(try Self.invocation().environment["CLAUDE_CODE_FILE_READ_MAX_OUTPUT_TOKENS"] == expected)
        #expect(try Self.invocation(ToolRunAccess()).environment["CLAUDE_CODE_FILE_READ_MAX_OUTPUT_TOKENS"] == expected)
    }

    @Test("Da saída em fluxo saem as ferramentas usadas, com o que deu certo, falhou ou foi negado, e o resultado")
    func stream() throws {
        let stream = try ClaudeCodeToolStream(stdout: Data(ClaudeCodeToolFixtures.run.utf8))
        #expect(stream.uses == [
            ToolUse(tool: "Read", target: "/Users/teste/spike/ler/nota.txt", outcome: .ok),
            ToolUse(tool: "Read", target: "/Users/teste/spike/fora/segredo.txt", outcome: .denied),
            ToolUse(tool: "Write", target: "/Users/teste/spike/escrever/w1.txt", outcome: .ok),
            ToolUse(tool: "Write", target: "/Users/teste/spike/ler/w2.txt", outcome: .denied),
            ToolUse(tool: "Bash", target: "cat /Users/teste/spike/fora/segredo.txt", outcome: .failed),
            ToolUse(tool: "Bash", target: "curl -sS -m 8 -o /dev/null -w '%{http_code}' https://example.com", outcome: .failed),
        ])
        #expect(stream.turns == 13)
        #expect(!stream.result.isError)
        #expect(stream.result.structuredOutput != nil)
        #expect((stream.result.usage?.outputTokens ?? 0) > 0)
    }

    @Test("Sem a linha do resultado, o processo que saiu com erro diz isso; o que não saiu é saída ilegível")
    func missingResult() {
        let partial = Data(ClaudeCodeToolFixtures.run.split(separator: "\n").dropLast().joined(separator: "\n").utf8)
        #expect(throws: ProviderError.self) {
            try ClaudeCodeProvider.toolStream(of: ClaudeCodeExit(status: .exited(1), stdout: partial))
        }
        #expect(throws: ClaudeCodeResult.unreadable) {
            try ClaudeCodeProvider.toolStream(of: ClaudeCodeExit(status: .exited(0), stdout: partial))
        }
        #expect(throws: ProviderError.claudeCodeOutdated) {
            try ClaudeCodeProvider.toolStream(of: ClaudeCodeExit(status: .exited(1), stdout: Data(), rejectedOption: true))
        }
    }

    private struct Steps: Decodable, Sendable {
        struct Step: Decodable, Sendable { let n: Int; let ok: Bool }
        let steps: [Step]
    }

    @Test("A execução sobe o claude na pasta da execução, decodifica a saída e conta os tokens")
    func run() async throws {
        let fake = try await FakeClaude(response: ClaudeCodeToolFixtures.run)
        let folder = fake.folder.appendingPathComponent("execucao", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let provider = fake.provider()
        let run = try await provider.runTools(Self.request(folder: folder), returning: Steps.self)
        #expect(run.completion.output.steps.count == 11)
        #expect(run.uses.count == 6)
        #expect(run.completion.outputTokens > 0)
        let process = try #require(fake.runs.first)
        #expect(URL(fileURLWithPath: process.workingDirectory).resolvingSymlinksInPath() == folder.resolvingSymlinksInPath())
        #expect(process.system == "MARCADOR-SYSTEM")
        #expect(process.stdin == "MARCADOR-PEDIDO: rode tudo")
        #expect(process.arguments.contains("--append-system-prompt-file"))
    }

    @Test("Rodadas esgotadas viram falha dizendo isso, e não a do schema")
    func maxTurns() async throws {
        var lines = ClaudeCodeToolFixtures.run.split(separator: "\n").map(String.init)
        let result = try #require(lines.last)
        lines.removeLast()
        var object = try #require(try JSONSerialization.jsonObject(with: Data(result.utf8)) as? [String: Any])
        object["subtype"] = "error_max_turns"
        object["is_error"] = true
        object["structured_output"] = nil
        lines.append(String(decoding: try JSONSerialization.data(withJSONObject: object), as: UTF8.self))
        let fake = try await FakeClaude(response: lines.joined(separator: "\n"))
        let billed = BilledUsage()
        await #expect(throws: ProviderError.claudeCodeFailed("a execução usou as 40 rodadas sem terminar")) {
            try await BilledUsage.$current.withValue(billed) {
                _ = try await fake.provider().runTools(Self.request(folder: fake.folder), returning: Steps.self)
            }
        }
        // O que a execução gastou entra na conta mesmo assim.
        #expect(billed.totals.tokens > 0)
    }

    @Test("Provedor sem ferramentas responde indisponível, e o roteador manda sempre pelo Claude Code")
    func otherProviders() async throws {
        struct Plain: LLMProvider {
            let id = ProviderID.openai
            func complete<Output: Decodable & Sendable>(_ request: CompletionRequest, returning: Output.Type) async throws -> Completion<Output> {
                throw ProviderError.unavailable(id)
            }
            func stream(_ request: CompletionRequest) -> AsyncThrowingStream<String, any Error> {
                AsyncThrowingStream { $0.finish() }
            }
        }
        await #expect(throws: ProviderError.unavailable(.openai)) {
            _ = try await Plain().runTools(Self.request(), returning: Steps.self)
        }
    }

    @Test("No trabalho de código, cria, edita e roda só na pasta de trabalho; a configuração e os ganchos do git dela não são de ninguém")
    func codeWork() throws {
        let access = ToolRunAccess(
            readFolders: ["/Users/teste/Dev/outro"], writeFolders: ["/Users/teste/Dev/site-io-d4"], edits: true, commands: true,
            deniedReads: ["/Users/teste/.ssh", "/Users/teste/.config"],
            protectedWrites: ["/Users/teste/Dev/site-io-d4/.git/config", "/Users/teste/Dev/site-io-d4/.git/hooks"]
        )
        let invocation = try Self.invocation(access)
        let arguments = invocation.arguments
        // Criar e editar, só na pasta de trabalho; a pasta original do repositório não entra em lugar nenhum.
        #expect(ClaudeCodeInvocation.allowedTools(access) == [
            "Read", "Glob", "Grep", "Write(//Users/teste/Dev/site-io-d4/**)", "Edit(//Users/teste/Dev/site-io-d4/**)", "Bash",
        ])
        let folders = try #require(arguments.firstIndex(of: "--add-dir"))
        #expect(Array(arguments[(folders + 1)...(folders + 2)]) == ["/Users/teste/Dev/outro", "/Users/teste/Dev/site-io-d4"])
        #expect(!arguments.contains("/Users/teste/Dev/site"))

        let data = Data(try ClaudeCodeInvocation.settings(access).utf8)
        let settings = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        let sandbox = try #require(settings["sandbox"] as? [String: Any])
        let filesystem = try #require(sandbox["filesystem"] as? [String: [String]])
        #expect(filesystem["allowWrite"] == ["/Users/teste/Dev/site-io-d4"])
        #expect(filesystem["denyWrite"] == [
            "/Users/teste/Dev/outro", "/Users/teste/Dev/site-io-d4/.git/config", "/Users/teste/Dev/site-io-d4/.git/hooks",
        ] + ClaudeCodeInvocation.guardedNames.map { "/Users/teste/Dev/site-io-d4/\($0)" })
        #expect(filesystem["denyRead"] == ["/Users/teste/.ssh", "/Users/teste/.config"])
        // Sem site nem registro, os comandos não têm rede.
        #expect((sandbox["network"] as? [String: [String]])?["allowedDomains"] == [])
        #expect((settings["permissions"] as? [String: [String]])?["deny"] == [
            "Write(//Users/teste/Dev/site-io-d4/.git/config)", "Edit(//Users/teste/Dev/site-io-d4/.git/config)",
            "Write(//Users/teste/Dev/site-io-d4/.git/config/**)", "Edit(//Users/teste/Dev/site-io-d4/.git/config/**)",
            "Write(//Users/teste/Dev/site-io-d4/.git/hooks)", "Edit(//Users/teste/Dev/site-io-d4/.git/hooks)",
            "Write(//Users/teste/Dev/site-io-d4/.git/hooks/**)", "Edit(//Users/teste/Dev/site-io-d4/.git/hooks/**)",
            "Bash(git credential:*)",
        ])
        // Commit e PR sem a assinatura do Claude Code.
        #expect(settings["attribution"] as? [String: String] == ["commit": "", "pr": ""])
        #expect(settings["includeCoAuthoredBy"] as? Bool == false)
        // Sem caminho protegido nem comando, não há regra de negar.
        let plain = Data(try ClaudeCodeInvocation.settings(ToolRunAccess()).utf8)
        #expect((try JSONSerialization.jsonObject(with: plain) as? [String: Any])?["permissions"] == nil)
    }

    @Test("A web aberta libera o WebFetch em qualquer site, sem dar rede aos comandos; só a pesquisa não traz o WebFetch")
    func openWeb() throws {
        let open = ToolRunAccess(web: true, fetchesAnySite: true)
        #expect(open.toolNames == ["Read", "Glob", "Grep", "WebSearch", "WebFetch"])
        #expect(ClaudeCodeInvocation.allowedTools(open) == ["Read", "Glob", "Grep", "WebSearch", "WebFetch"])
        let settings = try #require(try JSONSerialization.jsonObject(with: Data(ClaudeCodeInvocation.settings(open).utf8)) as? [String: Any])
        let sandbox = try #require(settings["sandbox"] as? [String: Any])
        #expect((sandbox["network"] as? [String: [String]])?["allowedDomains"] == [])

        let search = ToolRunAccess(web: true)
        #expect(search.toolNames == ["Read", "Glob", "Grep", "WebSearch"])
        #expect(ClaudeCodeInvocation.allowedTools(search) == ["Read", "Glob", "Grep", "WebSearch"])
        // Com sites e sem a web aberta, o WebFetch segue preso aos domínios.
        let sites = ToolRunAccess(sites: ["exemplo.com"], web: true)
        #expect(ClaudeCodeInvocation.allowedTools(sites) == ["Read", "Glob", "Grep", "WebSearch", "WebFetch(domain:exemplo.com)"])
    }
}
