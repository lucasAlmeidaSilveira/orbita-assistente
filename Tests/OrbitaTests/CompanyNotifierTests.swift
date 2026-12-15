import Foundation
import Testing
import OrbitaCore
@testable import Orbita

/// Central de notificações de mentira: guarda o que foi publicado e o que foi retirado.
@MainActor
private final class RecordingCenter: NotificationCenterClient {
    private(set) var authorizationRequests = 0
    private(set) var posted: [OrbitaNotification] = []
    private(set) var removed: [String] = []

    /// O que está na Central agora.
    var showing: [String] { posted.map(\.id).filter { !removed.contains($0) } }

    func requestAuthorization() async -> Bool {
        authorizationRequests += 1
        return true
    }

    func post(_ notification: OrbitaNotification) { posted.append(notification) }
    func remove(_ ids: [String]) { removed.append(contentsOf: ids) }
}

@MainActor
@Suite("Empresa: notificações de proposta, de conversa pausada e do fim do deploy")
struct CompanyNotifierTests {
    private final class Trace {
        var destinations: [AppDestination] = []
    }

    private struct Setup {
        let model: CompanyModel
        let notifier: CompanyNotifier
        let center: RecordingCenter
        let trace: Trace
    }

    private func setup() async -> Setup {
        let model = CompanyModel(client: DemoCompanyClient(replyDelay: .milliseconds(10)), retryDelay: .milliseconds(20))
        let center = RecordingCenter()
        let trace = Trace()
        let notifier = CompanyNotifier(model: model, connectTimeout: .milliseconds(200)) { trace.destinations.append($0) }
        notifier.start(center: center)
        model.start()
        await eventually { model.isConnected }
        return Setup(model: model, notifier: notifier, center: center, trace: trace)
    }

    /// Pede um agente ao Lume da demonstração, que responde com uma proposta nova.
    private func propose(_ setup: Setup) async throws -> Proposal {
        let lume = try #require(await setup.model.openLume())
        #expect(await setup.model.send("Quero criar um agente de pesquisa", to: lume))
        await eventually { setup.center.posted.contains { $0.category == .approval } }
        // O aviso da proposta chega antes do retrato que a traz.
        await eventually { setup.model.snapshot.proposals.contains { $0.title.contains("Ganimedes") } }
        return try #require(setup.model.snapshot.proposals.first { $0.title.contains("Ganimedes") })
    }

    @Test("A notificação leva a órbita e o nome dela; sem órbita, é da original; a órbita apagada leva as dela embora")
    func orbit() async throws {
        let model = CompanyModel(client: DemoCompanyClient(replyDelay: .milliseconds(10)), retryDelay: .milliseconds(20))
        let center = RecordingCenter()
        let home = OrbitID("casa")
        let notifier = CompanyNotifier(model: model, orbit: home, orbitName: { "Casa" }) { _ in }
        notifier.start(center: center)
        model.start()
        await eventually { model.isConnected }
        let setup = Setup(model: model, notifier: notifier, center: center, trace: Trace())
        _ = try await propose(setup)
        let posted = try #require(center.posted.first { $0.category == .approval })
        #expect(posted.title == "Lume pede você · Casa")
        #expect(CompanyNotifier.orbit(in: posted.info) == home)
        #expect(CompanyNotifier.orbit(in: ["conversa": "x"]) == .origin)
        notifier.retire()
        #expect(center.showing.isEmpty)
        model.stop()
    }

    @Test("O que já esperava na abertura não notifica; a proposta nova notifica com quem pede e o que pede")
    func newProposal() async throws {
        let setup = await setup()
        await eventually { setup.center.authorizationRequests == 1 }
        #expect(setup.model.snapshot.proposals.count == 4)
        #expect(setup.center.posted.isEmpty)

        let proposal = try await propose(setup)
        let posted = try #require(setup.center.posted.first)
        #expect(setup.center.posted.count == 1)
        #expect(posted.id == CompanyNotifier.id(of: proposal.id))
        #expect(posted.category == .approval)
        #expect(posted.title == "Lume pede você")
        #expect(posted.body == proposal.title)
        setup.model.stop()
    }

    @Test("Aprovar pela notificação manda a mesma resposta do cartão, e a notificação sai")
    func approve() async throws {
        let setup = await setup()
        let proposal = try await propose(setup)
        let id = CompanyNotifier.id(of: proposal.id)
        await setup.notifier.respond(to: id, action: .approve)
        await eventually { !setup.model.snapshot.proposals.contains { $0.id == proposal.id } }
        await eventually { setup.model.agents.contains { $0.planet == "Ganimedes" } }
        await eventually { setup.center.removed.contains(id) }
        #expect(setup.center.showing.isEmpty)
        #expect(setup.trace.destinations.isEmpty)
        setup.model.stop()
    }

    @Test("Respondida no cartão, a notificação sai; o botão de uma proposta que não espera mais só limpa")
    func answeredElsewhere() async throws {
        let setup = await setup()
        let proposal = try await propose(setup)
        let id = CompanyNotifier.id(of: proposal.id)
        await setup.model.answer(proposal, with: .reject)
        await eventually { setup.center.removed.contains(id) }
        let team = setup.model.agents.count

        await setup.notifier.respond(to: id, action: .approve)
        #expect(setup.model.agents.count == team)
        #expect(setup.trace.destinations.isEmpty)
        setup.model.stop()
    }

    @Test("O clique no corpo abre as Propostas; o da conversa pausada abre a conversa")
    func open() async throws {
        let setup = await setup()
        let proposal = try await propose(setup)
        await setup.notifier.respond(to: CompanyNotifier.id(of: proposal.id), action: .open)
        #expect(setup.trace.destinations == [.proposals])

        // A trava pausou uma conversa: o Helper avisa e a notificação diz qual.
        let paused = try #require(setup.model.snapshot.teamConversations.first { $0.conversation.state == .paused }).conversation
        setup.model.onPaused?(paused)
        let notice = try #require(setup.center.posted.last)
        #expect(notice.id == CompanyNotifier.id(ofPaused: paused.id))
        #expect(notice.category == .alert)
        #expect(notice.title == "Conversa pausada")
        #expect(notice.body.hasPrefix("# Revisão semanal dos contextos"))
        await setup.notifier.respond(to: notice.id, action: .open, info: notice.info)
        #expect(setup.trace.destinations == [.proposals, .conversation(paused.id)])
        setup.model.stop()
    }

    @Test("O fim do deploy depois do merge notifica o resultado; o clique abre a conversa da demanda; sem deploy, não notifica")
    func deploy() async throws {
        let setup = await setup()
        let demand = try #require(setup.model.snapshot.demands.first { !$0.openPullRequests.isEmpty })
        let request = try #require(demand.openPullRequests.first)
        let review = try #require(await setup.model.reviewPullRequest(demand: demand.id, url: request.url).review)
        let order = PullRequestMerge(url: request.url, method: .squash, headCommit: review.headCommit, deletesBranch: true)
        #expect(await setup.model.mergePullRequest(demand: demand.id, order) == nil)

        // A demonstração termina o deploy pouco depois do merge, como o Helper avisa no fim.
        await eventually { setup.center.posted.contains { $0.id == CompanyNotifier.id(ofDeploy: request.url) } }
        let notice = try #require(setup.center.posted.last)
        #expect(notice.category == .alert)
        #expect(notice.title == "Deploy concluído")
        #expect(notice.body == "PR #12 (orbita-assistente) · d6 Corrigir o atalho da busca: CI (Actions) e Vercel passaram.")
        await setup.notifier.respond(to: notice.id, action: .open, info: notice.info)
        #expect(setup.trace.destinations == [.conversation(demand.conversationID)])

        // Nada rodou no commit do merge: o aviso na conversa basta.
        var quiet = request
        quiet.deploy = PullRequestRef.Deploy(commit: String(repeating: "a", count: 40), startedAt: Date(), state: .nothing)
        let count = setup.center.posted.count
        setup.model.onDeploy?(DeployReport(
            demandID: demand.id, conversationID: demand.conversationID, demandRef: demand.ref, demandTitle: demand.title, request: quiet
        ))
        #expect(setup.center.posted.count == count)
        setup.model.stop()
    }

    @Test("Parado, o notificador não publica mais")
    func stopped() async throws {
        let setup = await setup()
        setup.notifier.stop()
        #expect(setup.model.onProposal == nil)
        #expect(setup.model.onPaused == nil)
        #expect(setup.model.onDeploy == nil)
        setup.model.stop()
    }
}
