import CoreGraphics
import Foundation

/// Um pedaço do texto de uma fala: o texto corrido ou um desenho em SVG.
public enum MessagePart: Hashable, Sendable {
    case text(String)
    case drawing(SVGDrawing)

    /// Separa do texto os desenhos que vieram nele: o bloco cercado (```svg) que é um SVG inteiro e o
    /// `<svg>…</svg>` solto. O SVG dentro de um bloco de outro código, entre crases ou quebrado
    /// continua texto.
    public static func split(_ text: String) -> [MessagePart] {
        guard text.range(of: "<svg", options: .caseInsensitive) != nil else { return [.text(text)] }
        var parts: [MessagePart] = []
        var plain: [Substring] = []

        func flush() {
            guard !plain.isEmpty else { return }
            parts += loose(plain.joined(separator: "\n"))
            plain = []
        }

        let lines = text.split(separator: "\n", omittingEmptySubsequences: false)
        var index = 0
        while index < lines.count {
            guard let fence = fence(lines[index]) else {
                plain.append(lines[index])
                index += 1
                continue
            }
            // Sem a linha que fecha, o bloco vai até o fim do texto.
            let end = lines[(index + 1)...].firstIndex { closes($0, fence) } ?? lines.count
            let block = lines[(index + 1)..<end].joined(separator: "\n")
            let last = min(end, lines.count - 1)
            flush()
            if let drawing = SVGDrawing(block) {
                parts.append(.drawing(drawing))
            } else {
                parts.append(.text(lines[index...last].joined(separator: "\n")))
            }
            index = last + 1
        }
        flush()
        return parts.contains { $0.isDrawing } ? tidy(parts) : [.text(text)]
    }

    private var isDrawing: Bool {
        if case .drawing = self { return true }
        return false
    }

    /// As crases que abrem um bloco ("```svg"), ou `nil` quando a linha não abre nenhum.
    private static func fence(_ line: Substring) -> Int? {
        let trimmed = line.drop { $0 == " " }
        let ticks = trimmed.prefix { $0 == "`" }.count
        return ticks >= 3 && !trimmed.dropFirst(ticks).contains("`") ? ticks : nil
    }

    private static func closes(_ line: Substring, _ ticks: Int) -> Bool {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        return trimmed.count >= ticks && trimmed.allSatisfy { $0 == "`" }
    }

    /// Os `<svg>…</svg>` soltos no texto corrido.
    private static func loose(_ text: String) -> [MessagePart] {
        var parts: [MessagePart] = []
        var start = text.startIndex
        var from = start
        while let open = text.range(of: "<svg", options: .caseInsensitive, range: from..<text.endIndex),
              let close = text.range(of: "</svg>", options: .caseInsensitive, range: open.upperBound..<text.endIndex) {
            let isQuoted = open.lowerBound > text.startIndex && text[text.index(before: open.lowerBound)] == "`"
            if !isQuoted, let drawing = SVGDrawing(String(text[open.lowerBound..<close.upperBound])) {
                parts.append(.text(String(text[start..<open.lowerBound])))
                parts.append(.drawing(drawing))
                start = close.upperBound
            }
            from = close.upperBound
        }
        parts.append(.text(String(text[start...])))
        return parts
    }

    /// Junta os textos vizinhos, que são linhas seguidas, e tira as linhas vazias em volta dos desenhos.
    private static func tidy(_ parts: [MessagePart]) -> [MessagePart] {
        var merged: [MessagePart] = []
        for part in parts {
            if case .text(let text) = part, case .text(let before)? = merged.last {
                merged[merged.count - 1] = .text(before + "\n" + text)
            } else {
                merged.append(part)
            }
        }
        return merged.compactMap { part in
            guard case .text(let text) = part else { return part }
            let trimmed = text.trimmingCharacters(in: .newlines)
            return trimmed.allSatisfy(\.isWhitespace) ? nil : .text(trimmed)
        }
    }
}

/// Um desenho em SVG que veio numa fala, já conferido: é XML inteiro, com `svg` na raiz.
public struct SVGDrawing: Hashable, Sendable {
    /// O código como o agente escreveu: é o que o "Copiar o SVG" copia.
    public let source: String
    /// O código que vai para a tela: o de `source`, com os `xmlns` que faltavam.
    let markup: String
    /// O tamanho que o desenho declara, só para a proporção.
    public let size: CGSize
    /// O nome que o desenho dá a si mesmo (`aria-label` ou `<title>`).
    public let title: String?

    /// Acima disso o SVG fica como texto.
    static let maxBytes = 500_000

    public init?(_ source: String) {
        let source = source.trimmingCharacters(in: .whitespacesAndNewlines)
        // Entidade própria só serve para inchar o arquivo: nenhum desenho de agente precisa.
        guard source.hasPrefix("<"), source.utf8.count <= Self.maxBytes,
              source.range(of: "<!ENTITY", options: .caseInsensitive) == nil,
              let root = source.range(of: "<svg(?=[\\s>])[^>]*>", options: .regularExpression)
        else { return nil }
        // Sem o `xmlns`, o SVG vale dentro de uma página, mas não como imagem.
        let tag = source[root]
        var missing = ""
        if !tag.contains("xmlns=") { missing += " xmlns=\"http://www.w3.org/2000/svg\"" }
        if source.contains("xlink:"), !tag.contains("xmlns:xlink=") { missing += " xmlns:xlink=\"http://www.w3.org/1999/xlink\"" }
        var markup = source
        markup.insert(contentsOf: missing, at: source.index(root.lowerBound, offsetBy: 4))

        let reader = Reader()
        let parser = XMLParser(data: Data(markup.utf8))
        parser.shouldProcessNamespaces = true
        parser.shouldResolveExternalEntities = false
        parser.delegate = reader
        guard parser.parse(), let attributes = reader.root else { return nil }

        self.source = source
        self.markup = markup
        size = Self.size(attributes)
        let title = (attributes["aria-label"] ?? reader.title).trimmingCharacters(in: .whitespacesAndNewlines)
        self.title = title.isEmpty ? nil : title
    }

    /// `width` e `height`; sem um deles (ou em porcentagem), o `viewBox`; sem nada, o que os navegadores usam.
    private static func size(_ attributes: [String: String]) -> CGSize {
        func length(_ name: String) -> Double? {
            guard let text = attributes[name]?.trimmingCharacters(in: .whitespaces), !text.hasSuffix("%") else { return nil }
            return Double(text.prefix { $0.isNumber || $0 == "." }).flatMap { $0 > 0 ? $0 : nil }
        }
        if let width = length("width"), let height = length("height") { return CGSize(width: width, height: height) }
        let box = (attributes["viewBox"] ?? "").split { $0 == " " || $0 == "," || $0.isNewline }.compactMap { Double($0) }
        if box.count == 4, box[2] > 0, box[3] > 0, box[2].isFinite, box[3].isFinite { return CGSize(width: box[2], height: box[3]) }
        return CGSize(width: 300, height: 150)
    }

    /// O tamanho na tela: a proporção do desenho, dentro de `limit`. O que é menor que `smallest` no
    /// lado maior (um ícone de 24) cresce até lá: SVG não perde nada ao crescer.
    public func fitted(in limit: CGSize, smallest: CGFloat) -> CGSize {
        let longest = max(size.width, size.height)
        let scale = min(max(1, smallest / longest), limit.width / size.width, limit.height / size.height)
        return CGSize(width: max(1, (size.width * scale).rounded()), height: max(1, (size.height * scale).rounded()))
    }

    private final class Reader: NSObject, XMLParserDelegate {
        private(set) var root: [String: String]?
        private(set) var title = ""
        private var path: [String] = []

        func parser(
            _ parser: XMLParser, didStartElement name: String, namespaceURI: String?, qualifiedName: String?,
            attributes: [String: String]
        ) {
            if path.isEmpty {
                guard name == "svg" else { return parser.abortParsing() }
                root = attributes
            }
            path.append(name)
        }

        func parser(_ parser: XMLParser, didEndElement name: String, namespaceURI: String?, qualifiedName: String?) {
            path.removeLast()
        }

        func parser(_ parser: XMLParser, foundCharacters text: String) {
            if path == ["svg", "title"] { title += text }
        }
    }
}
