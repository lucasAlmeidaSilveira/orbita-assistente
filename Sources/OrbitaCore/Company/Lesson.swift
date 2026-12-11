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
    /// A quantos turnos ele foi com o texto (achado pela busca ou aberto pelo agente). É o que
    /// mostra ao usuário quais servem e quais nunca foram a lugar nenhum.
    public var uses: Int
    /// O último turno a que ele foi com o texto.
    public var lastUsedAt: Date?

    public init(
        id: UUID = UUID(), number: Int = 0, title: String, text: String, author: Author, demand: Int? = nil,
        createdAt: Date = Date(), updatedAt: Date? = nil, uses: Int = 0, lastUsedAt: Date? = nil
    ) {
        self.id = id
        self.number = number
        self.title = title
        self.text = text
        self.author = author
        self.demand = demand
        self.createdAt = createdAt
        self.updatedAt = updatedAt ?? createdAt
        self.uses = uses
        self.lastUsedAt = lastUsedAt
    }

    /// O aprendizado gravado antes da contagem de uso lê com zero.
    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(UUID.self, forKey: .id)
        number = try container.decode(Int.self, forKey: .number)
        title = try container.decode(String.self, forKey: .title)
        text = try container.decode(String.self, forKey: .text)
        author = try container.decode(Author.self, forKey: .author)
        demand = try container.decodeIfPresent(Int.self, forKey: .demand)
        createdAt = try container.decode(Date.self, forKey: .createdAt)
        updatedAt = try container.decode(Date.self, forKey: .updatedAt)
        uses = try container.decodeIfPresent(Int.self, forKey: .uses) ?? 0
        lastUsedAt = try container.decodeIfPresent(Date.self, forKey: .lastUsedAt)
    }

    /// "ap7"
    public var ref: String { "\(Self.refPrefix)\(number)" }

    public static let refPrefix = "ap"
    public static let maxTitle = 120
    public static let maxText = 1_500
    /// Quantos a empresa guarda. Não é limite de consumo, e o turno não fica mais caro com a base
    /// cheia: ele leva sempre o mesmo tanto (`LessonIndex`). É só o teto do que o Helper mantém em memória.
    public static let maxLessons = 3_000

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

/// As palavras da busca dos aprendizados e as réguas dela. A busca é só por palavras e em memória
/// (`LessonIndex`): nada aqui chama o modelo.
public enum LessonSearch {
    public struct Match: Sendable, Hashable {
        public var lesson: Lesson
        public var score: Double
        /// Combina o bastante para o texto dele entrar no turno sem ninguém pedir.
        public var isStrong: Bool
        /// Combina o bastante para o título dele entrar no turno.
        public var isRelated: Bool
    }

    /// A nota a partir da qual o aprendizado entra com o texto quando o turno tem uma palavra só do
    /// título dele: uma rara do título (vale perto de 1) com duas raras do texto.
    public static let strongScore = 1.3
    /// A nota do título que basta quando o turno tem duas ou mais palavras dele: duas em que uma é
    /// rara, ou várias de peso médio. Duas que quase todo aprendizado tem não chegam perto.
    public static let pairScore = 1.0
    /// A nota a partir da qual o aprendizado entra só pelo título.
    public static let relatedScore = 0.5
    /// Quanto as palavras que só estão no texto somam, no máximo: quem decide é o título.
    static let textBonus = 0.5
    /// A partir de quanto dois títulos são o mesmo pedido (`LessonIndex.twin`): a parte do peso das
    /// palavras dos dois que está em ambos. "Recriar pedido na AllPost como V2" e "Recriar pedidos
    /// como V2 na AllPost (volume errado)" passam; "Relatório de vendas da semana" e "do mês", não.
    public static let twinShare = 0.6

    /// Os aprendizados que têm alguma palavra de `text`, do que mais combina para o que menos.
    /// Monta o índice a cada chamada: quem busca muitas vezes guarda um `LessonIndex`.
    public static func rank(_ lessons: [Lesson], against text: String) -> [Match] {
        LessonIndex(lessons).matches(text)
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

/// Os aprendizados prontos para a busca. O Helper guarda um e o atualiza quando um aprendizado
/// entra, muda ou sai; o turno só consulta, sem reler nem recortar o texto de ninguém. Cada palavra
/// vira um número e cada aprendizado guarda só os números das suas: com 3.000 aprendizados cheios o
/// índice ocupa poucos MB, e uma busca passa por todos em milésimos de segundo.
public struct LessonIndex: Sendable {
    private struct Entry: Sendable {
        var lesson: Lesson
        /// As palavras do título e as que só estão no texto, pelo número de cada uma.
        var title: [Int32]
        var rest: [Int32]
    }

    private var entries: [UUID: Entry] = [:]
    /// O número de cada palavra já vista.
    private var numbers: [String: Int32] = [:]
    /// Quantos aprendizados têm cada palavra, pelo número dela.
    private var having: [Int] = []

    public init(_ lessons: [Lesson] = []) {
        for lesson in lessons { put(lesson) }
    }

    public var count: Int { entries.count }
    public var isEmpty: Bool { entries.isEmpty }

    public subscript(id: UUID) -> Lesson? { entries[id]?.lesson }

    /// Todos, do mais novo para o mais antigo.
    public var lessons: [Lesson] {
        entries.values.map(\.lesson).sorted { $0.number > $1.number }
    }

    /// O aprendizado de uma referência ("ap7"), sem contar maiúscula.
    public func lesson(ref: String) -> Lesson? {
        let ref = ref.lowercased()
        guard ref.hasPrefix(Lesson.refPrefix), let number = Int(ref.dropFirst(Lesson.refPrefix.count)) else { return nil }
        return entries.values.first { $0.lesson.number == number }?.lesson
    }

    /// Põe o aprendizado novo, ou troca o que tem o mesmo id.
    public mutating func put(_ lesson: Lesson) {
        if let old = entries[lesson.id], old.lesson.title == lesson.title, old.lesson.text == lesson.text {
            entries[lesson.id]?.lesson = lesson   // só mudou o que não é palavra (o uso, o autor)
            return
        }
        remove(lesson.id)
        let title = LessonSearch.terms(lesson.title)
        let rest = LessonSearch.terms(lesson.text).subtracting(title)
        let entry = Entry(lesson: lesson, title: title.map { number(of: $0) }, rest: rest.map { number(of: $0) })
        for number in entry.title + entry.rest { having[Int(number)] += 1 }
        entries[lesson.id] = entry
    }

    public mutating func remove(_ id: UUID) {
        guard let old = entries.removeValue(forKey: id) else { return }
        for number in old.title + old.rest { having[Int(number)] -= 1 }
    }

    private mutating func number(of term: String) -> Int32 {
        if let number = numbers[term] { return number }
        let number = Int32(having.count)
        numbers[term] = number
        having.append(0)
        return number
    }

    /// Quanto vale uma palavra: 1 a que só um aprendizado tem, perto de 0 a que quase todos têm. É
    /// o peso do BM25 dividido pelo da palavra mais rara, para a régua valer igual com 5 e com
    /// 3.000 aprendizados: o que conta é a parte da base que tem a palavra, não quantos a têm.
    public func weight(_ term: String) -> Double {
        weight(having: numbers[term].map { having[Int($0)] } ?? 0)
    }

    private func weight(having: Int) -> Double {
        let total = Double(max(count, 1))
        func rarity(_ having: Double) -> Double { log(1 + (total - having + 0.5) / (having + 0.5)) }
        return rarity(Double(max(having, 1))) / rarity(1)
    }

    /// Os aprendizados que têm alguma palavra de `text`, do que mais combina para o que menos; no
    /// empate, o mais recente. O que não tem palavra nenhuma do texto não vem.
    public func matches(_ text: String) -> [LessonSearch.Match] {
        var weights: [Int32: Double] = [:]
        for term in LessonSearch.terms(text) {
            if let number = numbers[term], having[Int(number)] > 0 { weights[number] = weight(having: having[Int(number)]) }
        }
        guard !weights.isEmpty else { return [] }
        var found: [LessonSearch.Match] = []
        for entry in entries.values {
            var titleScore = 0.0, titleHits = 0, textScore = 0.0, textHits = 0
            for number in entry.title {
                if let weight = weights[number] { titleScore += weight; titleHits += 1 }
            }
            for number in entry.rest {
                if let weight = weights[number] { textScore += weight; textHits += 1 }
            }
            guard titleHits + textHits > 0 else { continue }
            let score = titleScore + min(LessonSearch.textBonus, textScore / 4)
            let isStrong = titleHits > 0 && (score >= LessonSearch.strongScore || (titleHits >= 2 && titleScore >= LessonSearch.pairScore))
            found.append(LessonSearch.Match(lesson: entry.lesson, score: score, isStrong: isStrong, isRelated: score >= LessonSearch.relatedScore))
        }
        return found.sorted { left, right in
            if left.score != right.score { return left.score > right.score }
            if left.lesson.updatedAt != right.lesson.updatedAt { return left.lesson.updatedAt > right.lesson.updatedAt }
            return left.lesson.number > right.lesson.number
        }
    }

    /// O aprendizado que já existe para o mesmo pedido de um título novo: os dois títulos dividem
    /// pelo menos duas palavras, e o que dividem é a maior parte do peso das palavras de ambos
    /// (`LessonSearch.twinShare`). Dois títulos que só dividem palavras que a base inteira tem
    /// ("pedido") não são o mesmo.
    public func twin(ofTitle title: String, except id: UUID? = nil) -> Lesson? {
        let terms = LessonSearch.terms(title)
        guard terms.count >= 2 else { return nil }
        // As palavras do título novo que a base conhece, com o peso; a que ela nunca viu vale 1.
        var known: [Int32: Double] = [:]
        var total = 0.0
        for term in terms {
            let weight = weight(term)
            total += weight
            if let number = numbers[term] { known[number] = weight }
        }
        var best: (lesson: Lesson, share: Double)?
        for entry in entries.values where entry.lesson.id != id {
            var both = 0.0, shared = 0, onlyThere = 0.0
            for number in entry.title {
                if let weight = known[number] { both += weight; shared += 1 } else { onlyThere += weight(having: having[Int(number)]) }
            }
            guard shared >= 2 else { continue }
            let share = both / (total + onlyThere)
            guard share >= LessonSearch.twinShare else { continue }
            if best == nil || share > best!.share || (share == best!.share && entry.lesson.number < best!.lesson.number) {
                best = (entry.lesson, share)
            }
        }
        return best?.lesson
    }
}
