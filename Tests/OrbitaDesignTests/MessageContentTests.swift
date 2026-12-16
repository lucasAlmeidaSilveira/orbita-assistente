import AppKit
import Network
import Testing
@testable import OrbitaDesign

/// O SVG que vem numa fala: o que vira desenho, o que continua texto e a imagem que sai.
struct MessageContentTests {
    private static let logo = """
        <svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 470 96" width="470" height="96" aria-label="Fila Livre" style="color:#1D4ED8">
          <title>Outro nome</title>
          <rect x="34" y="34" width="28" height="28" fill="currentColor"/>
        </svg>
        """

    private func drawings(_ text: String) -> [SVGDrawing] {
        MessagePart.split(text).compactMap { if case .drawing(let drawing) = $0 { drawing } else { nil } }
    }

    @Test("O bloco cercado com um SVG vira desenho, com o texto de antes e o de depois sem as cercas")
    func fenced() throws {
        let parts = MessagePart.split("**Conceito 1**\n\n```svg\n\(Self.logo)\n```\n\nNão conferi.")
        let drawing = try #require(SVGDrawing(Self.logo))
        #expect(parts == [.text("**Conceito 1**"), .drawing(drawing), .text("Não conferi.")])
        #expect(drawing.source == Self.logo)
        #expect(drawing.size == CGSize(width: 470, height: 96))
        #expect(drawing.title == "Fila Livre")
    }

    @Test("Vários desenhos na mesma fala, cercado, solto e em bloco sem fechar, saem na ordem")
    func several() {
        let small = "<svg viewBox='0 0 24 24'><title>Ícone</title><circle r='5'/></svg>"
        let parts = MessagePart.split("Um:\n```xml\n<?xml version=\"1.0\"?>\n\(Self.logo)\n```\nDois: \(small) e três:\n```svg\n\(small)")
        #expect(parts.count == 6)
        #expect(drawings("Um \(small)").first?.title == "Ícone")
        #expect(drawings("Um \(small)").first?.size == CGSize(width: 24, height: 24))
        guard parts.count == 6 else { return }
        #expect(parts[0] == .text("Um:"))
        #expect(parts[2] == .text("Dois: "))
        #expect(parts[4] == .text(" e três:"))
    }

    @Test("Continua texto, igual ao que veio: sem SVG, quebrado, entre crases, dentro de outro código ou com entidade", arguments: [
        "Três **problemas**:\n\n- um;\n- dois.",
        "```svg\n<svg><g></svg>\n```",
        "```svg\n<svg viewBox=\"0 0 1 1\"><path",
        "Use `<svg viewBox=\"0 0 1 1\"></svg>` no componente.",
        "Assim:\n\n```tsx\nexport const A = () => <svg viewBox=\"0 0 1 1\"></svg>\n```\n\nPronto.",
        "```svg\n<!DOCTYPE svg [<!ENTITY a \"aaaa\">]><svg viewBox=\"0 0 1 1\"><text>&a;</text></svg>\n```",
    ])
    func staysText(_ text: String) {
        #expect(MessagePart.split(text) == [.text(text)])
    }

    @Test("O código sem xmlns ganha os que faltam só no que vai para a tela")
    func namespaces() throws {
        let source = "<svg viewBox=\"0 0 10 10\"><use xlink:href=\"#a\"/></svg>"
        let drawing = try #require(SVGDrawing(source))
        #expect(drawing.source == source)
        #expect(drawing.markup.hasPrefix("<svg xmlns=\"http://www.w3.org/2000/svg\" xmlns:xlink=\"http://www.w3.org/1999/xlink\" viewBox"))
    }

    @Test("O tamanho vem de width e height, do viewBox ou do padrão, e a tela só usa a proporção")
    func sizes() throws {
        func size(_ attributes: String) -> CGSize? { SVGDrawing("<svg \(attributes)></svg>")?.size }
        #expect(size("width=\"20mm\" height=\"10mm\"") == CGSize(width: 20, height: 10))
        #expect(size("width=\"100%\" height=\"100%\" viewBox=\"0,0,30,60\"") == CGSize(width: 30, height: 60))
        #expect(size("viewBox=\"0 0 0 0\"") == CGSize(width: 300, height: 150))
        let limit = CGSize(width: 480, height: 320)
        #expect(SVGDrawing("<svg viewBox='0 0 24 24'></svg>")?.fitted(in: limit, smallest: 160) == CGSize(width: 160, height: 160))
        #expect(SVGDrawing("<svg viewBox='0 0 960 96'></svg>")?.fitted(in: limit, smallest: 160) == CGSize(width: 480, height: 48))
        #expect(SVGDrawing("<svg viewBox='0 0 300 96'></svg>")?.fitted(in: limit, smallest: 160) == CGSize(width: 300, height: 96))
    }

    @MainActor
    @Test("A imagem sai com as cores do SVG, o fundo transparente e a marca de desenho claro; o vazio não sai")
    func renders() async throws {
        func picture(_ source: String) async throws -> SVGPicture? {
            await SVGRenderer.shared.picture(of: try #require(SVGDrawing(source)), size: CGSize(width: 100, height: 50))
        }
        // Sem viewBox e sem xmlns, e com a cor vinda do CSS.
        let dark = try #require(try await picture("<svg width='200' height='100'><style>.a{fill:#1D4ED8}</style><rect class='a' width='100' height='100'/></svg>"))
        #expect(!dark.isLight)
        #expect(dark.image.size == CGSize(width: 100, height: 50))
        let photo = try #require(dark.image.cgImage(forProposedRect: nil, context: nil, hints: nil))
        #expect(photo.width == 200 && photo.height == 100)
        let bitmap = NSBitmapImageRep(cgImage: photo)
        let painted = try #require(bitmap.colorAt(x: 50, y: 50))
        #expect(abs(painted.blueComponent - 0xD8 / 255) < 0.03 && abs(painted.redComponent - 0x1D / 255) < 0.03)
        #expect(bitmap.colorAt(x: 150, y: 50)?.alphaComponent == 0)

        #expect(try await picture("<svg viewBox='0 0 2 1'><rect width='1' height='1' fill='white'/></svg>")?.isLight == true)
        #expect(try await picture("<svg viewBox='0 0 2 1'></svg>") == nil)
    }

    @MainActor
    @Test("O desenho que aponta para fora é desenhado sem abrir conexão nenhuma e sem rodar script")
    func offline() async throws {
        let listener = try NWListener(using: .tcp, on: .any)
        let (connections, arrived) = AsyncStream<Void>.makeStream()
        listener.newConnectionHandler = { connection in
            arrived.yield()
            connection.cancel()
        }
        let port = await withCheckedContinuation { continuation in
            listener.stateUpdateHandler = { if case .ready = $0 { continuation.resume(returning: listener.port!.rawValue) } }
            listener.start(queue: .global())
        }
        defer { listener.cancel() }
        let url = "http://127.0.0.1:\(port)"
        let drawing = try #require(SVGDrawing("""
            <svg viewBox="0 0 2 1" onload="fetch('\(url)/onload')">
              <style>@import url("\(url)/a.css"); @font-face { font-family: F; src: url("\(url)/f.woff") } text { font-family: F }</style>
              <rect width="1" height="1" fill="#111827"/><text>a</text>
              <image href="\(url)/a.png" width="1" height="1"/><use href="\(url)/a.svg#b"/>
              <script>fetch("\(url)/script")</script>
              <foreignObject width="1" height="1"><iframe xmlns="http://www.w3.org/1999/xhtml" src="\(url)/frame"></iframe></foreignObject>
            </svg>
            """))
        #expect(await SVGRenderer().picture(of: drawing, size: CGSize(width: 40, height: 20)) != nil)
        try await Task.sleep(for: .milliseconds(300))
        arrived.finish()
        var count = 0
        for await _ in connections { count += 1 }
        #expect(count == 0)
    }
}
