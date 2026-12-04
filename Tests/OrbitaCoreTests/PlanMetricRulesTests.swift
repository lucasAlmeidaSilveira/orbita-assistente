import Foundation
import Testing
@testable import OrbitaCore

@Suite("Métricas do Claude Code: condições e ligações")
struct PlanMetricRulesTests {
    /// Disparado por métrica, como um vigia dos limites.
    private let vigia = Fixtures.manifest(
        id: "vigia", planet: "Vigia", trigger: .event(.metric), sources: [], filters: [],
        permissions: [.notify], outputs: [.alert]
    )
    private let kepler = Fixtures.manifest(
        id: "kepler", planet: "Kepler", trigger: .event(.task), sources: [], filters: [],
        permissions: [.createTasks]
    )

    private var rules: TrajectoryRules { TrajectoryRules(agents: [vigia, kepler]) }

    private func link(_ condition: String?, to agent: String = "vigia", id: UUID = UUID()) -> Trajectory {
        Trajectory(
            id: id, from: .source(.claudeCode), to: AgentID(agent), carries: [.metric],
            condition: condition.map { Rule(kind: .condition, text: $0) }
        )
    }

    @Test("As duas frases de métrica: texto, limiar e o menu do tipo")
    func presets() {
        #expect(ConditionPreset.above70.rawValue == "Só quando passar de 70%")
        #expect(ConditionPreset.above90.rawValue == "Só quando passar de 90%")
        #expect(ConditionPreset.presets(for: .metric) == [.above70, .above90])
        #expect(ConditionPreset.above70.threshold == 70)
        #expect(ConditionPreset.above90.threshold == 90)
        #expect(ConditionPreset.urgentTask.threshold == nil)
        #expect(ConditionPreset(text: "  so quando PASSAR de 90% ") == .above90)
        #expect(ConditionPreset.above90.unmet == "leitura abaixo de 90%")
    }

    @Test("Cruza só subindo, da leitura de baixo para a do limiar ou acima")
    func crossing() {
        let preset = ConditionPreset.above90
        #expect(preset.crossed(from: 89.9, to: 90))
        #expect(preset.crossed(from: 0, to: 100))
        #expect(!preset.crossed(from: 90, to: 95), "já estava acima")
        #expect(!preset.crossed(from: 95, to: 89), "descendo")
        #expect(!preset.crossed(from: 50, to: 89.9), "não chegou")
        #expect(!preset.crossed(from: nil, to: 95), "sem anterior, a leitura só serve de base")
        #expect(ConditionPreset.above70.crossed(from: 69, to: 70))
        #expect(!ConditionPreset.urgentTask.crossed(from: 0, to: 100))
    }

    @Test("No agente, a frase olha o nível; métrica que não é porcentagem fica com o modelo")
    func holds() {
        func metric(_ value: Double, unit: String = "%") -> EventPayload {
            .metric(MetricSample(name: "plan.session", value: value, unit: unit, at: Date(timeIntervalSince1970: 0)))
        }
        #expect(ConditionPreset.above90.holds(for: metric(93)) == true)
        #expect(ConditionPreset.above90.holds(for: metric(90)) == true)
        #expect(ConditionPreset.above90.holds(for: metric(74)) == false)
        #expect(ConditionPreset.above70.holds(for: metric(74)) == true)
        #expect(ConditionPreset.above90.holds(for: metric(128, unit: "")) == nil)
        #expect(ConditionPreset.above90.holds(for: .tick(ScheduledTick(firedAt: Date(timeIntervalSince1970: 0), label: "x"))) == nil)
    }

    @Test("A fonte Claude Code produz métricas e se chama Claude Code")
    func produces() {
        #expect(rules.produces(.source(.claudeCode)) == [.metric])
        #expect(rules.carries(from: .source(.claudeCode), to: AgentID("vigia")) == [.metric])
        #expect(rules.carries(from: .source(.claudeCode), to: AgentID("kepler")) == [])
        #expect(rules.name(of: .source(.claudeCode)) == "Claude Code")
        #expect(rules.name(of: .source(.whatsapp)) == "WhatsApp")
        #expect(rules.name(of: .source(.system)) == "Sistema")
    }

    @Test("Critério de aceite: trajetória da fonte sem condição pronta é recusada com o motivo; com ela, é aceita")
    func refusesWithoutThreshold() {
        let refusal = "A fonte Claude Code publica a cada leitura: escolha Só quando passar de 70% ou de 90%."
        #expect(rules.refusal(for: link(nil)) == refusal)
        #expect(rules.refusal(for: link("Só quando estiver alto")) == refusal)
        #expect(rules.refusal(for: link("Só quando a urgência for URGENTE")) == refusal)
        #expect(rules.refusal(for: [link(nil)], current: []) == refusal)
        #expect(rules.refusal(for: link("Só quando passar de 90%")) == nil)
        #expect(rules.refusal(for: link("Só quando passar de 70%")) == nil)
        #expect(rules.refusal(for: [link("Só quando passar de 90%")], current: []) == nil)

        // Condição desligada vale como nenhuma.
        var off = link("Só quando passar de 90%")
        off.condition?.isEnabled = false
        #expect(rules.refusal(for: off) == refusal)

        // Tirar a condição de uma ligação que já existe também é recusado: a ligação é a mesma,
        // mas passaria a entregar cada leitura.
        let id = UUID()
        let current = [link("Só quando passar de 90%", id: id)]
        #expect(rules.refusal(for: [link(nil, id: id)], current: current) == refusal)
        #expect(rules.refusal(for: [link("Só quando passar de 70%", id: id)], current: current) == nil)
        // O tipo continua conferido antes da condição.
        #expect(rules.refusal(for: link("Só quando passar de 90%", to: "kepler"))?.hasPrefix("Claude Code produz métrica") == true)
    }

    @Test("A frase de limiar só conta ligada e entre as duas de métrica")
    func threshold() {
        #expect(TrajectoryRules.threshold(of: link("Só quando passar de 90%")) == .above90)
        #expect(TrajectoryRules.threshold(of: link("so quando passar de 70%")) == .above70)
        #expect(TrajectoryRules.threshold(of: link("Só tarefas com prazo")) == nil)
        #expect(TrajectoryRules.threshold(of: link(nil)) == nil)
    }

    @Test("A ligação nova que sai do Claude Code já nasce com a condição de 90% e passa; a do WhatsApp nasce sem")
    func newTrajectory() throws {
        let made = try #require(rules.newTrajectory(from: .source(.claudeCode), to: AgentID("vigia")))
        #expect(made.carries == [.metric])
        #expect(made.condition?.text == ConditionPreset.above90.rawValue)
        #expect(made.condition?.isEnabled == true)
        #expect(TrajectoryRules.threshold(of: made) == .above90)
        #expect(rules.refusal(for: [made], current: []) == nil)
        // Sem tipo em comum, nada a criar.
        #expect(rules.newTrajectory(from: .source(.claudeCode), to: AgentID("kepler")) == nil)

        let listener = Fixtures.manifest(id: "proxima", planet: "Proxima", trigger: .event(.message), sources: [SourceRef(source: .whatsapp)], filters: [])
        let whatsapp = try #require(TrajectoryRules(agents: [listener]).newTrajectory(from: .source(.whatsapp), to: AgentID("proxima")))
        #expect(whatsapp.condition == nil)
    }

    @Test("Etapa 10: o lançamento liga cada fonte do agente novo pela regra do Fluxo: o Claude Code com 90%, o WhatsApp sem condição, uma vez cada")
    func sourceTrajectoriesOnLaunch() throws {
        let farol = Fixtures.manifest(
            id: "farol", planet: "Farol", trigger: .event(.metric),
            sources: [SourceRef(source: .claudeCode), SourceRef(source: .claudeCode)], filters: [],
            permissions: [.notify], outputs: [.alert]
        )
        let listener = Fixtures.manifest()
        let rules = TrajectoryRules(agents: [vigia, kepler, farol, listener])
        let links = rules.sourceTrajectories(for: farol)
        #expect(links.count == 1, "a fonte repetida no rascunho liga uma vez só")
        let link = try #require(links.first)
        #expect(link.from == .source(.claudeCode) && link.to == farol.id && link.carries == [.metric])
        #expect(TrajectoryRules.threshold(of: link) == .above90)
        #expect(rules.refusal(for: [link], current: []) == nil)

        let whatsapp = rules.sourceTrajectories(for: listener)
        #expect(whatsapp.map(\.from) == [.source(.whatsapp)])
        #expect(whatsapp.first?.carries == [.message])
        #expect(whatsapp.first?.condition == nil)

        // Sem o gatilho de métrica, a fonte não tem o que entregar: nenhuma ligação (o validador já recusa).
        var wrong = farol
        wrong.trigger = .event(.task)
        #expect(TrajectoryRules(agents: [wrong]).sourceTrajectories(for: wrong).isEmpty)
    }
}
