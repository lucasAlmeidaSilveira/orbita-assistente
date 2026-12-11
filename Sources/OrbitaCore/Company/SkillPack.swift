import Foundation

/// O que as auditorias do skills.sh dizem de uma skill, lido na instalação. Só existe para skill
/// de repositório público do GitHub que o skills.sh já auditou.
public struct SkillAudit: Codable, Sendable, Hashable {
    /// O skills.sh marcou a skill como arriscada.
    public var isFlagged: Bool
    /// "Gen: safe · Socket: 0 alerts · Snyk: low"
    public var summary: String
    /// A página com os detalhes, no skills.sh.
    public var details: String?

    public init(isFlagged: Bool, summary: String, details: String? = nil) {
        self.isFlagged = isFlagged
        self.summary = summary
        self.details = details
    }
}

/// Uma skill do skills.sh instalada neste Mac: um guia de trabalho (`SKILL.md`) escrito por
/// terceiros, que o usuário instala nos Ajustes e põe na ficha de um agente. A descrição entra no
/// SYSTEM do turno; o texto, inteiro se é curto (`inlineText`) ou quando o agente o abre. Não é uma
/// habilidade (`Skill`): não dá ferramenta nem permissão.
public struct SkillPack: Codable, Sendable, Hashable, Identifiable {
    /// O nome da pasta da skill: é por ele que a ficha, o Lume e a tela a chamam.
    public var name: String
    /// O nome que o CLI do skills.sh conhece (pode ter espaço e maiúscula): é com ele que se remove.
    public var title: String
    /// A descrição do cabeçalho do `SKILL.md`: o que a skill faz e quando usar.
    public var summary: String
    /// De onde veio, como `dono/repo` do GitHub.
    public var source: String
    /// O commit instalado. A skill só muda com o Atualizar do usuário.
    public var commit: String?
    public var audit: SkillAudit?
    /// Quantos caracteres tem o texto que os turnos usam.
    public var characters: Int
    /// O `SKILL.md` passa de `maxText`: o que entra no prompt é o começo.
    public var isCut: Bool
    /// Os arquivos de apoio da pasta da skill, pelo caminho dentro dela (até `maxFiles`).
    public var files: [String]
    public var installedAt: Date

    public var id: String { name }

    public init(
        name: String, title: String? = nil, summary: String = "", source: String, commit: String? = nil,
        audit: SkillAudit? = nil, characters: Int = 0, isCut: Bool = false, files: [String] = [],
        installedAt: Date = Date()
    ) {
        self.name = name
        self.title = title ?? name
        self.summary = summary
        self.source = source
        self.commit = commit
        self.audit = audit
        self.characters = characters
        self.isCut = isCut
        self.files = files
        self.installedAt = installedAt
    }

    /// Quanto do texto de uma skill fica guardado para os turnos.
    public static let maxText = 16_000
    /// Até este tamanho, o texto vai inteiro no SYSTEM de todo turno: abrir custaria mais do que
    /// carregar. A skill maior vai só pela descrição, e o agente abre o texto quando a tarefa pede.
    public static let inlineText = 2_500

    /// O texto vai inteiro no SYSTEM, em vez de ser aberto sob demanda.
    public var isInline: Bool { characters <= Self.inlineText }
    /// Quanto da descrição fica guardado.
    public static let maxSummary = 600
    /// Quantos arquivos de apoio a ficha da skill lista.
    public static let maxFiles = 40
    /// Quantas skills ficam instaladas.
    public static let maxInstalled = 30

    /// Um nome de skill como a ficha o guarda: sem espaço nas pontas e em minúsculas.
    public static func handle(_ name: String) -> String {
        name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }

    /// O nome de pasta de uma skill: letras minúsculas, dígitos, `.`, `_` e `-`, sem começar por
    /// ponto nem traço. É o que vira caminho no disco e nome no prompt.
    public static func isName(_ text: String) -> Bool {
        text.wholeMatch(of: /[a-z0-9][a-z0-9._-]{0,79}/) != nil
    }

    /// `dono/repo` do GitHub. Outros endereços que o CLI aceita ficam de fora.
    public static func isSource(_ text: String) -> Bool {
        text.wholeMatch(of: /[A-Za-z0-9][A-Za-z0-9-]{0,38}\/[A-Za-z0-9._-]{1,100}/) != nil && !text.hasSuffix(".") && !text.contains("..")
    }

    /// O nome de uma skill como o skills.sh a lista: pode ter espaço, nunca começa por traço
    /// (viraria opção do CLI).
    public static func isTitle(_ text: String) -> Bool {
        text.wholeMatch(of: /[A-Za-z0-9][A-Za-z0-9 ._-]{0,79}/) != nil
    }
}

/// Quanto o CLI do skills.sh pode levar: ele baixa o pacote do npm e fala com a rede.
public enum SkillsTimeouts {
    /// Buscar e remover.
    public static let search: TimeInterval = 60
    /// Instalar e atualizar (clona o repositório da skill).
    public static let install: TimeInterval = 180
}

/// Uma skill achada na busca do skills.sh.
public struct SkillListing: Codable, Sendable, Hashable, Identifiable {
    /// `dono/repo`.
    public var source: String
    /// O nome da skill no repositório.
    public var name: String
    /// "244.8K", como o skills.sh conta.
    public var installs: String
    /// A página da skill no skills.sh.
    public var url: String?

    public var id: String { "\(source)@\(name)" }

    public init(source: String, name: String, installs: String = "", url: String? = nil) {
        self.source = source
        self.name = name
        self.installs = installs
        self.url = url
    }
}

/// As skills instaladas e se dá para buscar e instalar agora.
public struct SkillsState: Codable, Sendable, Hashable {
    /// Em ordem de nome.
    public var packs: [SkillPack]
    /// Por que não dá para buscar nem instalar (o `npx` do Node não foi achado); `nil` quando dá.
    public var unavailable: String?

    public init(packs: [SkillPack] = [], unavailable: String? = nil) {
        self.packs = packs
        self.unavailable = unavailable
    }

    public static let empty = SkillsState()

    public func pack(_ name: String) -> SkillPack? {
        let handle = SkillPack.handle(name)
        return packs.first { $0.name == handle }
    }
}

/// O `SKILL.md` de uma skill: o cabeçalho (YAML entre `---`) e o texto.
public struct SkillDocument: Sendable, Hashable {
    public var name: String?
    public var summary: String
    /// O texto sem o cabeçalho, já cortado em `SkillPack.maxText`.
    public var body: String
    public var isCut: Bool

    /// Lê o cabeçalho só no que o app usa (`name` e `description`): valor na mesma linha, com ou
    /// sem aspas, ou em bloco (`>` e `|`) nas linhas recuadas de baixo. O resto do YAML é ignorado.
    public init(_ text: String) {
        let lines = text.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n")
        var fields: [String: String] = [:]
        var bodyStart = 0
        if lines.first?.trimmingCharacters(in: .whitespaces) == "---",
           let end = lines.dropFirst().firstIndex(where: { $0.trimmingCharacters(in: .whitespaces) == "---" }) {
            bodyStart = end + 1
            var index = 1
            while index < end {
                let line = lines[index]
                index += 1
                guard let first = line.first, !first.isWhitespace, first != "#", let colon = line.firstIndex(of: ":") else { continue }
                let key = line[..<colon].trimmingCharacters(in: .whitespaces)
                var value = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
                var continuation: [String] = []
                while index < end, lines[index].first?.isWhitespace == true || lines[index].isEmpty {
                    continuation.append(lines[index].trimmingCharacters(in: .whitespaces))
                    index += 1
                }
                if value.isEmpty || value.wholeMatch(of: /[>|][+-]?/) != nil {
                    value = continuation.filter { !$0.isEmpty }.joined(separator: " ")
                } else if !continuation.isEmpty {
                    // Um valor simples que continua nas linhas recuadas de baixo.
                    value = ([value] + continuation.filter { !$0.isEmpty }).joined(separator: " ")
                }
                fields[key] = Self.unquoted(value)
            }
        }
        let whole = lines[bodyStart...].joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
        name = fields["name"].flatMap { $0.isEmpty ? nil : $0 }
        let description = fields["description"] ?? ""
        summary = description.count > SkillPack.maxSummary ? String(description.prefix(SkillPack.maxSummary - 1)) + "…" : description
        isCut = whole.count > SkillPack.maxText
        body = isCut ? String(whole.prefix(SkillPack.maxText)) : whole
    }

    private static func unquoted(_ value: String) -> String {
        guard value.count >= 2, let first = value.first, first == value.last, first == "\"" || first == "'" else { return value }
        let inner = String(value.dropFirst().dropLast())
        return first == "\""
            ? inner.replacingOccurrences(of: "\\\"", with: "\"").replacingOccurrences(of: "\\n", with: " ")
            : inner.replacingOccurrences(of: "''", with: "'")
    }
}
