import Foundation
import OrbitaCore

/// O deploy depois do merge feito pelo Órbita: o Helper lê no GitHub o que roda no commit do
/// merge (os workflows do Actions e os status, como o da Vercel) até tudo terminar, guarda no PR
/// da demanda, mostra na conversa dela e, no fim, deixa um aviso ali e avisa o app para a
/// notificação. Só lê o GitHub e não chama o modelo.
extension Company {
    /// Passa a acompanhar o deploy do PR: o merge acabou de sair, ou o Helper subiu com um no meio.
    func watchDeploy(demand: UUID, url: String) {
        guard deployWatches[url] == nil else { return }
        deployWatches[url] = Task { [weak self] in
            await self?.followDeploy(demand: demand, url: url)
        }
    }

    /// Na subida: volta a ler os deploys que estavam rodando quando o Helper parou.
    func resumeDeploys() async {
        for demand in (try? await database.demands.watchingDeploy()) ?? [] {
            for request in demand.deployingPullRequests { watchDeploy(demand: demand.id, url: request.url) }
        }
    }

    private func followDeploy(demand id: UUID, url: String) async {
        defer { deployWatches[url] = nil }
        var settledSince: Date?
        var failures = 0
        var wait = DeployTiming.firstLook
        while !Task.isCancelled {
            do { try await sleep(wait) } catch { return }
            wait = DeployTiming.interval
            guard let demand = try? await database.demands.get(id),
                  let request = demand.pullRequests.first(where: { $0.url == url }),
                  let deploy = request.deploy, deploy.state.isWatching else { return }
            var next: PullRequestRef.Deploy
            do {
                let runs = try await pullRequests.deployRuns(of: request, commit: deploy.commit)
                failures = 0
                (next, settledSince) = PullRequestService.advance(deploy, with: runs, settledSince: settledSince, now: now())
            } catch {
                guard !Task.isCancelled else { return }
                failures += 1
                next = PullRequestService.stoppedIfLate(deploy, now: now())
                if next.state.isWatching, failures >= DeployTiming.failuresToStop || pullRequests.tools.gh == nil {
                    next.state = .stopped
                    next.finishedAt = now()
                    next.problem = Self.text(of: error)
                }
            }
            guard next != deploy else { continue }
            await save(next, of: url, in: id)
            guard next.state.isWatching else { return }
        }
    }

    /// Grava o deploy no PR da demanda como ela está agora. No fim, o aviso na conversa e o
    /// `deployFinished` para o app.
    private func save(_ deploy: PullRequestRef.Deploy, of url: String, in id: UUID) async {
        await beginChange()
        defer { endChange() }
        guard var demand = try? await database.demands.get(id), var request = demand.pullRequests.first(where: { $0.url == url }) else { return }
        request.deploy = deploy
        demand.store(request)
        do {
            try await database.demands.update(demand)
        } catch {
            Self.log.error("O deploy não pôde ser gravado: \(String(describing: type(of: error)), privacy: .public)")
            return
        }
        if !deploy.state.isWatching {
            await notice(Self.deployNotice(request), in: demand.conversationID, isError: deploy.state == .failed)
            broadcast(.deployFinished(DeployReport(
                demandID: demand.id, conversationID: demand.conversationID, demandRef: demand.ref, demandTitle: demand.title, request: request
            )))
        }
        await broadcastConversation(demand.conversationID)
        await broadcastSnapshot()
    }

    // MARK: O aviso

    /// O aviso do fim na conversa da demanda.
    static func deployNotice(_ request: PullRequestRef) -> String {
        guard let deploy = request.deploy else { return "" }
        let place = request.repository.isEmpty ? "" : " (\(request.repository))"
        let what = "\(request.title)\(place)"
        let runs = deploy.summary
        let link = deploy.link.map { " Veja em \($0)" } ?? ""
        let took = deploy.finishedAt.map { " em \(duration($0.timeIntervalSince(deploy.startedAt)))" } ?? ""
        switch deploy.state {
        case .passed: return "Deploy do \(what) concluído\(took): \(runs)."
        case .failed: return "Deploy do \(what) falhou\(took): \(runs).\(link)"
        case .cancelled: return "Deploy do \(what) cancelado: \(runs).\(link)"
        case .nothing: return "Nada rodou no GitHub depois do merge do \(what): não há deploy para acompanhar."
        case .stopped:
            let why = deploy.problem.map { ": \($0.hasSuffix(".") ? String($0.dropLast()) : $0)" } ?? ""
            return "O Órbita parou de acompanhar o deploy do \(what)\(why). Veja em \(deploy.link ?? request.url)"
        case .waiting, .running: return "Deploy do \(what) rodando: \(runs)."
        }
    }

    /// "40 s", "3 min".
    static func duration(_ seconds: TimeInterval) -> String {
        seconds < 60 ? "\(max(1, Int(seconds.rounded()))) s" : "\(Int((seconds / 60).rounded())) min"
    }
}
