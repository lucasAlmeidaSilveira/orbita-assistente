import Foundation

/// Um aprendizado da equipe: como se resolve um tipo de pedido, escrito por quem resolveu (ou pelo
/// usuário). É de todos os agentes, não de um só, e não disputa espaço com a memória de ninguém:
/// o turno recebe os que combinam com o pedido da vez (`LessonSearch`).
public struct Lesson: Codable, Sendable, Hashable, Identifiable {
    public var id: UUID
    /// O número na ordem de criação; a referência é `ap<número>`. O banco é quem dá.
    public var number: Int
    /// O pedido, com as palavras em que ele costuma chegar. É por aqui que o turno o acha.
    public var title: String
    /// Como se resolve: os passos, por onde (rota, tela, arquivo) e o que deu errado da outra vez.
    public var text: String
    /// Quem escreveu por último: um agente, ou o usuário (na tela Aprendizados).
    public var author: Author
    /// O número da demanda em que ele nasceu, quando nasceu de uma.
    public var demand: Int?
    public var createdAt: Date
    public var updatedAt: Date

    public init(
        id: UUID = UUID(), number: Int = 0, title: String, text: String, author: Author, demand: Int? = nil,
        createdAt: Date = Date(), updatedAt: Date? = nil
    ) {
        self.id = id
        self.number = number
        self.title = title
        self.text = text
        self.author = author
        self.demand = demand
        self.createdAt = createdAt
        self.updatedAt = updatedAt ?? createdAt
    }

    /// "ap7"
    public var ref: String { "\(Self.refPrefix)\(number)" }

    public static let refPrefix = "ap"
    public static let maxTitle = 120
    public static let maxText = 1_500
    /// Quantos a empresa guarda. Não é limite de consumo: é o que mantém a lista legível e a busca barata.
    public static let maxLessons = 300

    /// O título em uma linha, sem espaço nas pontas.
    public static func normalizedTitle(_ title: String) -> String {
        title.split(whereSeparator: \.isNewline).joined(separator: " ").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// O que não serve num título e num texto já normalizados; `nil` quando servem.
    public static func problem(title: String, text: String) -> String? {
        if title.isEmpty { return "O aprendizado precisa de título: o pedido, como ele costuma chegar." }
        if title.count > maxTitle { return "O título passa de \(maxTitle) caracteres." }
        if text.isEmpty { return "O aprendizado precisa dizer como se resolve." }
        if text.count > maxText { return "O texto passa de \(maxText) caracteres." }
        return nil
    }
}

/// O aprendizado como o usuário o escreve na tela. Sem `id`, é um novo.
public struct LessonDraft: Codable, Sendable, Hashable {
    public var id: UUID?
    public var title: String
    public var text: String

    public init(id: UUID? = nil, title: String, text: String) {
        self.id = id
        self.title = title
        self.text = text
    }
}

/// Acha os aprendizados que combinam com um texto, só por palavras e em memória: nada aqui chama o
/// modelo. O título pesa mais que o texto, e a palavra que aparece em muitos aprendizados pesa menos.
public enum LessonSearch {
    public struct Match: Sendable, Hashable {
        public var lesson: Lesson
        public var score: Double
        /// Combina o bastante para o texto dele entrar no turno sem ninguém pedir.
        public var isStrong: Bool
    }

    /// A nota a partir da qual o aprendizado entra com o texto. Uma palavra que só ele tem vale 1, e a
    /// que está em `n` aprendizados, 1/√n: passam duas palavras do título em que uma é rara, ou uma
    /// rara do título com duas do texto. Uma palavra só, ou duas comuns, não passam.
    public static let strongScore = 1.3
    /// Quanto as palavras que só estão no texto somam, no máximo: quem decide é o título.
    static let textBonus = 0.5

    /// Os aprendizados, do que mais combina com `text` para o que menos; no empate, o mais recente.
    public static func rank(_ lessons: [Lesson], against text: String) -> [Match] {
        let query = terms(text)
        let indexed = lessons.map { lesson -> (lesson: Lesson, title: Set<String>, all: Set<String>) in
            let title = terms(lesson.title)
            return (lesson, title, title.union(terms(lesson.text)))
        }
        var frequency: [String: Int] = [:]
        for item in indexed {
            for term in item.all { frequency[term, default: 0] += 1 }
        }
        func weight(_ term: String) -> Double { 1 / Double(frequency[term] ?? 1).squareRoot() }
        let matches = indexed.map { item -> Match in
            let inTitle = query.intersection(item.title)
            let inText = query.intersection(item.all).subtracting(item.title)
            let titleScore = inTitle.reduce(0) { $0 + weight($1) }
            let textScore = inText.reduce(0) { $0 + weight($1) }
            let score = titleScore + min(textBonus, textScore / 4)
            return Match(lesson: item.lesson, score: score, isStrong: titleScore > 0 && score >= strongScore)
        }
        return matches.sorted { left, right in
            left.score != right.score ? left.score > right.score : left.lesson.updatedAt > right.lesson.updatedAt
        }
    }

    /// As palavras de um texto que servem para comparar: em minúsculas, sem acento, sem as de
    /// ligação, sem número puro (o número de um pedido é de um caso só) e com o plural desfeito.
    public static func terms(_ text: String) -> Set<String> {
        let folded = text.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: Locale(identifier: "pt_BR"))
        var found: Set<String> = []
        for piece in folded.split(whereSeparator: { !($0.isLetter || $0.isNumber) }) {
            let word = String(piece)
            guard word.count >= 2, !word.allSatisfy(\.isNumber), !stopwords.contains(word) else { continue }
            let stem = singular(word)
            if !stopwords.contains(stem) { found.insert(stem) }
        }
        return found
    }

    /// O plural desfeito, de um jeito simples: basta que o singular e o plural caiam na mesma palavra.
    static func singular(_ word: String) -> String {
        guard word.count > 3, word.hasSuffix("s") else { return word }
        if word.hasSuffix("oes") || word.hasSuffix("aes") { return String(word.dropLast(3)) + "ao" }
        if word.count > 4, word.hasSuffix("res") || word.hasSuffix("zes") { return String(word.dropLast(2)) }
        return String(word.dropLast())
    }

    static let stopwords: Set<String> = [
        "a", "o", "as", "os", "um", "uma", "uns", "umas", "de", "da", "do", "das", "dos", "em", "no", "na", "nos", "nas",
        "por", "para", "pra", "pro", "com", "sem", "que", "se", "e", "ou", "mas", "como", "quando", "onde", "qual", "quais",
        "quem", "ao", "aos", "pelo", "pela", "pelos", "pelas", "este", "esta", "estes", "estas", "esse", "essa", "esses",
        "essas", "isso", "isto", "aquele", "aquela", "aqueles", "aquelas", "aquilo", "ele", "ela", "eles", "elas", "eu",
        "voce", "voces", "vc", "me", "te", "lhe", "seu", "sua", "seus", "suas", "meu", "minha", "meus", "minhas", "ser",
        "foi", "sao", "era", "esta", "estao", "estou", "tem", "ter", "tinha", "ha", "ja", "nao", "sim", "so", "mais",
        "menos", "muito", "muita", "tambem", "ate", "entre", "sobre", "depois", "antes", "pode", "podem", "posso", "favor",
        "bom", "boa", "dia", "tarde", "noite", "ola", "oi", "obrigado", "obrigada", "aqui", "ali", "la", "vai", "vou",
        "vamos", "preciso", "precisa", "precisamos", "quero", "queria", "gostaria", "consegue", "conseguem", "tudo",
        "todo", "toda", "todos", "todas", "cada", "outro", "outra", "outros", "outras", "mesmo", "mesma", "ainda", "agora",
        "hoje", "ontem", "amanha", "pq", "porque", "pois", "entao", "assim", "bem", "blz", "ok", "the", "of", "to", "and",
    ]
}
