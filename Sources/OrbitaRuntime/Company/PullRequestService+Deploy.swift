import Foundation
import OrbitaCore

/// Os prazos de acompanhar o deploy depois do merge.
enum DeployTiming {
    /// A primeira leitura: o GitHub cria os workflows e os status uns segundos depois do merge.
    static let firstLook: Duration = .seconds(10)
    /// Entre uma leitura e a outra, enquanto algo roda.
    static let interval: Duration = .seconds(15)
    /// Sem nada no commit até aqui, o repositório não tem deploy.
    static let appearWindow: TimeInterval = 180
    /// Com tudo terminado, quanto esperar por um workflow que só começa quando outro acaba
    /// (`workflow_run`) antes de dar o deploy por encerrado.
    static let settle: TimeInterval = 30
    /// Depois disto o Órbita para de ler, terminado ou não.
    static let limit: TimeInterval = 3_600
    /// Leituras seguidas que falham antes de parar.
    static let failuresToStop = 8
}

// MARK: O deploy depois do merge

extension PullRequestService {
    /// O que roda no commit do merge, numa chamada: os check suites (um por workflow do Actions,
    /// ou por app com checks) e os status do commit (a Vercel, por exemplo). Só lê.
    static let deployQuery = """
        query($owner: String!, $name: String!, $oid: GitObjectID!) {
          repository(owner: $owner, name: $name) {
            object(oid: $oid) {
              ... on Commit {
                checkSuites(first: 50) {
                  nodes {
                    status conclusion
                    app { name }
                    workflowRun { url workflow { name } }
                    checkRuns(first: 1) { totalCount nodes { detailsUrl } }
                  }
                }
                status { contexts { context state targetUrl } }
              }
            }
          }
        }
        """

    /// O commit do merge no `gh pr view --json …,mergeCommit`: `{"mergeCommit":{"oid":"…"}}`.
    static func mergeCommit(in json: String) -> String? {
        guard let object = try? JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any],
              let commit = object["mergeCommit"] as? [String: Any], let oid = commit["oid"] as? String, isCommit(oid) else { return nil }
        return oid
    }

    /// O que roda agora no commit do merge do PR.
    func deployRuns(of request: PullRequestRef, commit: String) async throws -> [PullRequestRef.Deploy.Run] {
        guard let (owner, name) = Self.repository(of: request.url) else { throw CommandFailure("O endereço do PR não é do GitHub.") }
        guard Self.isCommit(commit) else { throw CommandFailure("O commit do merge não é um hash.") }
        let read = try await gh(
            ["api", "graphql", "--raw-field", "query=\(Self.deployQuery)", "--raw-field", "owner=\(owner)",
             "--raw-field", "name=\(name)", "--raw-field", "oid=\(commit)"],
            in: nil
        )
        guard read.succeeded else { throw CommandFailure("O gh não leu o deploy: \(read.reason)") }
        guard let runs = Self.deployRuns(in: read.output) else { throw CommandFailure("O GitHub devolveu um deploy que o Órbita não entende.") }
        return runs
    }

    /// O JSON da `deployQuery`. Os check suites sem workflow e sem check nenhum ficam de fora: o
    /// GitHub cria um, parado na fila, para cada app instalado no repositório (Vercel, Render…),
    /// mesmo quando o app não roda nada. O commit que o GitHub ainda não conhece não tem nada.
    static func deployRuns(in json: String) -> [PullRequestRef.Deploy.Run]? {
        guard let object = try? JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any],
              let data = object["data"] as? [String: Any] else { return nil }
        guard let repository = data["repository"] as? [String: Any], let commit = repository["object"] as? [String: Any] else { return [] }
        var workflows: [PullRequestRef.Deploy.Run] = []
        var checks: [PullRequestRef.Deploy.Run] = []
        let suites = (commit["checkSuites"] as? [String: Any])?["nodes"] as? [[String: Any]] ?? []
        for suite in suites {
            let state = suiteState(status: suite["status"] as? String ?? "", conclusion: suite["conclusion"] as? String ?? "")
            let runs = suite["checkRuns"] as? [String: Any]
            if let workflow = suite["workflowRun"] as? [String: Any] {
                let name = (workflow["workflow"] as? [String: Any])?["name"] as? String ?? "Workflow"
                workflows.append(.init(name: name, kind: .workflow, state: state, url: link(workflow["url"])))
            } else if runs?["totalCount"] as? Int ?? 0 > 0 {
                let first = (runs?["nodes"] as? [[String: Any]])?.first
                let name = (suite["app"] as? [String: Any])?["name"] as? String ?? "Check"
                checks.append(.init(name: name, kind: .check, state: state, url: link(first?["detailsUrl"])))
            }
        }
        let contexts = (commit["status"] as? [String: Any])?["contexts"] as? [[String: Any]] ?? []
        let statuses = contexts.compactMap { context -> PullRequestRef.Deploy.Run? in
            guard let name = context["context"] as? String, !name.isEmpty else { return nil }
            return .init(name: name, kind: .status, state: statusState(context["state"] as? String ?? ""), url: link(context["targetUrl"]))
        }
        return workflows + checks + statuses
    }

    static func suiteState(status: String, conclusion: String) -> PullRequestRef.Deploy.Run.State {
        switch status {
        case "COMPLETED":
            switch conclusion {
            case "SUCCESS", "NEUTRAL": .passed
            case "SKIPPED": .skipped
            case "CANCELLED": .cancelled
            default: .failed
            }
        case "IN_PROGRESS": .running
        default: .queued
        }
    }

    /// O status do commit: a Vercel fica em `PENDING` enquanto faz o deploy.
    static func statusState(_ state: String) -> PullRequestRef.Deploy.Run.State {
        switch state {
        case "SUCCESS": .passed
        case "FAILURE", "ERROR": .failed
        case "PENDING": .running
        default: .queued
        }
    }

    /// Só endereço `https`.
    private static func link(_ value: Any?) -> String? {
        guard let text = value as? String, let url = URL(string: text), url.scheme == "https", url.host != nil else { return nil }
        return text
    }

    /// O passo seguinte do acompanhamento, com o que a leitura trouxe. `settledSince` é desde
    /// quando tudo está terminado, sem nada novo: passado o `settle`, o deploy acaba.
    static func advance(
        _ deploy: PullRequestRef.Deploy, with runs: [PullRequestRef.Deploy.Run], settledSince: Date?, now: Date
    ) -> (deploy: PullRequestRef.Deploy, settledSince: Date?) {
        var next = deploy
        let appeared = Set(runs.map { "\($0.kind.rawValue):\($0.name)" }) != Set(deploy.runs.map { "\($0.kind.rawValue):\($0.name)" })
        next.runs = runs
        if runs.isEmpty {
            guard now.timeIntervalSince(deploy.startedAt) >= DeployTiming.appearWindow else {
                next.state = .waiting
                return (next, nil)
            }
            next.state = .nothing
            next.finishedAt = now
            return (next, nil)
        }
        guard runs.allSatisfy(\.state.isDone) else {
            next.state = .running
            return (stoppedIfLate(next, now: now), nil)
        }
        let since = appeared ? now : (settledSince ?? now)
        guard now.timeIntervalSince(since) >= DeployTiming.settle else {
            next.state = .running
            return (stoppedIfLate(next, now: now), since)
        }
        next.state = runs.contains { $0.state == .failed } ? .failed : runs.contains { $0.state == .cancelled } ? .cancelled : .passed
        next.finishedAt = since
        return (next, nil)
    }

    /// Passou do `limit` sem terminar: o Órbita para de ler.
    static func stoppedIfLate(_ deploy: PullRequestRef.Deploy, now: Date) -> PullRequestRef.Deploy {
        guard deploy.state.isWatching, now.timeIntervalSince(deploy.startedAt) >= DeployTiming.limit else { return deploy }
        var stopped = deploy
        stopped.state = .stopped
        stopped.finishedAt = now
        stopped.problem = "passou de uma hora sem terminar"
        return stopped
    }
}
