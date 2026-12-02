import Foundation
import Testing
import OrbitaCore
@testable import OrbitaDesign

@Suite("Widgets · textos e contas")
struct WidgetTests {
    @Test("Os trechos finais em caixa alta vão para a etiqueta da direita")
    func titleParts() {
        #expect(WidgetText.titleParts("Draugr · Grupo Produção · TESTE · 7 DIAS") == ("Draugr · Grupo Produção", "TESTE · 7 DIAS"))
        #expect(WidgetText.titleParts("RAM · ÚLTIMA HORA") == ("RAM", "ÚLTIMA HORA"))
        #expect(WidgetText.titleParts("Mensagens hoje") == ("Mensagens hoje", nil))
        // O título nunca some inteiro, mesmo todo em caixa alta.
        #expect(WidgetText.titleParts("RAM") == ("RAM", nil))
        // Número sozinho não é etiqueta.
        #expect(WidgetText.titleParts("Pedidos · 2026") == ("Pedidos · 2026", nil))
    }

    @Test("Fração do número com limite: de 0 a 1, sem limite não há barra")
    func fraction() {
        #expect(WidgetText.fraction(value: 72, limit: 90) == 0.8)
        #expect(WidgetText.fraction(value: 135, limit: 90) == 1)
        #expect(WidgetText.fraction(value: -5, limit: 90) == 0)
        #expect(WidgetText.fraction(value: 72, limit: nil) == nil)
        #expect(WidgetText.fraction(value: 72, limit: 0) == nil)
        #expect(WidgetText.fraction(value: .nan, limit: 90) == nil)
        #expect(!WidgetText.isOverLimit(value: 89.9, limit: 90))
        #expect(WidgetText.isOverLimit(value: 90, limit: 90))
        #expect(!WidgetText.isOverLimit(value: 500, limit: nil))
    }

    @Test("Número em português, com a unidade")
    func number() {
        #expect(WidgetText.number(72, unit: "%") == "72%")
        #expect(WidgetText.number(3.46, unit: "GB") == "3,5 GB")
        #expect(WidgetText.number(128, unit: "") == "128")
    }

    @Test("Etiqueta conhecida vira VerdictTag; as outras ficam neutras")
    func tags() {
        #expect(WidgetText.tagStyle("URGENTE") == .urgent)
        #expect(WidgetText.tagStyle("tarefa") == .task)
        #expect(WidgetText.tagStyle("Atenção") == .attention)
        #expect(WidgetText.tagStyle("PEDE VOCÊ") == .asksYou)
        #expect(WidgetText.tagStyle("lote 7") == nil)
        #expect(WidgetText.isMuted(tag: "FALHOU"))
        #expect(!WidgetText.isMuted(tag: "lote 7"))
        #expect(!WidgetText.isMuted(tag: nil))
    }

    @Test("Tarefa: projeto, prazo dito como na conversa e se já foi feita")
    func taskMeta() throws {
        let zone = try #require(TimeZone(identifier: "America/Sao_Paulo"))
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = zone
        let now = Date(timeIntervalSince1970: 1_796_051_520) // terça 15:12
        let tomorrow = try #require(calendar.date(byAdding: .day, value: 1, to: calendar.startOfDay(for: now)))
        var item = TaskItem(title: "Enviar orçamento", due: tomorrow)
        #expect(WidgetText.taskMeta(WidgetTask(item: item, project: "Loja"), now: now, calendar: calendar) == "Loja · amanhã")
        item.due = nil
        #expect(WidgetText.taskMeta(WidgetTask(item: item), now: now, calendar: calendar) == "Caixa geral")
        item.status = .done
        #expect(WidgetText.taskMeta(WidgetTask(item: item, project: "Loja"), now: now, calendar: calendar) == "Loja · feita")
    }

    @Test("WidgetSpec ida e volta em JSON, com a pilha")
    func coding() throws {
        let spec = WidgetSpec.stack([
            .metric(title: "RAM", value: 72, unit: "%", limit: 90),
            .line(title: "RAM", points: [DataPoint(at: Date(timeIntervalSince1970: 0), value: 1)]),
            .list(title: "Teste", items: [ListItem(title: "a", detail: "b", tag: "TAREFA")]),
            .task(UUID()),
        ])
        let data = try JSONEncoder().encode(spec)
        #expect(try JSONDecoder().decode(WidgetSpec.self, from: data) == spec)
    }
}
