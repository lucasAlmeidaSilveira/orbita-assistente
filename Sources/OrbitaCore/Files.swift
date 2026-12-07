import Foundation

/// Os arquivos de texto que o usuário anexa na conversa: por ora, Markdown (`.md`). O texto fica na
/// própria mensagem (`ConversationMessage.files`), já conferido por `MessageFile.read`.
public enum OrbitaFile {
    /// Quantos arquivos uma mensagem do usuário leva (as imagens contam à parte).
    public static let perMessage = 4
    /// O maior texto de um arquivo: perto de 25 mil tokens.
    public static let maxCharacters = 100_000
    /// Arquivo maior que isto nem é lido.
    public static let maxSourceBytes = 1024 * 1024
    /// O maior nome, com a extensão.
    public static let maxName = 120
    /// As extensões aceitas, em minúsculas.
    public static let extensions: Set<String> = ["md", "markdown"]

    /// Se o nome é de um arquivo que entra na conversa.
    public static func accepts(_ name: String) -> Bool {
        extensions.contains((name as NSString).pathExtension.lowercased())
    }
}

public enum FileProblem: Error, Equatable, Sendable {
    /// Não é `.md`.
    case notMarkdown
    /// Não é texto em UTF-8.
    case notText
    case empty
    case tooLarge

    public var text: String {
        switch self {
        case .notMarkdown: "Só entram arquivos .md."
        case .notText: "O arquivo não é texto em UTF-8."
        case .empty: "O arquivo está vazio."
        case .tooLarge: "O arquivo passa de \(OrbitaFile.maxCharacters.formatted(.number.locale(Locale(identifier: "pt_BR")))) caracteres."
        }
    }
}

/// Um arquivo anexado a uma mensagem: o nome e o texto inteiro.
public struct MessageFile: Codable, Sendable, Hashable {
    public let name: String
    public let text: String

    public init(name: String, text: String) {
        self.name = name
        self.text = text
    }

    /// Lê um arquivo como veio do disco (ou da tela): o nome sem pasta, numa linha só e de até
    /// `maxName`; o texto em UTF-8, sem a marca de ordem de bytes e com as quebras de linha em `\n`.
    /// Arquivo que não é `.md`, binário (com byte nulo), vazio ou grande demais fica de fora.
    public static func read(name rawName: String, data: Data) throws -> MessageFile {
        let name = normalizedName(rawName)
        guard OrbitaFile.accepts(name) else { throw FileProblem.notMarkdown }
        guard data.count <= OrbitaFile.maxSourceBytes else { throw FileProblem.tooLarge }
        guard var text = String(data: data, encoding: .utf8), !text.contains("\u{0}") else { throw FileProblem.notText }
        if text.hasPrefix("\u{FEFF}") { text.removeFirst() }
        text = text.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw FileProblem.empty }
        guard text.count <= OrbitaFile.maxCharacters else { throw FileProblem.tooLarge }
        return MessageFile(name: name, text: text)
    }

    /// O mesmo arquivo, conferido de novo: é o que o Helper faz com o que a tela manda.
    public func checked() throws -> MessageFile {
        try Self.read(name: name, data: Data(text.utf8))
    }

    /// O nome sem pasta, numa linha só e sem espaço sobrando. O longo demais perde o fim do nome e
    /// fica com a extensão.
    static func normalizedName(_ raw: String) -> String {
        let last = raw.split(separator: "/", omittingEmptySubsequences: true).last.map(String.init) ?? raw
        let name = last.split(whereSeparator: { $0.isWhitespace || $0.isNewline }).joined(separator: " ")
        guard name.count > OrbitaFile.maxName else { return name }
        let ext = (name as NSString).pathExtension
        let base = (name as NSString).deletingPathExtension
        return String(base.prefix(OrbitaFile.maxName - ext.count - 2)) + "…." + ext
    }
}
