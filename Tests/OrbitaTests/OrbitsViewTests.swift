import CoreGraphics
import Foundation
import Testing
import OrbitaCore
import OrbitaDesign
@testable import Orbita

/// A tela Órbitas: o que ela tira do retrato da empresa, sem pedir nada a ninguém.
@Suite("Empresa: Órbitas")
struct OrbitsViewTests {
    private static let ceres = AgentID("ceres"), tita = AgentID("tita"), io = AgentID("io"), europa = AgentID("europa")

    @MainActor
    private static func demo() async throws -> CompanyModel {
        let model = CompanyModel(client: DemoCompanyClient(replyDelay: .milliseconds(10)), retryDelay: .milliseconds(10))
        model.start()
        for _ in 0..<400 where !model.isConnected { try await Task.sleep(for: .milliseconds(5)) }
        #expect(model.isConnected)
        return model
    }

    /// A linha liga estes dois pontos, em qualquer sentido.
    private static func joins(_ link: SkyLink, _ one: CGPoint?, _ other: CGPoint?) -> Bool {
        (link.start == one && link.end == other) || (link.start == other && link.end == one)
    }

    @Test("--screen=orbitas abre a tela, e o ⌘K leva a ela")
    func route() {
        #expect(LaunchOptions(arguments: ["--demo", "--screen=orbitas"]).route == .orbits)
        let commands = CommandCatalog.commands(CommandCatalog.Input())
        let orbits = commands.first { $0.id == "ir:orbitas" }
        #expect(orbits?.action == .go(.orbits))
        #expect(CommandCatalog.results(for: "planetas", in: commands).first?.id == "ir:orbitas")
    }

    @Test("Na demonstração, a Ceres chamou a Titã: o sinal corre dela para a Titã, e as ligações saem das conversas de equipe")
    @MainActor
    func demoScene() async throws {
        let model = try await Self.demo()
        defer { model.stop() }
        let scene = OrbitScene(snapshot: model.snapshot, chosen: nil)
        #expect(scene.calls.map { [$0.from, $0.to] } == [[Self.ceres, Self.tita]])
        #expect(model.activity(of: Self.tita) == .working)
        #expect(Set(scene.relations.map(\.pair)) == [
            AgentPair(Self.ceres, Self.tita), AgentPair(Self.ceres, Self.io), AgentPair(Self.tita, Self.io), AgentPair(Self.tita, Self.europa),
        ])
        // Quem está em espera mostra só o nome; os outros, o estado em texto.
        #expect(scene.state(of: Self.europa) == nil)
        #expect(scene.state(of: Self.tita)?.text == "● TRABALHANDO")
        #expect(scene.state(of: Self.io)?.text == "◐ PEDE VOCÊ")
        // No painel, o estado da barra lateral: com a demanda que ocupa o agente, ou livre.
        #expect(scene.fullState(of: Self.europa).text == "○ LIVRE")
        #expect(scene.fullState(of: Self.io).text == "◐ PEDE VOCÊ · d1")
        #expect(scene.spoken(try #require(model.agent(Self.tita))).contains("respondendo a Ceres"))

        let layout = OrbitLayout(size: OrbitLayout.designSize)
        let at = layout.positions(for: scene.agents.map(\.id))
        let signals = scene.signals(layout, at)
        #expect(signals.count == 1)
        #expect(signals.first?.start == at[Self.ceres])
        #expect(signals.first?.end == at[Self.tita])
        // O sinal corre em cima da linha da ligação: a mesma curva.
        let link = try #require(scene.links(layout, at).first { Self.joins($0, at[Self.ceres], at[Self.tita]) })
        #expect(signals.first?.control == link.control)
        #expect(scene.links(layout, at).allSatisfy { $0.emphasis == .normal })
        #expect(scene.labelSides(layout, at).count == 4)
    }

    @Test("A escolha destaca as ligações dela e apaga as outras; a que tem sinal correndo não ganha a linha cheia por cima")
    @MainActor
    func focus() async throws {
        let model = try await Self.demo()
        defer { model.stop() }
        let layout = OrbitLayout(size: OrbitLayout.designSize)
        let snapshot = model.snapshot
        let at = layout.positions(for: snapshot.agents.map(\.id))
        func emphasis(_ scene: OrbitScene, _ one: AgentID, _ other: AgentID) -> SkyLink.Emphasis? {
            scene.links(layout, at).first { Self.joins($0, at[one], at[other]) }?.emphasis
        }

        let io = OrbitScene(snapshot: snapshot, chosen: .planet(Self.io))
        #expect(io.focus == .planet(Self.io))
        #expect(emphasis(io, Self.io, Self.tita) == .highlighted)
        #expect(emphasis(io, Self.io, Self.ceres) == .highlighted)
        #expect(emphasis(io, Self.tita, Self.europa) == .dimmed)
        #expect(emphasis(io, Self.ceres, Self.tita) == .dimmed)
        #expect(io.calls(of: io.focus).isEmpty)
        #expect(io.relations(of: Self.io).count == 2)
        #expect(io.conversations(of: Self.io).allSatisfy { $0.conversation.participants.contains(Self.io) })

        let tita = OrbitScene(snapshot: snapshot, chosen: .planet(Self.tita))
        #expect(emphasis(tita, Self.tita, Self.europa) == .highlighted)
        #expect(emphasis(tita, Self.ceres, Self.tita) == .normal)
        #expect(tita.calls(of: tita.focus).count == 1)

        let link = OrbitScene(snapshot: snapshot, chosen: .link(AgentPair(Self.tita, Self.europa)))
        #expect(emphasis(link, Self.tita, Self.europa) == .highlighted)
        #expect(emphasis(link, Self.io, Self.tita) == .dimmed)
        #expect(link.relation(AgentPair(Self.europa, Self.tita))?.conversations.count == 1)

        // Quem saiu da equipe e a ligação que não existe deixam de estar escolhidos.
        #expect(OrbitScene(snapshot: snapshot, chosen: .planet(AgentID("plutao"))).focus == nil)
        #expect(OrbitScene(snapshot: snapshot, chosen: .link(AgentPair(Self.ceres, Self.europa))).focus == nil)
    }

    @Test("Na empresa vazia não há ligações nem sinais")
    @MainActor
    func empty() async throws {
        let model = CompanyModel(client: DemoCompanyClient(sample: .empty, replyDelay: .milliseconds(10)), retryDelay: .milliseconds(10))
        model.start()
        defer { model.stop() }
        for _ in 0..<400 where !model.isConnected { try await Task.sleep(for: .milliseconds(5)) }
        let scene = OrbitScene(snapshot: model.snapshot, chosen: nil)
        #expect(scene.agents.isEmpty && scene.relations.isEmpty && scene.calls.isEmpty)
        #expect(OrbitsPresentation.signalsBadge(scene.calls.count) == nil)
    }
}
