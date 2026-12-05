import Darwin
import Foundation
import OrbitaCore

/// Executa a ação de um planeta com ferramentas que chegou ao barramento: aprovada em "Aguardando
/// você" ou publicada direto em Agir. O `PermissionGuard` já conferiu a permissão, a pasta e o
/// caminho; aqui o arquivo é gravado sem seguir link para fora da pasta, e o comando roda no
/// sandbox do macOS, escrevendo só na pasta (e na temporária), sem ler as pastas protegidas e sem rede.
public struct ActionExecutor: Sendable {
    struct Outcome: Sendable, Hashable {
        /// A ação foi feita (o comando rodou, mesmo saindo com erro).
        let done: Bool
        let summary: String
        let steps: [ReasoningStep]
    }

    var home: String = NSHomeDirectory()
    var temporaryDirectory: String = NSTemporaryDirectory()
    var sandboxExecutable = URL(fileURLWithPath: "/usr/bin/sandbox-exec")
    var shell = URL(fileURLWithPath: "/bin/zsh")
    /// Prazo do comando; o do manifesto (`AgentTools.maxMinutes`) quando há.
    var defaultTimeout: TimeInterval = TimeInterval(AgentTools.defaultMinutes * 60)

    public init() {}

    init(home: String, temporaryDirectory: String) {
        self.home = home
        self.temporaryDirectory = temporaryDirectory
    }

    /// Quanto da saída do comando vai ao log: as últimas linhas, cada uma cortada.
    static let outputLines = 20
    static let outputLineLimit = 300
    /// O que o comando escrever além disto é descartado (só o fim interessa).
    static let outputLimit = 1024 * 1024

    func run(_ action: AgentAction, timeout: TimeInterval? = nil) async -> Outcome {
        switch action.kind {
        case .writeFile: write(action)
        case .runCommand: await command(action, timeout: timeout ?? defaultTimeout)
        }
    }

    // MARK: Arquivo

    func write(_ action: AgentAction) -> Outcome {
        let folderName = (action.folder as NSString).lastPathComponent
        let failure = { (reason: String) in
            Outcome(done: false, summary: "Não criou \(action.path) em \(folderName): \(reason)", steps: [])
        }
        guard let folder = Self.realPath(action.folder) else { return failure("a pasta não existe.") }
        // Sem `standardizingPath`: ele tira o "/private" do caminho real e o arquivo pareceria fora.
        let parts = action.path.split(separator: "/").filter { $0 != "." }
        guard !parts.isEmpty, !parts.contains(".."), !action.path.hasPrefix("/"), !action.path.hasPrefix("~") else {
            return failure("o caminho sai da pasta.")
        }
        let target = folder + "/" + parts.joined(separator: "/")
        let parent = (target as NSString).deletingLastPathComponent
        do {
            try FileManager.default.createDirectory(atPath: parent, withIntermediateDirectories: true)
        } catch {
            return failure("a pasta do arquivo não pôde ser criada.")
        }
        // Uma pasta do caminho pode ser um link para fora: o caminho real tem de continuar dentro.
        guard let realParent = Self.realPath(parent), realParent == folder || realParent.hasPrefix(folder + "/") else {
            return failure("o caminho sai da pasta.")
        }
        let existed = FileManager.default.fileExists(atPath: target)
        // O arquivo em si não pode ser link: O_NOFOLLOW recusa.
        let descriptor = open(target, O_WRONLY | O_CREAT | O_TRUNC | O_NOFOLLOW | O_CLOEXEC, 0o644)
        guard descriptor >= 0 else {
            return failure(errno == ELOOP ? "o arquivo é um link." : "o arquivo não pôde ser aberto.")
        }
        let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        do {
            try handle.write(contentsOf: Data(action.content.utf8))
            try handle.close()
        } catch {
            return failure("o arquivo não pôde ser gravado.")
        }
        let verb = existed ? "Atualizou" : "Criou"
        return Outcome(done: true, summary: "\(verb) \(action.path) em \(folderName).", steps: [])
    }

    // MARK: Comando

    /// O perfil do sandbox: tudo como de costume, menos escrever fora da pasta e da temporária, ler
    /// as pastas protegidas e usar a rede. Os caminhos vão por parâmetro (`-D`), nunca no texto.
    static func profile(protectedCount: Int) -> String {
        var lines = [
            "(version 1)",
            "(allow default)",
            "(deny file-write*)",
            #"(allow file-write* (subpath (param "PASTA")) (subpath (param "TEMP")) (literal "/dev/null") (literal "/dev/tty") (literal "/dev/dtracehelper") (regex #"^/dev/fd/"))"#,
            "(deny network*)",
        ]
        if protectedCount > 0 {
            let paths = (0..<protectedCount).map { #"(subpath (param "P\#($0)"))"# }.joined(separator: " ")
            lines.append("(deny file-read* \(paths))")
        }
        return lines.joined(separator: "\n")
    }

    func arguments(for action: AgentAction, folder: String) -> [String] {
        let protected = ToolRunSetup.protectedPaths(home: home).map { Self.realPath($0) ?? $0 }
        var arguments = ["-D", "PASTA=\(folder)", "-D", "TEMP=\(Self.realPath(temporaryDirectory) ?? temporaryDirectory)"]
        for (index, path) in protected.enumerated() { arguments += ["-D", "P\(index)=\(path)"] }
        arguments += ["-p", Self.profile(protectedCount: protected.count), shell.path, "-c", action.command]
        return arguments
    }

    func environment() -> [String: String] {
        [
            "HOME": home,
            "USER": NSUserName(),
            "PATH": "/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin",
            "LANG": "pt_BR.UTF-8",
            "TMPDIR": temporaryDirectory,
        ]
    }

    func command(_ action: AgentAction, timeout: TimeInterval) async -> Outcome {
        let folderName = (action.folder as NSString).lastPathComponent
        let shown = PromptAssembler.oneLine(action.command, limit: 200)
        let failure = { (reason: String) in
            Outcome(done: false, summary: "Não rodou “\(shown)” em \(folderName): \(reason)", steps: [])
        }
        guard let folder = Self.realPath(action.folder) else { return failure("a pasta não existe.") }
        let output = URL(fileURLWithPath: temporaryDirectory).appendingPathComponent("orbita-acao-\(UUID().uuidString).log")
        guard FileManager.default.createFile(atPath: output.path, contents: nil, attributes: [.posixPermissions: 0o600]),
              let writer = try? FileHandle(forWritingTo: output) else { return failure("a saída não pôde ser preparada.") }
        defer { try? FileManager.default.removeItem(at: output) }

        let process = Process()
        process.executableURL = sandboxExecutable
        process.arguments = arguments(for: action, folder: folder)
        process.environment = environment()
        process.currentDirectoryURL = URL(fileURLWithPath: folder, isDirectory: true)
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = writer
        process.standardError = writer
        let finished = Finished()
        process.terminationHandler = { _ in finished.signal() }
        do {
            try process.run()
        } catch {
            try? writer.close()
            return failure("o processo não subiu.")
        }
        try? writer.close()
        let timedOut = await finished.wait(timeout: timeout) == false
        if timedOut {
            // Pelo PID, nunca pelo nome: SIGTERM e, 3 s depois, SIGKILL.
            let pid = process.processIdentifier
            kill(pid, SIGTERM)
            if await finished.wait(timeout: 3) == false { kill(pid, SIGKILL) }
            _ = await finished.wait(timeout: 5)
        }
        let tail = Self.tail(of: output)
        var steps = tail.map { ReasoningStep(kind: .info, text: $0) }
        if timedOut {
            steps.append(ReasoningStep(kind: .warning, text: "Passou de \(Int(timeout / 60)) min e foi encerrado."))
            return Outcome(done: true, summary: "Rodou “\(shown)” em \(folderName), mas passou do prazo.", steps: steps)
        }
        let status = process.terminationStatus
        if process.terminationReason == .uncaughtSignal {
            steps.append(ReasoningStep(kind: .warning, text: "Parou com o sinal \(status)."))
        } else if status != 0 {
            steps.append(ReasoningStep(kind: .warning, text: "Saiu com o código \(status)."))
        }
        let result = status == 0 && process.terminationReason == .exit ? "" : " (com erro)"
        return Outcome(done: true, summary: "Rodou “\(shown)” em \(folderName)\(result).", steps: steps)
    }

    /// As últimas linhas da saída, sem linhas vazias, cada uma cortada.
    static func tail(of file: URL) -> [String] {
        guard let handle = try? FileHandle(forReadingFrom: file) else { return [] }
        defer { try? handle.close() }
        let size = (try? handle.seekToEnd()) ?? 0
        let start = size > UInt64(outputLimit) ? size - UInt64(outputLimit) : 0
        try? handle.seek(toOffset: start)
        let data = (try? handle.readToEnd()) ?? Data()
        let lines = String(decoding: data, as: UTF8.self)
            .split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
        return lines.suffix(outputLines).map { PromptAssembler.oneLine($0, limit: outputLineLimit) }
    }

    /// O caminho real (sem links), ou `nil` se não existe.
    static func realPath(_ path: String) -> String? {
        guard let resolved = Darwin.realpath(path, nil) else { return nil }
        defer { free(resolved) }
        return String(cString: resolved)
    }
}

/// O fim do processo, esperado com prazo. Confere a cada 50 ms: a ação é rara e a espera, curta
/// perto do comando, e assim nenhuma continuação fica pendurada quando o prazo vence.
private final class Finished: @unchecked Sendable {
    private let lock = NSLock()
    private var isDone = false

    func signal() {
        lock.withLock { isDone = true }
    }

    /// `true` se terminou dentro do prazo.
    func wait(timeout: TimeInterval) async -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while !lock.withLock({ isDone }) {
            guard Date() < deadline else { return false }
            try? await Task.sleep(for: .milliseconds(50))
        }
        return true
    }
}
