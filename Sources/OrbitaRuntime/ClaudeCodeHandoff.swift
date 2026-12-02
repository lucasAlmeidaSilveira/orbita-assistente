import Foundation

/// Abre um script `.command` no Terminal. Atrás de um protocolo para os testes não abrirem nada.
public protocol TerminalLauncher: Sendable {
    func open(script: URL) throws
}

/// O Terminal do macOS, pelo `open`: funciona a partir do Helper, que não tem interface.
public struct SystemTerminal: TerminalLauncher {
    public init() {}

    public func open(script: URL) throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/open")
        process.arguments = ["-a", "Terminal", script.path]
        try process.run()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else {
            throw HandoffError.terminalFailed(process.terminationStatus)
        }
    }
}

public enum HandoffError: Error, LocalizedError, Hashable {
    case terminalFailed(Int32)

    public var errorDescription: String? {
        switch self {
        case .terminalFailed(let status): "O Terminal não abriu (saída \(status))."
        }
    }
}

/// Grava o prompt e um script que entra na pasta do repositório e roda `claude` com ele.
///
/// O texto do prompt nasceu de mensagens: nunca é posto dentro do script. O script lê o arquivo
/// do prompt para uma variável, apaga os dois arquivos e passa a variável ao `claude` como um
/// argumento só.
public struct ClaudeCodeHandoff: Sendable {
    public let folder: URL
    /// Arquivos que sobraram de um script que nunca rodou saem depois disto.
    static let staleAfter: TimeInterval = 24 * 3600

    public init(folder: URL = ClaudeCodeHandoff.defaultFolder) {
        self.folder = folder
    }

    /// `~/Library/Application Support/Orbita/handoff/`
    public static var defaultFolder: URL {
        URL.applicationSupportDirectory
            .appendingPathComponent("Orbita", isDirectory: true)
            .appendingPathComponent("handoff", isDirectory: true)
    }

    /// Grava os dois arquivos e devolve o script.
    public func prepare(prompt: String, repository: URL, planMode: Bool, now: Date = Date()) throws -> URL {
        let manager = FileManager.default
        try manager.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        // A pasta pode já existir com outra permissão: só o usuário entra nela, sempre.
        try manager.setAttributes([.posixPermissions: 0o700], ofItemAtPath: folder.path)
        removeStale(now: now)

        let name = UUID().uuidString
        let promptURL = folder.appendingPathComponent("\(name).md")
        let scriptURL = folder.appendingPathComponent("\(name).command")
        guard manager.createFile(atPath: promptURL.path, contents: Data(prompt.utf8), attributes: [.posixPermissions: 0o600]) else {
            throw CocoaError(.fileWriteUnknown)
        }
        let script = Self.script(repository: repository.path, promptFile: promptURL.path, planMode: planMode)
        guard manager.createFile(atPath: scriptURL.path, contents: Data(script.utf8), attributes: [.posixPermissions: 0o700]) else {
            try? manager.removeItem(at: promptURL)
            throw CocoaError(.fileWriteUnknown)
        }
        return scriptURL
    }

    /// Shell de login e interativo: o `claude` costuma estar num PATH montado no `.zprofile` ou no `.zshrc`.
    static func script(repository: String, promptFile: String, planMode: Bool) -> String {
        var command = "claude"
        if planMode { command += " --permission-mode plan" }
        return """
            #!/bin/zsh -il
            # Gerado pelo Órbita: abre o Claude Code na pasta do projeto com o prompt da tarefa.
            cd -- \(shellQuote(repository)) || exit 1
            prompt_file=\(shellQuote(promptFile))
            prompt="$(cat -- "$prompt_file")"
            rm -f -- "$prompt_file" "$0"
            if ! command -v claude >/dev/null 2>&1; then
              echo "Não achei o comando claude. Instale o Claude Code e tente de novo; o prompt continua na tarefa."
              exit 1
            fi
            exec \(command) -- "$prompt"

            """
    }

    /// O arquivo do prompt que acompanha um script (mesmo nome, `.md`).
    static func promptFile(of script: URL) -> URL {
        script.deletingPathExtension().appendingPathExtension("md")
    }

    /// Aspas simples do shell: nada dentro delas é interpretado; a própria aspa vira '\''.
    static func shellQuote(_ text: String) -> String {
        "'" + text.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    private func removeStale(now: Date) {
        let manager = FileManager.default
        let files = (try? manager.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
        for file in files {
            let modified = (try? file.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate ?? now
            if now.timeIntervalSince(modified) > Self.staleAfter { try? manager.removeItem(at: file) }
        }
    }
}
