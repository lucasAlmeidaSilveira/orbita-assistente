import Foundation
import Testing
import class OrbitaTestSupport.TemporaryRepository
@testable import OrbitaConnectors

@Suite("Leitura do repositório")
struct RepositoryReaderTests {
    let reader = RepositoryReader()

    // MARK: Stack

    @Test("Next.js com Tailwind e TypeScript sai do package.json")
    func detectsNext() throws {
        let repo = try TemporaryRepository()
        try repo.write(#"{"dependencies":{"next":"15","react":"19"},"devDependencies":{"tailwindcss":"4","typescript":"5"}}"#, to: "package.json")
        #expect(reader.detectStack(at: repo.path) == "Next.js + Tailwind + TypeScript")
    }

    @Test("package.json sem framework conhecido é Node.js; tsconfig conta como TypeScript")
    func detectsPlainNode() throws {
        let repo = try TemporaryRepository()
        try repo.write(#"{"dependencies":{"left-pad":"1"}}"#, to: "package.json")
        #expect(reader.detectStack(at: repo.path) == "Node.js")
        try repo.write("{}", to: "tsconfig.json")
        #expect(reader.detectStack(at: repo.path) == "Node.js + TypeScript")
    }

    @Test("package.json quebrado ainda diz Node.js")
    func brokenPackageJSON() throws {
        let repo = try TemporaryRepository()
        try repo.write("{ isto não é json", to: "package.json")
        #expect(reader.detectStack(at: repo.path) == "Node.js")
    }

    @Test("Um arquivo de manifesto por linguagem", arguments: [
        ("Package.swift", "Swift (SwiftPM)"),
        ("Cargo.toml", "Rust"),
        ("go.mod", "Go"),
        ("pyproject.toml", "Python"),
        ("requirements.txt", "Python"),
        ("pom.xml", "Java (Maven)"),
        ("build.gradle.kts", "Gradle"),
        ("composer.json", "PHP"),
        ("pubspec.yaml", "Flutter"),
    ])
    func detectsByManifest(file: String, stack: String) throws {
        let repo = try TemporaryRepository()
        try repo.write("", to: file)
        #expect(reader.detectStack(at: repo.path) == stack)
    }

    @Test("Rails, Django e Laravel são reconhecidos pelo arquivo que os denuncia")
    func detectsFrameworks() throws {
        let rails = try TemporaryRepository()
        try rails.write("gem \"rails\", \"~> 8\"", to: "Gemfile")
        #expect(reader.detectStack(at: rails.path) == "Ruby on Rails")

        let django = try TemporaryRepository()
        try django.write("", to: "requirements.txt")
        try django.write("", to: "manage.py")
        #expect(reader.detectStack(at: django.path) == "Python (Django)")

        let laravel = try TemporaryRepository()
        try laravel.write("{}", to: "composer.json")
        try laravel.write("", to: "artisan")
        #expect(reader.detectStack(at: laravel.path) == "PHP (Laravel)")
    }

    @Test("Repositório com duas stacks lista as duas")
    func detectsMixed() throws {
        let repo = try TemporaryRepository()
        try repo.write(#"{"dependencies":{"react":"19"}}"#, to: "package.json")
        try repo.write("", to: "Package.swift")
        #expect(reader.detectStack(at: repo.path) == "React + Swift (SwiftPM)")
    }

    @Test("Pasta sem manifesto conhecido, vazia ou inexistente não tem stack")
    func detectsNothing() throws {
        let repo = try TemporaryRepository()
        #expect(reader.detectStack(at: repo.path) == nil)
        try repo.write("oi", to: "README.md")
        #expect(reader.detectStack(at: repo.path) == nil)
        #expect(reader.detectStack(at: repo.path + "/nao-existe") == nil)
    }

    // MARK: CLAUDE.md

    @Test("CLAUDE.md é cortado em 4 KB sem deixar caractere quebrado")
    func cutsClaudeMD() throws {
        let repo = try TemporaryRepository()
        // "é" ocupa 2 bytes: com um "a" na frente, o corte em 4096 cai no meio de um deles.
        try repo.write("a" + String(repeating: "é", count: 4000), to: "CLAUDE.md")
        let snapshot = try #require(reader.snapshot(of: repo.path))
        let text = try #require(snapshot.claudeMD)
        #expect(snapshot.claudeMDPath == "CLAUDE.md")
        #expect(text.utf8.count <= RepositoryReader.claudeMDLimit)
        #expect(text.utf8.count >= RepositoryReader.claudeMDLimit - 2)
        #expect(!text.unicodeScalars.contains("\u{FFFD}"))
    }

    @Test("Sem CLAUDE.md na raiz, vale o de .claude/; sem nenhum, nada")
    func findsClaudeMD() throws {
        let repo = try TemporaryRepository()
        #expect(try #require(reader.snapshot(of: repo.path)).claudeMD == nil)
        try repo.write("regras da pasta .claude", to: ".claude/CLAUDE.md")
        let nested = try #require(reader.snapshot(of: repo.path))
        #expect(nested.claudeMDPath == ".claude/CLAUDE.md")
        #expect(nested.claudeMD == "regras da pasta .claude")
        try repo.write("regras da raiz", to: "CLAUDE.md")
        #expect(try #require(reader.snapshot(of: repo.path)).claudeMD == "regras da raiz")
    }

    @Test("CLAUDE.md que é atalho para fora do repositório não é lido")
    func refusesSymlinkOutside() throws {
        let outside = try TemporaryRepository()
        try outside.write("segredo de outra pasta", to: "segredo.md")
        let repo = try TemporaryRepository()
        try FileManager.default.createSymbolicLink(
            at: repo.root.appendingPathComponent("CLAUDE.md"),
            withDestinationURL: outside.root.appendingPathComponent("segredo.md")
        )
        #expect(try #require(reader.snapshot(of: repo.path)).claudeMD == nil)
    }

    // MARK: Árvore

    @Test("A árvore tem dois níveis, sem ocultos nem pastas de dependência")
    func listsTwoLevels() throws {
        let repo = try TemporaryRepository()
        try repo.write("", to: "README.md")
        try repo.write("", to: "src/app/page.tsx")
        try repo.write("", to: "src/lib/deep/util.ts")
        try repo.write("", to: "node_modules/react/index.js")
        try repo.write("", to: ".git/config")
        try repo.write("", to: ".env")
        try repo.folder("public")

        let tree = try #require(reader.snapshot(of: repo.path)).tree
        #expect(tree == ["public/", "README.md", "src/", "src/app/", "src/lib/"])
    }

    @Test("Pasta que é atalho aparece, mas a leitura não entra nela")
    func doesNotFollowSymlinkedFolders() throws {
        let outside = try TemporaryRepository()
        try outside.write("", to: "privado.txt")
        let repo = try TemporaryRepository()
        try FileManager.default.createSymbolicLink(
            at: repo.root.appendingPathComponent("atalho"), withDestinationURL: outside.root
        )
        #expect(try #require(reader.snapshot(of: repo.path)).tree == ["atalho"])
    }

    @Test("A árvore para no teto e avisa que cortou, sem esconder a raiz")
    func capsTree() throws {
        let repo = try TemporaryRepository()
        for index in 0..<30 { try repo.write("", to: "raiz-\(index).txt") }
        for index in 0..<300 { try repo.write("", to: "src/arquivo-\(index).ts") }

        let snapshot = try #require(reader.snapshot(of: repo.path))
        #expect(snapshot.tree.count == RepositoryReader.maxEntries)
        #expect(snapshot.isTreeTruncated)
        #expect(snapshot.tree.filter { !$0.contains("/") }.count == 30)
    }

    // MARK: Caminho

    @Test("O caminho é mostrado com ~ e a pasta que não existe não vira retrato")
    func pathsAndMissingFolder() throws {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        #expect(RepositoryReader.display(home + "/Dev/loja/") == "~/Dev/loja")
        #expect(RepositoryReader.expand("~/Dev/loja").path == home + "/Dev/loja")
        #expect(reader.snapshot(of: "/pasta/que/nao/existe") == nil)

        let repo = try TemporaryRepository()
        try repo.write("", to: "arquivo.txt")
        #expect(!reader.isDirectory(repo.path + "/arquivo.txt"))
        #expect(reader.isDirectory(repo.path))
    }
}
