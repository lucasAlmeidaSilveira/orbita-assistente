import Foundation
import Testing
import OrbitaCore
@testable import OrbitaDesign

@Suite("Empresa: textos de estado")
struct CompanyPresentationTests {
    @Test("Todo estado de agente tem texto, com o símbolo na frente")
    func activity() {
        #expect(CompanyPresentation.activity(.idle).text == "○ EM ESPERA")
        #expect(CompanyPresentation.activity(.working).text == "● TRABALHANDO")
        #expect(CompanyPresentation.activity(.holding(1)).text == "◐ 1 GUARDADA")
        #expect(CompanyPresentation.activity(.holding(3)).text == "◐ 3 GUARDADAS")
        #expect(CompanyPresentation.activity(.failing("Sem login.")).text == "✕ FALHOU")
        #expect(CompanyPresentation.activity(.failing("Sem login.")).tone == .danger)
        #expect(CompanyPresentation.spokenActivity(.holding(3)) == "3 guardadas")
    }

    @Test("O expediente diz o estado e quantas pendências estão guardadas")
    func shift() {
        #expect(CompanyPresentation.shiftLabel(isOn: true, held: 4) == "EXPEDIENTE LIGADO")
        #expect(CompanyPresentation.shiftLabel(isOn: false, held: 0) == "EXPEDIENTE DESLIGADO")
        #expect(CompanyPresentation.shiftLabel(isOn: false, held: 1) == "EXPEDIENTE DESLIGADO · 1 GUARDADA")
        #expect(CompanyPresentation.shiftLabel(isOn: false, held: 12) == "EXPEDIENTE DESLIGADO · 12 GUARDADAS")
        #expect(CompanyPresentation.shiftTip(isOn: false, held: 2).hasSuffix("Há 2 pendências guardadas."))
    }

    @Test("A proposta diz o que é, o estado e o texto inteiro que ela põe")
    func proposal() {
        let draft = AgentDraft(planet: "Calisto", role: "Revisão", context: "Você é a Calisto.", skills: [.code])
        #expect(CompanyPresentation.proposalKind(.createAgent(draft)) == "PROPOSTA · NOVO AGENTE")
        #expect(CompanyPresentation.proposalKind(.editManual("Somos diretos.")) == "PROPOSTA · MANUAL DA EMPRESA")
        #expect(CompanyPresentation.proposalText(.editAgent(AgentID("calisto"), draft))?.text == "Você é a Calisto.")
        #expect(CompanyPresentation.proposalText(.editManual("Somos diretos."))?.label == "Manual")
        let texts = [Proposal.State.pending, .approved, .rejected, .expired, .failed].map { CompanyPresentation.proposalState($0).text }
        #expect(texts == ["◐ ESPERA VOCÊ", "● APROVADA", "○ RECUSADA", "○ NÃO VALE MAIS", "✕ NÃO DEU"])
    }

    @Test("A hora de uma fala sai curta hoje e com o dia nos outros dias")
    func time() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try #require(TimeZone(identifier: "America/Sao_Paulo"))
        let now = try #require(calendar.date(from: DateComponents(year: 2026, month: 12, day: 5, hour: 10, minute: 30)))
        let morning = try #require(calendar.date(from: DateComponents(year: 2026, month: 12, day: 5, hour: 9, minute: 4)))
        let yesterday = try #require(calendar.date(from: DateComponents(year: 2026, month: 12, day: 4, hour: 18, minute: 45)))
        #expect(CompanyPresentation.time(morning, now: now, calendar: calendar) == "09:04")
        #expect(CompanyPresentation.time(yesterday, now: now, calendar: calendar) == "04/12 18:45")
    }

    @Test("O texto de uma fala mantém as quebras de linha e desenha negrito e código")
    func rich() {
        let text = CompanyPresentation.rich("Três **problemas**:\n- um;\n- dois com `código`.")
        #expect(String(text.characters) == "Três problemas:\n- um;\n- dois com código.")
        #expect(text.runs.contains { $0.inlinePresentationIntent == .stronglyEmphasized })
        #expect(text.runs.contains { $0.inlinePresentationIntent == .code })
    }
}
