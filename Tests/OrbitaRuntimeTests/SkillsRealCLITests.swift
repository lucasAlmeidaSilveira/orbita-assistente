import Foundation
import Testing
import OrbitaCore
@testable import OrbitaRuntime

/// O CLI do skills.sh de verdade: baixa o pacote do npm e fala com o skills.sh e o GitHub. Só roda
/// a pedido, numa pasta temporária, e não chama o modelo:
///
///     ORBITA_REAL_SKILLS=1 Scripts/test.sh --filter SkillsRealCLITests
@Suite("Skills pelo CLI de verdade", .enabled(if: ProcessInfo.processInfo.environment["ORBITA_REAL_SKILLS"] != nil))
struct SkillsRealCLITests {
    @Test("A busca acha skills, o add instala na pasta do Órbita com o commit, e o remove tira", .timeLimit(.minutes(10)))
    func searchInstallRemove() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("orbita-skills-real-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let cli = SkillsCLI(runner: SystemCommandRunner(), npx: SkillsCLI.system.npx, folder: folder)
        try #require(cli.npx != nil, "o npx não foi achado")

        let listings = try await cli.search("pdf")
        #expect(listings.contains { $0.source == "anthropics/skills" && $0.name == "pdf" })
        #expect(listings.allSatisfy { $0.url?.hasPrefix("https://skills.sh/") == true })

        let installed = try await cli.install(source: "anthropics/skills", name: "pdf", now: Date())
        #expect(installed.pack.name == "pdf" && installed.pack.source == "anthropics/skills")
        #expect(installed.pack.commit?.count == 40)
        #expect(!installed.pack.summary.isEmpty && !installed.body.isEmpty && !installed.body.hasPrefix("---"))
        #expect(installed.pack.files.contains("REFERENCE.md"))
        #expect(FileManager.default.fileExists(atPath: cli.folder(of: "pdf").appendingPathComponent("SKILL.md").path))
        // Nada vai para fora da pasta do Órbita.
        let top = try FileManager.default.contentsOfDirectory(atPath: folder.path).sorted()
        #expect(top == [".agents", "skills-lock.json"])
        print("skill real:", installed.pack.name, installed.pack.commit ?? "-", installed.pack.characters, installed.pack.files.count, installed.pack.audit?.summary ?? "sem auditoria")

        await cli.remove(installed.pack)
        #expect(!FileManager.default.fileExists(atPath: cli.folder(of: "pdf").path))
    }
}
