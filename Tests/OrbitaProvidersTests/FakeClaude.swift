import Darwin
import Foundation
import Testing
@testable import OrbitaProviders

/// O `claude` de mentira dos testes (fase 8): um script de shell numa pasta temporária. A cada
/// processo, grava em `runs/<pid>/` os argumentos, o ambiente, a entrada, o SYSTEM e as permissões do
/// arquivo e da pasta dele, e anota no `log` quando começou e terminou. Enquanto existir o arquivo
/// `hold`, espera; depois devolve `response` (se houver), escreve `stderr` na saída de erro e sai com
/// o código de `exit-code`. Com `late-stderr`, deixa um neto que escreve isso na saída de erro 0,3 s
/// depois de o processo sair. Com `ignore-term`, ignora o SIGTERM. Nenhum teste chama o `claude` de
/// verdade.
final class FakeClaude: Sendable {
    let folder: URL
    let workspace: URL
    /// O PID de cada processo que o provedor subiu, anotado na hora do `posix_spawn`.
    private let spawned = PIDList()

    private static let script = #"""
    #!/bin/sh
    if [ "$1" = "--aquecer" ]; then exit 0; fi
    dir=$(/usr/bin/dirname "$0")
    run="$dir/runs/$$"
    /bin/mkdir -p "$run"
    echo "$$" > "$run/pid"
    echo "start $$" >> "$dir/log"
    if [ -f "$dir/ignore-term" ]; then trap '' TERM; fi
    printf '%s\0' "$@" > "$run/args"
    /usr/bin/env > "$run/env"
    /bin/pwd -P > "$run/cwd"
    /bin/cat > "$run/stdin"
    previous=""
    for argument in "$@"; do
      if [ "$previous" = "--system-prompt-file" ]; then
        /usr/bin/stat -f '%Lp' "$argument" > "$run/system-mode"
        /usr/bin/stat -f '%Lp' "$(/usr/bin/dirname "$argument")" > "$run/folder-mode"
        /bin/cat "$argument" > "$run/system"
      fi
      previous="$argument"
    done
    : > "$run/ready"
    while [ -f "$dir/hold" ]; do /bin/sleep 0.05; done
    if [ -f "$dir/stderr" ]; then /bin/cat "$dir/stderr" >&2; fi
    if [ -f "$dir/late-stderr" ]; then (exec 1>&-; /bin/sleep 0.3; /bin/cat "$dir/late-stderr" >&2) & fi
    if [ -f "$dir/response" ]; then /bin/cat "$dir/response"; fi
    echo "end $$" >> "$dir/log"
    exit "$(/bin/cat "$dir/exit-code" 2>/dev/null || echo 0)"
    """#

    init(response: String? = ClaudeCodeFixtures.success, exitCode: Int32 = 0) async throws {
        folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("orbita-claude-falso-\(UUID().uuidString)", isDirectory: true)
        workspace = folder.appendingPathComponent("claude-code", isDirectory: true)
        try FileManager.default.createDirectory(at: folder.appendingPathComponent("runs"), withIntermediateDirectories: true)
        try Data(Self.script.utf8).write(to: executable)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: executable.path)
        if let response { try set("response", response) }
        if exitCode != 0 { try set("exit-code", String(exitCode)) }
        // O macOS confere um executável novo na primeira vez que ele roda (de 0,1 a mais de 1 s com
        // os testes em paralelo); depois, ele sobe em milissegundos. A primeira vez é aqui, fora do
        // tempo dos testes de prazo, e sem prender thread: esperar parado travaria os outros testes.
        _ = try await ClaudeCodeProcesses().run(ClaudeCodeInvocation(
            executable: executable, arguments: ["--aquecer"], environment: ["PATH": ClaudeCodeInvocation.path],
            workingDirectory: folder, input: Data()
        ), timeout: 60)
    }

    deinit {
        try? FileManager.default.removeItem(at: folder)
    }

    var executable: URL { folder.appendingPathComponent("claude") }

    /// Grava (ou, com `nil`, apaga) um dos arquivos de controle: `hold`, `ignore-term`, `response`,
    /// `stderr`, `late-stderr`, `exit-code`.
    func set(_ name: String, _ content: String?) throws {
        let file = folder.appendingPathComponent(name)
        if let content {
            try Data(content.utf8).write(to: file)
        } else {
            try? FileManager.default.removeItem(at: file)
        }
    }

    func hold() throws { try set("hold", "") }
    func release() throws { try set("hold", nil) }

    /// Um processo que rodou.
    struct Run {
        let folder: URL

        var pid: pid_t { pid_t(text("pid").trimmingCharacters(in: .whitespacesAndNewlines)) ?? 0 }
        var stdin: String { text("stdin") }
        var system: String { text("system") }
        var systemMode: String { text("system-mode").trimmingCharacters(in: .whitespacesAndNewlines) }
        var folderMode: String { text("folder-mode").trimmingCharacters(in: .whitespacesAndNewlines) }
        var workingDirectory: String { text("cwd").trimmingCharacters(in: .whitespacesAndNewlines) }
        var isReady: Bool { FileManager.default.fileExists(atPath: folder.appendingPathComponent("ready").path) }

        var arguments: [String] {
            var parts = text("args").components(separatedBy: "\0")
            if parts.last == "" { parts.removeLast() }
            return parts
        }

        /// O ambiente que o processo recebeu, sem o que o próprio `sh` acrescenta.
        var environment: [String: String] {
            var result: [String: String] = [:]
            for line in text("env").split(separator: "\n") {
                guard let equals = line.firstIndex(of: "=") else { continue }
                let key = String(line[..<equals])
                guard !["PWD", "OLDPWD", "SHLVL", "_"].contains(key) else { continue }
                result[key] = String(line[line.index(after: equals)...])
            }
            return result
        }

        private func text(_ name: String) -> String {
            (try? String(contentsOf: folder.appendingPathComponent(name), encoding: .utf8)) ?? ""
        }
    }

    var runs: [Run] {
        let root = folder.appendingPathComponent("runs")
        let items = (try? FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)) ?? []
        return items.map(Run.init)
    }

    /// Quantos processos chegaram a rodar ao mesmo tempo, pela ordem do `log`.
    var maxConcurrent: Int {
        let lines = (try? String(contentsOf: folder.appendingPathComponent("log"), encoding: .utf8)) ?? ""
        var current = 0
        var highest = 0
        for line in lines.split(separator: "\n") {
            current += line.hasPrefix("start") ? 1 : -1
            highest = max(highest, current)
        }
        return highest
    }

    /// Espera até `count` processos estarem no ponto de espera, por até 10 s.
    func waitUntilReady(_ count: Int) async throws {
        try await waitUntil("\(count) processos prontos") { self.runs.filter(\.isReady).count >= count }
    }

    func waitUntil(_ what: String, _ condition: @escaping @Sendable () -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(10)
        while !condition() {
            guard ContinuousClock.now < deadline else {
                Issue.record("Passou o prazo esperando: \(what)")
                throw CancellationError()
            }
            try await Task.sleep(for: .milliseconds(20))
        }
    }

    /// Os PIDs dos processos que subiram, rodando o script até o fim ou não.
    var spawnedPIDs: [pid_t] { spawned.all }

    /// O provedor com este `claude`, uma pasta de passagem própria e prazos curtos.
    func provider(
        timeout: TimeInterval = 30, terminateGrace: TimeInterval = 0.2, outputLimit: Int = ClaudeCodeProcesses.outputLimit,
        user: ClaudeCodeUser = .current, now: @escaping @Sendable () -> Date = { Date() }
    ) -> ClaudeCodeProvider {
        let executable = executable
        let spawned = spawned
        return ClaudeCodeProvider(
            workspace: ClaudeCodeWorkspace(folder: workspace), executable: { executable }, user: { user },
            timeout: timeout, terminateGrace: terminateGrace, outputLimit: outputLimit, now: now,
            didSpawn: { spawned.add($0) }
        )
    }
}

/// Relógio que o teste adianta à mão.
final class TestClock: @unchecked Sendable {
    private let lock = NSLock()
    private var current: Date

    init(_ start: Date) { current = start }

    var now: Date { lock.withLock { current } }
    func advance(_ seconds: TimeInterval) { lock.withLock { current += seconds } }
}

final class PIDList: @unchecked Sendable {
    private let lock = NSLock()
    private var pids: [pid_t] = []

    func add(_ pid: pid_t) { lock.withLock { pids.append(pid) } }
    var all: [pid_t] { lock.withLock { pids } }
}

/// O caminho sem links simbólicos (`/var` é `/private/var`), como o processo vê.
func realPath(_ path: String) -> String {
    guard let resolved = realpath(path, nil) else { return path }
    defer { free(resolved) }
    return String(cString: resolved)
}

/// O processo não existe mais (já foi recolhido).
func processIsGone(_ pid: pid_t) -> Bool {
    pid > 0 && kill(pid, 0) == -1 && errno == ESRCH
}
