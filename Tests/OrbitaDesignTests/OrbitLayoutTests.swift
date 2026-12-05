import AppKit
import CoreGraphics
import Foundation
import Testing
import OrbitaCore
@testable import OrbitaDesign

@Suite("Órbitas: geometria")
struct OrbitLayoutTests {
    private static let layout = OrbitLayout(size: OrbitLayout.designSize)

    private static func ids(_ count: Int) -> [AgentID] {
        (0..<count).map { AgentID("planeta-\($0)") }
    }

    @Test("Os anéis enchem de dentro para fora (2, 3 e 4), e o que sobra se reparte na mesma proporção")
    func ringCounts() {
        #expect(OrbitLayout.ringCounts(for: 0) == [0, 0, 0])
        #expect(OrbitLayout.ringCounts(for: 1) == [1, 0, 0])
        #expect(OrbitLayout.ringCounts(for: 4) == [2, 2, 0])
        #expect(OrbitLayout.ringCounts(for: 9) == [2, 3, 4])
        #expect(OrbitLayout.ringCounts(for: 10) == [2, 3, 5])
        #expect(OrbitLayout.ringCounts(for: 12) == [3, 4, 5])
        #expect(OrbitLayout.ringCounts(for: 18) == [4, 6, 8])
        for count in 0...40 { #expect(OrbitLayout.ringCounts(for: count).reduce(0, +) == count) }
    }

    @Test("Cada planeta fica em cima do anel dele, e quem já estava não sai do lugar quando chega mais um")
    func positions() throws {
        let layout = Self.layout
        var before: [AgentID: CGPoint] = [:]
        for count in 1...9 {
            let ids = Self.ids(count)
            let at = layout.positions(for: ids)
            #expect(at.count == count)
            for (id, point) in before { #expect(at[id] == point, "\(id) mudou de lugar com \(count) planetas") }
            before = at
            // Sobre a elipse do anel: (x/rx)² + (y/ry)² = 1.
            let counts = OrbitLayout.ringCounts(for: count)
            var index = 0
            for ring in 0..<OrbitLayout.ringCount {
                let radii = layout.radii(ofRing: ring)
                for _ in 0..<counts[ring] {
                    let point = try #require(at[ids[index]])
                    let x = (point.x - layout.center.x) / radii.width, y = (point.y - layout.center.y) / radii.height
                    #expect(abs(x * x + y * y - 1) < 0.0001)
                    index += 1
                }
            }
        }
    }

    @Test("Com a equipe cheia, nenhuma esfera encosta em outra nem no Lume, em qualquer tamanho de janela")
    func noOverlap() {
        for size in [OrbitLayout.designSize, CGSize(width: 696, height: 748), CGSize(width: 1400, height: 1100)] {
            let layout = OrbitLayout(size: size)
            for count in [4, 9, 14, 24] {
                let points = Array(layout.positions(for: Self.ids(count)).values) + [layout.center]
                for (index, one) in points.enumerated() {
                    for other in points.dropFirst(index + 1) {
                        #expect(hypot(one.x - other.x, one.y - other.y) > Tokens.Size.planetGraphSelected, "\(count) planetas em \(size)")
                    }
                }
            }
        }
    }

    @Test("A linha entre dois planetas desvia do Lume: a que passaria por cima dele dá a volta por cima")
    func control() {
        let layout = Self.layout
        let center = layout.center
        // Os dois do anel de dentro ficam um de cada lado da estrela.
        let left = layout.position(ring: 0, index: 0, count: 2), right = layout.position(ring: 0, index: 1, count: 2)
        let control = layout.control(from: left, to: right)
        #expect(control.y < center.y)
        #expect(control == layout.control(from: right, to: left))
        // O ponto do meio da curva passa longe da estrela e do nome dela.
        let middle = OrbitLayout.point(from: left, to: right, control: control, at: 0.5)
        #expect(center.y - middle.y > Tokens.Size.coronaInner / 2)
        // Uma linha que não passa perto curva pouco, para o lado de fora.
        let up = layout.position(ring: 1, index: 0, count: 3)
        let gentle = layout.control(from: right, to: up)
        let chord = CGPoint(x: (right.x + up.x) / 2, y: (right.y + up.y) / 2)
        #expect(hypot(gentle.x - center.x, gentle.y - center.y) > hypot(chord.x - center.x, chord.y - center.y))
        #expect(OrbitLayout.point(from: left, to: right, control: control, at: 0) == left)
        #expect(OrbitLayout.point(from: left, to: right, control: control, at: 1) == right)
    }

    @Test("O texto fica embaixo da esfera, a não ser que em cima cruze menos coisa")
    func labelSides() {
        let layout = Self.layout
        let ids = Self.ids(2)
        let top = CGPoint(x: 500, y: 300), bottom = CGPoint(x: 505, y: 420)
        let at = [ids[0]: top, ids[1]: bottom]
        let size = CGSize(width: 100, height: 32)
        let sizes = [ids[0]: size, ids[1]: size]
        // Sem linhas, os dois embaixo.
        #expect(layout.labelSides(for: ids, at: at, sizes: sizes, curves: []) == [ids[0]: .below, ids[1]: .below])
        // Uma linha quase reta entre os dois passa por baixo do de cima: o texto dele sobe.
        let curve = OrbitLayout.Curve(start: top, end: bottom, control: CGPoint(x: 502, y: 360))
        let sides = layout.labelSides(for: ids, at: at, sizes: sizes, curves: [curve])
        #expect(sides == [ids[0]: .above, ids[1]: .below])
        #expect(layout.labelRect(.above, at: top, size: size).maxY == top.y - OrbitLayout.labelDrop)
        #expect(layout.labelRect(.below, at: top, size: size).minY == top.y + OrbitLayout.labelDrop)
        #expect(layout.labelRect(.below, at: top, size: size).midX == top.x)
    }
}

@MainActor
@Suite("Órbitas: sinais")
struct SkySignalsTests {
    private static let signal = SkySignal(start: CGPoint(x: 100, y: 200), end: CGPoint(x: 400, y: 240), control: CGPoint(x: 250, y: 120))

    @Test("Com movimento, um tracejado corre por sinal, de quem chamou para quem responde, sem fim")
    func runs() throws {
        let view = SkySignalsView()
        view.show([Self.signal, Self.signal], isAnimating: true)
        #expect(view.runningCount == 2)
        // Por sinal: o halo, o tracejado e a seta.
        #expect(view.layer?.sublayers?.count == 6)
        let dashes = try #require(view.layer?.sublayers?[1] as? CAShapeLayer)
        let run = try #require(dashes.animation(forKey: "ciclo") as? CABasicAnimation)
        #expect(run.keyPath == "lineDashPhase")
        #expect(run.repeatCount == .infinity)
        #expect(run.duration == Tokens.Motion.beam)
        // A fase diminui: o tracejado anda do começo para o fim da curva.
        #expect((run.toValue as? Double ?? 0) < (run.fromValue as? Double ?? 0))
    }

    @Test("Com Reduzir Movimento o tracejado fica parado, com a seta dizendo o sentido; sem sinal, nada")
    func still() {
        let view = SkySignalsView()
        view.show([Self.signal], isAnimating: false)
        #expect(view.runningCount == 0)
        #expect(view.layer?.sublayers?.count == 3)
        view.show([Self.signal], isAnimating: true)
        #expect(view.runningCount == 1)
        view.show([], isAnimating: true)
        #expect(view.layer?.sublayers?.isEmpty != false)
    }

    @Test("A seta fica na curva, antes da esfera de quem responde, e aponta para ela")
    func arrow() {
        let box = SkySignalsView.arrowPath(for: Self.signal).boundingBox
        let end = Self.signal.end
        let center = CGPoint(x: box.midX, y: box.midY)
        let distance = hypot(center.x - end.x, center.y - end.y)
        #expect(distance > Tokens.Size.planetGraph / 2)
        #expect(distance < Tokens.Size.planetGraph / 2 + Tokens.Size.signalArrow * 3)
        #expect(center.x < end.x)
    }
}

@Suite("Órbitas: textos")
struct OrbitsPresentationTests {
    private static let date = Date(timeIntervalSince1970: 1_796_212_800)
    private static var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "America/Sao_Paulo")!
        return calendar
    }

    @Test("O resumo conta os planetas, as ligações e os sinais de agora")
    func summary() {
        #expect(OrbitsPresentation.summary(agents: 0, relations: 0, calls: 0) == "Só o Lume, por enquanto")
        #expect(OrbitsPresentation.summary(agents: 1, relations: 0, calls: 0) == "1 planeta · nenhuma ligação")
        #expect(OrbitsPresentation.summary(agents: 4, relations: 1, calls: 0) == "4 planetas · 1 ligação")
        #expect(OrbitsPresentation.summary(agents: 4, relations: 5, calls: 1) == "4 planetas · 5 ligações · 1 sinal agora")
        #expect(OrbitsPresentation.summary(agents: 4, relations: 5, calls: 2) == "4 planetas · 5 ligações · 2 sinais agora")
        #expect(OrbitsPresentation.signalsBadge(0) == nil)
        #expect(OrbitsPresentation.signalsBadge(1) == "● 1 SINAL")
        #expect(OrbitsPresentation.signalsBadge(3) == "● 3 SINAIS")
    }

    @Test("A ligação diz quantas conversas e a hora da última; o sinal diz quem chamou quem e onde")
    func lines() {
        let talks = [0, 420].map { offset in
            Conversation(kind: .team(topic: "Tema"), createdAt: Self.date, updatedAt: Self.date.addingTimeInterval(offset))
        }
        let pair = AgentPair(AgentID("ceres"), AgentID("tita"))
        let now = Self.date.addingTimeInterval(3_600)
        #expect(OrbitsPresentation.relationLine(AgentRelation(pair: pair, conversations: talks), now: now, calendar: Self.calendar) == "2 conversas · última 09:07")
        #expect(OrbitsPresentation.relationLine(AgentRelation(pair: pair, conversations: [talks[0]]), now: now, calendar: Self.calendar) == "1 conversa · última 09:00")
        #expect(OrbitsPresentation.call(from: "Ceres", to: "Titã") == "Ceres chamou Titã")
        #expect(OrbitsPresentation.callDetail(to: "Titã", topic: "Lume cria agentes vagos") == "Titã responde em “Lume cria agentes vagos”")
        #expect(OrbitsPresentation.callDetail(to: "Titã", topic: nil) == "Titã está respondendo")

        let summary = ConversationSummary(conversation: talks[1], lastAuthor: .agent(AgentID("io")), lastText: "No prompt.")
        #expect(OrbitsPresentation.conversationLine(summary, name: { _ in "Io" }, now: now, calendar: Self.calendar) == "09:07 · Io: No prompt.")
        #expect(OrbitsPresentation.conversationLine(ConversationSummary(conversation: talks[1]), name: { _ in nil }, now: now, calendar: Self.calendar) == "09:07")
    }

    @Test("O planeta é lido como uma frase, sem símbolo: o estado, a quem responde e com quem divide conversa")
    func spoken() {
        let agent = Agent(id: AgentID("tita"), planet: "Titã", role: "Engenharia de prompt", context: "Contexto.", createdAt: Self.date)
        #expect(OrbitsPresentation.spokenPlanet(agent, state: "trabalhando", answering: ["Ceres"], linked: ["Ceres", "Io", "Europa"])
            == "Titã, Engenharia de prompt, trabalhando, respondendo a Ceres, na mesma conversa que Ceres, Io e Europa")
        #expect(OrbitsPresentation.spokenPlanet(agent, state: "em espera", answering: [], linked: []) == "Titã, Engenharia de prompt, em espera, sem ligações")
        #expect(OrbitsPresentation.list(["Ceres", "Io"]) == "Ceres e Io")
        #expect(OrbitsPresentation.list(["Ceres"]) == "Ceres")
        // O estado embaixo do nome alarga e dobra a altura do texto.
        let plain = OrbitsPresentation.labelSize(name: "Io", state: nil)
        let busy = OrbitsPresentation.labelSize(name: "Io", state: "● TRABALHANDO")
        #expect(busy.width > plain.width && busy.height == plain.height * 2)
    }
}
