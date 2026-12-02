import Foundation

/// Lê o que um agente com `readRepository` pode saber de um repositório local: a stack (por
/// arquivos na raiz), o `CLAUDE.md` e a árvore de primeiro e segundo nível. Só leitura, só nomes
/// e o `CLAUDE.md`: nenhum outro arquivo é aberto além dos manifestos usados para detectar a stack.
public struct RepositoryReader: Sendable {
    public struct Snapshot: Sendable, Hashable {
        /// Caminho como é mostrado, com `~` no lugar da pasta do usuário.
        public var path: String
        public var stack: String?
        /// Caminho do `CLAUDE.md` relativo à raiz, se existe.
        public var claudeMDPath: String?
        /// Começo do `CLAUDE.md`, até `claudeMDLimit` bytes.
        public var claudeMD: String?
        /// Entradas de primeiro e segundo nível, relativas à raiz; pasta termina com `/`.
        public var tree: [String]
        /// A árvore tinha mais entradas que o teto.
        public var isTreeTruncated: Bool
    }

    public static let claudeMDLimit = 4096
    public static let maxEntries = 200
    /// Manifesto maior que isto não é lido para detectar a stack.
    static let manifestLimit = 1_048_576
    /// Pastas que só fazem volume: dependências e saída de build.
    static let ignored: Set<String> = [
        "node_modules", "build", "dist", "DerivedData", "Pods", "vendor", "target", "out",
        "__pycache__", "venv", "coverage",
    ]

    public init() {}

    // MARK: Caminho

    /// Caminho absoluto, com `~` expandido.
    public static func expand(_ path: String) -> URL {
        let trimmed = path.trimmingCharacters(in: .whitespacesAndNewlines)
        return URL(fileURLWithPath: (trimmed as NSString).expandingTildeInPath, isDirectory: true).standardizedFileURL
    }

    /// Como o caminho é guardado e mostrado: absoluto, com `~` no lugar da pasta do usuário.
    public static func display(_ path: String) -> String {
        (expand(path).path as NSString).abbreviatingWithTildeInPath
    }

    public func isDirectory(_ path: String) -> Bool {
        var isDirectory: ObjCBool = false
        return FileManager.default.fileExists(atPath: Self.expand(path).path, isDirectory: &isDirectory) && isDirectory.boolValue
    }

    /// `nil` quando a pasta não existe.
    public func snapshot(of path: String) -> Snapshot? {
        guard isDirectory(path) else { return nil }
        let root = Self.expand(path)
        let claude = claudeMD(at: root)
        let tree = tree(at: root)
        return Snapshot(
            path: Self.display(path), stack: detectStack(at: path),
            claudeMDPath: claude?.path, claudeMD: claude?.text,
            tree: tree.entries, isTreeTruncated: tree.isTruncated
        )
    }

    // MARK: Stack

    /// Detecção simples por arquivos na raiz. `nil` quando nada conhecido aparece.
    public func detectStack(at path: String) -> String? {
        let root = Self.expand(path)
        let names = Set((try? FileManager.default.contentsOfDirectory(atPath: root.path)) ?? [])
        guard !names.isEmpty else { return nil }
        var parts: [String] = []

        if names.contains("package.json") {
            parts.append(contentsOf: Self.nodeStack(
                packageJSON: read(root.appendingPathComponent("package.json")),
                hasTSConfig: names.contains("tsconfig.json")
            ))
        }
        if names.contains("Package.swift") {
            parts.append("Swift (SwiftPM)")
        } else if names.contains(where: { $0.hasSuffix(".xcodeproj") || $0.hasSuffix(".xcworkspace") }) {
            parts.append("Swift (Xcode)")
        }
        if names.contains("Cargo.toml") { parts.append("Rust") }
        if names.contains("go.mod") { parts.append("Go") }
        if names.contains("pyproject.toml") || names.contains("requirements.txt") {
            parts.append(names.contains("manage.py") ? "Python (Django)" : "Python")
        }
        if names.contains("Gemfile") {
            let gemfile = read(root.appendingPathComponent("Gemfile")).map { String(decoding: $0, as: UTF8.self) } ?? ""
            parts.append(gemfile.contains("rails") ? "Ruby on Rails" : "Ruby")
        }
        if names.contains("pom.xml") {
            parts.append("Java (Maven)")
        } else if names.contains("build.gradle") || names.contains("build.gradle.kts") {
            parts.append("Gradle")
        }
        if names.contains("composer.json") { parts.append(names.contains("artisan") ? "PHP (Laravel)" : "PHP") }
        if names.contains("pubspec.yaml") { parts.append("Flutter") }

        return parts.isEmpty ? nil : parts.prefix(4).joined(separator: " + ")
    }

    /// Framework principal e os complementos que mudam como se escreve código no projeto.
    static func nodeStack(packageJSON: Data?, hasTSConfig: Bool) -> [String] {
        var dependencies = Set<String>()
        if let packageJSON, let object = try? JSONSerialization.jsonObject(with: packageJSON) as? [String: Any] {
            for key in ["dependencies", "devDependencies"] {
                if let section = object[key] as? [String: Any] { dependencies.formUnion(section.keys) }
            }
        }
        let frameworks: [(package: String, name: String)] = [
            ("next", "Next.js"), ("nuxt", "Nuxt"), ("@sveltejs/kit", "SvelteKit"), ("@angular/core", "Angular"),
            ("expo", "Expo"), ("react-native", "React Native"), ("astro", "Astro"), ("svelte", "Svelte"),
            ("vue", "Vue"), ("react", "React"), ("express", "Express"),
        ]
        var parts = [frameworks.first { dependencies.contains($0.package) }?.name ?? "Node.js"]
        if dependencies.contains("tailwindcss") { parts.append("Tailwind") }
        if dependencies.contains("typescript") || hasTSConfig { parts.append("TypeScript") }
        return parts
    }

    // MARK: CLAUDE.md

    /// O `CLAUDE.md` da raiz (ou de `.claude/`), cortado em `claudeMDLimit` bytes.
    func claudeMD(at root: URL) -> (path: String, text: String)? {
        for relative in ["CLAUDE.md", ".claude/CLAUDE.md"] {
            let url = root.appendingPathComponent(relative)
            guard isInside(url, root: root), let data = read(url, limit: Self.claudeMDLimit, cutting: true) else { continue }
            // O corte pode cair no meio de um caractere: o pedaço quebrado sai.
            var text = String(decoding: data, as: UTF8.self)
            while text.unicodeScalars.last == "\u{FFFD}" { text.unicodeScalars.removeLast() }
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }
            return (relative, trimmed)
        }
        return nil
    }

    // MARK: Árvore

    /// Primeiro nível inteiro, depois o segundo, até o teto: assim o corte nunca esconde a raiz.
    func tree(at root: URL) -> (entries: [String], isTruncated: Bool) {
        let top = children(of: root)
        var entries: [String] = []
        var isTruncated = false
        var nested: [String: [String]] = [:]
        var budget = Self.maxEntries - min(top.count, Self.maxEntries)
        if top.count > Self.maxEntries { isTruncated = true }

        for entry in top.prefix(Self.maxEntries) where entry.isDirectory {
            let inner = children(of: root.appendingPathComponent(entry.name, isDirectory: true))
            let kept = inner.prefix(budget)
            if kept.count < inner.count { isTruncated = true }
            budget -= kept.count
            nested[entry.name] = kept.map { "\(entry.name)/\($0.name)\($0.isDirectory ? "/" : "")" }
        }
        for entry in top.prefix(Self.maxEntries) {
            entries.append(entry.isDirectory ? "\(entry.name)/" : entry.name)
            entries.append(contentsOf: nested[entry.name] ?? [])
        }
        return (entries, isTruncated)
    }

    private struct Child {
        let name: String
        let isDirectory: Bool
    }

    /// Entradas visíveis de uma pasta, em ordem alfabética. Atalho (symlink) aparece como arquivo:
    /// a leitura não sai do repositório por ele.
    private func children(of folder: URL) -> [Child] {
        let keys: [URLResourceKey] = [.isDirectoryKey, .isSymbolicLinkKey]
        let urls = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: keys)) ?? []
        return urls.compactMap { url -> Child? in
            let name = url.lastPathComponent
            guard !name.hasPrefix("."), !Self.ignored.contains(name) else { return nil }
            let values = try? url.resourceValues(forKeys: Set(keys))
            let isDirectory = values?.isDirectory == true && values?.isSymbolicLink != true
            return Child(name: name, isDirectory: isDirectory)
        }
        .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    // MARK: Leitura

    /// O arquivo, depois de resolvidos os atalhos, continua dentro da raiz.
    private func isInside(_ url: URL, root: URL) -> Bool {
        let resolved = url.resolvingSymlinksInPath().path
        let base = root.resolvingSymlinksInPath().path
        return resolved.hasPrefix(base.hasSuffix("/") ? base : base + "/")
    }

    /// Lê um arquivo comum. Com `cutting`, devolve só o começo; sem, recusa o que passa do limite.
    private func read(_ url: URL, limit: Int = RepositoryReader.manifestLimit, cutting: Bool = false) -> Data? {
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory), !isDirectory.boolValue,
              let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }
        guard let data = try? handle.read(upToCount: limit + 1) else { return nil }
        if data.count > limit { return cutting ? data.prefix(limit) : nil }
        return data
    }
}
