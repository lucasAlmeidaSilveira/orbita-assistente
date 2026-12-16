import Darwin
import Foundation

/// O resultado de um comando que o Helper rodou (`git` ou `gh`).
public struct CommandResult: Sendable, Hashable {
    public var status: Int32
    public var output: String
    public var error: String

    public init(status: Int32 = 0, output: String = "", error: String = "") {
        self.status = status
        self.output = output
        self.error = error
    }

    public var succeeded: Bool { status == 0 }
    /// A saída sem o espaço das pontas.
    public var text: String { output.trimmingCharacters(in: .whitespacesAndNewlines) }
    /// A última linha do erro (ou da saída), para dizer por que não deu.
    public var reason: String {
        let lines = (error.isEmpty ? output : error).split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }
        return String((lines.last { !$0.isEmpty } ?? "saiu com o código \(status)").prefix(300))
    }
}

/// Roda um executável pelo caminho absoluto, com os argumentos numa lista: nunca por um shell, e
/// nunca com texto do modelo virando comando. Os testes trocam por um de mentira.
public protocol CommandRunning: Sendable {
    func run(_ executable: String, _ arguments: [String], in directory: String?, timeout: TimeInterval) async throws -> CommandResult
    /// O mesmo, guardando os últimos `tail` bytes da saída: num log longo, o que importa está no fim.
    func run(_ executable: String, _ arguments: [String], in directory: String?, timeout: TimeInterval, tail: Int) async throws -> CommandResult
}

extension CommandRunning {
    public func run(
        _ executable: String, _ arguments: [String], in directory: String?, timeout: TimeInterval, tail: Int
    ) async throws -> CommandResult {
        try await run(executable, arguments, in: directory, timeout: timeout)
    }
}

public struct CommandFailure: Error, LocalizedError, Sendable {
    public let text: String
    public init(_ text: String) { self.text = text }
    public var errorDescription: String? { text }
}

public struct SystemCommandRunner: CommandRunning {
    /// Quanto da saída e do erro de um comando o Helper guarda.
    public static let outputLimit = 200_000

    public init() {}

    /// O ambiente do comando: o do usuário, sem nada que peça resposta no terminal. O
    /// `SSH_AUTH_SOCK` passa para o `git push` por SSH achar o agente de chaves.
    static func environment() -> [String: String] {
        let current = ProcessInfo.processInfo.environment
        var environment = [
            "HOME": NSHomeDirectory(),
            "USER": NSUserName(),
            "LOGNAME": NSUserName(),
            "PATH": "/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin",
            "LANG": "en_US.UTF-8",
            "TMPDIR": NSTemporaryDirectory(),
            "GIT_TERMINAL_PROMPT": "0",
            "GH_PROMPT_DISABLED": "1",
            "GH_NO_UPDATE_NOTIFIER": "1",
            "NO_COLOR": "1",
        ]
        if let socket = current["SSH_AUTH_SOCK"] { environment["SSH_AUTH_SOCK"] = socket }
        return environment
    }

    public func run(
        _ executable: String, _ arguments: [String], in directory: String?, timeout: TimeInterval
    ) async throws -> CommandResult {
        try await run(executable, arguments, in: directory, timeout: timeout, input: nil)
    }

    public func run(
        _ executable: String, _ arguments: [String], in directory: String?, timeout: TimeInterval, tail: Int
    ) async throws -> CommandResult {
        try await run(executable, arguments, in: directory, timeout: timeout, input: nil, outputLimit: tail, keepsEnd: true)
    }

    /// Com `input`, o texto vai pela entrada padrão do processo: é por onde passa o que não pode
    /// aparecer nos argumentos nem no ambiente (a conexão de um banco). Cabe o que cabe num pipe.
    /// Com `keepsEnd`, o que passa de `outputLimit` sai do começo, e não do fim.
    public func run(
        _ executable: String, _ arguments: [String], in directory: String?, timeout: TimeInterval, input: Data?,
        outputLimit: Int = SystemCommandRunner.outputLimit, keepsEnd: Bool = false
    ) async throws -> CommandResult {
        guard executable.hasPrefix("/"), FileManager.default.isExecutableFile(atPath: executable) else {
            throw CommandFailure("\((executable as NSString).lastPathComponent) não está instalado em \(executable).")
        }
        let folder = URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
        let id = UUID().uuidString
        let files = ["saida", "erro"].map { folder.appendingPathComponent("orbita-comando-\(id)-\($0).log") }
        defer { files.forEach { try? FileManager.default.removeItem(at: $0) } }
        var writers: [FileHandle] = []
        for file in files {
            guard FileManager.default.createFile(atPath: file.path, contents: nil, attributes: [.posixPermissions: 0o600]),
                  let writer = try? FileHandle(forWritingTo: file) else {
                throw CommandFailure("A saída do comando não pôde ser preparada.")
            }
            writers.append(writer)
        }

        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        process.environment = Self.environment()
        if let directory { process.currentDirectoryURL = URL(fileURLWithPath: directory, isDirectory: true) }
        let stdin = input.map { _ in Pipe() }
        process.standardInput = stdin ?? FileHandle.nullDevice
        process.standardOutput = writers[0]
        process.standardError = writers[1]
        let finished = CommandFinished()
        process.terminationHandler = { _ in finished.signal() }
        do {
            try process.run()
        } catch {
            writers.forEach { try? $0.close() }
            throw CommandFailure("\((executable as NSString).lastPathComponent) não subiu.")
        }
        writers.forEach { try? $0.close() }
        if let stdin, let input {
            // O processo pode ter saído antes de ler: o erro de escrita não importa, o resultado diz.
            try? stdin.fileHandleForWriting.write(contentsOf: input)
            try? stdin.fileHandleForWriting.close()
        }
        let pid = process.processIdentifier
        if await finished.wait(timeout: timeout) == false {
            // Pelo PID, nunca pelo nome: SIGTERM e, 3 s depois, SIGKILL.
            kill(pid, SIGTERM)
            if await finished.wait(timeout: 3) == false { kill(pid, SIGKILL) }
            _ = await finished.wait(timeout: 5)
            if Task.isCancelled { throw CancellationError() }
            throw CommandFailure("\((executable as NSString).lastPathComponent) \(arguments.first ?? "") passou de \(Int(timeout)) s.")
        }
        func read(_ file: URL) -> String {
            guard let handle = try? FileHandle(forReadingFrom: file) else { return "" }
            defer { try? handle.close() }
            if keepsEnd, let size = try? handle.seekToEnd() {
                try? handle.seek(toOffset: size > UInt64(outputLimit) ? size - UInt64(outputLimit) : 0)
            }
            let data = (try? handle.read(upToCount: outputLimit)) ?? Data()
            return String(decoding: data, as: UTF8.self)
        }
        let status = process.terminationReason == .exit ? process.terminationStatus : -1
        return CommandResult(status: status, output: read(files[0]), error: read(files[1]))
    }
}

/// O fim do processo, esperado com prazo. Confere a cada 50 ms: o comando é raro, e assim nenhuma
/// continuação fica pendurada quando o prazo vence ou a tarefa é cancelada.
private final class CommandFinished: @unchecked Sendable {
    private let lock = NSLock()
    private var isDone = false

    func signal() {
        lock.withLock { isDone = true }
    }

    /// `true` se terminou dentro do prazo. A tarefa cancelada conta como prazo vencido.
    func wait(timeout: TimeInterval) async -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while !lock.withLock({ isDone }) {
            guard Date() < deadline, !Task.isCancelled else { return lock.withLock { isDone } }
            try? await Task.sleep(for: .milliseconds(50))
        }
        return true
    }
}
