import Foundation
import Testing

/// Regra do projeto: a cópia instalada e a de `build/` têm o mesmo nome de processo e o mesmo
/// bundle id. Nada encerra processo pelo nome; este teste lê o código para a regra não depender
/// de revisão.
@Suite("Nada encerra processo pelo nome, pelo código-fonte")
struct ProcessByNameSourceTests {
    private static let root = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()

    private static func files(in folder: String, extension ext: String) throws -> [(name: String, text: String)] {
        let url = root.appendingPathComponent(folder)
        let items = try #require(FileManager.default.enumerator(at: url, includingPropertiesForKeys: nil))
        return try items.compactMap { $0 as? URL }.filter { $0.pathExtension == ext }.map {
            (name: $0.lastPathComponent, text: try String(contentsOf: $0, encoding: .utf8))
        }
    }

    /// O código sem os comentários: a regra é citada em comentários.
    private static func code(_ text: String, comment: String) -> String {
        text.split(separator: "\n", omittingEmptySubsequences: false)
            .map { line in line.range(of: comment).map { String(line[..<$0.lowerBound]) } ?? String(line) }
            .joined(separator: "\n")
    }

    @Test("O Swift não procura nem encerra app pelo nome, nem encerra outro app")
    func swiftCode() throws {
        let files = try Self.files(in: "Sources", extension: "swift")
        #expect(files.count > 40)
        for file in files {
            let code = Self.code(file.text, comment: "//")
            for banned in ["pkill", "killall", "forceTerminate", "localizedName", "processName", "NSWorkspace.shared.runningApplications"] {
                #expect(!code.contains(banned), "\(file.name) usa \(banned)")
            }
            #expect(!(code.contains("NSRunningApplication") && code.contains(".terminate()")), "\(file.name) encerra outro app")
        }
    }

    @Test("Os scripts encerram só pelo caminho deste pacote ou pelo rótulo do launchd")
    func scripts() throws {
        let scripts = try Self.files(in: "Scripts", extension: "sh")
        #expect(!scripts.isEmpty)
        for script in scripts {
            let code = Self.code(script.text, comment: "#")
            #expect(!code.contains("killall"), "\(script.name) usa killall")
            for line in code.split(separator: "\n") where line.contains("pkill") {
                #expect(line.contains("pkill -f") && line.contains("$APP/Contents/MacOS/"), "\(script.name): \(line)")
            }
        }
    }
}
