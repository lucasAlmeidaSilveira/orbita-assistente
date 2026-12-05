import Foundation
import OrbitaCore

/// O CLI do skills.sh (`npx skills`), rodado pelo Helper para procurar, instalar e remover skills.
///
/// O CLI trabalha numa pasta só do Órbita, como se ela fosse um projeto: as skills ficam em
/// `<pasta>/.agents/skills/<nome>` e o `skills-lock.json` guarda o commit de cada uma. Nada vai
/// para `~/.claude` nem para a pasta de outro agente. O pacote roda numa versão fixa: a busca sai
/// em texto, e uma versão nova poderia mudar o formato sem avisar.
///
/// Só o usuário chega aqui, pelos Ajustes: nenhum texto do modelo vira argumento do CLI.
public struct SkillsCLI: Sendable {
    /// O que uma instalação deixou: os dados da skill e o texto que entra no prompt.
    public struct Installed: Sendable, Hashable {
        public var pack: SkillPack
        public var body: String
    }

    public var runner: any CommandRunning
    /// `nil` quando o Node não foi achado: não dá para buscar nem instalar.
    public var npx: String?
    /// A pasta em que o CLI trabalha.
    public var folder: URL

    public init(runner: any CommandRunning, npx: String?, folder: URL) {
        self.runner = runner
        self.npx = npx
        self.folder = folder
    }

    /// O pacote do npm, na versão em que a saída foi conferida. Trocar é à mão, relendo o formato
    /// da busca (`listings`) e do JSON do `add` (`installed`).
    public static let package = "skills@1.10.1"
    static let npxCandidates = ["/opt/homebrew/bin/npx", "/usr/local/bin/npx"]
    static let searchTimeout = SkillsTimeouts.search
    static let installTimeout = SkillsTimeouts.install
    /// Quantas skills uma busca devolve.
    static let maxListings = 20
    public static let missingNode = "O Node não foi achado neste Mac (procurei o npx em /opt/homebrew/bin e /usr/local/bin). "
        + "As skills do skills.sh são instaladas pelo CLI dele, que precisa do Node 22 ou mais novo."

    /// `~/Library/Application Support/Orbita/skills`
    public static var defaultFolder: URL {
        URL.applicationSupportDirectory
            .appendingPathComponent("Orbita", isDirectory: true)
            .appendingPathComponent("skills", isDirectory: true)
    }

    public static var system: SkillsCLI {
        SkillsCLI(
            runner: SystemCommandRunner(),
            npx: npxCandidates.first { FileManager.default.isExecutableFile(atPath: $0) },
            folder: defaultFolder
        )
    }

    /// Onde a skill `name` fica no disco.
    public func folder(of name: String) -> URL {
        folder.appendingPathComponent(".agents/skills", isDirectory: true).appendingPathComponent(name, isDirectory: true)
    }

    private func run(_ arguments: [String], timeout: TimeInterval) async throws -> CommandResult {
        guard let npx else { throw CommandFailure(Self.missingNode) }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        return try await runner.run(npx, ["--yes", Self.package] + arguments, in: folder.path, timeout: timeout)
    }

    // MARK: Busca

    /// Procura no skills.sh. O texto do usuário vai como um argumento só, sem os traços da frente:
    /// não vira opção do CLI.
    public func search(_ query: String) async throws -> [SkillListing] {
        let flat = query.split(whereSeparator: \.isNewline).joined(separator: " ").trimmingCharacters(in: .whitespaces)
        let text = String(flat.drop { $0 == "-" || $0 == " " }.prefix(80))
        guard !text.isEmpty else { return [] }
        let result = try await run(["find", text], timeout: Self.searchTimeout)
        guard result.succeeded else { throw CommandFailure("A busca no skills.sh não deu: \(result.reason)") }
        return Array(Self.listings(in: result.output).prefix(Self.maxListings))
    }

    /// As linhas `dono/repo@skill 12.3K installs` da saída do `find`, cada uma seguida (ou não) do
    /// endereço da skill no skills.sh. O resto da saída (o desenho do nome, as dicas) é ignorado.
    static func listings(in output: String) -> [SkillListing] {
        var listings: [SkillListing] = []
        for raw in Self.plain(output).split(whereSeparator: \.isNewline) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if let match = line.wholeMatch(of: /(\S+\/\S+?)@(.+?)\s+([0-9][0-9.,]*[KMB]?)\s+installs?/) {
                let source = String(match.1)
                let name = String(match.2)
                guard SkillPack.isSource(source), SkillPack.isTitle(name) else { continue }
                let listing = SkillListing(source: source, name: name, installs: String(match.3))
                if !listings.contains(where: { $0.id == listing.id }) { listings.append(listing) }
            } else if let match = line.firstMatch(of: /https:\/\/skills\.sh\/[A-Za-z0-9._~%\/-]+/), var last = listings.popLast() {
                if last.url == nil { last.url = String(match.0) }
                listings.append(last)
            }
        }
        return listings
    }

    /// A saída sem as sequências de cor do terminal.
    static func plain(_ text: String) -> String {
        text.replacing(/\u{1B}\[[0-9;?]*[A-Za-z]/, with: "")
    }

    // MARK: Instalação

    /// Instala a skill `name` de `source` (ou instala de novo, no commit mais novo) e lê o que ficou
    /// no disco. A cópia é sempre de arquivo, nunca de link.
    public func install(source: String, name: String, now: Date) async throws -> Installed {
        let source = source.trimmingCharacters(in: .whitespacesAndNewlines)
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard SkillPack.isSource(source) else {
            throw CommandFailure("“\(source)” não é um repositório do GitHub na forma dono/repo.")
        }
        guard SkillPack.isTitle(name) else { throw CommandFailure("“\(name)” não é nome de skill.") }
        let result = try await run(
            ["add", source, "--skill", name, "--agent", "universal", "--copy", "--yes", "--json"], timeout: Self.installTimeout
        )
        let report = try Self.installed(in: result, name: name)
        let folderName = URL(fileURLWithPath: report.path).lastPathComponent
        // O CLI diz onde pôs: só vale a pasta de skills do Órbita, com nome de pasta de skill.
        guard SkillPack.isName(folderName),
              URL(fileURLWithPath: report.path).resolvingSymlinksInPath().path == folder(of: folderName).resolvingSymlinksInPath().path else {
            throw CommandFailure("O CLI do skills.sh instalou “\(name)” fora da pasta do Órbita. Nada foi guardado.")
        }
        let read = try read(folderName)
        return Installed(
            pack: SkillPack(
                name: folderName, title: report.name, summary: read.document.summary, source: source,
                commit: commit(of: report.name), audit: report.audit, characters: read.document.body.count,
                isCut: read.document.isCut, files: read.files, installedAt: now
            ),
            body: read.document.body
        )
    }

    struct Report: Sendable, Hashable {
        var name: String
        var path: String
        var audit: SkillAudit?
    }

    /// O JSON que o `add --json` escreve na saída: uma lista com um item por skill pedida.
    private struct Entry: Decodable {
        struct Security: Decodable {
            var gen: String?
            var socket: String?
            var snyk: String?
            var flagged: Bool?
            var details: String?
        }

        var name: String?
        var status: String
        var path: String?
        var reason: String?
        var error: String?
        var security: Security?
    }

    static func installed(in result: CommandResult, name: String) throws -> Report {
        let text = plain(result.output)
        guard let start = text.firstIndex(of: "["), let end = text.lastIndex(of: "]"), start < end,
              let entries = try? JSONDecoder().decode([Entry].self, from: Data(text[start...end].utf8)), !entries.isEmpty else {
            throw CommandFailure("O CLI do skills.sh não disse o que instalou: \(result.reason)")
        }
        guard let entry = entries.first(where: { $0.status == "installed" }), let path = entry.path else {
            let first = entries[0]
            if first.status == "skipped" {
                throw CommandFailure("Esse repositório não tem uma skill chamada “\(name)”.")
            }
            let why = (first.error ?? first.reason ?? result.reason).split(whereSeparator: \.isNewline).prefix(2).joined(separator: " ")
            throw CommandFailure("A skill não foi instalada: \(String(why.prefix(300)))")
        }
        var audit: SkillAudit?
        if let security = entry.security {
            let parts = [("Gen", security.gen), ("Socket", security.socket), ("Snyk", security.snyk)]
                .compactMap { label, value in value.map { "\(label): \($0)" } }
            audit = SkillAudit(
                isFlagged: security.flagged ?? false, summary: String(parts.joined(separator: " · ").prefix(200)),
                details: security.details.flatMap { $0.hasPrefix("https://skills.sh/") ? String($0.prefix(300)) : nil }
            )
        }
        return Report(name: entry.name ?? name, path: path, audit: audit)
    }

    /// O commit que o `skills-lock.json` guarda para a skill.
    func commit(of title: String) -> String? {
        struct Lock: Decodable {
            struct Skill: Decodable { var commit: String? }
            var skills: [String: Skill]
        }
        guard let data = try? Data(contentsOf: folder.appendingPathComponent("skills-lock.json")),
              let lock = try? JSONDecoder().decode(Lock.self, from: data),
              let commit = lock.skills[title]?.commit, commit.wholeMatch(of: /[0-9a-f]{7,64}/) != nil else { return nil }
        return commit
    }

    static let maxSkillFile = 1_000_000

    /// O `SKILL.md` e a lista dos outros arquivos da pasta da skill. Um link que tenha vindo na
    /// pasta é apagado: a pasta entra nos turnos como leitura, e um link levaria a leitura para fora dela.
    func read(_ name: String) throws -> (document: SkillDocument, files: [String]) {
        let root = folder(of: name)
        let keys: [URLResourceKey] = [.isRegularFileKey, .isSymbolicLinkKey]
        if let walker = FileManager.default.enumerator(at: root, includingPropertiesForKeys: keys) {
            for case let item as URL in walker where (try? item.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink) == true {
                try FileManager.default.removeItem(at: item)
            }
        }
        let file = root.appendingPathComponent("SKILL.md")
        guard let values = try? file.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey]), values.isRegularFile == true,
              let size = values.fileSize, size <= Self.maxSkillFile,
              let text = try? String(contentsOf: file, encoding: .utf8) else {
            throw CommandFailure("O SKILL.md de “\(name)” não pôde ser lido.")
        }
        let document = SkillDocument(text)
        guard !document.body.isEmpty else { throw CommandFailure("O SKILL.md de “\(name)” está vazio.") }
        var files: [String] = []
        let prefix = root.standardizedFileURL.path + "/"
        if let walker = FileManager.default.enumerator(at: root, includingPropertiesForKeys: [.isRegularFileKey], options: [.skipsHiddenFiles]) {
            for case let item as URL in walker {
                guard (try? item.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true else { continue }
                let path = item.standardizedFileURL.path
                guard path.hasPrefix(prefix) else { continue }
                let relative = String(path.dropFirst(prefix.count))
                if relative != "SKILL.md" { files.append(relative) }
            }
        }
        return (document, Array(files.sorted().prefix(SkillPack.maxFiles)))
    }

    // MARK: Remoção

    /// Tira a skill da pasta e do `skills-lock.json`. Se o CLI não der conta (sem Node, sem rede),
    /// a pasta sai mesmo assim: a skill removida não pode continuar no disco.
    public func remove(_ pack: SkillPack) async {
        if npx != nil, SkillPack.isTitle(pack.title) {
            _ = try? await run(["remove", pack.title, "--yes"], timeout: Self.searchTimeout)
        }
        guard SkillPack.isName(pack.name) else { return }
        try? FileManager.default.removeItem(at: folder(of: pack.name))
    }
}
