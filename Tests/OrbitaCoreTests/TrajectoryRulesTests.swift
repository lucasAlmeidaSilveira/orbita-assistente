import Foundation
import Testing
@testable import OrbitaCore

@Suite("TrajectoryRules")
struct TrajectoryRulesTests {
    private let proxima = Fixtures.manifest()
    private let kepler = Fixtures.manifest(
        id: "kepler", planet: "Kepler", trigger: .event(.task), sources: [], filters: [],
        permissions: [.readMessages, .createTasks]
    )
    private let galileo = Fixtures.manifest(
        id: "galileo", planet: "Galileo", trigger: .event(.task), sources: [], filters: [],
        permissions: [.readMessages, .readRepository, .createCodePrompt], outputs: [.codePrompt]
    )
    private let hypatia = Fixtures.manifest(
        id: "hypatia", planet: "Hypatia", trigger: .schedule(cron: "0 18 * * 5"),
        permissions: [.readMessages, .createNotes], outputs: [.summary]
    )
    private let draugr = Fixtures.manifest(
        id: "draugr", planet: "Draugr", permissions: [.readMessages, .notify, .createTasks], outputs: [.alert, .task]
    )
    /// Recebe tarefas e devolve tarefas, como o Kepler: dá para fechar um ciclo com ele.
    private let vesta = Fixtures.manifest(
        id: "vesta", planet: "Vesta", trigger: .event(.task), sources: [], filters: [], permissions: [.createTasks]
    )

    private var rules: TrajectoryRules { TrajectoryRules(agents: [proxima, kepler, galileo, hypatia, draugr, vesta]) }

    private func link(_ from: String, _ to: String, _ carries: Set<PayloadKind>) -> Trajectory {
        let emitter: EmitterID = from == "whatsapp" ? .source(.whatsapp) : .agent(AgentID(from))
        return Trajectory(from: emitter, to: AgentID(to), carries: carries)
    }

    @Test("O que cada nó produz e recebe")
    func producesAndReceives() {
        #expect(rules.produces(.source(.whatsapp)) == [.message])
        #expect(rules.produces(.source(.system)) == [])
        #expect(rules.produces(.agent(AgentID("draugr"))) == [.alert, .task])
        #expect(rules.produces(.lume) == [])
        #expect(rules.receives(AgentID("proxima")) == [.message])
        #expect(rules.receives(AgentID("kepler")) == [.task])
        // Agendada, mas escuta o WhatsApp: recebe mensagens como dado.
        #expect(rules.receives(AgentID("hypatia")) == [.message])
        #expect(rules.receives(AgentID("plutao")) == [])
    }

    @Test("Uma ligação nova leva o que a origem produz e o destino recebe")
    func carries() {
        #expect(rules.carries(from: .agent(AgentID("draugr")), to: AgentID("kepler")) == [.task])
        #expect(rules.carries(from: .source(.whatsapp), to: AgentID("hypatia")) == [.message])
        #expect(rules.carries(from: .agent(AgentID("galileo")), to: AgentID("proxima")) == [])
    }

    @Test("Compatibilidade com os agentes da carga e o Draugr")
    func matrix() {
        let valid = [
            link("whatsapp", "proxima", [.message]), link("whatsapp", "hypatia", [.message]),
            link("proxima", "kepler", [.task]), link("kepler", "galileo", [.task]),
            link("draugr", "kepler", [.task]), link("proxima", "galileo", [.task]),
        ]
        for trajectory in valid {
            #expect(rules.refusal(for: trajectory) == nil, "\(trajectory.from.wireValue) → \(trajectory.to.rawValue)")
        }
        let invalid = [
            link("galileo", "proxima", [.codePrompt]), link("draugr", "kepler", [.alert]),
            link("whatsapp", "kepler", [.message]), link("hypatia", "kepler", [.summary]),
            link("draugr", "kepler", []),
        ]
        for trajectory in invalid {
            #expect(rules.refusal(for: trajectory) != nil, "\(trajectory.from.wireValue) → \(trajectory.to.rawValue)")
        }
    }

    @Test("A recusa explica o que cada lado produz e recebe")
    func explanations() {
        #expect(rules.refusal(for: link("draugr", "proxima", [.alert])) == "Draugr produz tarefa e alerta; Proxima só recebe mensagem.")
        #expect(rules.refusal(for: link("galileo", "kepler", [.codePrompt])) == "Galileo produz prompt; Kepler só recebe tarefa.")
        let silent = Fixtures.manifest(id: "muda", planet: "Muda", trigger: .manual, sources: [], filters: [], permissions: [], outputs: [])
        let withSilent = TrajectoryRules(agents: [proxima, silent])
        #expect(withSilent.refusal(for: link("muda", "proxima", [.message])) == "Muda não produz nada que siga adiante; Proxima só recebe mensagem.")
        #expect(withSilent.refusal(for: link("proxima", "muda", [.task])) == "Proxima produz tarefa; Muda não recebe eventos por trajetória.")
        #expect(rules.refusal(for: link("kepler", "kepler", [.task]))?.contains("si mesmo") == true)
        #expect(rules.refusal(for: link("whatsapp", "plutao", [.message])) == "A trajetória aponta para um agente que não existe: “plutao”.")
    }

    @Test("Ligação repetida é recusada")
    func duplicate() {
        let current = [link("proxima", "kepler", [.task])]
        #expect(rules.refusal(for: current + [link("proxima", "kepler", [.task])], current: current) == "Proxima já alimenta Kepler.")
        #expect(rules.refusal(for: [link("whatsapp", "proxima", [.message]), link("whatsapp", "proxima", [.message])], current: [])
            == "WhatsApp já alimenta Proxima.")
    }

    @Test("A → B → A é recusado com o caminho; caminho maior também")
    func cycles() {
        let current = [link("kepler", "vesta", [.task])]
        #expect(rules.refusal(for: current + [link("vesta", "kepler", [.task])], current: current)
            == "Isso fecharia o ciclo Vesta → Kepler → Vesta. Ciclos ficam de fora até existir o orçamento por agente.")

        let chain = [link("proxima", "kepler", [.task]), link("kepler", "vesta", [.task]), link("vesta", "galileo", [.task])]
        let closing = link("galileo", "kepler", [.task])
        // O Galileo não produz tarefa: a recusa por tipo vem antes do ciclo.
        #expect(rules.refusal(for: chain + [closing], current: chain)?.contains("ciclo") == false)
        let draugrLoop = [link("draugr", "kepler", [.task]), link("kepler", "vesta", [.task])]
        #expect(rules.cycle(through: link("vesta", "kepler", [.task]), in: draugrLoop + [link("vesta", "kepler", [.task])])
            == [.agent(AgentID("vesta")), .agent(AgentID("kepler")), .agent(AgentID("vesta"))])
        // Um caminho que não volta não é ciclo.
        #expect(rules.refusal(for: chain, current: []) == nil)
    }

    @Test("Trajetória antiga que não mudou passa; pausar ou trocar a condição não a confere de novo")
    func legacyUnchanged() {
        // Gravada antes destas regras: o Galileo não produz tarefa.
        let legacy = link("galileo", "kepler", [.task])
        #expect(rules.refusal(for: [legacy, link("proxima", "kepler", [.task])], current: [legacy]) == nil)
        var paused = legacy
        paused.isPaused = true
        paused.condition = Rule(kind: .condition, text: "Só tarefas de código")
        #expect(rules.refusal(for: [paused], current: [legacy]) == nil)
        // Religada (outra carga), é conferida.
        var rewired = legacy
        rewired.carries = [.codePrompt]
        #expect(rules.refusal(for: [rewired], current: [legacy]) == "Galileo produz prompt; Kepler só recebe tarefa.")
    }

    @Test("Lista de tipos em português")
    func kindList() {
        #expect(TrajectoryRules.list([.task]) == "tarefa")
        #expect(TrajectoryRules.list([.task, .alert]) == "tarefa e alerta")
        #expect(TrajectoryRules.list([.summary, .message, .alert]) == "mensagem, alerta e resumo")
        #expect(TrajectoryRules.list([]) == "nada")
    }
}
