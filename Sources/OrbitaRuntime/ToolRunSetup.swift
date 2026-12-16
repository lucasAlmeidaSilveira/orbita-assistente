import Darwin
import Foundation
import OrbitaConnectors
import OrbitaCore
import OrbitaProviders

/// O que o runtime prepara para um turno com ferramentas: o que nenhum comando lê na pasta pessoal
/// e a pasta de passagem onde o turno roda.
enum ToolRunSetup {
    /// Pastas da pasta pessoal que nenhum comando lê: chaves, logins, dados dos apps (o Órbita
    /// incluído) e mensagens. Valem para o sandbox do Claude Code e para o comando aprovado.
    static let protectedInHome = [
        ".ssh", ".claude", ".gnupg", ".aws", ".config", ".docker", ".kube", ".netrc",
        "Library/Keychains", "Library/Application Support", "Library/Messages", "Library/Mail",
        "Library/Cookies", "Library/Containers", "Library/Group Containers", "Library/Safari", "Library/Accounts",
    ]

    static func protectedPaths(home: String) -> [String] {
        protectedInHome.map { (home as NSString).appendingPathComponent($0) }
    }

    // MARK: Os pacotes

    /// Prepara a pasta em que os comandos dos agentes guardam os pacotes que baixam, só do usuário,
    /// com a configuração do `pnpm` e a do Docker (sem os logins do usuário). Os arquivos são escritos
    /// a cada turno: os comandos podem mudá-los. Devolve o caminho com os atalhos resolvidos.
    static func preparePackageCache(at path: String) throws -> String {
        let manager = FileManager.default
        let root = URL(fileURLWithPath: path, isDirectory: true)
        let docker = root.appendingPathComponent(ToolRunAccess.dockerConfigFolder, isDirectory: true)
        let pnpm = root.appendingPathComponent(ToolRunAccess.configFolder + "/pnpm", isDirectory: true)
        for folder in [root, docker, pnpm] {
            try manager.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        }
        let real = CodeWorkspace.realPath(path)
        try JSONSerialization.data(withJSONObject: ["cliPluginsExtraDirs": [DockerHost.plugins]], options: .withoutEscapingSlashes)
            .write(to: docker.appendingPathComponent("config.json"), options: .atomic)
        try Data("store-dir=\(real)/pnpm\n".utf8).write(to: pnpm.appendingPathComponent("rc"), options: .atomic)
        return real
    }

    // MARK: Pasta da execução

    /// Onde ficam as pastas das execuções: na pasta temporária do usuário, só dele.
    static func root(temporary: URL = FileManager.default.temporaryDirectory) -> URL {
        temporary.appendingPathComponent("orbita-planetas", isDirectory: true)
    }

    /// Apaga a pasta da execução. Sobras de uma execução interrompida saem quando o Helper sobe.
    static func remove(_ folder: URL) {
        try? FileManager.default.removeItem(at: folder)
    }

    /// Apaga as pastas de execução com mais de um dia.
    static func removeLeftovers(root: URL, now: Date) {
        let manager = FileManager.default
        let items = (try? manager.contentsOfDirectory(at: root, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
        for item in items {
            let modified = (try? item.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate ?? .distantPast
            if now.timeIntervalSince(modified) > 86_400 { try? manager.removeItem(at: item) }
        }
    }
}
