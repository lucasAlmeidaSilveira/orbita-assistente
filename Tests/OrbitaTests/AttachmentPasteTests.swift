import AppKit
import Foundation
import Testing
@testable import Orbita

/// O ⌘V no campo da conversa: o que anexa e o que segue colando como texto. Cada teste usa uma área
/// de transferência só dele, para não mexer na do usuário.
@MainActor
@Suite struct AttachmentPasteTests {
    private func withBoard(_ body: (NSPasteboard) throws -> Void) rethrows {
        let board = NSPasteboard(name: NSPasteboard.Name("dev.orbita.testes.\(UUID().uuidString)"))
        defer { board.releaseGlobally() }
        board.clearContents()
        try body(board)
    }

    private static func bitmap(_ type: NSBitmapImageRep.FileType) -> Data {
        let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: 4, pixelsHigh: 4, bitsPerSample: 8, samplesPerPixel: 4,
            hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
        )!
        return rep.representation(using: type, properties: [:])!
    }

    private let png = Self.bitmap(.png)

    @Test func imagemCopiadaAnexa() {
        withBoard { board in
            board.setData(png, forType: .png)
            let picked = DraftAttachments.pasted(from: board)
            #expect(picked?.images == [png])
            #expect(picked?.files.isEmpty == true)
        }
    }

    @Test func preferePngAoTiff() {
        withBoard { board in
            board.declareTypes([.tiff, .png], owner: nil)
            board.setData(Self.bitmap(.tiff), forType: .tiff)
            board.setData(png, forType: .png)
            #expect(DraftAttachments.pasted(from: board)?.images == [png])
        }
    }

    @Test func imagemComTextoColaComoTexto() {
        withBoard { board in
            board.declareTypes([.png, .string], owner: nil)
            board.setData(png, forType: .png)
            board.setString("Receita\t1.234\nCusto\t567", forType: .string)
            #expect(DraftAttachments.pasted(from: board) == nil)
        }
    }

    @Test func imagemComOProprioEnderecoAnexa() {
        withBoard { board in
            board.declareTypes([.png, .string], owner: nil)
            board.setData(png, forType: .png)
            board.setString("https://exemplo.com/foto.png\n", forType: .string)
            #expect(DraftAttachments.pasted(from: board)?.images == [png])
        }
    }

    @Test func soTextoColaComoTexto() {
        withBoard { board in
            board.setString("só texto", forType: .string)
            #expect(DraftAttachments.pasted(from: board) == nil)
        }
    }

    @Test func arquivosCopiadosNoFinderAnexam() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("orbita-colar-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let note = folder.appendingPathComponent("nota.md")
        let photo = folder.appendingPathComponent("foto.png")
        let report = folder.appendingPathComponent("relatorio.pdf")
        try Data("# Nota\n\nO que combinamos.".utf8).write(to: note)
        try png.write(to: photo)
        try Data("%PDF-1.4".utf8).write(to: report)
        try withBoard { board in
            board.writeObjects([note, photo, report].map { $0 as NSURL })
            let picked = try #require(DraftAttachments.pasted(from: board))
            #expect(picked.files.map(\.name) == ["nota.md"])
            #expect(picked.images == [png])
            #expect(picked.problems.count == 1)
            #expect(picked.problems.first?.hasPrefix("relatorio.pdf:") == true)
        }
    }

    @Test func soOCampoEmFocoNaJanelaDaTeclaRecebe() throws {
        _ = NSApplication.shared
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 200, height: 100), styleMask: [.titled], backing: .buffered, defer: false)
        defer { window.close() }
        window.isReleasedWhenClosed = false
        let target = AttachmentPaste.Target()
        window.contentView?.addSubview(target.view)
        var received: [DraftAttachments.Picked] = []
        target.attach = { received.append($0) }
        AttachmentPaste.register(target)
        defer { AttachmentPaste.unregister(target) }
        let original = AttachmentPaste.pasteboard
        defer { AttachmentPaste.pasteboard = original }

        func key(_ characters: String, _ flags: NSEvent.ModifierFlags) throws -> NSEvent {
            try #require(NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0, windowNumber: window.windowNumber,
                context: nil, characters: characters, charactersIgnoringModifiers: characters, isARepeat: false, keyCode: 9
            ))
        }

        let paste = try key("v", .command)
        let pasteMatchingStyle = try key("v", [.command, .shift])
        let copy = try key("c", .command)

        withBoard { board in
            board.setData(png, forType: .png)
            AttachmentPaste.pasteboard = board
            // Campo sem foco: a tecla segue o caminho de sempre.
            #expect(!AttachmentPaste.handle(paste))
            target.isActive = true
            #expect(!AttachmentPaste.handle(pasteMatchingStyle))
            #expect(!AttachmentPaste.handle(copy))
            #expect(AttachmentPaste.handle(paste))
            #expect(received.map(\.images) == [[png]])
        }
        withBoard { board in
            board.setString("texto", forType: .string)
            AttachmentPaste.pasteboard = board
            #expect(!AttachmentPaste.handle(paste))
            #expect(received.count == 1)
        }
    }
}
