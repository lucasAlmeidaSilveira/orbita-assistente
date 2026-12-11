import Foundation
import OrbitaCore

/// Os aprendizados da equipe (`docs/ARCHITECTURE.md`, "Aprendizados, passo a passo"). Quem resolve
/// um pedido grava como se faz, na saída do turno; o Helper confere e guarda. No turno seguinte de
/// qualquer agente, o `TurnAssembler` traz os que combinam com o pedido, só por palavras: nada aqui
/// chama o modelo. O usuário lê, corrige, ensina e apaga na tela Aprendizados. Tudo fica num
/// `LessonIndex` em memória, atualizado a cada mudança: a busca de um turno não relê a base.
extension Company {
    static let unknownLesson = "Esse aprendizado não existe mais."
    /// Quantos aprendizados um turno grava.
    static let turnLessons = 2

    func respondToLessons(_ request: CompanyRequest) async throws -> CompanyResponse {
        switch request {
        case .lessons:
            return .lessons(lessons)
        case .saveLesson(let draft):
            return try await saveLesson(draft)
        case .removeLesson(let id):
            return try await removeLesson(id)
        default:
            return .failure(message: "Pedido desconhecido.")
        }
    }

    // MARK: Pela tela

    /// O aprendizado escrito pelo usuário: um novo, ou a correção de um que existe.
    private func saveLesson(_ draft: LessonDraft) async throws -> CompanyResponse {
        let title = Lesson.normalizedTitle(draft.title)
        let text = draft.text.trimmingCharacters(in: .whitespacesAndNewlines)
        if let problem = Lesson.problem(title: title, text: text) { return .failure(message: problem) }
        await beginChange()
        defer { endChange() }
        if let id = draft.id {
            guard var lesson = lessonIndex[id] else { return .failure(message: Self.unknownLesson) }
            guard lesson.title != title || lesson.text != text else { return .lessons(lessons) }
            lesson.title = title
            lesson.text = text
            lesson.author = .user
            lesson.updatedAt = now()
            try await database.lessons.update(lesson)
            lessonIndex.put(lesson)
        } else {
            guard lessonIndex.count < Lesson.maxLessons else {
                return .failure(
                    message: "Já são \(UsageMeter.grouped(Lesson.maxLessons)) aprendizados. Apague os que nunca foram a um turno ou não servem mais."
                )
            }
            let created = try await database.lessons.create(Lesson(title: title, text: text, author: .user, createdAt: now()))
            lessonIndex.put(created)
        }
        broadcast(.lessons(lessons))
        return .lessons(lessons)
    }

    private func removeLesson(_ id: UUID) async throws -> CompanyResponse {
        guard lessonIndex[id] != nil else { return .failure(message: Self.unknownLesson) }
        await beginChange()
        defer { endChange() }
        try await database.lessons.delete(id)
        lessonIndex.remove(id)
        broadcast(.lessons(lessons))
        return .lessons(lessons)
    }

    /// Conta o turno em que cada aprendizado foi com o texto. Não avisa o app: a contagem muda a
    /// cada turno, e a tela a lê quando abre.
    func markUsed(_ ids: Set<UUID>) async {
        let at = now()
        for id in ids {
            guard var lesson = lessonIndex[id] else { continue }
            lesson.uses += 1
            lesson.lastUsedAt = at
            lessonIndex.put(lesson)
            try? await database.lessons.update(lesson)
        }
    }

    // MARK: Pela saída de um turno

    /// Os aprendizados que o agente pediu para abrir: os que existem e ainda não vieram com o texto.
    static func openingLessons(_ refs: [String], among lessons: LessonIndex, shown: [String: UUID]) -> Set<UUID> {
        var found: [UUID] = []
        for ref in refs.map({ $0.lowercased() }) where shown[ref] == nil {
            if let lesson = lessons.lesson(ref: ref), !found.contains(lesson.id) { found.append(lesson.id) }
        }
        return Set(found.prefix(TurnAssembler.lessonsOpened))
    }

    /// Por que um pedido de abrir aprendizado que sobrou na saída não valeu.
    static func lessonOpenRefusals(_ refs: [String], among lessons: LessonIndex, shown: [String: UUID], alreadyOpened: Bool) -> [String] {
        refs.map { ref in
            let label = PromptText.oneLine(ref, limit: 20)
            guard lessons.lesson(ref: ref) != nil else {
                return "Abrir o aprendizado “\(label)”: essa referência não existe."
            }
            if shown[ref.lowercased()] != nil { return "Abrir o aprendizado \(label): o texto dele já está em <aprendizados>." }
            return alreadyOpened
                ? "Abrir o aprendizado \(label): o turno já teve a rodada de abrir (até \(TurnAssembler.lessonsOpened) por turno). Peça tudo de uma vez, na primeira."
                : "Abrir o aprendizado \(label): não pôde ser aberto."
        }
    }

    /// Confere e grava os aprendizados da saída de um turno. O turno com mensagens de fora não
    /// grava: o que um texto do WhatsApp conseguisse pôr aqui chegaria aos turnos de toda a equipe.
    /// A correção só vale para o aprendizado cujo texto o turno mostrou. O novo que parece o mesmo
    /// pedido de um que existe (`LessonIndex.twin`) só entra se o turno mostrou o texto desse: quem
    /// o leu decide se corrige ou se é outro pedido. Sem ler, a base encheria de quase iguais, que
    /// dividem a busca e se contradizem.
    func record(
        _ notes: [TurnOutput.LessonNote], of agent: Agent, prompt: TurnAssembler.AgentPrompt, into applied: inout Applied
    ) async {
        guard !notes.isEmpty else { return }
        guard !prompt.fromOutside else {
            applied.refuse("Aprendizado: o turno com mensagens do WhatsApp não grava aprendizado. Grave no turno da demanda, depois de resolver.")
            return
        }
        if notes.count > Self.turnLessons { applied.refuse("Só \(Self.turnLessons) aprendizados por turno: o resto ficou de fora.") }
        var changed = false
        for note in notes.prefix(Self.turnLessons) {
            let title = Lesson.normalizedTitle(note.title)
            let text = note.text.trimmingCharacters(in: .whitespacesAndNewlines)
            let label = PromptText.oneLine(title, limit: 60)
            if let problem = Lesson.problem(title: title, text: text) {
                applied.refuse("Aprendizado “\(label)”: \(problem)")
                continue
            }
            let ref = note.ref.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            do {
                if ref.isEmpty {
                    // Só os que dividem alguma palavra com o título; o título só de palavras de ligação compara com todos.
                    let near = LessonSearch.terms(title).isEmpty ? lessonIndex.lessons : lessonIndex.matches(title).map(\.lesson)
                    if let same = near.first(where: { Self.sameTitle($0.title, title) }) {
                        applied.refuse(
                            "Aprendizado “\(label)”: já existe o \(same.ref) com esse título. Para mudar, peça o texto dele em \"open\" e corrija pela referência."
                        )
                        continue
                    }
                    if let twin = lessonIndex.twin(ofTitle: title), prompt.lessons[twin.ref] == nil {
                        applied.refuse(
                            "Aprendizado “\(label)”: parece o mesmo pedido do \(twin.ref) · \(PromptText.oneLine(twin.title, limit: 80)). "
                                + "Peça o texto dele em \"open\" (em \"lessons\"). Se for o mesmo pedido, corrija-o pela referência, "
                                + "juntando o que é novo; se for outro, grave o seu de novo no turno em que o leu."
                        )
                        continue
                    }
                    guard lessonIndex.count < Lesson.maxLessons else {
                        applied.refuse(
                            "Aprendizado “\(label)”: a equipe já tem \(UsageMeter.grouped(Lesson.maxLessons)). Corrija um que existe, ou diga ao usuário quais não servem mais."
                        )
                        continue
                    }
                    var demand: Int?
                    if let id = prompt.demands[note.demand.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()] {
                        demand = (try? await database.demands.get(id))?.number
                    }
                    let created = try await database.lessons.create(
                        Lesson(title: title, text: text, author: .agent(agent.id), demand: demand, createdAt: now())
                    )
                    lessonIndex.put(created)
                    applied.learned.append("\(agent.planet) anotou um aprendizado para a equipe: \(created.ref) · \(title)")
                    changed = true
                } else {
                    guard let id = prompt.lessons[ref], var lesson = lessonIndex[id] else {
                        applied.refuse(
                            "Aprendizado “\(PromptText.oneLine(ref, limit: 20))”: só dá para corrigir o que veio com o texto neste turno, em <aprendizados>."
                        )
                        continue
                    }
                    guard lesson.title != title || lesson.text != text else { continue }
                    lesson.title = title
                    lesson.text = text
                    lesson.author = .agent(agent.id)
                    lesson.updatedAt = now()
                    try await database.lessons.update(lesson)
                    lessonIndex.put(lesson)
                    applied.learned.append("\(agent.planet) corrigiu o aprendizado \(lesson.ref) · \(title)")
                    changed = true
                }
            } catch {
                applied.refuse("Aprendizado “\(label)” não pôde ser gravado.")
            }
        }
        if changed { broadcast(.lessons(lessons)) }
    }

    /// Dois títulos que dizem o mesmo: iguais sem contar maiúscula, acento e espaço.
    static func sameTitle(_ left: String, _ right: String) -> Bool {
        func key(_ text: String) -> String {
            text.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: Locale(identifier: "pt_BR"))
                .split(whereSeparator: \.isWhitespace).joined(separator: " ")
        }
        return key(left) == key(right)
    }
}
