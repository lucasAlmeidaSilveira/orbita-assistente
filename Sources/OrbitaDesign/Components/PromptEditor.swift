import AppKit
import SwiftUI

/// Editor de texto longo (o contexto e a memória da ficha, o manual): mono 12/19 sobre `promptBg`,
/// títulos `#` em ciano, o nome do projeto em violeta ("Projeto Loja"), quando dado, e marcadores
/// ⟨…⟩ de lacuna em âmbar, inteiros numa linha. É um `NSTextView` de verdade: seleção, desfazer, busca e VoiceOver vêm do sistema.
public struct PromptEditor: View {
    @Binding private var text: String
    private let project: String?
    private let isEditable: Bool
    private let label: String
    private let onCommit: () -> Void

    /// - Parameters:
    ///   - project: nome do projeto da tarefa; fica violeta onde vier depois de "Projeto ".
    ///   - label: o que o VoiceOver diz do campo (as instruções de um planeta usam o mesmo editor).
    ///   - onCommit: o editor perdeu o foco depois de uma edição; é a hora de gravar.
    public init(
        text: Binding<String>, project: String? = nil, isEditable: Bool = true,
        label: String = "Prompt para Claude Code", onCommit: @escaping () -> Void = {}
    ) {
        self._text = text
        self.project = project
        self.isEditable = isEditable
        self.label = label
        self.onCommit = onCommit
    }

    public var body: some View {
        PromptTextView(text: $text, project: project, isEditable: isEditable, label: label, onCommit: onCommit)
            .background(Tokens.Colors.promptBg, in: RoundedRectangle(cornerRadius: Tokens.Radius.panel))
            .overlay(RoundedRectangle(cornerRadius: Tokens.Radius.panel).strokeBorder(Tokens.Colors.promptBorder, lineWidth: Tokens.Stroke.hairline))
            .clipShape(RoundedRectangle(cornerRadius: Tokens.Radius.panel))
            .accessibilityLabel(label)
    }

    // MARK: Destaque

    /// Atributos do texto inteiro: base, títulos, projeto e marcadores. Devolve os marcadores, que o
    /// editor usa para não quebrar a linha no meio deles. Exposto para os testes.
    @discardableResult
    static func highlight(_ storage: NSTextStorage, project: String? = nil) -> [NSRange] {
        let whole = NSRange(location: 0, length: storage.length)
        let text = storage.string as NSString
        storage.beginEditing()
        storage.setAttributes(baseAttributes, range: whole)
        text.enumerateSubstrings(in: whole, options: [.byLines, .substringNotRequired]) { _, range, _, _ in
            if text.substring(with: range).hasPrefix("# ") {
                storage.addAttribute(.foregroundColor, value: NSColor(Tokens.Colors.accent), range: range)
            }
        }
        for range in projectRanges(in: storage.string, project: project) {
            storage.addAttribute(.foregroundColor, value: NSColor(Tokens.Colors.projectChipText), range: range)
        }
        let markers = markerRanges(in: storage.string)
        for range in markers {
            storage.addAttributes([
                .foregroundColor: NSColor(Tokens.Colors.attention),
                .backgroundColor: NSColor(Tokens.Colors.gapMarkerBg),
            ], range: range)
        }
        storage.endEditing()
        return markers
    }

    /// O nome do projeto onde ele vem logo depois de "Projeto " (maiúscula ou não): só o nome.
    static func projectRanges(in text: String, project: String?) -> [NSRange] {
        guard let project, !project.isEmpty else { return [] }
        let ns = text as NSString
        let needle = "Projeto \(project)"
        var found: [NSRange] = []
        var search = NSRange(location: 0, length: ns.length)
        while true {
            let match = ns.range(of: needle, options: [.caseInsensitive], range: search)
            guard match.location != NSNotFound else { break }
            // Só a palavra inteira: "Projeto Loja" não pinta "Projeto Lojas".
            let end = NSMaxRange(match)
            let next = end < ns.length ? ns.substring(with: NSRange(location: end, length: 1)) : ""
            if next.rangeOfCharacter(from: .alphanumerics) == nil {
                let prefix = ("Projeto " as NSString).length
                found.append(NSRange(location: match.location + prefix, length: match.length - prefix))
            }
            search = NSRange(location: end, length: ns.length - end)
        }
        return found
    }

    /// A linha pode quebrar antes deste caractere? Não no meio de um marcador ⟨…⟩: ele é uma
    /// pílula e vai inteiro para a linha de baixo. Antes do ⟨ e depois do ⟩, pode.
    nonisolated static func allowsLineBreak(before index: Int, markers: [NSRange]) -> Bool {
        !markers.contains { index > $0.location && index < NSMaxRange($0) }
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

    /// Tab sai do editor em vez de escrever uma tabulação: sem isso o teclado fica preso aqui,
    /// e quem só passava pelo campo mudava o prompt. ⌥Tab continua escrevendo a tabulação.
    override func insertTab(_ sender: Any?) {
        window?.selectNextKeyView(self)
    }

    override func insertBacktab(_ sender: Any?) {
        window?.selectPreviousKeyView(self)
    }
}

private struct PromptTextView: NSViewRepresentable {
    @Binding var text: String
    let project: String?
    let isEditable: Bool
    let label: String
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
        textView.setAccessibilityLabel(label)
        textView.layoutManager?.delegate = context.coordinator.lineBreaks
        scroll.documentView = textView
        context.coordinator.load(text, into: textView)
        textView.isEditable = isEditable
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        context.coordinator.parent = self
        guard let textView = scroll.documentView as? NSTextView else { return }
        textView.isEditable = isEditable
        if textView.string != text || context.coordinator.project != project {
            context.coordinator.load(text, into: textView)
        }
    }

    @MainActor final class Coordinator: NSObject, NSTextViewDelegate {
        var parent: PromptTextView
        private var isEdited = false
        /// O delegado do layout guarda os marcadores; o `delegate` do layout é fraco, então mora aqui.
        let lineBreaks = MarkerLineBreaks()
        /// O projeto com que o texto foi pintado.
        private(set) var project: String?

        init(_ parent: PromptTextView) {
            self.parent = parent
        }

        func load(_ text: String, into textView: NSTextView) {
            let selection = textView.selectedRanges
            textView.string = text
            paint(textView)
            let length = (text as NSString).length
            textView.selectedRanges = selection.map { value in
                let range = value.rangeValue
                return NSValue(range: NSRange(location: min(range.location, length), length: 0))
            }
            isEdited = false
        }

        func textDidChange(_ notification: Notification) {
            guard let textView = notification.object as? NSTextView else { return }
            paint(textView)
            isEdited = true
            parent.text = textView.string
        }

        private func paint(_ textView: NSTextView) {
            project = parent.project
            guard let storage = textView.textStorage else { return }
            lineBreaks.markers = PromptEditor.highlight(storage, project: project)
        }

        func textDidEndEditing(_ notification: Notification) {
            guard isEdited else { return }
            isEdited = false
            parent.onCommit()
        }
    }
}

/// Não deixa a linha quebrar no meio de um marcador ⟨…⟩. O layout pode perguntar fora da main
/// thread (layout em segundo plano), por isso os marcadores ficam atrás de uma trava.
final class MarkerLineBreaks: NSObject, NSLayoutManagerDelegate, @unchecked Sendable {
    private let lock = NSLock()
    private var ranges: [NSRange] = []

    var markers: [NSRange] {
        get { lock.withLock { ranges } }
        set { lock.withLock { ranges = newValue } }
    }

    func layoutManager(_ layoutManager: NSLayoutManager, shouldBreakLineByWordBeforeCharacterAt charIndex: Int) -> Bool {
        PromptEditor.allowsLineBreak(before: charIndex, markers: markers)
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
