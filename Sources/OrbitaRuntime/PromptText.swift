import Foundation

/// O texto que entra num prompt vindo de fora ou de uma conversa: escapado e em uma linha.
enum PromptText {
    /// Uma linha só, cortada em `limit` caracteres com "…".
    static func oneLine(_ text: String, limit: Int = 400) -> String {
        let flat = text.split(whereSeparator: \.isNewline).joined(separator: " ")
        return flat.count > limit ? String(flat.prefix(limit)) + "…" : flat
    }

    /// Sem `<`, `>` e `&`: o texto não fecha nem abre delimitador do prompt.
    static func escape(_ text: String) -> String {
        text.replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
    }
}

enum RuntimeResources {
    /// Pasta de recursos do runtime. O `build-app.sh` copia as pastas para `Contents/Resources`;
    /// com `swift run` e nos testes vale o bundle gerado pelo SwiftPM.
    static func folder(_ name: String) -> URL {
        if let url = Bundle.main.resourceURL?.appendingPathComponent(name, isDirectory: true),
           FileManager.default.fileExists(atPath: url.path) {
            return url
        }
        return (Bundle.module.resourceURL ?? Bundle.module.bundleURL).appendingPathComponent(name, isDirectory: true)
    }
}
