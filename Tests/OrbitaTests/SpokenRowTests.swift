import Foundation
import Testing
import OrbitaCore
import OrbitaDesign
@testable import Orbita

private let speaker = AgentManifest(
    id: AgentID("proxima"), planet: "Proxima", planetMeaning: "", role: "Escuta WhatsApp", summary: "", orbit: .comunicacao,
    trigger: .event(.message), model: ModelRef(provider: .anthropic, model: "claude-sonnet-5-5"),
    createdAt: .distantPast, updatedAt: .distantPast
)
private let moment = Date(timeIntervalSince1970: 1_796_212_800)

private func verdict(_ verdict: Verdict, confidence: Confidence = .high, summary: String, steps: [ReasoningStep] = [], error: String? = nil) -> Decision {
    Decision(
        agent: speaker.id, input: UUID(), correlationID: UUID(), verdict: verdict, confidence: confidence, summary: summary,
        steps: steps, rulesApplied: [], usage: Usage(model: speaker.model, inputTokens: 0, outputTokens: 0, latencyMs: 0),
        outputs: [], error: error, createdAt: moment
    )
}

private func incoming(_ text: String) -> IncomingMessage {
    IncomingMessage(
        id: "MSG1", chat: "5511900000001@s.whatsapp.net", chatName: "Ana", isGroup: false,
        sender: "5511900000001@s.whatsapp.net", senderName: "Ana", text: text, sentAt: moment
    )
}

private func spoken(_ entry: DecisionEntry, agent: AgentManifest? = speaker) -> String {
    DecisionLogRow(entry: entry, agent: agent, isSelected: false) {}.spokenLabel
}

/// O VoiceOver lê cada linha como uma frase, na ordem em que se entende, sem os símbolos da tela.
@MainActor
@Suite("Linhas faladas · log de decisões")
struct SpokenDecisionRowTests {
    private let time = DayLabel.time(moment)

    @Test("Tarefa criada de uma mensagem: quem, o quê, quando, a mensagem, o resumo e a confiança")
    func task() {
        let entry = DecisionEntry(
            decision: verdict(.task, summary: "Tarefa criada: Enviar orçamento revisado"),
            message: incoming("Consegue me mandar o orçamento até amanhã?")
        )
        #expect(spoken(entry) == "Proxima criou uma tarefa às \(time). “Consegue me mandar o orçamento até amanhã?”. Tarefa criada: Enviar orçamento revisado. Confiança alta.")
    }

    @Test("Alerta urgente diz o nível; sem mensagem, o resumo não se repete")
    func urgentAlert() {
        let entry = DecisionEntry(decision: verdict(.alert, confidence: .medium, summary: "Impressora 2 parou"), urgency: .urgent)
        #expect(spoken(entry) == "Proxima emitiu um alerta às \(time). Urgente. Impressora 2 parou. Confiança média.")
    }

    @Test("Falha diz o motivo e não inventa confiança")
    func failed() {
        let entry = DecisionEntry(decision: verdict(.failed, summary: "Não decidiu", error: "Orçamento do dia esgotado: 200.000 tokens. Volta à meia-noite."))
        #expect(spoken(entry) == "Proxima não conseguiu decidir às \(time). Não decidiu. Orçamento do dia esgotado: 200.000 tokens. Volta à meia-noite.")
    }

    @Test("Decisão corrigida que virou regra diz as duas coisas")
    func corrected() {
        let ignored = verdict(.ignored, summary: "Conversa casual")
        let entry = DecisionEntry(
            decision: ignored, message: incoming("Manda o boleto?"),
            correction: Correction(decision: ignored.id, expected: .task, createdRule: UUID())
        )
        #expect(spoken(entry) == "Proxima ignorou uma mensagem às \(time). “Manda o boleto?”. Conversa casual. Você corrigiu, virou regra. Confiança alta.")
    }

    @Test("Agente que já saiu do sistema é dito pelo id")
    func unknownAgent() {
        let entry = DecisionEntry(decision: verdict(.ignored, summary: "Conversa casual"))
        #expect(spoken(entry, agent: nil).hasPrefix("Proxima ignorou uma mensagem às \(time)."))
    }
}

@MainActor
@Suite("Linhas faladas · tarefas")
struct SpokenTaskRowTests {
    private func spoken(_ task: TaskItem) -> String {
        TaskRow(task: task, isSelected: false, agentName: { _ in "Proxima" }, now: moment, select: {}, toggle: {}).spokenLabel
    }

    @Test("Tarefa simples: o título e quem criou")
    func plain() {
        #expect(spoken(TaskItem(title: "Pagar boleto", origin: TaskOrigin(agents: [speaker.id]))) == "Pagar boleto, Proxima")
        #expect(spoken(TaskItem(title: "Pagar boleto")) == "Pagar boleto")
    }

    @Test("Tarefa de código urgente com prompt pronto: tudo por extenso, sem símbolo")
    func code() {
        let task = TaskItem(
            title: "Corrigir o cálculo do frete", due: moment, urgency: .urgent, needsCode: true, status: .promptReady,
            origin: TaskOrigin(senderName: "Ana")
        )
        let text = spoken(task)
        #expect(text == "Corrigir o cálculo do frete, tarefa de código, prompt pronto, urgente, Ana, \(DayLabel.text(for: moment, relativeTo: moment))")
        #expect(text.rangeOfCharacter(from: CharacterSet(charactersIn: "●◌·</>")) == nil)
    }

    @Test("Feita: não diz urgente e diz quando foi feita")
    func done() {
        let task = TaskItem(title: "Pagar boleto", urgency: .urgent, status: .done, completedAt: moment)
        #expect(spoken(task) == "Pagar boleto, feita \(DayLabel.text(for: moment, relativeTo: moment))")
    }
}
