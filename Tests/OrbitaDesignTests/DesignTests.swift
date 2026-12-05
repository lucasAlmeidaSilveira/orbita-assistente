import AppKit
import CoreGraphics
import CoreText
import Foundation
import Testing
import OrbitaCore
@testable import OrbitaDesign

@Suite("Fontes")
struct FontRegistryTests {
    @Test("As duas famílias do design são registradas")
    func registers() {
        FontRegistry.registerBundledFonts()
        let faces = FontRegistry.registeredFaces
        #expect(faces.contains { $0.hasPrefix("SpaceGrotesk") })
        #expect(faces.contains { $0.hasPrefix("JetBrainsMono") })
        for family in ["Space Grotesk", "JetBrains Mono"] {
            let font = CTFontCreateWithName(family as CFString, 12, nil)
            #expect(CTFontCopyFamilyName(font) as String == family)
        }
    }
}


@MainActor
@Suite("PromptEditor")
struct PromptEditorTests {
    @Test("Acha os marcadores ⟨…⟩ em unidades do NSString, inclusive depois de emoji e acento")
    func markers() {
        let text = "# Objetivo\nArte 🎨 é: ⟨local da arte: aguardando você⟩ e ⟨valor⟩\n⟨quebrado\n⟩"
        let ranges = PromptEditor.markerRanges(in: text)
        let ns = text as NSString
        #expect(ranges.map { ns.substring(with: $0) } == ["⟨local da arte: aguardando você⟩", "⟨valor⟩"])
    }

    @Test("Títulos em ciano, marcadores em âmbar sobre fundo, o resto na cor do texto")
    func highlight() {
        let storage = NSTextStorage(string: "# Contexto\nTexto com ⟨lacuna⟩.\nNão é # título")
        PromptEditor.highlight(storage)
        func color(at index: Int, _ key: NSAttributedString.Key = .foregroundColor) -> NSColor? {
            storage.attribute(key, at: index, effectiveRange: nil) as? NSColor
        }
        let ns = storage.string as NSString
        #expect(color(at: 0) == NSColor(Tokens.Colors.accent))
        #expect(color(at: ns.range(of: "Texto").location) == NSColor(Tokens.Colors.textSecondary))
        #expect(color(at: ns.range(of: "⟨lacuna⟩").location) == NSColor(Tokens.Colors.attention))
        #expect(color(at: ns.range(of: "⟨lacuna⟩").location, .backgroundColor) == NSColor(Tokens.Colors.gapMarkerBg))
        #expect(color(at: ns.range(of: "# título").location) == NSColor(Tokens.Colors.textSecondary))
    }

    @Test("O nome do projeto fica violeta depois de “Projeto ”, só a palavra inteira")
    func projectName() {
        let text = "# Contexto\nProjeto Loja — Next.js, em ~/dev/loja.\nNo projeto loja, a home.\nProjeto Lojas não é o mesmo."
        let ns = text as NSString
        let ranges = PromptEditor.projectRanges(in: text, project: "Loja")
        #expect(ranges.map { ns.substring(with: $0) } == ["Loja", "loja"])
        #expect(PromptEditor.projectRanges(in: text, project: nil).isEmpty)

        let storage = NSTextStorage(string: text)
        PromptEditor.highlight(storage, project: "Loja")
        let color = storage.attribute(.foregroundColor, at: ns.range(of: "Loja").location, effectiveRange: nil) as? NSColor
        #expect(color == NSColor(Tokens.Colors.projectChipText))
        let after = storage.attribute(.foregroundColor, at: ns.range(of: "Next.js").location, effectiveRange: nil) as? NSColor
        #expect(after == NSColor(Tokens.Colors.textSecondary))
    }

    @Test("A linha não quebra no meio de um marcador ⟨…⟩; antes e depois, pode")
    func markerStaysWhole() throws {
        let markers = [NSRange(location: 10, length: 8)]
        #expect(PromptEditor.allowsLineBreak(before: 10, markers: markers))
        #expect(!PromptEditor.allowsLineBreak(before: 11, markers: markers))
        #expect(!PromptEditor.allowsLineBreak(before: 17, markers: markers))
        #expect(PromptEditor.allowsLineBreak(before: 18, markers: markers))

        // Layout de verdade, numa coluna estreita: o marcador inteiro cai na mesma linha.
        let text = "Substituir o banner da home pela arte: ⟨local da arte: aguardando você⟩ e publicar."
        let storage = NSTextStorage(string: text)
        let lineBreaks = MarkerLineBreaks()
        lineBreaks.markers = PromptEditor.highlight(storage)
        let layout = NSLayoutManager()
        layout.delegate = lineBreaks
        storage.addLayoutManager(layout)
        let container = NSTextContainer(size: NSSize(width: 330, height: CGFloat.greatestFiniteMagnitude))
        container.lineFragmentPadding = 0
        layout.addTextContainer(container)
        layout.ensureLayout(for: container)

        let marker = try #require(lineBreaks.markers.first)
        let first = layout.glyphIndexForCharacter(at: marker.location)
        let last = layout.glyphIndexForCharacter(at: NSMaxRange(marker) - 1)
        let lineOfFirst = layout.lineFragmentRect(forGlyphAt: first, effectiveRange: nil)
        let lineOfLast = layout.lineFragmentRect(forGlyphAt: last, effectiveRange: nil)
        #expect(lineOfFirst == lineOfLast)
        // E o texto quebrou mesmo (senão o teste não diria nada).
        let lineOfStart = layout.lineFragmentRect(forGlyphAt: 0, effectiveRange: nil)
        #expect(lineOfStart != lineOfFirst)
    }

    @Test("⌘C sem seleção copia o prompt inteiro; com seleção, só a seleção")
    func copy() {
        let view = PromptNSTextView()
        view.string = "# Contexto\nTudo"
        let saved = NSPasteboard.general.string(forType: .string)
        defer {
            NSPasteboard.general.clearContents()
            if let saved { NSPasteboard.general.setString(saved, forType: .string) }
        }
        view.setSelectedRange(NSRange(location: 3, length: 0))
        view.copy(nil)
        #expect(NSPasteboard.general.string(forType: .string) == "# Contexto\nTudo")
        view.setSelectedRange(NSRange(location: 2, length: 8))
        view.copy(nil)
        #expect(NSPasteboard.general.string(forType: .string) == "Contexto")
    }

}

@MainActor
@Suite("Controle segmentado pelo teclado")
struct SegmentedControlKeyboardTests {
    private let options: [SegmentedControl<Int>.Option] = [.init(1, "Um"), .init(2, "Dois", isEnabled: false), .init(3, "Três"), .init(4, "Quatro")]

    @Test("Sem cursor, o anel fica no segmento selecionado; com cursor, nele")
    func marked() {
        #expect(SegmentedControl<Int>.marked(cursor: nil, selection: 3) == 3)
        #expect(SegmentedControl<Int>.marked(cursor: 4, selection: 3) == 4)
    }

    @Test("As setas andam um segmento, pulam o desligado e param nas pontas")
    func step() {
        #expect(SegmentedControl.step(from: 1, by: 1, in: options) == 3)
        #expect(SegmentedControl.step(from: 3, by: -1, in: options) == 1)
        #expect(SegmentedControl.step(from: 3, by: 1, in: options) == 4)
        #expect(SegmentedControl.step(from: 4, by: 1, in: options) == 4)
        #expect(SegmentedControl.step(from: 1, by: -1, in: options) == 1)
    }

    @Test("Com o anel num segmento que foi desligado, a seta vai para o primeiro ligado")
    func stepFromDisabled() {
        #expect(SegmentedControl.step(from: 2, by: 1, in: options) == 1)
    }
}

/// Regra do projeto: animação em ciclo só em camada do Core Animation, e toda animação do SwiftUI
/// consulta o Reduzir Movimento. Este teste lê o código-fonte para a regra não depender de revisão.
@Suite("Reduzir Movimento, pelo código-fonte")
struct ReduceMotionSourceTests {
    private static let sources = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("Sources")

    private static func swiftFiles() throws -> [(name: String, text: String)] {
        let files = try #require(FileManager.default.enumerator(at: sources, includingPropertiesForKeys: nil))
        return try files.compactMap { $0 as? URL }.filter { $0.pathExtension == "swift" }.map {
            (name: $0.lastPathComponent, text: try String(contentsOf: $0, encoding: .utf8))
        }
    }

    /// O código sem os comentários: a regra é citada em comentários de quem a segue.
    private static func code(_ text: String) -> String {
        text.split(separator: "\n", omittingEmptySubsequences: false)
            .map { line in line.range(of: "//").map { String(line[..<$0.lowerBound]) } ?? String(line) }
            .joined(separator: "\n")
    }

    @Test("Nenhuma tela usa animação em ciclo do SwiftUI")
    func noCyclicSwiftUIAnimation() throws {
        let files = try Self.swiftFiles()
        #expect(files.count > 40)
        // As telas da empresa, a barra e os limites do Claude Code entram na varredura.
        let names = Set(files.map(\.name))
        for name in [
            "PlanUsage.swift", "PlanUsagePresentation.swift", "MenuBarGlyph.swift", "PlanUsageModel.swift", "CompanyMenuBar.swift",
            "CompanyShell.swift", "ConversationView.swift", "CommandPaletteView.swift", "Company.swift", "WindowVisibility.swift",
            "LoginItemPresentation.swift",
        ] {
            #expect(names.contains(name), "\(name) ficou fora da varredura")
        }
        for file in files {
            let code = Self.code(file.text)
            #expect(!code.contains("repeatForever"), "\(file.name) usa repeatForever")
            #expect(!code.contains("TimelineView(.animation"), "\(file.name) usa TimelineView(.animation)")
        }
    }

    @Test("Todo arquivo que anima pelo SwiftUI consulta o Reduzir Movimento")
    func everySwiftUIAnimationChecksReduceMotion() throws {
        let animated = try Self.swiftFiles().filter {
            let code = Self.code($0.text)
            return code.contains("withAnimation") || code.contains(".animation(")
        }
        #expect(!animated.isEmpty)
        for file in animated {
            #expect(file.text.contains("accessibilityReduceMotion"), "\(file.name) anima sem consultar accessibilityReduceMotion")
        }
    }
}
