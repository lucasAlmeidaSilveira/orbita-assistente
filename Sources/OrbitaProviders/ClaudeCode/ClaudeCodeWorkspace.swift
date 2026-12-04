import Darwin
import Foundation

/// A pasta de passagem do acesso pelo Claude Code (fase 8): `0700`, só com os arquivos do SYSTEM de
/// cada chamada (`<uuid>.md`, `0600`, apagado quando o processo termina) e o script do login. É
/// também a pasta de trabalho do `claude`, para nenhum `CLAUDE.md` ou configuração de projeto entrar.
public struct ClaudeCodeWorkspace: Sendable {
    public let folder: URL
    /// Arquivos que sobraram (o Helper caiu no meio de uma chamada) saem depois disto.
    static let staleAfter: TimeInterval = 24 * 3600

    public init(folder: URL = ClaudeCodeWorkspace.defaultFolder) {
        self.folder = folder
    }

    /// `~/Library/Application Support/Orbita/claude-code/`
    public static var defaultFolder: URL {
        URL.applicationSupportDirectory
            .appendingPathComponent("Orbita", isDirectory: true)
            .appendingPathComponent("claude-code", isDirectory: true)
    }

    /// Cria a pasta, e devolve a uma que já existe a permissão `0700`.
    func prepare() throws {
        let manager = FileManager.default
        try manager.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try manager.setAttributes([.posixPermissions: 0o700], ofItemAtPath: folder.path)
    }

    /// Grava o SYSTEM de uma chamada num arquivo novo, `0600` desde a criação.
    func writeSystemPrompt(_ text: String) throws -> URL {
        try write(Data(text.utf8), named: "\(UUID().uuidString).md", mode: 0o600)
    }

    /// Grava um arquivo novo na pasta, com a permissão dada desde a criação (nunca por cima de outro).
    func write(_ data: Data, named name: String, mode: mode_t) throws -> URL {
        try prepare()
        let file = folder.appendingPathComponent(name)
        let descriptor = open(file.path, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC, mode)
        guard descriptor >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        do {
            try handle.write(contentsOf: data)
            try handle.close()
        } catch {
            try? FileManager.default.removeItem(at: file)
            throw error
        }
        return file
    }

    func remove(_ file: URL) {
        try? FileManager.default.removeItem(at: file)
    }

    /// Tira o que ficou de chamadas que não terminaram: tudo com mais de um dia.
    public func removeStale(now: Date = Date()) {
        let manager = FileManager.default
        let items = (try? manager.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
        for item in items {
            let modified = (try? item.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate ?? now
            if now.timeIntervalSince(modified) > Self.staleAfter { try? manager.removeItem(at: item) }
        }
    }
}
