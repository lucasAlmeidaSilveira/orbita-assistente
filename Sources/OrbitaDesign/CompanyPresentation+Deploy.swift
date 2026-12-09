import Foundation
import OrbitaCore

/// Os textos do deploy depois do merge: a faixa na conversa da demanda, o menu do PR e a notificação.
extension CompanyPresentation {
    /// Uma linha da faixa do deploy: um PR com deploy rodando. O `id` é o do PR (`pullRequestID`).
    public struct DeployLine: Identifiable, Hashable, Sendable {
        public struct Run: Hashable, Sendable {
            public let text: String
            public let tone: Tone
        }

        public let id: UUID
        /// O repositório (ou a branch, no PR antigo).
        public let place: String
        /// "PR #12"
        public let tag: String
        public let detail: String
        public let runs: [Run]
        /// Aonde o clique leva: o que falhou, senão o que roda; sem nenhum, o PR.
        public let link: String
        public let spoken: String
    }

    /// "◐ DEPLOY RODANDO", "◌ ESPERANDO O DEPLOY", com o número quando há mais de um PR.
    public static func deployTitle(_ requests: [PullRequestRef]) -> String {
        let count = requests.count > 1 ? " (\(requests.count))" : ""
        let running = requests.contains { $0.deploy?.state == .running }
        return running ? "◐ DEPLOY RODANDO\(count)" : "◌ ESPERANDO O DEPLOY\(count)"
    }

    /// O selo de um workflow ou status: "◐ DEPLOY · RODANDO", "● VERCEL · PASSOU", "✕ MIGRATIONS · FALHOU".
    public static func deployRun(_ run: PullRequestRef.Deploy.Run) -> DeployLine.Run {
        switch run.state {
        case .queued: DeployLine.Run(text: "◌ \(run.name) · na fila", tone: .attention)
        case .running: DeployLine.Run(text: "◐ \(run.name) · rodando", tone: .attention)
        case .passed: DeployLine.Run(text: "● \(run.name) · passou", tone: .active)
        case .failed: DeployLine.Run(text: "✕ \(run.name) · falhou", tone: .danger)
        case .cancelled: DeployLine.Run(text: "○ \(run.name) · cancelado", tone: .quiet)
        case .skipped: DeployLine.Run(text: "○ \(run.name) · pulado", tone: .quiet)
        }
    }

    public static func deployLine(_ request: PullRequestRef) -> DeployLine {
        let place = request.repository.isEmpty ? request.branch : request.repository
        let deploy = request.deploy
        let merged = deploy.map { "merge às \(time($0.startedAt))" } ?? "merge feito"
        let runs = deploy?.runs ?? []
        let detail: String
        if runs.isEmpty {
            detail = "\(merged) · esperando o GitHub mostrar o que roda"
        } else {
            let done = runs.filter(\.state.isDone).count
            detail = "\(merged) · \(done) de \(runs.count) \(done == 1 ? "terminou" : "terminaram")"
        }
        let summary = deploy?.summary ?? ""
        return DeployLine(
            id: pullRequestID(request), place: place, tag: request.title, detail: detail, runs: runs.map(deployRun),
            link: deploy?.link ?? request.url,
            spoken: "Deploy do \(request.title) em \(place): " + (summary.isEmpty ? "esperando o GitHub mostrar o que roda" : summary)
        )
    }

    /// O item do deploy no menu do PR: "Deploy rodando", "Deploy concluído", "Deploy falhou"… com a
    /// hora do fim e o tom. `nil` no PR sem deploy acompanhado.
    public static func deployMenuItem(_ request: PullRequestRef) -> (text: String, detail: String?, tone: Tone)? {
        guard let deploy = request.deploy else { return nil }
        let end = deploy.finishedAt.map { time($0) }
        return switch deploy.state {
        case .waiting: ("Deploy: esperando o GitHub", nil, .attention)
        case .running: ("Deploy rodando", deploy.summary, .attention)
        case .passed: ("Deploy concluído", end, .active)
        case .failed: ("Deploy falhou", end, .danger)
        case .cancelled: ("Deploy cancelado", end, .quiet)
        case .nothing: ("Sem deploy", "Nada rodou depois do merge", .quiet)
        case .stopped: ("Deploy sem fim visto", deploy.problem, .quiet)
        }
    }

    /// A notificação do fim do deploy. `nil` quando nada rodou: o aviso na conversa basta.
    public static func deployNotification(_ report: DeployReport) -> (title: String, body: String)? {
        guard let deploy = report.request.deploy else { return nil }
        let place = report.request.repository.isEmpty ? "" : " (\(report.request.repository))"
        let what = "\(report.request.title)\(place) · \(report.demandRef) \(report.demandTitle)"
        return switch deploy.state {
        case .passed: ("Deploy concluído", "\(what): \(deploy.summary).")
        case .failed: ("Deploy falhou", "\(what): \(deploy.summary).")
        case .cancelled: ("Deploy cancelado", "\(what): \(deploy.summary).")
        case .stopped: ("O Órbita parou de acompanhar o deploy", "\(what): \(deploy.problem ?? "veja no GitHub").")
        case .waiting, .running, .nothing: nil
        }
    }
}
