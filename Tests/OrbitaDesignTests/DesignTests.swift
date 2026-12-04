import AppKit
import CoreGraphics
import CoreText
import Foundation
import Testing
import OrbitaCore
@testable import OrbitaDesign

private func manifest(_ planet: String, role: String, orbit: Orbit, trigger: Trigger = .event(.message), model: ModelRef = ModelRef(provider: .anthropic, model: "claude-sonnet-5-5")) -> AgentManifest {
    AgentManifest(
        id: AgentID(planet: planet), planet: planet, planetMeaning: "", role: role, summary: "", orbit: orbit,
        trigger: trigger, model: model, createdAt: .distantPast, updatedAt: .distantPast
    )
}

@Suite("OrbitLayout")
struct OrbitLayoutTests {
    private let layout = OrbitLayout(size: OrbitLayout.designSize)

    @Test("No tamanho do design a escala é 1 e os anéis têm os raios do .dc.html")
    func designSize() {
        #expect(layout.scale == 1)
        #expect(layout.center.y == 380)
        #expect(layout.radii(for: .comunicacao) == CGSize(width: 150, height: 70))
        #expect(layout.radii(for: .projetos) == CGSize(width: 270, height: 128))
        #expect(layout.radii(for: .maquina) == CGSize(width: 390, height: 186))
        #expect(layout.ringRect(for: .maquina).width == 780)
    }

    @Test("Todo planeta fica sobre a elipse da própria órbita", arguments: Orbit.allCases, [1, 2, 3, 5, 8])
    func planetsSitOnTheirRing(orbit: Orbit, count: Int) {
        let radii = layout.radii(for: orbit)
        for index in 0..<count {
            let point = layout.position(orbit: orbit, index: index, count: count)
            let x = (point.x - layout.center.x) / radii.width
            let y = (point.y - layout.center.y) / radii.height
            #expect(abs(x * x + y * y - 1) < 1e-9)
        }
    }

    @Test("Os quatro planetas de exemplo caem perto de onde o design os desenhou")
    func matchesDesignComposition() {
        // Centros no .dc.html, em coordenadas do desenho de 880 de largura (centro em 440).
        let expected: [(Orbit, Int, Int, CGPoint)] = [
            (.comunicacao, 0, 2, CGPoint(x: 299, y: 376)), // Proxima
            (.comunicacao, 1, 2, CGPoint(x: 581, y: 424)), // Hypatia
            (.projetos, 0, 1, CGPoint(x: 575, y: 287)), // Kepler
            (.maquina, 0, 1, CGPoint(x: 102, y: 495)), // o primeiro da órbita Máquina
        ]
        for (orbit, index, count, design) in expected {
            let point = layout.position(orbit: orbit, index: index, count: count)
            let dx = (point.x - layout.center.x) - (design.x - 440)
            let dy = point.y - design.y
            #expect(hypot(dx, dy) < 26, "\(orbit) \(index): \(point)")
        }
    }

    @Test("Planetas da mesma órbita não se sobrepõem", arguments: Orbit.allCases, [2, 3, 4, 5, 6, 9])
    func noOverlap(orbit: Orbit, count: Int) {
        let points = (0..<count).map { layout.position(orbit: orbit, index: $0, count: count) }
        for first in points.indices {
            for second in points.indices where second > first {
                let distance = hypot(points[first].x - points[second].x, points[first].y - points[second].y)
                #expect(distance > Tokens.Size.planetGraphSelected, "\(count) planetas: \(first) e \(second)")
            }
        }
    }

    @Test("A escala acompanha a área e respeita os limites")
    func scaling() {
        let small = OrbitLayout(size: CGSize(width: 694, height: 748)) // janela mínima de 1280×800
        #expect(small.scale < 1)
        #expect(small.ringRect(for: .maquina).minX >= 0)
        #expect(small.ringRect(for: .maquina).maxX <= 694)
        #expect(small.center.x == 347)

        #expect(OrbitLayout(size: CGSize(width: 200, height: 200)).scale == 0.6)
        #expect(OrbitLayout(size: CGSize(width: 4000, height: 3000)).scale == 1.5)
    }

    @Test("O texto vai para o lado com espaço; embaixo quando selecionado")
    func labelSides() {
        #expect(layout.labelSide(for: CGPoint(x: 100, y: 300), isSelected: false) == .trailing)
        #expect(layout.labelSide(for: CGPoint(x: 800, y: 300), isSelected: false) == .leading)
        #expect(layout.labelSide(for: CGPoint(x: 800, y: 300), isSelected: true) == .belowTrailing)
        #expect(layout.labelSide(for: CGPoint(x: 100, y: 300), isSelected: true) == .belowLeading)
        // O Proxima fica à esquerda do Lume, na mesma altura: o texto vai para fora, não por cima da estrela.
        let proxima = layout.position(orbit: .comunicacao, index: 0, count: 2)
        #expect(layout.labelSide(for: proxima, isSelected: false) == .leading)
        let machine = layout.position(orbit: .maquina, index: 0, count: 1)
        #expect(layout.labelSide(for: machine, isSelected: false) == .trailing)
    }

    /// Posições de um céu com `counts` planetas por órbita, ids "órbita-índice".
    private func sky(_ counts: [Orbit: Int]) -> [AgentID: CGPoint] {
        var positions: [AgentID: CGPoint] = [:]
        for (orbit, count) in counts {
            for index in 0..<count {
                positions[AgentID("\(orbit.rawValue)-\(index)")] = layout.position(orbit: orbit, index: index, count: count)
            }
        }
        return positions
    }

    /// Quantos textos cruzam outro texto, uma esfera, o Lume ou saem da área. Sem `sizes`, todo
    /// texto tem o tamanho estimado, o de uma linha de estado longa.
    private func crossings(
        _ positions: [AgentID: CGPoint], _ sides: [AgentID: OrbitLayout.LabelSide], sizes: [AgentID: CGSize] = [:],
        selected: AgentID? = nil, waiting: Set<AgentID> = []
    ) -> [String] {
        let rects = sides.map { id, side in
            (id, layout.labelRect(
                side, at: positions[id]!, isSelected: id == selected, isWaiting: waiting.contains(id),
                size: sizes[id] ?? OrbitLayout.labelEstimate
            ))
        }
        let area = CGRect(origin: .zero, size: layout.size)
        var found: [String] = []
        for (id, rect) in rects {
            if !area.contains(rect) { found.append("\(id) sai da área") }
            if rect.intersection(layout.lumeBox).width > 0 && rect.intersection(layout.lumeBox).height > 0 { found.append("\(id) cruza o Lume") }
            for ring in layout.ringLabelBoxes {
                let cross = rect.intersection(ring)
                if !cross.isNull, cross.width > 0, cross.height > 0 { found.append("\(id) cobre o nome de um anel") }
            }
            for (other, point) in positions where other != id {
                let box = layout.planetBox(at: point, isSelected: other == selected, isWaiting: waiting.contains(other))
                let cross = rect.intersection(box)
                if !cross.isNull, cross.width > 0, cross.height > 0 { found.append("\(id) cobre \(other)") }
            }
            for (other, otherRect) in rects where other.rawValue > id.rawValue {
                let cross = rect.intersection(otherRect)
                if !cross.isNull, cross.width > 0, cross.height > 0 { found.append("\(id) cruza \(other)") }
            }
        }
        return found
    }

    /// Composição do design: dois na Comunicação, dois em Projetos, um na Máquina.
    private let designCounts: [Orbit: Int] = [.comunicacao: 2, .projetos: 2, .maquina: 1]

    @Test("Com até 7 planetas numa órbita, os textos não se cruzam nem cobrem esfera ou Lume", arguments: Orbit.allCases)
    func labelsApart(orbit: Orbit) {
        for count in 1...7 {
            var counts = designCounts
            counts[orbit] = count
            let positions = sky(counts)
            let problems = crossings(positions, layout.labelSides(for: positions))
            #expect(problems.isEmpty, "\(count) em \(orbit.rawValue): \(problems)")
            // O texto inteiro cabe: nenhuma órbita fica com a linha curta.
            #expect(planetLabels(positions).compactOrbits.isEmpty, "\(count) em \(orbit.rawValue)")
        }
    }

    /// A órbita de cada planeta do `sky`, pelo id "órbita-índice".
    private func orbits(_ positions: [AgentID: CGPoint]) -> [AgentID: Orbit] {
        positions.keys.reduce(into: [:]) { result, id in
            result[id] = Orbit(rawValue: String(id.rawValue.split(separator: "-")[0]))
        }
    }

    /// Texto inteiro com o tamanho estimado; curto com um nome longo e "● EM ÓRBITA", medidos.
    private let compactSize = PlanetLabelMetrics.size(name: "Copernico", state: "● EM ÓRBITA", isProminent: false)

    private func planetLabels(_ positions: [AgentID: CGPoint], selected: AgentID? = nil) -> OrbitLayout.PlanetLabels {
        layout.planetLabels(
            for: positions, orbits: orbits(positions),
            sizes: positions.mapValues { _ in OrbitLayout.LabelSizes(full: OrbitLayout.labelEstimate, compact: compactSize) },
            selected: selected
        )
    }

    /// O tamanho de cada texto como a tela desenha: curto nas órbitas cheias.
    private func drawnSizes(_ positions: [AgentID: CGPoint], _ labels: OrbitLayout.PlanetLabels) -> [AgentID: CGSize] {
        let orbits = orbits(positions)
        return positions.keys.reduce(into: [:]) { result, id in
            result[id] = labels.compactOrbits.contains(orbits[id]!) ? compactSize : OrbitLayout.labelEstimate
        }
    }

    @Test("Com 8 ou mais numa órbita, a linha de estado fica curta onde precisa e nada se cruza", arguments: Orbit.allCases)
    func crowdedOrbit(orbit: Orbit) {
        // A Comunicação, o anel menor, cabe até 9; com 10, um texto ainda cobre uma esfera.
        for count in 8...(orbit == .comunicacao ? 9 : 10) {
            var counts = designCounts
            counts[orbit] = count
            let positions = sky(counts)
            let labels = planetLabels(positions)
            let problems = crossings(positions, labels.sides, sizes: drawnSizes(positions, labels))
            #expect(problems.isEmpty, "\(count) em \(orbit.rawValue): \(problems)")
            // A órbita cheia é a primeira a encurtar; a Máquina, a de fora, cabe inteira até 10.
            if !labels.compactOrbits.isEmpty { #expect(labels.compactOrbits.contains(orbit)) }
        }
        var counts = designCounts
        counts[.projetos] = 8
        // Com 8 em Projetos, o texto inteiro de um planeta da Comunicação ainda cobria uma esfera.
        #expect(planetLabels(sky(counts)).compactOrbits == [.projetos, .comunicacao])
    }

    @Test("De 5 a 8 em cada órbita, tudo com a linha curta, nada se cruza")
    func crowdedEverywhere() {
        for count in 5...8 {
            let positions = sky([.comunicacao: count, .projetos: count, .maquina: count])
            let labels = planetLabels(positions)
            let problems = crossings(positions, labels.sides, sizes: drawnSizes(positions, labels))
            #expect(problems.isEmpty, "\(count) em cada: \(problems)")
        }
    }

    /// O que o texto do selecionado cruza sozinho, sem contar os outros textos: esfera, Lume,
    /// nome de anel ou a borda.
    private func ownCrossings(_ side: OrbitLayout.LabelSide, of id: AgentID, _ positions: [AgentID: CGPoint], size: CGSize) -> Int {
        let rect = layout.labelRect(side, at: positions[id]!, isSelected: true, size: size)
        func hits(_ box: CGRect) -> Bool {
            let cross = rect.intersection(box)
            return !cross.isNull && cross.width > 0 && cross.height > 0
        }
        var count = CGRect(origin: .zero, size: layout.size).contains(rect) ? 0 : 1
        if hits(layout.lumeBox) { count += 1 }
        count += layout.ringLabelBoxes.filter(hits).count
        count += positions.filter { $0.key != id && hits(layout.planetBox(at: $0.value)) }.count
        return count
    }

    @Test("Selecionado numa órbita cheia: se embaixo da mira o texto cruza sozinho e em cima não, ele sobe", arguments: Orbit.allCases)
    func selectedInCrowd(orbit: Orbit) {
        let sides: [OrbitLayout.LabelSide] = [.belowTrailing, .belowLeading, .aboveTrailing, .aboveLeading]
        var moved = 0
        for count in 5...8 {
            var counts = designCounts
            counts[orbit] = count
            let positions = sky(counts)
            for id in positions.keys {
                let labels = planetLabels(positions, selected: id)
                let size = drawnSizes(positions, labels)[id]!
                let best = sides.map { ownCrossings($0, of: id, positions, size: size) }.min()!
                let chosen = try! #require(labels.sides[id])
                #expect(ownCrossings(chosen, of: id, positions, size: size) == best, "\(count) em \(orbit.rawValue), \(id): \(chosen)")
                if chosen == .aboveTrailing || chosen == .aboveLeading { moved += 1 }
            }
        }
        #expect(moved > 0, "nenhum selecionado subiu em \(orbit.rawValue)")
        // Com 5 na Comunicação, embaixo da mira o texto da comunicacao-0 cobria a esfera da comunicacao-4.
        var counts = designCounts
        counts[.comunicacao] = 5
        let selected = AgentID("comunicacao-0")
        let side = planetLabels(sky(counts), selected: selected).sides[selected]
        #expect(side == .aboveTrailing || side == .aboveLeading)
    }

    @Test("Selecionar um planeta não muda quais órbitas ficam com a linha curta")
    func compactIgnoresSelection() {
        var counts = designCounts
        counts[.projetos] = 8
        let positions = sky(counts)
        let base = planetLabels(positions).compactOrbits
        for id in positions.keys {
            #expect(planetLabels(positions, selected: id).compactOrbits == base, "\(id)")
        }
    }

    @Test("Até quatro em cada órbita ao mesmo tempo, com um selecionado e um pedindo você, também cabe")
    func labelsApartEverywhere() {
        for count in 1...4 {
            let positions = sky([.comunicacao: count, .projetos: count, .maquina: count])
            #expect(crossings(positions, layout.labelSides(for: positions)).isEmpty, "\(count) em cada")
        }
        let positions = sky(designCounts)
        let selected = AgentID("projetos-0")
        let waiting: Set<AgentID> = [AgentID("comunicacao-1")]
        let sides = layout.labelSides(for: positions, selected: selected, waiting: waiting)
        // O selecionado fica embaixo da mira; aqui, à direita o texto cruzaria o Lume.
        #expect(sides[selected] == .belowLeading)
        #expect(crossings(positions, sides, selected: selected, waiting: waiting).isEmpty)
    }

    @Test("Sem cruzamento, o selecionado fica embaixo do lado que a regra do design manda")
    func designSelectionKept() {
        let positions = sky(designCounts)
        let proxima = AgentID("comunicacao-0")
        let sides = layout.labelSides(for: positions, selected: proxima)
        #expect(sides[proxima] == layout.labelSide(for: positions[proxima]!, isSelected: true))
        #expect(crossings(positions, sides, selected: proxima).isEmpty)
    }

    @Test("O texto do planeta é medido com as fontes do design, perto do que a tela desenha")
    func labelMetrics() {
        // Na captura de 1440 pt, "● REDATOR DE PROMPTS · CLAUDE" ocupa uns 192 pt.
        let size = PlanetLabelMetrics.size(name: "Galileo", state: "● REDATOR DE PROMPTS · CLAUDE", isProminent: false)
        #expect((185...200).contains(size.width), "\(size)")
        #expect((28...40).contains(size.height), "\(size)")
        let short = PlanetLabelMetrics.size(name: "Hypatia", state: "○ ECLIPSE", isProminent: false)
        #expect(short.width < size.width)
    }

    @Test("Sem cruzamento, cada texto fica onde a regra do design manda")
    func designSidesKept() {
        let positions = sky(designCounts)
        let sides = layout.labelSides(for: positions)
        for (id, point) in positions {
            #expect(sides[id] == layout.labelSide(for: point, isSelected: false), "\(id)")
        }
    }

    @Test("A curva das linhas se afasta do Lume")
    func controlBendsAwayFromCenter() {
        let start = CGPoint(x: 299, y: 376)
        let end = CGPoint(x: 575, y: 287)
        let control = layout.control(from: start, to: end, bend: 0.3)
        let middle = CGPoint(x: (start.x + end.x) / 2, y: (start.y + end.y) / 2)
        let fromCenter = { (point: CGPoint) in hypot(point.x - layout.center.x, point.y - layout.center.y) }
        #expect(fromCenter(control) > fromCenter(middle))
    }

    @Test("As fontes ficam nos cantos esquerdos: o Claude Code embaixo, longe do WhatsApp")
    func sources() {
        #expect(layout.sourceAnchor(.whatsapp) == CGPoint(x: 69, y: 101))
        #expect(layout.sourceAnchor(.claudeCode) == CGPoint(x: 71, y: 759))
        #expect(layout.sourceAnchor(.system) == CGPoint(x: 71, y: 759))
        // Em qualquer tamanho de janela, as duas estrelas (com o rótulo) não se encostam.
        for size in [OrbitLayout.designSize, CGSize(width: 900, height: 560), CGSize(width: 1800, height: 1200)] {
            let sized = OrbitLayout(size: size)
            let whatsapp = sized.sourceAnchor(.whatsapp)
            let claude = sized.sourceAnchor(.claudeCode)
            #expect(claude.y - whatsapp.y > Tokens.Size.sourceStar * 4, "\(size)")
        }
    }
}

@Suite("Apresentação dos agentes")
struct AgentPresentationTests {
    @Test("Linha de estado sempre traz símbolo e texto", arguments: [
        (AgentStatus.orbiting, "● ESCUTA WHATSAPP · CLAUDE"),
        (.eclipse, "○ ESCUTA WHATSAPP · ECLIPSE"),
        (.waitingForYou, "◐ ESCUTA WHATSAPP · PEDE VOCÊ"),
        (.failing("sem chave"), "✕ ESCUTA WHATSAPP · FALHANDO"),
        (.budgetExceeded, "✕ ESCUTA WHATSAPP · ORÇAMENTO ESGOTADO"),
    ])
    func stateLine(status: AgentStatus, expected: String) {
        #expect(manifest("Proxima", role: "Escuta WhatsApp", orbit: .comunicacao).stateLine(status) == expected)
    }

    @Test("Na órbita cheia, a linha curta traz só o símbolo e o estado", arguments: [
        (AgentStatus.orbiting, false, "● EM ÓRBITA"),
        (.orbiting, true, "● NOVO"),
        (.eclipse, false, "○ ECLIPSE"),
        (.waitingForYou, false, "◐ PEDE VOCÊ"),
        (.failing("sem chave"), false, "✕ FALHANDO"),
    ])
    func compactStateLine(status: AgentStatus, isNew: Bool, expected: String) {
        let proxima = manifest("Proxima", role: "Escuta WhatsApp", orbit: .comunicacao)
        #expect(StateLabel.text(manifest: proxima, status: status, isNew: isNew, isCompact: true) == expected)
        let full = PlanetLabelMetrics.size(of: proxima, status: status, isSelected: false, isNew: isNew)
        #expect(PlanetLabelMetrics.sizes(of: proxima, status: status, isSelected: false, isNew: isNew).compact.width < full.width)
    }

    @Test("Rótulo falado segue o padrão do design")
    func spokenLabel() {
        let proxima = manifest("Proxima", role: "Escuta WhatsApp", orbit: .comunicacao)
        #expect(proxima.spokenLabel(.orbiting, isSelected: true) == "Proxima, escuta WhatsApp, em órbita, selecionado")
        #expect(proxima.spokenLabel(.eclipse) == "Proxima, escuta WhatsApp, em eclipse, pausado")
        #expect(proxima.spokenLabel(.waitingForYou) == "Proxima, escuta WhatsApp, aguardando você")
    }

    @Test("Rótulo falado dos estados da fase 6: orçamento esgotado, falhando e novo")
    func spokenLabelOfNewStates() {
        let proxima = manifest("Proxima", role: "Escuta WhatsApp", orbit: .comunicacao)
        #expect(proxima.spokenLabel(.budgetExceeded) == "Proxima, escuta WhatsApp, orçamento esgotado, volta à meia-noite")
        #expect(proxima.spokenLabel(.failing("sem chave")) == "Proxima, escuta WhatsApp, falhando: sem chave")
        #expect(proxima.spokenLabel(.orbiting, isNew: true) == "Proxima, escuta WhatsApp, em órbita, novo")
        #expect(proxima.spokenLabel(.orbiting, isSelected: true, isNew: true) == "Proxima, escuta WhatsApp, em órbita, novo, selecionado")
    }

    @Test("Nenhum rótulo falado leva os símbolos da tela", arguments: [
        AgentStatus.orbiting, .waitingForYou, .eclipse, .failing("sem chave"), .budgetExceeded,
    ])
    func spokenLabelHasNoSymbols(status: AgentStatus) {
        let spoken = manifest("Proxima", role: "Escuta WhatsApp", orbit: .comunicacao).spokenLabel(status, isNew: true)
        #expect(!spoken.contains(status.symbol))
        #expect(spoken.rangeOfCharacter(from: CharacterSet(charactersIn: "●◐○◌✕·")) == nil)
    }

    @Test("Gatilhos viram texto curto", arguments: [
        (Trigger.event(.message), "Nova mensagem"), (.event(.task), "Nova tarefa"),
        (.schedule(cron: "0 18 * * 5"), "Sexta 18:00"), (.schedule(cron: "30 8 * * *"), "Todo dia 08:30"),
        (.schedule(cron: "*/5 * * * *"), "Cron */5 * * * *"), (.continuous(everySeconds: 60), "A cada 1 min"),
        (.continuous(everySeconds: 45), "A cada 45 s"), (.continuous(everySeconds: 7200), "A cada 2 h"), (.manual, "Manual"),
    ])
    func triggers(trigger: Trigger, expected: String) {
        #expect(trigger.displayName == expected)
    }

    @Test("Modelos viram nome curto")
    func models() {
        #expect(ModelRef(provider: .anthropic, model: "claude-sonnet-5-5").displayName == "Claude Sonnet")
        #expect(ModelRef(provider: .anthropic, model: "claude-haiku-5-5").displayName == "Claude Haiku")
        #expect(ModelRef(provider: .local, model: "llama3.2").displayName == "Local · llama3.2")
        #expect(ModelRef(provider: .local, model: "llama3.2").familyTag == "LOCAL")
    }

    @Test("Toda órbita e todo estado têm nome")
    func names() {
        #expect(Orbit.allCases.map(\.displayName) == ["Comunicação", "Projetos", "Máquina"])
        #expect(Autonomy.allCases.map(\.displayName) == ["Observar", "Sugerir", "Agir"])
        for status in [AgentStatus.orbiting, .waitingForYou, .eclipse, .failing("x"), .budgetExceeded] {
            #expect(!status.label.isEmpty)
            #expect(!status.symbol.isEmpty)
        }
    }
}

@Suite("Fontes")
struct FontRegistryTests {
    @Test("As duas famílias do design são registradas")
    func registers() {
        FontRegistry.registerBundledFonts()
        let faces = FontRegistry.registeredFaces
        #expect(faces.contains { $0.hasPrefix("SpaceGrotesk") })
        #expect(faces.contains { $0.hasPrefix("JetBrainsMono") })
        for family in ["Space Grotesk", "JetBrains Mono"] {
            let font = CTFontCreateWithName(family as CFString, 12, nil)
            #expect(CTFontCopyFamilyName(font) as String == family)
        }
    }
}

/// Um de cada caso de `SkyAnimation`: toda animação em ciclo do app passa pelos testes de parar.
private let allSkyAnimations: [SkyAnimation] = [
    .reticle, .corona, .flare(scale: 1),
    .beam(start: CGPoint(x: 10, y: 10), end: CGPoint(x: 180, y: 90), control: CGPoint(x: 60, y: 140)),
    .disk,
    .flowBeam(
        FlowGraphLayout.Curve(
            start: CGPoint(x: 10, y: 10), control1: CGPoint(x: 80, y: 10), control2: CGPoint(x: 110, y: 90), end: CGPoint(x: 180, y: 90)
        ),
        color: Tokens.Colors.accent, isSelected: false
    ),
]

@MainActor
@Suite("Animações em ciclo")
struct SkyLayerTests {
    private func view(_ animation: SkyAnimation, isAnimating: Bool) -> SkyLayerView {
        let view = SkyLayerView(frame: NSRect(x: 0, y: 0, width: 200, height: 200))
        view.show(animation, isAnimating: isAnimating)
        view.layoutSubtreeIfNeeded()
        return view
    }

    @Test("Ligada, cada camada ganha uma animação que se repete sem fim", arguments: allSkyAnimations)
    func animates(animation: SkyAnimation) throws {
        let content = try #require(view(animation, isAnimating: true).layer?.sublayers?.first)
        let cycle = try #require(content.animation(forKey: "ciclo"))
        #expect(cycle.repeatCount == .infinity)
        #expect(cycle.duration > 0)
    }

    @Test("Desligada (Reduce Motion, janela inativa), fica só o desenho parado", arguments: allSkyAnimations)
    func still(animation: SkyAnimation) throws {
        let content = try #require(view(animation, isAnimating: false).layer?.sublayers?.first)
        #expect(content.animationKeys() == nil)
    }

    @Test("Desligar depois de ligada remove a animação")
    func stops() throws {
        let view = view(.reticle, isAnimating: true)
        #expect(view.layer?.sublayers?.first?.animationKeys() == ["ciclo"])
        view.show(.reticle, isAnimating: false)
        #expect(view.layer?.sublayers?.count == 1)
        #expect(view.layer?.sublayers?.first?.animationKeys() == nil)
    }

    @Test("As durações são as do design")
    func durations() throws {
        let expected: [(SkyAnimation, Double, Bool)] = [
            (.reticle, 18, false), (.corona, 2, true), (.flare(scale: 1), 0.9, true), (allSkyAnimations[3], 1.6, false),
        ]
        for (animation, duration, autoreverses) in expected {
            let cycle = try #require(view(animation, isAnimating: true).layer?.sublayers?.first?.animation(forKey: "ciclo"))
            #expect(cycle.duration == duration)
            #expect(cycle.autoreverses == autoreverses)
        }
    }

    @Test("A camada não intercepta cliques")
    func passesClicksThrough() {
        #expect(view(.reticle, isAnimating: true).hitTest(NSPoint(x: 100, y: 100)) == nil)
    }
}


@MainActor
@Suite("PromptEditor")
struct PromptEditorTests {
    @Test("Acha os marcadores ⟨…⟩ em unidades do NSString, inclusive depois de emoji e acento")
    func markers() {
        let text = "# Objetivo\nArte 🎨 é: ⟨local da arte: aguardando você⟩ e ⟨valor⟩\n⟨quebrado\n⟩"
        let ranges = PromptEditor.markerRanges(in: text)
        let ns = text as NSString
        #expect(ranges.map { ns.substring(with: $0) } == ["⟨local da arte: aguardando você⟩", "⟨valor⟩"])
    }

    @Test("Títulos em ciano, marcadores em âmbar sobre fundo, o resto na cor do texto")
    func highlight() {
        let storage = NSTextStorage(string: "# Contexto\nTexto com ⟨lacuna⟩.\nNão é # título")
        PromptEditor.highlight(storage)
        func color(at index: Int, _ key: NSAttributedString.Key = .foregroundColor) -> NSColor? {
            storage.attribute(key, at: index, effectiveRange: nil) as? NSColor
        }
        let ns = storage.string as NSString
        #expect(color(at: 0) == NSColor(Tokens.Colors.accent))
        #expect(color(at: ns.range(of: "Texto").location) == NSColor(Tokens.Colors.textSecondary))
        #expect(color(at: ns.range(of: "⟨lacuna⟩").location) == NSColor(Tokens.Colors.attention))
        #expect(color(at: ns.range(of: "⟨lacuna⟩").location, .backgroundColor) == NSColor(Tokens.Colors.gapMarkerBg))
        #expect(color(at: ns.range(of: "# título").location) == NSColor(Tokens.Colors.textSecondary))
    }

    @Test("O nome do projeto fica violeta depois de “Projeto ”, só a palavra inteira")
    func projectName() {
        let text = "# Contexto\nProjeto Loja — Next.js, em ~/dev/loja.\nNo projeto loja, a home.\nProjeto Lojas não é o mesmo."
        let ns = text as NSString
        let ranges = PromptEditor.projectRanges(in: text, project: "Loja")
        #expect(ranges.map { ns.substring(with: $0) } == ["Loja", "loja"])
        #expect(PromptEditor.projectRanges(in: text, project: nil).isEmpty)

        let storage = NSTextStorage(string: text)
        PromptEditor.highlight(storage, project: "Loja")
        let color = storage.attribute(.foregroundColor, at: ns.range(of: "Loja").location, effectiveRange: nil) as? NSColor
        #expect(color == NSColor(Tokens.Colors.projectChipText))
        let after = storage.attribute(.foregroundColor, at: ns.range(of: "Next.js").location, effectiveRange: nil) as? NSColor
        #expect(after == NSColor(Tokens.Colors.textSecondary))
    }

    @Test("A linha não quebra no meio de um marcador ⟨…⟩; antes e depois, pode")
    func markerStaysWhole() throws {
        let markers = [NSRange(location: 10, length: 8)]
        #expect(PromptEditor.allowsLineBreak(before: 10, markers: markers))
        #expect(!PromptEditor.allowsLineBreak(before: 11, markers: markers))
        #expect(!PromptEditor.allowsLineBreak(before: 17, markers: markers))
        #expect(PromptEditor.allowsLineBreak(before: 18, markers: markers))

        // Layout de verdade, numa coluna estreita: o marcador inteiro cai na mesma linha.
        let text = "Substituir o banner da home pela arte: ⟨local da arte: aguardando você⟩ e publicar."
        let storage = NSTextStorage(string: text)
        let lineBreaks = MarkerLineBreaks()
        lineBreaks.markers = PromptEditor.highlight(storage)
        let layout = NSLayoutManager()
        layout.delegate = lineBreaks
        storage.addLayoutManager(layout)
        let container = NSTextContainer(size: NSSize(width: 330, height: CGFloat.greatestFiniteMagnitude))
        container.lineFragmentPadding = 0
        layout.addTextContainer(container)
        layout.ensureLayout(for: container)

        let marker = try #require(lineBreaks.markers.first)
        let first = layout.glyphIndexForCharacter(at: marker.location)
        let last = layout.glyphIndexForCharacter(at: NSMaxRange(marker) - 1)
        let lineOfFirst = layout.lineFragmentRect(forGlyphAt: first, effectiveRange: nil)
        let lineOfLast = layout.lineFragmentRect(forGlyphAt: last, effectiveRange: nil)
        #expect(lineOfFirst == lineOfLast)
        // E o texto quebrou mesmo (senão o teste não diria nada).
        let lineOfStart = layout.lineFragmentRect(forGlyphAt: 0, effectiveRange: nil)
        #expect(lineOfStart != lineOfFirst)
    }

    @Test("⌘C sem seleção copia o prompt inteiro; com seleção, só a seleção")
    func copy() {
        let view = PromptNSTextView()
        view.string = "# Contexto\nTudo"
        let saved = NSPasteboard.general.string(forType: .string)
        defer {
            NSPasteboard.general.clearContents()
            if let saved { NSPasteboard.general.setString(saved, forType: .string) }
        }
        view.setSelectedRange(NSRange(location: 3, length: 0))
        view.copy(nil)
        #expect(NSPasteboard.general.string(forType: .string) == "# Contexto\nTudo")
        view.setSelectedRange(NSRange(location: 2, length: 8))
        view.copy(nil)
        #expect(NSPasteboard.general.string(forType: .string) == "Contexto")
    }

    @Test("Título das lacunas no singular e no plural")
    func gapTitle() {
        let open = Gap(question: "a?", options: ["x", "y"], placeholder: "⟨a⟩")
        let done = Gap(question: "b?", options: ["x", "y"], placeholder: "⟨b⟩", answer: "x")
        #expect(GapCard(gaps: [open, done]) { _, _ in }.title == "LACUNAS · 1 DE 2 RESOLVIDA")
        #expect(GapCard(gaps: [done, done]) { _, _ in }.title == "LACUNAS · 2 DE 2 RESOLVIDAS")
        #expect(GapCard(gaps: [open]) { _, _ in }.title == "LACUNAS · 0 DE 1 RESOLVIDAS")
    }
}

@MainActor
@Suite("Controle segmentado pelo teclado")
struct SegmentedControlKeyboardTests {
    private let options: [SegmentedControl<Int>.Option] = [.init(1, "Um"), .init(2, "Dois", isEnabled: false), .init(3, "Três"), .init(4, "Quatro")]

    @Test("Sem cursor, o anel fica no segmento selecionado; com cursor, nele")
    func marked() {
        #expect(SegmentedControl<Int>.marked(cursor: nil, selection: 3) == 3)
        #expect(SegmentedControl<Int>.marked(cursor: 4, selection: 3) == 4)
    }

    @Test("As setas andam um segmento, pulam o desligado e param nas pontas")
    func step() {
        #expect(SegmentedControl.step(from: 1, by: 1, in: options) == 3)
        #expect(SegmentedControl.step(from: 3, by: -1, in: options) == 1)
        #expect(SegmentedControl.step(from: 3, by: 1, in: options) == 4)
        #expect(SegmentedControl.step(from: 4, by: 1, in: options) == 4)
        #expect(SegmentedControl.step(from: 1, by: -1, in: options) == 1)
    }

    @Test("Com o anel num segmento que foi desligado, a seta vai para o primeiro ligado")
    func stepFromDisabled() {
        #expect(SegmentedControl.step(from: 2, by: 1, in: options) == 1)
    }
}

/// Regra do projeto: animação em ciclo só em camada do Core Animation, e toda animação do SwiftUI
/// consulta o Reduzir Movimento. Este teste lê o código-fonte para a regra não depender de revisão.
@Suite("Reduzir Movimento, pelo código-fonte")
struct ReduceMotionSourceTests {
    private static let sources = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("Sources")

    private static func swiftFiles() throws -> [(name: String, text: String)] {
        let files = try #require(FileManager.default.enumerator(at: sources, includingPropertiesForKeys: nil))
        return try files.compactMap { $0 as? URL }.filter { $0.pathExtension == "swift" }.map {
            (name: $0.lastPathComponent, text: try String(contentsOf: $0, encoding: .utf8))
        }
    }

    /// O código sem os comentários: a regra é citada em comentários de quem a segue.
    private static func code(_ text: String) -> String {
        text.split(separator: "\n", omittingEmptySubsequences: false)
            .map { line in line.range(of: "//").map { String(line[..<$0.lowerBound]) } ?? String(line) }
            .joined(separator: "\n")
    }

    @Test("Nenhuma tela usa animação em ciclo do SwiftUI")
    func noCyclicSwiftUIAnimation() throws {
        let files = try Self.swiftFiles()
        #expect(files.count > 40)
        // Os arquivos dos limites do Claude Code (fase 7) entram na varredura.
        let names = Set(files.map(\.name))
        for name in [
            "PlanUsage.swift", "PlanUsagePresentation.swift", "MenuBarGlyph.swift", "PlanUsageModel.swift", "MenuBarPanel.swift",
            "Sources.swift", "SourcesPresentation.swift", "SourcesModel.swift", "SourcesScreen.swift", "WindowVisibility.swift",
            "LegacyApp.swift", "LegacyAppPresentation.swift", "LegacyAppModel.swift", "LoginItemPresentation.swift",
        ] {
            #expect(names.contains(name), "\(name) ficou fora da varredura")
        }
        for file in files {
            let code = Self.code(file.text)
            #expect(!code.contains("repeatForever"), "\(file.name) usa repeatForever")
            #expect(!code.contains("TimelineView(.animation"), "\(file.name) usa TimelineView(.animation)")
        }
    }

    @Test("Todo arquivo que anima pelo SwiftUI consulta o Reduzir Movimento")
    func everySwiftUIAnimationChecksReduceMotion() throws {
        let animated = try Self.swiftFiles().filter {
            let code = Self.code($0.text)
            return code.contains("withAnimation") || code.contains(".animation(")
        }
        #expect(!animated.isEmpty)
        for file in animated {
            #expect(file.text.contains("accessibilityReduceMotion"), "\(file.name) anima sem consultar accessibilityReduceMotion")
        }
    }
}
