import CoreGraphics
import Foundation
import Testing
import OrbitaCore
@testable import OrbitaDesign

@Suite("Órbitas: textos e desenho")
struct OrbitPresentationTests {
    @Test("A linha do seletor diz primeiro o que pede você, depois a equipe")
    func lines() {
        #expect(OrbitPresentation.line(.init(agents: 4, working: 1, asking: 2)).text == "◐ 2 pedem você")
        #expect(OrbitPresentation.line(.init(agents: 4, working: 1)).text == "4 agentes, 1 trabalhando")
        #expect(OrbitPresentation.line(.init()).text == "Só o Lume")
        #expect(OrbitPresentation.line(.init(isLoading: true)).text == "Conectando…")
        #expect(OrbitPresentation.line(.init(problem: "x")).text == "✕ Não abriu")
        #expect(OrbitPresentation.summary(.init(agents: 1, openDemands: 1)) == "1 agente · 1 demanda aberta")
        #expect(OrbitPresentation.elsewhere(0) == nil)
        #expect(OrbitPresentation.elsewhere(3) == "Outra pede você (3)")
    }

    @Test("O VoiceOver ouve o nome, se é a aberta, os números e o que espera")
    func spoken() {
        #expect(
            OrbitPresentation.spoken("Casa", .init(agents: 2, asking: 1, openDemands: 3, shiftIsOn: true), isCurrent: true)
                == "Órbita Casa, aberta agora, 2 agentes, 3 demandas abertas, expediente ligado, 1 pede você"
        )
    }

    @Test("Os planetas ficam dentro do desenho e não caem uns sobre os outros, com qualquer equipe e largura de cartão")
    func layout() {
        for width in [272.0, 300, 420] {
            let size = CGSize(width: width, height: Tokens.Size.orbitMiniature)
            let layout = OrbitSystemLayout(size: size)
            let planets = layout.planets(40)
            #expect(planets.count == OrbitSystemLayout.maxPlanets)
            for (index, planet) in planets.enumerated() {
                let radius = planet.diameter / 2
                #expect(CGRect(origin: .zero, size: size).contains(CGRect(
                    x: planet.center.x - radius, y: planet.center.y - radius, width: planet.diameter, height: planet.diameter
                )))
                #expect(hypot(planet.center.x - layout.center.x, planet.center.y - layout.center.y) > radius)
                for other in planets[(index + 1)...] {
                    let distance = hypot(planet.center.x - other.center.x, planet.center.y - other.center.y)
                    #expect(distance > (planet.diameter + other.diameter) / 2, "os planetas se tocam com largura \(width)")
                }
            }
            #expect(layout.planets(0).isEmpty)
            // Entrar alguém não tira os outros do lugar.
            #expect(Array(layout.planets(5).prefix(4)) == layout.planets(4))
        }
    }

    @Test("Todo símbolo existe no sistema e tem nome próprio")
    func symbols() {
        #expect(Set(OrbitSymbol.allCases.map(\.systemName)).count == OrbitSymbol.allCases.count)
        #expect(Set(OrbitSymbol.allCases.map(\.label)).count == OrbitSymbol.allCases.count)
    }
}
