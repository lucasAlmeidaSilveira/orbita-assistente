import Foundation
import Testing
import OrbitaCore
@testable import OrbitaDesign

@Suite("Deploy depois do merge: textos da faixa, do menu do PR e da notificação")
struct DeployPresentationTests {
    typealias Run = PullRequestRef.Deploy.Run

    static func request(_ state: PullRequestRef.Deploy.State, _ runs: [Run] = [], finished: Date? = nil) -> PullRequestRef {
        PullRequestRef(
            url: "https://github.com/lucas/site/pull/4", number: 4, state: .merged, branch: "orbita/io/d7", repository: "site",
            deploy: .init(commit: String(repeating: "a", count: 40), startedAt: Date(), state: state, runs: runs, finishedAt: finished)
        )
    }

    static let running = [
        Run(name: "Deploy", kind: .workflow, state: .running, url: "https://github.com/lucas/site/actions/runs/1"),
        Run(name: "Vercel", kind: .status, state: .passed, url: "https://vercel.com/lucas/site"),
    ]

    @Test("O título da faixa diz se algo roda ou se ainda espera o GitHub, com o número quando há mais de um PR")
    func title() {
        #expect(CompanyPresentation.deployTitle([Self.request(.running, Self.running)]) == "◐ DEPLOY RODANDO")
        #expect(CompanyPresentation.deployTitle([Self.request(.waiting)]) == "◌ ESPERANDO O DEPLOY")
        #expect(CompanyPresentation.deployTitle([Self.request(.waiting), Self.request(.running, Self.running)]) == "◐ DEPLOY RODANDO (2)")
    }

    @Test("Um selo por workflow ou status, com o estado e o tom")
    func runs() {
        #expect(CompanyPresentation.deployRun(Run(name: "Deploy", kind: .workflow, state: .running)) == .init(text: "◐ Deploy · rodando", tone: .attention))
        #expect(CompanyPresentation.deployRun(Run(name: "Vercel", kind: .status, state: .passed)) == .init(text: "● Vercel · passou", tone: .active))
        #expect(CompanyPresentation.deployRun(Run(name: "Migrations", kind: .workflow, state: .failed)) == .init(text: "✕ Migrations · falhou", tone: .danger))
        #expect(CompanyPresentation.deployRun(Run(name: "CI", kind: .workflow, state: .queued)) == .init(text: "◌ CI · na fila", tone: .attention))
        #expect(CompanyPresentation.deployRun(Run(name: "CI", kind: .workflow, state: .cancelled)).tone == .quiet)
    }

    @Test("A linha da faixa: o repositório, o PR, quanto já terminou e aonde o clique leva")
    func line() {
        let line = CompanyPresentation.deployLine(Self.request(.running, Self.running))
        #expect(line.place == "site" && line.tag == "PR #4")
        #expect(line.detail.hasSuffix(" · 1 de 2 terminou"))
        #expect(line.runs.map(\.text) == ["◐ Deploy · rodando", "● Vercel · passou"])
        #expect(line.link == "https://github.com/lucas/site/actions/runs/1")
        #expect(line.spoken == "Deploy do PR #4 em site: Deploy (Actions) ainda roda; Vercel passou")
        let waiting = CompanyPresentation.deployLine(Self.request(.waiting))
        #expect(waiting.detail.hasSuffix(" · esperando o GitHub mostrar o que roda") && waiting.runs.isEmpty)
        #expect(waiting.link == "https://github.com/lucas/site/pull/4")
    }

    @Test("O item do deploy no menu do PR")
    func menu() {
        #expect(CompanyPresentation.deployMenuItem(Self.request(.running, Self.running))?.text == "Deploy rodando")
        #expect(CompanyPresentation.deployMenuItem(Self.request(.failed))?.tone == .danger)
        #expect(CompanyPresentation.deployMenuItem(Self.request(.nothing))?.text == "Sem deploy")
        var open = Self.request(.running)
        open.deploy = nil
        #expect(CompanyPresentation.deployMenuItem(open) == nil)
    }

    @Test("A notificação do fim: o resultado no título, o PR, a demanda e o resumo no corpo; sem deploy, nenhuma")
    func notification() {
        func report(_ request: PullRequestRef) -> DeployReport {
            DeployReport(demandID: UUID(), conversationID: UUID(), demandRef: "d7", demandTitle: "Publicar a página de preços", request: request)
        }
        let failed = [Run(name: "Deploy", kind: .workflow, state: .failed), Run(name: "Vercel", kind: .status, state: .passed)]
        let text = CompanyPresentation.deployNotification(report(Self.request(.failed, failed)))
        #expect(text?.title == "Deploy falhou")
        #expect(text?.body == "PR #4 (site) · d7 Publicar a página de preços: Deploy (Actions) falhou; Vercel passou.")
        #expect(CompanyPresentation.deployNotification(report(Self.request(.passed, [failed[1]])))?.title == "Deploy concluído")
        #expect(CompanyPresentation.deployNotification(report(Self.request(.nothing))) == nil)
        #expect(CompanyPresentation.deployNotification(report(Self.request(.running, Self.running))) == nil)
    }
}
