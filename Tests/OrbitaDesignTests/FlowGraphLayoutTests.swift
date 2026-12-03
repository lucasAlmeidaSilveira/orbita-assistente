import CoreGraphics
import Foundation
import Testing
import OrbitaCore
@testable import OrbitaDesign

private func agent(
    _ planet: String, orbit: Orbit, trigger: Trigger = .event(.message), outputs: Set<PayloadKind> = [.task],
    enabled: Bool = true, order: Int = 0
) -> AgentManifest {
    let created = Date(timeIntervalSince1970: TimeInterval(order))
    return AgentManifest(
        id: AgentID(planet: planet), planet: planet, planetMeaning: "", role: "Função", summary: "", orbit: orbit,
        trigger: trigger, model: ModelRef(provider: .anthropic, model: "claude-haiku-5-5"), outputs: outputs,
        isEnabled: enabled, createdAt: created, updatedAt: created
    )
}

private func link(_ from: String, _ to: String, _ carries: Set<PayloadKind>, paused: Bool = false) -> Trajectory {
    let emitter: EmitterID = from == "whatsapp" ? .source(.whatsapp) : .agent(AgentID(from))
    return Trajectory(from: emitter, to: AgentID(to), carries: carries, isPaused: paused)
}

/// O que está na carga inicial, mais o Draugr ligado ao Kepler.
private enum Seed {
    static let proxima = agent("Proxima", orbit: .comunicacao, order: 1)
    static let kepler = agent("Kepler", orbit: .projetos, trigger: .event(.task), order: 2)
    static let galileo = agent("Galileo", orbit: .projetos, trigger: .event(.task), outputs: [.codePrompt], order: 3)
    static let hypatia = agent("Hypatia", orbit: .comunicacao, trigger: .schedule(cron: "0 18 * * 5"), outputs: [.summary], enabled: false, order: 4)
    static let draugr = agent("Draugr", orbit: .comunicacao, outputs: [.alert, .task], order: 5)

    static let agents = [proxima, kepler, galileo, hypatia, draugr]
    static let trajectories = [
        link("whatsapp", "proxima", [.message]), link("proxima", "kepler", [.task]), link("kepler", "galileo", [.task]),
        link("whatsapp", "hypatia", [.message]), link("whatsapp", "draugr", [.message]), link("draugr", "kepler", [.task]),
    ]
    static var layout: FlowGraphLayout { FlowGraphLayout(.init(agents: agents, trajectories: trajectories)) }
}

@Suite("FlowGraphLayout")
struct FlowGraphLayoutTests {
    private func frame(_ layout: FlowGraphLayout, _ id: String) throws -> CGRect {
        try #require(layout.node(.agent(AgentID(id)))).frame
    }

    @Test("Proxima → Kepler → Galileo dá três colunas de agentes; Fontes e Saídas nas pontas")
    func depthColumns() throws {
        let layout = Seed.layout
        #expect(try frame(layout, "proxima").minX == 200)
        #expect(try frame(layout, "draugr").minX == 200)
        #expect(try frame(layout, "kepler").minX == 460)
        #expect(try frame(layout, "galileo").minX == 720)
        #expect(layout.node(.source(.whatsapp))?.frame.minX == 24)
        #expect(layout.columns.map(\.title) == ["FONTES", "AGENTES", "AGENTES", "AGENTES", "SAÍDAS"])
        // Três colunas não cabem em 880: a área cresce e a tela rola.
        let tasks = try #require(layout.node(.output(.tasks)))
        #expect(tasks.frame.minX == 972)
        #expect(layout.size.width == tasks.frame.maxX + 28)
    }

    @Test("Faixas na ordem das órbitas; sem nó, a faixa encolhe para 32")
    func lanes() {
        let layout = Seed.layout
        #expect(layout.lanes.map(\.orbit) == [.comunicacao, .projetos, .maquina])
        #expect(layout.lanes[2].isCollapsed)
        #expect(layout.lanes[2].frame.height == 32)
        #expect(!layout.lanes[0].isCollapsed)
        // Três cartões: 3 × 64 + 2 × 24 + 36 de cada lado.
        #expect(layout.lanes[0].frame.height == 312)
        #expect(layout.lanes[1].frame.minY == layout.lanes[0].frame.maxY + 8)
        #expect(layout.columnTitleY == layout.lanes[2].frame.maxY + 8)
    }

    @Test("Cada nó fica dentro da própria faixa")
    func nodesInsideLanes() {
        let layout = Seed.layout
        for node in layout.nodes {
            let lane = layout.lanes.first { $0.orbit == node.orbit }
            #expect(lane.map { $0.frame.minY <= node.frame.minY && node.frame.maxY <= $0.frame.maxY } == true, "\(node.id)")
        }
    }

    @Test("Ligação a uma saída só quando nenhuma trajetória do agente leva o tipo")
    func outputLinks() {
        let layout = Seed.layout
        let outputs = Set(layout.edges.compactMap { edge -> String? in
            guard case .output(let agent, let output) = edge.id else { return nil }
            return "\(agent.rawValue)>\(output.rawValue)"
        })
        // O Proxima e o Kepler entregam tarefas adiante; o Draugr leva tarefa ao Kepler, mas o alerta vai às Notificações.
        #expect(outputs == ["galileo>tasks", "draugr>notifications", "hypatia>notes"])
        #expect(layout.node(.output(.widgets)) == nil)
        // A saída fica na faixa e na altura de quem a alimenta.
        let notifications = layout.node(.output(.notifications))
        #expect(notifications?.orbit == .comunicacao)
        #expect(notifications?.frame.midY == layout.node(.agent(AgentID("draugr")))?.frame.midY)
    }

    @Test("Rótulo com o tipo e a contagem; só dado fica sem contagem; pausada e eclipse ficam paradas")
    func labels() throws {
        let toKepler = Seed.trajectories[5]
        let toHypatia = Seed.trajectories[3]
        let layout = FlowGraphLayout(.init(
            agents: Seed.agents, trajectories: Seed.trajectories,
            counts: [.trajectory(toKepler.id): 2, .trajectory(toHypatia.id): 9, .output(AgentID("draugr"), .notifications): 1]
        ))
        #expect(layout.edge(.trajectory(toKepler.id))?.label == "tarefa · 2")
        #expect(layout.edge(.trajectory(toHypatia.id))?.label == "mensagem")
        #expect(layout.edge(.output(AgentID("draugr"), .notifications))?.label == "alerta · 1")
        #expect(layout.edge(.trajectory(toHypatia.id))?.isPaused == true)
        #expect(layout.edge(.output(AgentID("hypatia"), .notes))?.isPaused == true)
        #expect(layout.edge(.trajectory(toKepler.id))?.isPaused == false)
        #expect(FlowGraphLayout.label([.alert, .task], count: 1) == "tarefa, alerta · 1")

        // A curva sai da porta de saída e chega à de entrada, na horizontal.
        let edge = try #require(layout.edge(.trajectory(toKepler.id)))
        let draugr = try frame(layout, "draugr")
        let kepler = try frame(layout, "kepler")
        #expect(edge.curve.start == CGPoint(x: draugr.maxX, y: draugr.midY))
        #expect(edge.curve.end == CGPoint(x: kepler.minX, y: kepler.midY))
        #expect(edge.curve.control1.y == edge.curve.start.y)
        #expect(edge.curve.control2.y == edge.curve.end.y)
    }

    @Test("Ponto da tela com zoom volta ao espaço do layout")
    func layoutPoint() {
        #expect(FlowGraphLayout.layoutPoint(CGPoint(x: 300, y: 150), zoom: 100) == CGPoint(x: 300, y: 150))
        #expect(FlowGraphLayout.layoutPoint(CGPoint(x: 300, y: 150), zoom: 150) == CGPoint(x: 200, y: 100))
        #expect(FlowGraphLayout.layoutPoint(CGPoint(x: 100, y: 40), zoom: 50) == CGPoint(x: 200, y: 80))
        // Ida e volta: o que a tela desenha em (x·z, y·z) cai de novo em (x, y).
        let point = CGPoint(x: 437, y: 211)
        for zoom in stride(from: 50, through: 200, by: 10) {
            let scale = CGFloat(zoom) / 100
            let back = FlowGraphLayout.layoutPoint(CGPoint(x: point.x * scale, y: point.y * scale), zoom: zoom)
            #expect(abs(back.x - point.x) < 0.001 && abs(back.y - point.y) < 0.001)
        }
    }

    @Test("Rótulos que aparecem não se sobrepõem; fonte e saída curta ficam sem rótulo")
    func labelsApart() {
        let layout = Seed.layout
        let shown = layout.edges.filter(\.showsLabel)
        for (index, edge) in shown.enumerated() {
            for other in shown.dropFirst(index + 1) {
                #expect(!edge.labelFrame.intersects(other.labelFrame), "\(edge.label) × \(other.label)")
            }
        }
        #expect(!layout.edges.contains { if case .source = $0.from { $0.showsLabel } else { false } })
        // Entre agentes, sempre; o Galileo está colado nas Saídas (52 pt): sem rótulo.
        #expect(layout.edge(.trajectory(Seed.trajectories[5].id))?.showsLabel == true)
        #expect(layout.edge(.output(AgentID("galileo"), .tasks))?.showsLabel == false)
        #expect(layout.edge(.output(AgentID("draugr"), .notifications))?.showsLabel == true)
    }

    @Test("Oito agentes numa faixa não se sobrepõem")
    func eightInALane() {
        let agents = (1...8).map { agent("Astro \($0)", orbit: .maquina, order: $0) }
        let layout = FlowGraphLayout(.init(agents: agents, trajectories: agents.map { link("whatsapp", $0.id.rawValue, [.message]) }))
        let frames = layout.nodes.filter { if case .agent = $0.id { true } else { false } }.map(\.frame)
        #expect(frames.count == 8)
        for (index, frame) in frames.enumerated() {
            for other in frames.dropFirst(index + 1) { #expect(!frame.intersects(other)) }
        }
        let lane = layout.lanes[2].frame
        #expect(frames.allSatisfy { lane.contains($0) })
        // A fonte vai para a faixa de quem ela alimenta; a de Comunicação fica vazia.
        #expect(layout.node(.source(.whatsapp))?.orbit == .maquina)
        #expect(layout.lanes[0].isCollapsed)
    }

    @Test("Sem agente na Comunicação e o WhatsApp sem ligação, a faixa encolhe e a fonte vai para a primeira com agente")
    func unlinkedSourceLane() {
        let layout = FlowGraphLayout(.init(agents: [Seed.kepler], trajectories: []))
        #expect(layout.lanes[0].isCollapsed)
        #expect(layout.node(.source(.whatsapp))?.orbit == .projetos)
    }

    @Test("Na faixa, o cartão segue a média de quem o alimenta")
    func barycenter() throws {
        // O Vesta é mais antigo, mas é alimentado pelo Draugr, que fica embaixo do Proxima.
        let vesta = agent("Vesta", orbit: .projetos, trigger: .event(.task), order: 0)
        let layout = FlowGraphLayout(.init(
            agents: [Seed.proxima, Seed.draugr, Seed.kepler, vesta],
            trajectories: [
                link("whatsapp", "proxima", [.message]), link("whatsapp", "draugr", [.message]),
                link("proxima", "kepler", [.task]), link("draugr", "vesta", [.task]),
            ]
        ))
        #expect(try frame(layout, "proxima").minY < frame(layout, "draugr").minY)
        #expect(try frame(layout, "kepler").minY < frame(layout, "vesta").minY)
    }

    @Test("A mesma entrada dá o mesmo resultado, em qualquer ordem dos agentes")
    func deterministic() {
        let first = Seed.layout
        #expect(first == Seed.layout)
        #expect(first == FlowGraphLayout(.init(agents: Seed.agents.reversed(), trajectories: Seed.trajectories)))
    }

    @Test("Cartão arrastado fica onde foi solto; a área cresce para caber")
    func pinned() throws {
        let layout = FlowGraphLayout(.init(
            agents: Seed.agents, trajectories: Seed.trajectories, pinned: [AgentID("draugr"): CGPoint(x: 900, y: 700)]
        ))
        #expect(try frame(layout, "draugr").origin == CGPoint(x: 900, y: 700))
        #expect(layout.size.width >= 900 + 200 + 28)
        #expect(layout.columnTitleY >= 700 + 64)
        let edge = try #require(layout.edge(.trajectory(Seed.trajectories[5].id)))
        #expect(edge.curve.start == CGPoint(x: 1100, y: 732))
    }

    @Test("Agente escondido leva junto as linhas, mas o tipo que ele recebe não vira saída de quem o alimenta")
    func hiddenAgent() {
        let visible = Seed.agents.filter { $0.id != AgentID("kepler") }
        let layout = FlowGraphLayout(.init(agents: visible, trajectories: Seed.trajectories))
        #expect(!layout.edges.contains { $0.to == .agent(AgentID("kepler")) || $0.from == .agent(AgentID("kepler")) })
        #expect(!layout.edges.contains { $0.id == .output(AgentID("proxima"), .tasks) })
    }

    @Test("Igual ao design: duas colunas em 880, saídas a 712 e o rótulo no meio da curva")
    func matchesDesign() throws {
        // No design, o Draugr fica entre o Proxima e a Hypatia: aqui, criado entre os dois.
        let draugr = agent("Draugr", orbit: .comunicacao, outputs: [.alert, .task], order: 3)
        let agents = [Seed.proxima, draugr, Seed.hypatia, Seed.kepler]
        let toKepler = link("draugr", "kepler", [.task])
        let layout = FlowGraphLayout(.init(
            agents: agents,
            trajectories: [
                link("whatsapp", "proxima", [.message]), link("whatsapp", "draugr", [.message]), link("whatsapp", "hypatia", [.message]),
                link("proxima", "kepler", [.task]), toKepler,
            ]
        ))
        #expect(layout.size.width == 880)
        #expect(layout.node(.output(.tasks))?.frame.minX == 712)
        #expect(layout.lanes[1].frame.height == 148)
        let kepler = try frame(layout, "kepler")
        #expect(kepler.midY == layout.lanes[1].frame.midY)
        // Draugr no meio da Comunicação, como no design; o WhatsApp na altura dele.
        let middle = try frame(layout, "draugr")
        #expect(middle.midY == layout.lanes[0].frame.midY)
        #expect(layout.node(.source(.whatsapp))?.frame.midY == middle.midY)
        let curve = try #require(layout.edge(.trajectory(toKepler.id))).curve
        #expect(curve.control1.x == 430)
        #expect(curve.control2.x == 430)
    }
}

@Suite("Textos do Fluxo")
struct FlowTextTests {
    @Test("Estado do cartão com o modelo; pede você e falha sem modelo")
    func cardState() {
        let draugr = agent("Draugr", orbit: .comunicacao)
        #expect(FlowText.cardState(draugr, status: .orbiting) == "● EM ÓRBITA · HAIKU")
        #expect(FlowText.cardState(draugr, status: .eclipse) == "○ ECLIPSE · HAIKU")
        #expect(FlowText.cardState(draugr, status: .waitingForYou) == "◐ PEDE VOCÊ")
        #expect(FlowText.cardState(draugr, status: .failing("sem chave")) == "✕ FALHANDO")
    }

    @Test("Frase do inspetor: chega a cada evento; só dado diz quando é lido")
    func sentence() {
        #expect(FlowText.sentence(from: "Draugr", to: Seed.kepler, destinationName: "Kepler", kinds: [.task])
            == "Cada tarefa de Draugr chega a Kepler.")
        #expect(FlowText.sentence(from: "WhatsApp", to: Seed.hypatia, destinationName: "Hypatia", kinds: [.message])
            == "Hypatia lê cada mensagem de WhatsApp quando roda (sexta 18:00).")
    }

    @Test("Rótulos do VoiceOver, fila agrupada e balão")
    func spokenAndHints() {
        #expect(FlowText.spokenEdge(from: "Draugr", to: "Kepler", kinds: [.task], count: 2, isPaused: false)
            == "Trajetória de Draugr para Kepler, tarefa, 2 hoje")
        #expect(FlowText.spokenEdge(from: "WhatsApp", to: "Hypatia", kinds: [.message], count: nil, isPaused: true)
            == "Trajetória de WhatsApp para Hypatia, mensagem, pausada")
        #expect(FlowText.spokenOutput(from: "Galileo", to: .tasks, kinds: [.codePrompt], count: 3) == "Saída de Galileo para Tarefas, prompt, 3 hoje")
        let saoPaulo = TimeZone(identifier: "America/Sao_Paulo")!
        // 19:30 UTC são 16:30 em São Paulo.
        let pending = PendingDelivery(count: 3, deliverAt: Date(timeIntervalSince1970: 1_796_239_800))
        #expect(FlowText.pending(pending, timeZone: saoPaulo) == "3 esperando a entrega das 16:30")
        #expect(FlowText.dropHint(destination: "Kepler", accepts: [.alert, .task]).detail == "Kepler aceita: tarefa, alerta")
        #expect(FlowText.dropHint(destination: nil, accepts: []).detail == nil)
    }

    @Test("Carga e frases prontas por tipo")
    func payloadAndPresets() {
        #expect(PayloadKind.message.payloadFields == ["texto da mensagem", "remetente", "conversa"])
        #expect(PayloadKind.message.payloadExtra == "+ anexos")
        #expect(PayloadKind.task.conditionPresets.count == 3)
        #expect(PayloadKind.alert.conditionPresets == ["Só quando o nível for URGENTE"])
        #expect(PayloadKind.summary.conditionPresets.isEmpty)
        #expect(ModelRef(provider: .anthropic, model: "claude-sonnet-5-5").shortTag == "SONNET")
    }
}
