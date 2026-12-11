import Foundation
import Testing
@testable import OrbitaCore

/// Os aprendizados da equipe: o que serve num aprendizado, a busca por palavras que escolhe os de
/// cada turno e o pedido na saída do turno.
@Suite("Aprendizados: tipos e busca")
struct LessonTests {
    private static let date = Date(timeIntervalSince1970: 1_796_212_800)

    private static func lesson(_ number: Int, _ title: String, _ text: String = "Passos.", at offset: TimeInterval = 0) -> Lesson {
        Lesson(number: number, title: title, text: text, author: .user, createdAt: date.addingTimeInterval(offset))
    }

    private static let v2 = lesson(
        1, "Recriar pedido na AllPost como V2 (volume errado)",
        "POST /api/test/lucas/allpost-recriar-pedido?pedido=<order_uuid>. O order_uuid não é o número que o cliente manda: peça a conversão. Simule antes de gravar."
    )

    @Test("O título vai em uma linha; sem título, sem texto ou acima do tamanho, o aprendizado não serve")
    func problems() {
        #expect(Lesson.normalizedTitle("  Recriar\npedido  ") == "Recriar pedido")
        #expect(Lesson.problem(title: "Recriar pedido", text: "Pela rota X.") == nil)
        #expect(Lesson.problem(title: "", text: "Pela rota X.")?.contains("título") == true)
        #expect(Lesson.problem(title: "Recriar pedido", text: "")?.contains("como se resolve") == true)
        #expect(Lesson.problem(title: String(repeating: "a", count: Lesson.maxTitle + 1), text: "x") != nil)
        #expect(Lesson.problem(title: "a", text: String(repeating: "a", count: Lesson.maxText + 1)) != nil)
        #expect(Self.v2.ref == "ap1")
    }

    @Test("As palavras da busca: sem acento, sem maiúscula, sem as de ligação, sem número puro e com o plural desfeito")
    func terms() {
        #expect(LessonSearch.terms("Bom dia, pode criar esses pedidos como V2 por favor 28284 28295?") == ["criar", "pedido", "v2"])
        #expect(LessonSearch.terms("As emissões das notas fiscais e os valores") == ["emissao", "nota", "fiscai", "valor"])
        #expect(LessonSearch.terms("NF-e não saiu") == ["nf", "saiu"])
        #expect(LessonSearch.terms("  \n ").isEmpty)
    }

    @Test("O pedido como ele chega pelo WhatsApp acha o aprendizado que o resolve; a conversa sobre outra coisa, não")
    func findsTheRequest() throws {
        let lessons = [
            Self.v2,
            Self.lesson(2, "Relatório de vendas da semana", "GET /api/relatorios/vendas com as datas."),
            Self.lesson(3, "Etiqueta que não imprime no Zebra", "Reinstalar a fila de impressão."),
        ]
        let ranked = LessonSearch.rank(lessons, against: "Bom dia @121148343906539 pode criar esses pedidos como V2 por favor 28284\n28295")
        #expect(ranked.first?.lesson.ref == "ap1")
        #expect(ranked.first?.isStrong == true)
        #expect(ranked.dropFirst().allSatisfy { !$0.isStrong })

        // Uma palavra comum do título não basta.
        let other = LessonSearch.rank(lessons, against: "O pedido do cliente chegou amassado, o que eu respondo?")
        #expect(other.allSatisfy { !$0.isStrong })
        // O que não tem palavra nenhuma do texto não vem; no empate, o mais recente primeiro.
        let recent = [Self.lesson(1, "Alfa do frete", at: 0), Self.lesson(2, "Beta do frete", at: 60)]
        #expect(LessonSearch.rank(recent, against: "nada a ver").isEmpty)
        #expect(LessonSearch.rank(recent, against: "o frete subiu").map(\.lesson.ref) == ["ap2", "ap1"])
        #expect(LessonSearch.rank([], against: "qualquer").isEmpty)
    }

    @Test("Com a base grande a régua é a mesma: o assunto que 9 de mil aprendizados têm ainda traz o texto, e a palavra que todos têm não vale nada")
    func holdsAtScale() {
        var lessons = (1...1_000).map { Self.lesson($0, "Pedido parado no setor s\($0)", "Avise o responsável do setor.") }
        lessons += (1...9).map { Self.lesson(1_000 + $0, "Reenviar etiqueta pela transportadora t\($0)", "Pela rota da transportadora.") }
        let index = LessonIndex(lessons)
        #expect(index.count == 1_009)
        // Uma palavra que 9 de 1.009 têm continua rara; a que 1.000 têm, quase nada.
        #expect(index.weight("etiqueta") > 0.7 && index.weight("pedido") < 0.01 && index.weight("s7") == 1)

        let topic = index.matches("o cliente pediu para reenviar a etiqueta")
        #expect(topic.count == 9 && topic.allSatisfy(\.isStrong))
        let exact = index.matches("reenviar a etiqueta pela t4")
        #expect(exact.first?.lesson.ref == "ap1004")
        // "pedido parado" está em mil títulos: não traz texto nem título de nenhum.
        let common = index.matches("tem um pedido parado aqui")
        #expect(common.count == 1_000 && common.allSatisfy { !$0.isStrong && !$0.isRelated })
        // Com o setor, acha o dele.
        let one = index.matches("pedido parado no s412")
        #expect(one.first?.lesson.ref == "ap412" && one.first?.isStrong == true && one.filter(\.isStrong).count == 1)
    }

    @Test("O índice acompanha o que entra, muda e sai, e acha pela referência")
    func indexFollowsChanges() {
        var index = LessonIndex([Self.v2])
        #expect(index.lesson(ref: "AP1")?.id == Self.v2.id && index.lesson(ref: "ap2") == nil && index.lesson(ref: "x1") == nil)
        #expect(index.matches("recriar como v2").first?.isStrong == true)

        var changed = Self.v2
        changed.title = "Reemitir nota fiscal cancelada"
        index.put(changed)
        #expect(index.count == 1 && index[Self.v2.id]?.title == changed.title)
        #expect(index.matches("v2 volume errado").allSatisfy { !$0.isStrong })
        #expect(index.matches("reemitir a nota cancelada").first?.isStrong == true)

        // Só o uso mudou: as palavras seguem as mesmas.
        changed.uses = 3
        index.put(changed)
        #expect(index[Self.v2.id]?.uses == 3 && index.matches("reemitir a nota cancelada").count == 1)

        index.put(Self.lesson(2, "Etiqueta que não imprime"))
        #expect(index.lessons.map(\.ref) == ["ap2", "ap1"])
        index.remove(Self.v2.id)
        #expect(index.count == 1 && index.matches("reemitir nota").isEmpty && index.weight("etiqueta") == 1)
    }

    @Test("Dois títulos do mesmo pedido são achados como parecidos; o que só divide palavras comuns ou muda o que importa, não")
    func twins() {
        let index = LessonIndex([
            Self.lesson(1, "Recriar pedido na AllPost como V2"),
            Self.lesson(2, "Relatório de vendas da semana"),
            Self.lesson(3, "Cancelar pedido duplicado na Nuvemshop"),
        ])
        #expect(index.twin(ofTitle: "Recriar pedidos como V2 na AllPost (volume errado)")?.ref == "ap1")
        #expect(index.twin(ofTitle: "Como recriar os pedidos na allpost como v2?")?.ref == "ap1")
        #expect(index.twin(ofTitle: "Relatório de vendas do mês") == nil)
        #expect(index.twin(ofTitle: "Recriar pedido de teste na loja") == nil)
        #expect(index.twin(ofTitle: "Cancelar pedido") == nil)
        #expect(index.twin(ofTitle: "Etiqueta") == nil)
        // O próprio aprendizado não é parecido consigo.
        #expect(index.twin(ofTitle: "Recriar pedido na AllPost como V2", except: index.lesson(ref: "ap1")?.id) == nil)
    }

    @Test("A palavra que está em muitos aprendizados pesa menos: duas comuns não trazem o texto, uma rara com outra comum traz")
    func commonWordsWeighLess() {
        var lessons = (1...8).map { Self.lesson($0, "Pedido com nota parada \($0 == 1 ? "na Sefaz" : "caso \($0)")") }
        lessons.append(Self.lesson(9, "Pedido duplicado na Nuvemshop"))
        let common = LessonSearch.rank(lessons, against: "tem um pedido com a nota errada")
        #expect(common.allSatisfy { !$0.isStrong })
        let rare = LessonSearch.rank(lessons, against: "apareceu pedido duplicado de novo")
        #expect(rare.first?.lesson.ref == "ap9" && rare.first?.isStrong == true)
        #expect(rare.filter(\.isStrong).count == 1)
    }

    @Test("A saída do turno traz os aprendizados e o pedido de abrir um; a saída antiga, sem os campos, lê vazio")
    func turnOutput() throws {
        let json = #"""
            {"messages":[],"open":{"skills":[],"files":[],"lessons":[" ap3 ",""]},
             "lessons":[{"ref":"","title":"Recriar pedido como V2","text":"Pela rota X.","demand":"d48"},{"ref":"","title":" ","text":"","demand":""}],
             "memory":{"update":false,"text":""}}
            """#
        let output = try OrbitaJSON.decode(TurnOutput.self, from: json)
        #expect(output.open.lessons == ["ap3"] && !output.open.isEmpty)
        #expect(output.lessons == [TurnOutput.LessonNote(title: "Recriar pedido como V2", text: "Pela rota X.", demand: "d48")])

        let old = try OrbitaJSON.decode(TurnOutput.self, from: #"{"messages":[],"memory":{"update":false,"text":""}}"#)
        #expect(old.lessons.isEmpty && old.open.isEmpty)
        #expect(TurnOutput.jsonSchema.contains(#""lessons""#))
    }

    @Test("O aprendizado vai e volta em JSON")
    func roundTrip() throws {
        let lesson = Lesson(number: 7, title: "Título", text: "Texto", author: .agent(AgentID("saturno")), demand: 48, createdAt: Self.date)
        #expect(try OrbitaJSON.decode(Lesson.self, from: OrbitaJSON.encode(lesson)) == lesson)

        var used = lesson
        used.uses = 4
        used.lastUsedAt = Self.date.addingTimeInterval(60)
        let json = try OrbitaJSON.encodeString(used)
        #expect(try OrbitaJSON.decode(Lesson.self, from: json) == used)
        // O que foi gravado antes da contagem de uso lê com zero.
        let before = try #require(try JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any])
            .filter { $0.key != "uses" && $0.key != "lastUsedAt" }
        let old = try OrbitaJSON.decode(Lesson.self, from: JSONSerialization.data(withJSONObject: before))
        #expect(old.uses == 0 && old.lastUsedAt == nil && old.title == lesson.title)
    }
}
