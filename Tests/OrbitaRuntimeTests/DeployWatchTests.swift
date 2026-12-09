import Foundation
import Testing
import OrbitaCore
@testable import OrbitaRuntime

/// O deploy depois do merge: o que a consulta do `gh` devolve vira os workflows e os status, e a
/// regra de quando o deploy acaba (nada apareceu, tudo terminou, passou do prazo). Os JSONs têm o
/// formato que o GitHub devolveu para PRs de verdade (um deploy pelo Actions, um pela Vercel).
@Suite("Deploy depois do merge: a leitura e quando acaba")
struct DeployWatchTests {
    /// Os check suites que o GitHub cria para cada app instalado, parados na fila e sem check.
    static let phantoms = """
        {"status":"QUEUED","conclusion":null,"app":{"name":"Vercel"},"workflowRun":null,"checkRuns":{"totalCount":0,"nodes":[]}},
        {"status":"QUEUED","conclusion":null,"app":{"name":"Render"},"workflowRun":null,"checkRuns":{"totalCount":0,"nodes":[]}}
        """

    static let actions = """
        {"data":{"repository":{"object":{"checkSuites":{"nodes":[\(phantoms),
          {"status":"COMPLETED","conclusion":"FAILURE","app":{"name":"GitHub Actions"},
           "workflowRun":{"url":"https://github.com/dono/loja/actions/runs/48324243498","workflow":{"name":"Deploy"}},
           "checkRuns":{"totalCount":1,"nodes":[{"detailsUrl":"https://github.com/dono/loja/actions/runs/48324243498/job/1"}]}},
          {"status":"IN_PROGRESS","conclusion":null,"app":{"name":"GitHub Actions"},
           "workflowRun":{"url":"https://github.com/dono/loja/actions/runs/2","workflow":{"name":"Migrations"}},
           "checkRuns":{"totalCount":2,"nodes":[]}},
          {"status":"COMPLETED","conclusion":"SUCCESS","app":{"name":"Cloudflare Pages"},"workflowRun":null,
           "checkRuns":{"totalCount":1,"nodes":[{"detailsUrl":"https://dash.cloudflare.com/x"}]}}
        ]},"status":null}}}}
        """

    static let vercel = """
        {"data":{"repository":{"object":{"checkSuites":{"nodes":[\(phantoms)]},
          "status":{"contexts":[{"context":"Vercel","state":"PENDING","targetUrl":"https://vercel.com/dono/app/B2LC"},
                                {"context":"ci/lint","state":"ERROR","targetUrl":"javascript:alert(1)"}]}}}}}
        """

    typealias Run = PullRequestRef.Deploy.Run

    @Test("Os workflows, os checks de outro app e os status do commit; os suites parados sem check ficam de fora")
    func parse() throws {
        let actions = try #require(PullRequestService.deployRuns(in: Self.actions))
        #expect(actions == [
            Run(name: "Deploy", kind: .workflow, state: .failed, url: "https://github.com/dono/loja/actions/runs/48324243498"),
            Run(name: "Migrations", kind: .workflow, state: .running, url: "https://github.com/dono/loja/actions/runs/2"),
            Run(name: "Cloudflare Pages", kind: .check, state: .passed, url: "https://dash.cloudflare.com/x"),
        ])
        let vercel = try #require(PullRequestService.deployRuns(in: Self.vercel))
        // A Vercel fica em PENDING enquanto faz o deploy; endereço que não é https não vira link.
        #expect(vercel == [
            Run(name: "Vercel", kind: .status, state: .running, url: "https://vercel.com/dono/app/B2LC"),
            Run(name: "ci/lint", kind: .status, state: .failed, url: nil),
        ])
        // O commit que o GitHub ainda não mostra não tem nada; o que não é a resposta não é lido.
        #expect(PullRequestService.deployRuns(in: #"{"data":{"repository":{"object":null}}}"#) == [])
        #expect(PullRequestService.deployRuns(in: #"{"errors":[{"message":"Bad credentials"}]}"#) == nil)
        #expect(PullRequestService.deployRuns(in: "HTTP 502") == nil)
    }

    @Test("O estado de cada suite e de cada status")
    func states() {
        #expect(PullRequestService.suiteState(status: "COMPLETED", conclusion: "SUCCESS") == .passed)
        #expect(PullRequestService.suiteState(status: "COMPLETED", conclusion: "NEUTRAL") == .passed)
        #expect(PullRequestService.suiteState(status: "COMPLETED", conclusion: "SKIPPED") == .skipped)
        #expect(PullRequestService.suiteState(status: "COMPLETED", conclusion: "CANCELLED") == .cancelled)
        #expect(PullRequestService.suiteState(status: "COMPLETED", conclusion: "TIMED_OUT") == .failed)
        #expect(PullRequestService.suiteState(status: "COMPLETED", conclusion: "STARTUP_FAILURE") == .failed)
        #expect(PullRequestService.suiteState(status: "IN_PROGRESS", conclusion: "") == .running)
        #expect(PullRequestService.suiteState(status: "WAITING", conclusion: "") == .queued)
        #expect(PullRequestService.statusState("SUCCESS") == .passed)
        #expect(PullRequestService.statusState("FAILURE") == .failed)
        #expect(PullRequestService.statusState("PENDING") == .running)
        #expect(PullRequestService.statusState("EXPECTED") == .queued)
    }

    @Test("O commit do merge sai do gh pr view; sem ele (fila de merge), nada")
    func mergeCommit() {
        let oid = String(repeating: "ab", count: 20)
        #expect(PullRequestService.mergeCommit(in: #"{"state":"MERGED","mergeCommit":{"oid":"\#(oid)"}}"#) == oid)
        #expect(PullRequestService.mergeCommit(in: #"{"state":"OPEN","mergeCommit":null}"#) == nil)
        #expect(PullRequestService.mergeCommit(in: #"{"mergeCommit":{"oid":"--admin"}}"#) == nil)
    }

    private static let start = Date(timeIntervalSince1970: 1_800_000_000)
    private static func deploy(_ runs: [Run] = [], state: PullRequestRef.Deploy.State = .waiting) -> PullRequestRef.Deploy {
        PullRequestRef.Deploy(commit: String(repeating: "a", count: 40), startedAt: start, state: state, runs: runs)
    }

    @Test("Sem nada no commit, espera até a janela; passada ela, o repositório não tem deploy")
    func nothing() {
        let waiting = PullRequestService.advance(Self.deploy(), with: [], settledSince: nil, now: Self.start + 60)
        #expect(waiting.deploy.state == .waiting && waiting.settledSince == nil)
        let none = PullRequestService.advance(Self.deploy(), with: [], settledSince: nil, now: Self.start + DeployTiming.appearWindow)
        #expect(none.deploy.state == .nothing && none.deploy.finishedAt == Self.start + DeployTiming.appearWindow)
    }

    @Test("Com tudo terminado, espera o settle por um workflow que vem depois; o fim é a hora em que tudo terminou")
    func settle() {
        let deploy = Run(name: "Deploy", kind: .workflow, state: .running)
        let vercel = Run(name: "Vercel", kind: .status, state: .passed)
        var step = PullRequestService.advance(Self.deploy(), with: [deploy, vercel], settledSince: nil, now: Self.start + 10)
        #expect(step.deploy.state == .running && step.settledSince == nil)

        var done = deploy
        done.state = .passed
        step = PullRequestService.advance(step.deploy, with: [done, vercel], settledSince: step.settledSince, now: Self.start + 70)
        #expect(step.deploy.state == .running && step.settledSince == Self.start + 70)

        // Um workflow novo apareceu (o que roda depois do outro, com `workflow_run`): a espera recomeça.
        let late = Run(name: "Smoke", kind: .workflow, state: .passed)
        step = PullRequestService.advance(step.deploy, with: [done, vercel, late], settledSince: step.settledSince, now: Self.start + 85)
        #expect(step.deploy.state == .running && step.settledSince == Self.start + 85)
        step = PullRequestService.advance(step.deploy, with: [done, vercel, late], settledSince: step.settledSince, now: Self.start + 100)
        #expect(step.deploy.state == .running)
        step = PullRequestService.advance(step.deploy, with: [done, vercel, late], settledSince: step.settledSince, now: Self.start + 115)
        #expect(step.deploy.state == .passed && step.deploy.finishedAt == Self.start + 85 && step.settledSince == nil)
    }

    @Test("Falhou vale sobre cancelado, e cancelado sobre passou; pulado não conta como falha")
    func outcome() {
        func finished(_ states: [Run.State]) -> PullRequestRef.Deploy.State {
            let runs = states.enumerated().map { Run(name: "w\($0.offset)", kind: .workflow, state: $0.element) }
            let first = PullRequestService.advance(Self.deploy(runs, state: .running), with: runs, settledSince: nil, now: Self.start + 60)
            return PullRequestService.advance(first.deploy, with: runs, settledSince: first.settledSince, now: Self.start + 60 + DeployTiming.settle).deploy.state
        }
        #expect(finished([.passed, .failed, .cancelled]) == .failed)
        #expect(finished([.passed, .cancelled]) == .cancelled)
        #expect(finished([.passed, .skipped]) == .passed)
    }

    @Test("Passado o prazo sem terminar, o Órbita para de ler")
    func limit() {
        let running = [Run(name: "Deploy", kind: .workflow, state: .running)]
        let late = PullRequestService.advance(Self.deploy(running, state: .running), with: running, settledSince: nil, now: Self.start + DeployTiming.limit)
        #expect(late.deploy.state == .stopped && late.deploy.problem == "passou de uma hora sem terminar")
    }

    @Test("O resumo, o link e o aviso da conversa")
    func notice() {
        var request = PullRequestRef(url: "https://github.com/dono/loja/pull/12", number: 12, state: .merged, branch: "orbita/io/d6", repository: "loja")
        var deploy = Self.deploy([
            Run(name: "Vercel", kind: .status, state: .passed, url: "https://vercel.com/dono/loja/1"),
            Run(name: "Deploy", kind: .workflow, state: .failed, url: "https://github.com/dono/loja/actions/runs/1"),
        ], state: .failed)
        deploy.finishedAt = Self.start + 75
        request.deploy = deploy
        #expect(deploy.summary == "Deploy (Actions) falhou; Vercel passou")
        #expect(deploy.link == "https://github.com/dono/loja/actions/runs/1")
        #expect(Company.deployNotice(request)
            == "Deploy do PR #12 (loja) falhou em 1 min: Deploy (Actions) falhou; Vercel passou. Veja em https://github.com/dono/loja/actions/runs/1")

        deploy.runs = [Run(name: "Deploy", kind: .workflow, state: .passed), Run(name: "Vercel", kind: .status, state: .passed)]
        deploy.state = .passed
        deploy.finishedAt = Self.start + 40
        request.deploy = deploy
        #expect(Company.deployNotice(request) == "Deploy do PR #12 (loja) concluído em 40 s: Deploy (Actions) e Vercel passaram.")

        request.deploy = Self.deploy(state: .nothing)
        #expect(Company.deployNotice(request) == "Nada rodou no GitHub depois do merge do PR #12 (loja): não há deploy para acompanhar.")

        var stopped = Self.deploy(state: .stopped)
        stopped.problem = "O gh não leu o deploy: HTTP 401."
        request.deploy = stopped
        #expect(Company.deployNotice(request)
            == "O Órbita parou de acompanhar o deploy do PR #12 (loja): O gh não leu o deploy: HTTP 401. Veja em https://github.com/dono/loja/pull/12")
    }

    @Test("O PR gravado antes do deploy abre sem ele, e o deploy vai e volta pelo JSON")
    func codable() throws {
        let old = #"{"url":"https://github.com/dono/loja/pull/1","number":1,"state":"merged","branch":"orbita/io/d1","checkedAt":0}"#
        #expect(try JSONDecoder().decode(PullRequestRef.self, from: Data(old.utf8)).deploy == nil)
        var request = try JSONDecoder().decode(PullRequestRef.self, from: Data(old.utf8))
        request.deploy = Self.deploy([Run(name: "Vercel", kind: .status, state: .running, url: "https://vercel.com/x")], state: .running)
        let again = try JSONDecoder().decode(PullRequestRef.self, from: JSONEncoder().encode(request))
        #expect(again == request)
    }
}
