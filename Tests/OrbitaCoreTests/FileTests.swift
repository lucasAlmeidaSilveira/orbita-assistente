import Foundation
import Testing
@testable import OrbitaCore

/// O arquivo `.md` anexado: o que entra, como fica e o que fica de fora.
@Suite("Arquivos .md")
struct FileTests {
    @Test("O texto fica em UTF-8, sem a marca de ordem de bytes e com as quebras em \\n; o nome perde a pasta")
    func normalizes() throws {
        let data = Data("\u{FEFF}# Plano\r\nlinha um\rlinha dois\n".utf8)
        let file = try MessageFile.read(name: "/Users/eu/Docs/plano.md", data: data)
        #expect(file.name == "plano.md")
        #expect(file.text == "# Plano\nlinha um\nlinha dois\n")
        // Conferir de novo não muda nada.
        #expect(try file.checked() == file)
        #expect(try MessageFile.read(name: "NOTAS.Markdown", data: Data("oi".utf8)).name == "NOTAS.Markdown")
    }

    @Test("O nome vira uma linha só, e o longo demais perde o fim do nome, mas fica com a extensão")
    func names() throws {
        let file = try MessageFile.read(name: "meu\nplano  de\tférias.md", data: Data("oi".utf8))
        #expect(file.name == "meu plano de férias.md")
        let long = try MessageFile.read(name: String(repeating: "a", count: 300) + ".md", data: Data("oi".utf8))
        #expect(long.name.count == OrbitaFile.maxName)
        #expect(long.name.hasSuffix("….md"))
    }

    @Test("Fica de fora o que não é .md, não é texto, está vazio ou passa do teto")
    func refusals() {
        func problem(_ name: String, _ data: Data) -> FileProblem? {
            do {
                _ = try MessageFile.read(name: name, data: data)
                return nil
            } catch {
                return error as? FileProblem
            }
        }
        #expect(problem("plano.txt", Data("oi".utf8)) == .notMarkdown)
        #expect(problem("plano", Data("oi".utf8)) == .notMarkdown)
        #expect(problem(".md", Data("oi".utf8)) == .notMarkdown)
        #expect(problem("plano.md", Data([0xFF, 0xFE, 0x00, 0x41])) == .notText)
        #expect(problem("plano.md", Data("a\u{0}b".utf8)) == .notText)
        #expect(problem("plano.md", Data(" \n\t\n".utf8)) == .empty)
        #expect(problem("plano.md", Data(String(repeating: "a", count: OrbitaFile.maxCharacters + 1).utf8)) == .tooLarge)
        #expect(problem("plano.md", Data(count: OrbitaFile.maxSourceBytes + 1)) == .tooLarge)
        #expect(problem("plano.md", Data(String(repeating: "a", count: OrbitaFile.maxCharacters).utf8)) == nil)
        #expect(FileProblem.tooLarge.text == "O arquivo passa de 100.000 caracteres.")
    }

    @Test("A mensagem gravada antes dos arquivos abre sem nenhum, e a nova guarda o nome e o texto")
    func messageCoding() throws {
        let old = #"""
            {"id":"6F1F4A3E-2B1C-4C1E-9C1A-2E5D7B8C9D01","conversationID":"6F1F4A3E-2B1C-4C1E-9C1A-2E5D7B8C9D02",
             "author":"user","text":"oi","mentions":[],"isError":false,"createdAt":0}
            """#
        let decoded = try JSONDecoder().decode(ConversationMessage.self, from: Data(old.utf8))
        #expect(decoded.files.isEmpty && decoded.images.isEmpty)

        let message = ConversationMessage(
            conversationID: UUID(), author: .user, text: "", files: [MessageFile(name: "plano.md", text: "# Plano")]
        )
        let again = try JSONDecoder().decode(ConversationMessage.self, from: JSONEncoder().encode(message))
        #expect(again.files == message.files)
    }
}
