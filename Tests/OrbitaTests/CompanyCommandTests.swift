import Foundation
import Testing
import OrbitaCore
@testable import Orbita

@MainActor
@Suite("Empresa: painel de comando")
struct CompanyCommandTests {
    private final class Trace {
        var destinations: [AppDestination] = []
        var closings = 0
    }

    private static func started() async -> (CompanyModel, CommandPaletteModel, Trace) {
        let company = CompanyModel(client: DemoCompanyClient(replyDelay: .milliseconds(10)), retryDelay: .milliseconds(20))
        let trace = Trace()
        let model = CommandPaletteModel(company: company) { trace.destinations.append($0) }
        model.close = { trace.closings += 1 }
        company.start()
        await eventually { company.isConnected && !company.snapshot.demands.isEmpty }
        return (company, model, trace)
    }

    @Test("Sem texto, o painel mostra as telas e a chave do expediente; aprovar e recusar ficam no fim da lista")
    func catalog() async throws {
        let (company, model, _) = await Self.started()
        let commands = model.commands
        #expect(commands.prefix(8).map(\.id) == [
            "ir:lume", "ir:orbitas", "ir:demandas", "ir:propostas", "ir:aprendizados", "ir:nova-conversa", "ir:ajustes", "expediente:desligar",
        ])
        #expect(commands.first { $0.id == "ir:demandas" }?.detail == "5 abertas")
        #expect(commands.first { $0.id == "ir:propostas" }?.detail == "4 esperam você")
        #expect(model.results.count == CommandCatalog.limit)
        // Cada agente tem a conversa e a ficha; cada demanda aberta abre a conversa dela.
        #expect(commands.filter { $0.kind == .agent }.map(\.title).prefix(2) == ["Conversar com Ceres", "Ficha de Ceres"])
        #expect(commands.filter { $0.kind == .demand }.count == 5)
        let demand = try #require(company.snapshot.demands.first { $0.number == 2 })
        let line = try #require(commands.first { $0.id == "demanda:\(demand.id)" })
        #expect(line.detail == "d2 · Urgente · Nova · sem responsável")
        #expect(line.action == .go(.conversation(demand.conversationID)))
        // A conversa de uma demanda entra só pela demanda; a direta de assunto entra quando tem título.
        #expect(commands.filter { $0.kind == .conversation }.map(\.detail) == ["Pausada pela trava", "Conversa com Titã"])
        let topic = try #require(commands.first { $0.title == "Cargos da equipe para 2027" })
        let titled = try #require(company.snapshot.conversations.first { $0.conversation.title == "Cargos da equipe para 2027" })
        #expect(topic.action == .open(titled.id))
        // As propostas vêm por último, um par por proposta.
        #expect(commands.suffix(8).allSatisfy { $0.kind == .proposal })
        #expect(commands.filter { $0.kind == .proposal }.count == 8)
        #expect(commands.first { $0.kind == .proposal }?.spokenLabel.hasPrefix("Aprovar: ") == true)
        company.stop()
    }

    @Test("A busca pelo nome de um agente abre a conversa dele antes de qualquer proposta, e o texto que não casa vira pedido ao Lume")
    func search() async throws {
        let (company, model, trace) = await Self.started()
        model.query = "io"
        #expect(model.selected?.title == "Conversar com Io")
        #expect(model.results.last?.title == "Pedir ao Lume: “io”")
        await model.run(nil)
        #expect(trace.destinations == [.company(.agent(AgentID("io"), .chat))])
        #expect(trace.closings == 1)

        model.query = "ficha tita"
        #expect(model.selected?.title == "Ficha de Titã")
        model.query = "ajustes"
        await model.run(nil)
        #expect(trace.destinations.last == .company(.settings))

        model.query = "crie um agente que cuide das notas fiscais"
        #expect(model.results.map(\.kind) == [.lume])
        await model.run(nil)
        #expect(trace.destinations.last == .lume(["crie um agente que cuide das notas fiscais"]))

        // ↑ e ↓ dão a volta nas pontas.
        await model.opened()
        #expect(model.query.isEmpty && model.openings == 1)
        model.move(-1)
        #expect(model.selected == model.results.last)
        model.move(1)
        #expect(model.selected == model.results.first)
        company.stop()
    }

    @Test("O painel desliga e liga o expediente e responde a uma proposta, com o mesmo efeito da tela")
    func runs() async throws {
        let (company, model, trace) = await Self.started()
        #expect(company.snapshot.shiftIsOn)
        model.query = "desligar expediente"
        await model.run(nil)
        #expect(!company.snapshot.shiftIsOn && trace.closings == 1 && trace.destinations.isEmpty)
        model.query = "expediente"
        #expect(model.selected?.title == "Ligar o expediente")
        await model.run(nil)
        #expect(company.snapshot.shiftIsOn)

        let proposal = try #require(company.snapshot.proposals.first)
        let refuse = try #require(model.commands.first { $0.id == "proposta:\(proposal.id):recusar" })
        await model.run(refuse)
        await eventually { !company.snapshot.proposals.contains { $0.id == proposal.id } }
        #expect(company.snapshot.proposals.count == 3)
        // A mesma linha, clicada de novo, já não vale: o painel fica aberto e diz por quê.
        let closings = trace.closings
        await model.run(refuse)
        #expect(model.problem == "Essa proposta já foi respondida." && trace.closings == closings)
        company.stop()
    }

    @Test("Sem o Helper, navegar ainda vale; falar com o Lume e mexer no expediente dizem que ele precisa estar no ar")
    func offline() async {
        let company = CompanyModel(client: DeadCompanyClient(), retryDelay: .seconds(60))
        let trace = Trace()
        let model = CommandPaletteModel(company: company) { trace.destinations.append($0) }
        #expect(!model.isOnline)
        model.query = "demandas"
        await model.run(nil)
        #expect(trace.destinations == [.company(.demands)])
        model.query = "ligar expediente"
        await model.run(nil)
        #expect(model.problem == "O Helper precisa estar no ar para mudar o expediente.")
        await model.run(CommandCatalog.lume("oi"))
        #expect(model.problem == "O Helper precisa estar no ar para falar com o Lume.")
        #expect(trace.destinations.count == 1)
    }
}
