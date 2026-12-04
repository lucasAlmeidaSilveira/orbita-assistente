import Foundation
import Testing
import OrbitaCore
@testable import OrbitaDesign

private func agent(_ planet: String, orbit: Orbit, trigger: Trigger = .event(.message)) -> AgentManifest {
    let created = Date(timeIntervalSince1970: 0)
    return AgentManifest(
        id: AgentID(planet: planet), planet: planet, planetMeaning: "", role: "Função", summary: "", orbit: orbit,
        trigger: trigger, model: ModelRef(provider: .anthropic, model: "claude-haiku-5-5"), outputs: [.task],
        createdAt: created, updatedAt: created
    )
}

@Suite("Textos das ligações")
struct TrajectoryTextTests {
    private let kepler = agent("Kepler", orbit: .projetos, trigger: .event(.task))
    private let hypatia = agent("Hypatia", orbit: .comunicacao, trigger: .schedule(cron: "0 18 * * 5"))

    @Test("Frase do inspetor: chega a cada evento; só dado diz quando é lido")
    func sentence() {
        #expect(TrajectoryText.sentence(from: "Draugr", to: kepler, destinationName: "Kepler", kinds: [.task])
            == "Cada tarefa de Draugr chega a Kepler.")
        #expect(TrajectoryText.sentence(from: "WhatsApp", to: hypatia, destinationName: "Hypatia", kinds: [.message])
            == "Hypatia lê cada mensagem de WhatsApp quando roda (sexta 18:00).")
    }

    @Test("Rótulo do VoiceOver de cada ligação no céu")
    func spokenEdge() {
        #expect(TrajectoryText.spokenEdge(from: "Draugr", to: "Kepler", kinds: [.task], isPaused: false)
            == "Trajetória de Draugr para Kepler, tarefa")
        #expect(TrajectoryText.spokenEdge(from: "WhatsApp", to: "Hypatia", kinds: [.message], isPaused: true)
            == "Trajetória de WhatsApp para Hypatia, mensagem, pausada")
    }

    @Test("Fila da entrega agrupada e balão do arraste")
    func pendingAndHint() {
        let saoPaulo = TimeZone(identifier: "America/Sao_Paulo")!
        // 19:30 UTC são 16:30 em São Paulo.
        let pending = PendingDelivery(count: 3, deliverAt: Date(timeIntervalSince1970: 1_796_239_800))
        #expect(TrajectoryText.pending(pending, timeZone: saoPaulo) == "3 esperando a entrega das 16:30")

        let hint = TrajectoryText.dropHint(destination: "Kepler", accepts: [.alert, .task])
        #expect(hint.title == "Solte num planeta para ligar")
        #expect(hint.detail == "Kepler aceita: tarefa, alerta")
        #expect(TrajectoryText.dropHint(destination: "Hypatia", accepts: []).detail == "Hypatia não recebe eventos por trajetória")
        #expect(TrajectoryText.dropHint(destination: nil, accepts: []).detail == nil)
    }

    @Test("Carga e frases prontas por tipo")
    func payloadAndPresets() {
        #expect(PayloadKind.message.payloadFields == ["texto da mensagem", "remetente", "conversa"])
        #expect(PayloadKind.message.payloadExtra == "+ anexos")
        #expect(PayloadKind.task.conditionPresets.count == 3)
        #expect(PayloadKind.alert.conditionPresets == ["Só quando o nível for URGENTE"])
        #expect(PayloadKind.summary.conditionPresets.isEmpty)
    }
}
