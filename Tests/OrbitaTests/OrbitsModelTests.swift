import Foundation
import Testing
import OrbitaCore
import OrbitaDesign
import OrbitaStore
@testable import Orbita

@MainActor
@Suite("Órbitas: a janela com várias")
struct OrbitsModelTests {
    private static func started(
        _ helper: any HelperClient = DemoHelperClient(replyDelay: .milliseconds(10)), defaults: UserDefaults? = nil, opening: OrbitID? = nil
    ) async -> OrbitsModel {
        let orbits = OrbitsModel(helper: helper, defaults: defaults, opening: opening, retryDelay: .milliseconds(20))
        orbits.start()
        await eventually { !orbits.orbits.isEmpty && orbits.entries.values.allSatisfy(\.company.isConnected) }
        return orbits
    }

    private static func scratch(_ body: (UserDefaults) async throws -> Void) async rethrows {
        let name = "orbita-teste-orbitas-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: name)!
        defer { defaults.removePersistentDomain(forName: name) }
        try await body(defaults)
    }

    @Test("Todas ficam ligadas: a que não está na tela conta os agentes dela e o que pede você")
    func loads() async {
        let orbits = await Self.started()
        #expect(orbits.orbits.map(\.name) == ["Trabalho", "Projetos pessoais", "Estudos"])
        #expect(orbits.currentID == .origin)
        #expect(orbits.facts(of: DemoHelperClient.personal).agents == 2)
        #expect(orbits.facts(of: DemoHelperClient.study).agents == 0)
        #expect(orbits.planets(of: DemoHelperClient.personal) == [.green, .amber])
        // O selo do seletor fala só das outras; a barra de menus soma todas.
        #expect(orbits.askingElsewhere == 1)
        #expect(orbits.proposalCount == 5)
        orbits.stop()
    }

    @Test("Trocar guarda a órbita aberta para a próxima vez, e a tela e os rascunhos de cada uma ficam com ela")
    func switching() async {
        await Self.scratch { defaults in
            let orbits = await Self.started(defaults: defaults)
            orbits.current.memory.route = .demands
            orbits.current.memory.messageDrafts[.lume] = "Pela metade"
            orbits.select(DemoHelperClient.personal)
            #expect(orbits.current.company.agents.map(\.planet) == ["Juno", "Vesta"])
            #expect(orbits.current.memory.route == .lume)
            #expect(orbits.current.memory.messageDrafts.isEmpty)
            // Da tela Órbitas, quem sai não volta para ela.
            orbits.current.memory.route = .orbits
            orbits.select(.origin)
            #expect(orbits.current.memory.route == .demands)
            #expect(orbits.current.memory.messageDrafts[.lume] == "Pela metade")
            orbits.select(OrbitID("não existe"))
            #expect(orbits.currentID == .origin)
            orbits.select(DemoHelperClient.personal)
            #expect(orbits.current.memory.route == .lume)
            orbits.stop()

            #expect(OrbitsModel(helper: DeadHelperClient(), defaults: defaults).currentID == DemoHelperClient.personal)
        }
    }

    @Test("A última órbita aberta que já não existe dá lugar à original")
    func goneOrbit() async {
        let orbits = await Self.started(opening: OrbitID("apagada"))
        #expect(orbits.currentID == .origin)
        await eventually { orbits.entries[OrbitID("apagada")] == nil }
        orbits.stop()
    }

    @Test("Criar abre a órbita nova no Lume; com nome repetido volta o motivo; apagar a aberta volta à original")
    func lifecycle() async throws {
        let orbits = await Self.started()
        var added: [OrbitID] = [], removed: [OrbitID] = []
        orbits.onAdd = { added.append($0.id) }
        orbits.onRemove = { removed.append($0) }
        // Três cores em uso: a sugestão é a que sobra.
        #expect(orbits.suggestion.color == .green)
        #expect(await orbits.create(OrbitDraft(name: "estudos")) == "Já existe uma órbita com esse nome.")
        #expect(orbits.currentID == .origin)

        #expect(await orbits.create(OrbitDraft(name: "Clube")) == nil)
        let club = orbits.currentID
        #expect(orbits.currentOrbit?.name == "Clube")
        #expect(orbits.current.memory.route == .lume)
        #expect(added == [club])
        await eventually { orbits.current.company.isConnected }

        #expect(await orbits.update(club, with: OrbitDraft(name: "Clube do livro", symbol: .study)) == nil)
        #expect(orbits.currentOrbit?.symbol == .study)

        await orbits.delete(club)
        #expect(orbits.currentID == .origin)
        #expect(orbits.orbit(club) == nil && orbits.entries[club] == nil)
        #expect(removed == [club])
        #expect(orbits.leaving == nil && orbits.notice == nil)
        await orbits.delete(.origin)
        #expect(orbits.notice != nil && orbits.orbits.count == 3)
        orbits.stop()
    }

    /// Devolve o que o teste mandar, e guarda o jeito de mandar avisos.
    private final class StubHelper: HelperClient {
        let state: OrbitsState
        let updates: AsyncStream<HelperUpdate>
        let sink: AsyncStream<HelperUpdate>.Continuation

        init(_ state: OrbitsState) {
            self.state = state
            (updates, sink) = AsyncStream.makeStream()
        }

        func subscribe() async throws -> AsyncStream<HelperUpdate> { updates }
        func send(_ request: HelperRequest) async throws -> HelperResponse {
            switch request {
            case .orbits: .orbits(state)
            case .company(_, .snapshot): .company(.snapshot(CompanySnapshot()))
            default: .company(.failure(message: "fora do teste"))
            }
        }
    }

    @Test("Um aviso velho da lista, que chega depois do novo, não traz de volta uma órbita apagada")
    func staleList() async {
        let origin = Orbit(id: .origin, name: "Trabalho"), gone = Orbit(id: OrbitID("casa"), name: "Casa")
        let helper = StubHelper(OrbitsState(orbits: [origin], revision: 3))
        let orbits = OrbitsModel(helper: helper, retryDelay: .milliseconds(20))
        orbits.start()
        await eventually { orbits.orbits.count == 1 }
        helper.sink.yield(.orbits(OrbitsState(orbits: [origin, gone], revision: 2)))
        helper.sink.yield(.orbits(OrbitsState(orbits: [Orbit(id: .origin, name: "Loja")], revision: 4)))
        await eventually { orbits.currentOrbit?.name == "Loja" }
        #expect(orbits.entries[gone.id] == nil && orbits.orbits.count == 1)
        orbits.stop()
    }

    @Test("Pelo XPC, com o Helper de verdade: criar, falar com a empresa nova e apagar")
    func overXPC() async throws {
        let helper = try await HelperFixture(database: try OrbitaDatabase.inMemory())
        let orbits = await Self.started(helper.client)
        #expect(orbits.orbits.map(\.name) == [Orbit.originName])
        #expect(await orbits.create(OrbitDraft(name: "Casa")) == nil)
        let home = orbits.currentID
        await eventually { orbits.current.company.isConnected }
        await orbits.current.company.setShift(true)
        #expect(orbits.facts(of: home).shiftIsOn)
        #expect(!orbits.facts(of: .origin).shiftIsOn)
        await orbits.delete(home)
        #expect(orbits.notice == nil)
        #expect(orbits.orbits.map(\.id) == [.origin])
        orbits.stop()
        await helper.stop()
    }

    @Test("No ⌘K, trocar leva à outra órbita, e nova abre a folha")
    func palette() async {
        let orbits = await Self.started()
        let palette = CommandPaletteModel(company: orbits.origin.company, orbits: orbits)
        var shown = 0
        palette.showWindow = { shown += 1 }
        palette.query = "projetos pess"
        #expect(palette.selected?.action == .switchOrbit(DemoHelperClient.personal))
        await palette.run(nil)
        #expect(orbits.currentID == DemoHelperClient.personal)
        // O painel passa a falar da empresa da órbita nova.
        #expect(palette.company.agents.map(\.planet) == ["Juno", "Vesta"])
        #expect(!palette.commands.contains { $0.action == .switchOrbit(DemoHelperClient.personal) })
        palette.query = "nova órbita"
        await palette.run(nil)
        #expect(orbits.editor == .create)
        #expect(shown == 2)
        orbits.stop()
    }

    @Test("A casca de uma órbita não pega o pedido de outra: ele espera a troca")
    func router() {
        let router = AppRouter()
        router.request(.proposals, in: OrbitID("casa"))
        #expect(router.take(in: .origin) == nil)
        #expect(router.pending == .proposals)
        #expect(router.take(in: OrbitID("casa")) == .proposals)
        #expect(router.pending == nil)
        router.request(.proposals)
        #expect(router.take(in: .origin) == .proposals)
    }

    @Test("A ordem da equipe é de cada órbita, e a original fica na chave de sempre")
    func teamOrder() {
        #expect(TeamOrder.defaultsKey(for: .origin) == "equipe.ordem")
        #expect(TeamOrder.defaultsKey(for: OrbitID("a")) == "equipe.ordem.a")
    }

    @Test("O celular é do Mac: o modelo lê o estado ao ligar, segue os avisos e leva os pedidos dos Ajustes ao Helper")
    func phone() async {
        let orbits = await Self.started(DemoHelperClient(phone: LaunchOptions.phone("sem-celular"), replyDelay: .milliseconds(10)))
        let phone = orbits.phone
        await eventually { phone.isLoaded }
        #expect(phone.state == PhoneState(stage: .unpaired, bot: DemoHelperClient.demoBot))

        await phone.pair()
        guard case .pairing(let code, _) = phone.state.stage else { Issue.record("sem código"); return }
        #expect(code.count == 6 && phone.notice == nil)

        await phone.disconnect()
        #expect(phone.state == PhoneState())
        // O que o Helper recusa fica dito, e o estado não muda.
        #expect(await phone.connect(token: "sem dois pontos") == false)
        #expect(phone.notice?.contains("@BotFather") == true)
        #expect(phone.state.stage == .off)
        #expect(await phone.connect(token: "123456:AAbb"))
        #expect(phone.state.stage == .unpaired && phone.notice == nil)
        orbits.stop()
    }

    @Test("Um aviso do Helper sobre o celular chega ao modelo sem novo pedido")
    func phoneUpdates() async {
        let helper = StubHelper(OrbitsState(orbits: [Orbit(id: .origin, name: "Trabalho")]))
        let orbits = OrbitsModel(helper: helper, retryDelay: .milliseconds(20))
        orbits.start()
        await eventually { !orbits.orbits.isEmpty }
        // O Helper sem o canal não responde ao pedido: o cartão fica como desligado, sem aviso de erro.
        #expect(orbits.phone.state == PhoneState() && orbits.phone.notice == nil)
        let on = PhoneState(stage: .on, bot: "@orbita_bot")
        await eventually {
            helper.sink.yield(.phone(on))
            return orbits.phone.state == on
        }
        #expect(orbits.phone.isLoaded)
        orbits.stop()
    }

    @Test("--celular escolhe o estado do cartão na demonstração")
    func phoneOption() {
        #expect(LaunchOptions(arguments: []).phone == PhoneState())
        #expect(LaunchOptions(arguments: ["--celular=pareado"]).phone == PhoneState(stage: .on, bot: DemoHelperClient.demoBot))
        #expect(LaunchOptions(arguments: ["--celular=erro"]).phone.problem != nil)
        if case .pairing(let code, _) = LaunchOptions(arguments: ["--celular=codigo"]).phone.stage { #expect(code == "418207") } else {
            Issue.record("sem código")
        }
        #expect(LaunchOptions(arguments: ["--celular=sem-celular", "--scroll=celular"]).scroll == "celular")
    }

    @Test("--screen e --orbita abrem as telas novas")
    func options() {
        #expect(LaunchOptions(arguments: ["--screen=orbitas"]).route == .orbits)
        #expect(LaunchOptions(arguments: ["--screen=nova-orbita"]).orbitEditor == .create)
        #expect(LaunchOptions(arguments: ["--orbita=pessoal"]).orbit == "pessoal")
    }
}
