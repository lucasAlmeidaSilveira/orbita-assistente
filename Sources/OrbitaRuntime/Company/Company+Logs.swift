import Foundation
import OrbitaCore

/// Os logs do GitHub Actions (`docs/ARCHITECTURE.md`, "Logs do GitHub Actions, passo a passo"). Quem
/// tem Código pede a leitura na saída do turno; o Helper confere que o repositório é da ficha, lê com
/// o `gh` do usuário e chama o agente de novo, no mesmo turno, com o trecho que importa. O agente
/// segue sem rede e sem `gh`, e nada aqui muda o GitHub: não há como rodar de novo nem cancelar.
extension Company {
    /// Leituras por rodada. As rodadas são as mesmas das consultas ao banco (`queryRounds`).
    static let logsPerRound = 3

    /// A pasta dos logs inteiros de um turno, só do usuário; `nil` quando não pôde ser criada, e aí
    /// o agente fica com o trecho.
    static func makeLogFolder() -> URL? {
        let folder = ToolRunSetup.root().appendingPathComponent("logs-\(UUID().uuidString)", isDirectory: true)
        guard (try? FileManager.default.createDirectory(
            at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700]
        )) != nil else { return nil }
        return URL(fileURLWithPath: CodeWorkspace.realPath(folder.path), isDirectory: true)
    }

    /// Faz as leituras de uma rodada, uma depois da outra. A que não passa volta recusada, com o
    /// motivo; as outras seguem.
    func readLogs(
        _ requests: [TurnOutput.LogRequest], in repositories: [AgentRepository], into folder: URL?
    ) async -> [TurnAssembler.LogReading] {
        let service = ActionsLogs(tools: workspaces.tools)
        var readings: [TurnAssembler.LogReading] = []
        for (index, request) in requests.enumerated() {
            let job = request.job.trimmingCharacters(in: .whitespacesAndNewlines)
            var reading = TurnAssembler.LogReading(
                repository: request.repository.trimmingCharacters(in: .whitespacesAndNewlines),
                run: request.run.trimmingCharacters(in: .whitespacesAndNewlines), job: job, result: .refused("")
            )
            if index >= Self.logsPerRound {
                reading.result = .refused("só \(Self.logsPerRound) leituras por rodada: esta ficou de fora.")
            } else if let (target, linked) = ActionsLogs.target(reading.run) {
                switch await logRepository(reading.repository, linked: linked, in: repositories, service: service) {
                case .failure(let refusal):
                    reading.result = .refused(refusal.text)
                case .success(let found):
                    reading.repository = found.name
                    do {
                        reading.result = .report(try await service.read(target, job: job, of: found.origin, into: folder))
                    } catch {
                        reading.result = .failed(Self.text(of: error))
                    }
                }
            } else {
                reading.result = .refused(
                    "“\(PromptText.oneLine(reading.run, limit: 80))” não é um run: use o número ou o endereço do run no GitHub, "
                        + "o PR (PR 12) ou \"\(TurnOutput.LogRequest.latest)\"."
                )
            }
            readings.append(reading)
        }
        return readings
    }

    /// De qual repositório da ficha é o pedido, e onde ele fica no GitHub. O endereço que o agente
    /// traz só serve se for de um deles.
    private func logRepository(
        _ name: String, linked: ActionsLogs.Repository?, in repositories: [AgentRepository], service: ActionsLogs
    ) async -> Result<(name: String, origin: ActionsLogs.Repository), CommandFailure> {
        let names = repositories.map(\.name).joined(separator: ", ")
        var candidates = repositories
        if !name.isEmpty {
            candidates = repositories.filter { $0.name.lowercased() == name.lowercased() }
            if candidates.isEmpty { return .failure(CommandFailure("“\(name)” não está nos seus repositórios (\(names)).")) }
        }
        if linked == nil, candidates.count > 1 {
            return .failure(CommandFailure("você tem mais de um repositório (\(names)): diga qual em \"repository\"."))
        }
        for candidate in candidates {
            guard let origin = await service.repository(at: candidate.path) else { continue }
            if linked == nil || linked?.matches(origin) == true { return .success((candidate.name, origin)) }
        }
        if let linked {
            return .failure(CommandFailure("o endereço é de \(linked.owner)/\(linked.name), que não é \(name.isEmpty ? "um dos seus repositórios (\(names))" : "o “\(name)”")."))
        }
        return .failure(CommandFailure("o origin de “\(candidates.first?.name ?? name)” não é um repositório do github.com."))
    }

    /// O aviso da conversa: os logs que o agente leu no turno, para o usuário ver.
    static func logSummary(_ readings: [TurnAssembler.LogReading], by planet: String) -> String {
        let lines = readings.map { reading -> String in
            let outcome: String
            switch reading.result {
            case .refused(let reason): outcome = "recusada: \(PromptText.oneLine(reason, limit: 200))"
            case .failed(let reason): outcome = "não foi lida: \(PromptText.oneLine(reason, limit: 200))"
            case .report(let report):
                guard let run = report.run else {
                    outcome = report.runs.count == 1 ? "1 run" : "\(report.runs.count) runs"
                    break
                }
                let read = report.logs.filter { $0.problem == nil }.compactMap { log in report.jobs.first { $0.id == log.job }?.name }
                outcome = "\(PromptText.oneLine(run.name, limit: 80)) \(TurnAssembler.actionsState(run.state))"
                    + (read.isEmpty ? "" : ", log de \(PromptText.oneLine(read.joined(separator: ", "), limit: 200))")
            }
            let request = PromptText.oneLine(reading.run, limit: 160) + (reading.job.isEmpty ? "" : ", job \(PromptText.oneLine(reading.job, limit: 80))")
            return "- \(reading.repository.isEmpty ? "" : "\(reading.repository) · ")\(request) → \(outcome)"
        }
        return "\(planet) leu os logs do GitHub Actions neste turno:\n" + lines.joined(separator: "\n")
    }
}
