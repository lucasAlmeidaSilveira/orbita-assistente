import Foundation
import Testing
import OrbitaCore
import OrbitaProviders
import OrbitaStore
@testable import OrbitaRuntime

/// O Lume e o planeta com ferramentas: ele roda o planeta com um pedido, pelo cartão, mas não
/// cria nem muda as ferramentas, e a edição dele não as apaga.
@Suite("Lume · planeta com ferramentas")
struct LumeToolPlanetTests {
    /// A Vega: ferramentas sem pasta (vale em qualquer Mac), disparada pela tarefa de outro agente.
    private func vega(permissions: Set<Permission> = [.useWeb, .createNotes], autonomy: Autonomy = .suggest) -> AgentManifest {
        var manifest = makeManifest("vega", trigger: .event(.task), autonomy: autonomy, permissions: permissions, outputs: [.summary])
        manifest.tools = AgentTools(sites: ["github.com"], maxMinutes: 5)
        manifest.sources = []
        manifest.filters = []
        manifest.isNative = false
        return manifest
    }

    private func harness(_ replies: [FixtureProvider.Reply] = [], vega: AgentManifest) async throws -> LumeHarness {
        let harness = try await LumeHarness(replies)
        let response = await harness.service.handle(.upsertManifest(vega))
        #expect(isOK(response), "\(response)")
        return harness
    }

    @Test("Rodar: só o planeta com ferramentas; o cartão diz o pedido, e o Confirmar manda o tique do Lume com ele")
    func runs() async throws {
        let output = #"{"verdict":"ignored","confidence":"high","summary":"Nada novo no site","steps":[],"rulesApplied":[],"outputs":[]}"#
        let harness = try await harness([
            assistantTurn("Proponho.", actions: [
                LumeAction(kind: .runAgent, agent: "kepler", text: "Organize"),
                LumeAction(kind: .runAgent, agent: "vega", text: "Veja se o Astro tem versão nova"),
                LumeAction(kind: .runAgent, agent: "vega", text: "  "),
            ]),
            .json(output),
        ], vega: vega())
        let cards = try await harness.ask("Roda a Vega").actions
        #expect(cards.map(\.state) == [.failed, .pending, .failed])
        #expect(cards[0].error == "Só um planeta com ferramentas roda a pedido do Lume. Com Kepler, converse pelo chat dele.")
        #expect(cards[1].title == "Rodar Vega")
        #expect(cards[1].detail == "Roda agora pelo Claude Code, até 5 min, com o pedido “Veja se o Astro tem versão nova”. O resultado vai ao log de Vega.")
        #expect(!cards[1].isDestructive)
        #expect(cards[2].error == "Falta o pedido para Vega.")

        #expect(isOK(await harness.confirm(cards[1])))
        try await eventually { (try? await harness.database.decisions.query(DecisionQuery(agents: [AgentID("vega")])).count) == 1 }
        let decision = try #require(try await harness.database.decisions.query(DecisionQuery(agents: [AgentID("vega")])).first)
        let event = try #require(try await harness.database.events.get(decision.input))
        #expect(event.emitter == .lume)
        guard case .tick(let tick) = event.payload else {
            Issue.record("a entrada não é um tique")
            return
        }
        #expect(tick.label == "pedido do Lume")
        #expect(tick.request == "Veja se o Astro tem versão nova")
        let request = try #require(harness.provider.toolRequests.last)
        #expect(request.user.contains("<pedido_do_usuario>\nVeja se o Astro tem versão nova\n</pedido_do_usuario>"))
    }

    @Test("Agindo e mudando arquivos, o cartão de rodar é destrutivo e diz isso")
    func actsIsDestructive() async throws {
        let harness = try await harness([
            assistantTurn("Proponho.", actions: [LumeAction(kind: .runAgent, agent: "vega", text: "Atualize")]),
        ], vega: vega(permissions: [.useWeb, .createNotes], autonomy: .act))
        let card = try #require(try await harness.ask("Roda").actions.only)
        #expect(!card.isDestructive)
        guard case .valid(_, let detail, let isDestructive, _, _, _) = await harness.service.checkRun(
            {
                var acting = vega(permissions: [.runCommands, .createNotes], autonomy: .act)
                acting.tools = AgentTools(folders: [FolderGrant(path: "/Users/teste/Dev/site", canWrite: true)])
                return acting
            }(),
            request: "Atualize"
        ) else {
            Issue.record("não valeu")
            return
        }
        #expect(isDestructive)
        #expect(detail.hasSuffix("Agindo, ele cria arquivos e roda comandos sem pedir você."))
    }

    @Test("Editar pelo Lume mantém as ferramentas e as permissões delas, que o rascunho não tem")
    func editKeepsTools() async throws {
        let harness = try await harness(vega: vega())
        let saved = try #require(await harness.agent("vega"))
        var draft = AgentManifestDraft(saved)
        draft.permissions.removeAll { Permission.tools.contains($0) }
        draft.role = "Cuida do site"
        harness.provider.enqueue([
            assistantTurn("Proponho a função nova.", actions: [LumeAction(kind: .editAgent, agent: "vega")], draft: draft),
        ])
        let card = try #require(try await harness.ask("Muda a função da Vega").actions.only)
        #expect(card.state == .pending)
        #expect(isOK(await harness.confirm(card)))
        let edited = try #require(await harness.agent("vega"))
        #expect(edited.role == "Cuida do site")
        #expect(edited.tools == saved.tools)
        #expect(edited.permissions.contains(.useWeb))
    }

    @Test("O estado do Lume marca o planeta com ferramentas, com o que ele pode e os sites")
    func stateShowsTools() async throws {
        let harness = try await harness([assistantTurn("Oi.")], vega: vega())
        _ = try await harness.ask("Oi")
        let user = try #require(harness.provider.requests.last?.user)
        #expect(user.contains("· ferramentas useWeb · sites github.com · até 5 min"))
    }
}
