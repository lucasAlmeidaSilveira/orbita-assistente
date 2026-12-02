import AppKit
import SwiftUI

/// Editor do prompt para Claude Code (`Tarefa.dc.html`): mono 12/19 sobre `promptBg`, títulos `#`
/// em ciano e marcadores ⟨…⟩ de lacuna em âmbar. É um `NSTextView` de verdade: seleção, desfazer,
/// busca e VoiceOver vêm do sistema.
public struct PromptEditor: View {
    @Binding private var text: String
    private let isEditable: Bool
    private let onCommit: () -> Void

    /// - Parameters:
    ///   - onCommit: o editor perdeu o foco depois de uma edição; é a hora de gravar.
    public init(
        text: Binding<String>, isEditable: Bool = true, onCommit: @escaping () -> Void = {}
    ) {
        self._text = text
        self.isEditable = isEditable
        self.onCommit = onCommit
    }

    public var body: some View {
        PromptTextView(text: $text, isEditable: isEditable, onCommit: onCommit)
            .background(Tokens.Colors.promptBg, in: RoundedRectangle(cornerRadius: Tokens.Radius.panel))
            .overlay(RoundedRectangle(cornerRadius: Tokens.Radius.panel).strokeBorder(Tokens.Colors.promptBorder, lineWidth: Tokens.Stroke.hairline))
            .clipShape(RoundedRectangle(cornerRadius: Tokens.Radius.panel))
            .accessibilityLabel("Prompt para Claude Code")
    }

    // MARK: Destaque

    /// Atributos do texto inteiro: base, títulos e marcadores. Exposto para os testes.
    static func highlight(_ storage: NSTextStorage) {
        let whole = NSRange(location: 0, length: storage.length)
        let text = storage.string as NSString
        storage.beginEditing()
        storage.setAttributes(baseAttributes, range: whole)
        text.enumerateSubstrings(in: whole, options: [.byLines, .substringNotRequired]) { _, range, _, _ in
            if text.substring(with: range).hasPrefix("# ") {
                storage.addAttribute(.foregroundColor, value: NSColor(Tokens.Colors.accent), range: range)
            }
        }
        for range in markerRanges(in: storage.string) {
            storage.addAttributes([
                .foregroundColor: NSColor(Tokens.Colors.attention),
                .backgroundColor: NSColor(Tokens.Colors.gapMarkerBg),
            ], range: range)
        }
        storage.endEditing()
    }

    /// Onde estão os marcadores ⟨…⟩, em unidades do `NSString`.
    static func markerRanges(in text: String) -> [NSRange] {
        text.ranges(of: /⟨[^⟨⟩\n]*⟩/).map { NSRange($0, in: text) }
    }

    static var baseAttributes: [NSAttributedString.Key: Any] {
        let paragraph = NSMutableParagraphStyle()
        paragraph.minimumLineHeight = Tokens.Size.promptLine
        paragraph.maximumLineHeight = Tokens.Size.promptLine
        return [
            .font: NSFont(name: Tokens.Fonts.mono, size: Tokens.Fonts.promptSize) ?? .monospacedSystemFont(ofSize: Tokens.Fonts.promptSize, weight: .regular),
            .foregroundColor: NSColor(Tokens.Colors.textSecondary),
            .paragraphStyle: paragraph,
        ]
    }
}

/// `NSTextView` que, sem seleção, copia o prompt inteiro: ⌘C com o cursor parado no editor
/// faz o mesmo que o botão "Copiar prompt".
final class PromptNSTextView: NSTextView {
    override func copy(_ sender: Any?) {
        guard selectedRange().length == 0 else {
            super.copy(sender)
            return
        }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(string, forType: .string)
    }
}

private struct PromptTextView: NSViewRepresentable {
    @Binding var text: String
    let isEditable: Bool
    let onCommit: () -> Void

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSScrollView()
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.borderType = .noBorder

        let textView = PromptNSTextView()
        textView.delegate = context.coordinator
        textView.drawsBackground = false
        textView.isRichText = false
        textView.allowsUndo = true
        textView.isAutomaticQuoteSubstitutionEnabled = false
        textView.isAutomaticDashSubstitutionEnabled = false
        textView.isAutomaticTextReplacementEnabled = false
        textView.isAutomaticSpellingCorrectionEnabled = false
        textView.isContinuousSpellCheckingEnabled = false
        textView.textContainer?.lineFragmentPadding = 0
        textView.textContainerInset = NSSize(width: Tokens.Space.s18, height: Tokens.Space.s16)
        textView.insertionPointColor = NSColor(Tokens.Colors.accent)
        textView.selectedTextAttributes = [.backgroundColor: NSColor(Tokens.Colors.surfaceSelected)]
        textView.typingAttributes = PromptEditor.baseAttributes
        textView.isVerticallyResizable = true
        textView.isHorizontallyResizable = false
        textView.autoresizingMask = [.width]
        textView.textContainer?.widthTracksTextView = true
        textView.setAccessibilityLabel("Prompt para Claude Code")
        scroll.documentView = textView
        context.coordinator.load(text, into: textView)
        textView.isEditable = isEditable
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        context.coordinator.parent = self
        guard let textView = scroll.documentView as? NSTextView else { return }
        textView.isEditable = isEditable
        if textView.string != text { context.coordinator.load(text, into: textView) }
    }

    @MainActor final class Coordinator: NSObject, NSTextViewDelegate {
        var parent: PromptTextView
        private var isEdited = false

        init(_ parent: PromptTextView) {
            self.parent = parent
        }

        func load(_ text: String, into textView: NSTextView) {
            let selection = textView.selectedRanges
            textView.string = text
            if let storage = textView.textStorage { PromptEditor.highlight(storage) }
            let length = (text as NSString).length
            textView.selectedRanges = selection.map { value in
                let range = value.rangeValue
                return NSValue(range: NSRange(location: min(range.location, length), length: 0))
            }
            isEdited = false
        }

        func textDidChange(_ notification: Notification) {
            guard let textView = notification.object as? NSTextView else { return }
            if let storage = textView.textStorage { PromptEditor.highlight(storage) }
            isEdited = true
            parent.text = textView.string
        }

        func textDidEndEditing(_ notification: Notification) {
            guard isEdited else { return }
            isEdited = false
            parent.onCommit()
        }
    }
}

#if DEBUG
struct PromptEditor_Previews: PreviewProvider {
    static let sample = """
        # Contexto
        Projeto Loja — Next.js (App Router) + Tailwind, em ~/dev/loja.

        # Objetivo
        1. Substituir o banner principal da home pela nova arte: ⟨local da arte: aguardando você⟩
        2. Exibir uma faixa “Frete grátis acima de R$ 199” no topo do site.

        # Critérios de aceite
        - Banner responsivo (desktop e mobile), com alt text descritivo.
        """

    static var previews: some View {
        PromptEditor(text: .constant(sample))
            .frame(width: 620, height: 320)
            .padding()
            .background(Tokens.Colors.bg)
            .previewDisplayName("Editável, com lacuna")
        PromptEditor(text: .constant(sample.replacingOccurrences(of: "⟨local da arte: aguardando você⟩", with: "public/banners/home.png")), isEditable: false)
            .frame(width: 620, height: 320)
            .padding()
            .background(Tokens.Colors.bg)
            .previewDisplayName("Só leitura, lacuna respondida")
    }
}
#endif
