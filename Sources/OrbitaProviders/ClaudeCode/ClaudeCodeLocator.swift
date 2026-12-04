import Darwin
import Foundation
import OrbitaCore

/// Acha o `claude` (fase 8, decisão 6): o caminho gravado; sem ele, as pastas de sempre; por último,
/// o shell de login, porque o Helper sobe pelo launchd sem o `PATH` do Terminal. O caminho achado
/// não é resolvido: o link de `~/.local/bin` acompanha as atualizações do Claude Code.
struct ClaudeCodeLocator: Sendable {
    /// Onde procurar, nessa ordem.
    var folders: [URL]
    /// O shell de login; `nil` pula a pergunta a ele.
    var shell: URL?
    var shellTimeout: TimeInterval = ClaudeCodeTimeouts.shellLookup

    init(folders: [URL], shell: URL?, shellTimeout: TimeInterval = ClaudeCodeTimeouts.shellLookup) {
        self.folders = folders
        self.shell = shell
        self.shellTimeout = shellTimeout
    }

    init(user: ClaudeCodeUser, helperEnvironment: [String: String]) {
        self.init(folders: Self.folders(home: user.home), shell: Self.loginShell(helperEnvironment: helperEnvironment))
    }

    /// `~/.local/bin`, `/opt/homebrew/bin`, `/usr/local/bin` e `~/.claude/local`.
    static func folders(home: String) -> [URL] {
        let home = URL(fileURLWithPath: home, isDirectory: true)
        return [
            home.appendingPathComponent(".local/bin/claude"),
            URL(fileURLWithPath: "/opt/homebrew/bin/claude"),
            URL(fileURLWithPath: "/usr/local/bin/claude"),
            home.appendingPathComponent(".claude/local/claude"),
        ]
    }

    /// O `SHELL` do Helper, se for um executável; senão o shell do usuário no sistema. Só serve para
    /// escolher o shell: a variável não vai para processo nenhum.
    static func loginShell(helperEnvironment: [String: String]) -> URL? {
        if let shell = helperEnvironment["SHELL"], isExecutable(shell) {
            return URL(fileURLWithPath: shell)
        }
        if let entry = getpwuid(getuid()), let raw = entry.pointee.pw_shell {
            let shell = String(cString: raw)
            if isExecutable(shell) { return URL(fileURLWithPath: shell) }
        }
        return nil
    }

    /// Um arquivo comum, executável, por caminho absoluto.
    static func isExecutable(_ path: String) -> Bool {
        var isDirectory: ObjCBool = false
        return path.hasPrefix("/")
            && FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory)
            && !isDirectory.boolValue
            && FileManager.default.isExecutableFile(atPath: path)
    }

    /// O caminho do `claude`, ou `nil` se ele não está em lugar nenhum. Cancelado (o Helper parando),
    /// joga `CancellationError`.
    func locate(
        saved: String?, processes: ClaudeCodeProcesses, workingDirectory: URL, user: ClaudeCodeUser
    ) async throws -> URL? {
        if let saved, Self.isExecutable(saved) { return URL(fileURLWithPath: saved) }
        if let found = folders.first(where: { Self.isExecutable($0.path) }) { return found }
        return try await askShell(processes: processes, workingDirectory: workingDirectory, user: user)
    }

    /// `$SHELL -lc 'command -v claude'`, com o ambiente das chamadas e 5 s. Vale a última linha não
    /// vazia da saída (o perfil do shell pode escrever antes), se for o caminho absoluto de um
    /// executável: um alias ou uma função do shell não servem, porque o `claude` roda sem shell.
    func askShell(processes: ClaudeCodeProcesses, workingDirectory: URL, user: ClaudeCodeUser) async throws -> URL? {
        guard let shell else { return nil }
        let invocation = ClaudeCodeInvocation(
            executable: shell,
            arguments: ["-lc", "command -v claude"],
            environment: ClaudeCodeInvocation.environment(maxOutputTokens: nil, user: user),
            workingDirectory: workingDirectory,
            input: Data()
        )
        let exit: ClaudeCodeExit
        do {
            exit = try await processes.run(invocation, timeout: shellTimeout)
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            return nil
        }
        guard case .exited(0) = exit.status else { return nil }
        let line = String(decoding: exit.stdout, as: UTF8.self)
            .split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .last { !$0.isEmpty }
        guard let line, Self.isExecutable(line) else { return nil }
        return URL(fileURLWithPath: line)
    }
}
