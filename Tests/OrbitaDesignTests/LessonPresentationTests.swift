import Foundation
import Testing
import OrbitaCore
@testable import OrbitaDesign

@Suite("Aprendizados: textos da tela")
struct LessonPresentationTests {
    private static var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "America/Sao_Paulo")!
        return calendar
    }

    private static let date = Date(timeIntervalSince1970: 1_796_212_800)

    @Test("A linha do aprendizado diz a referência, quem escreveu, a demanda em que nasceu e quando")
    func line() {
        let now = Self.date.addingTimeInterval(3 * 86_400)
        let byAgent = Lesson(number: 3, title: "Título", text: "Texto", author: .agent(AgentID("saturno")), demand: 48, createdAt: Self.date)
        let stamp = CompanyPresentation.time(Self.date, now: now, calendar: Self.calendar)
        #expect(
            CompanyPresentation.lessonLine(byAgent, now: now, calendar: Self.calendar) { _ in "Saturno" } == "ap3 · Saturno · d48 · \(stamp)"
        )
        let byUser = Lesson(number: 4, title: "Título", text: "Texto", author: .user, createdAt: Self.date)
        #expect(CompanyPresentation.lessonLine(byUser, now: now, calendar: Self.calendar) { _ in nil } == "ap4 · Você · \(stamp)")
    }

    @Test("O uso do aprendizado: em quantos turnos entrou e quando foi o último")
    func use() {
        let now = Self.date.addingTimeInterval(3 * 86_400)
        var lesson = Lesson(number: 3, title: "Título", text: "Texto", author: .user, createdAt: Self.date)
        #expect(CompanyPresentation.lessonUse(lesson, now: now, calendar: Self.calendar) == "ainda não entrou em nenhum turno")
        lesson.uses = 1
        lesson.lastUsedAt = Self.date
        let stamp = CompanyPresentation.time(Self.date, now: now, calendar: Self.calendar)
        #expect(CompanyPresentation.lessonUse(lesson, now: now, calendar: Self.calendar) == "entrou em 1 turno, em \(stamp)")
        lesson.uses = 12
        #expect(CompanyPresentation.lessonUse(lesson, now: now, calendar: Self.calendar) == "entrou em 12 turnos, o último em \(stamp)")
        let today = CompanyPresentation.time(Self.date, now: Self.date, calendar: Self.calendar)
        #expect(CompanyPresentation.lessonUse(lesson, now: Self.date, calendar: Self.calendar) == "entrou em 12 turnos, o último às \(today)")
    }

    @Test("Procurar acha pelas palavras do título, do texto ou pela referência, sem contar maiúscula nem acento; e há o filtro dos que nunca entraram num turno")
    func filter() {
        let lessons = [
            Lesson(number: 1, title: "Recriar pedido como V2", text: "Pela rota da AllPost.", author: .user, createdAt: Self.date, uses: 2),
            Lesson(number: 2, title: "Relatório de vendas", text: "Emissão semanal.", author: .user, createdAt: Self.date),
        ]
        #expect(CompanyPresentation.lessons(lessons, matching: "", unusedOnly: true).map(\.number) == [2])
        #expect(CompanyPresentation.lessons(lessons, matching: "allpost", unusedOnly: true).isEmpty)
        #expect(CompanyPresentation.lessons(lessons, matching: "  ") == lessons)
        #expect(CompanyPresentation.lessons(lessons, matching: "allpost v2").map(\.number) == [1])
        #expect(CompanyPresentation.lessons(lessons, matching: "EMISSAO").map(\.number) == [2])
        #expect(CompanyPresentation.lessons(lessons, matching: "ap2").map(\.number) == [2])
        #expect(CompanyPresentation.lessons(lessons, matching: "etiqueta").isEmpty)
    }
}
