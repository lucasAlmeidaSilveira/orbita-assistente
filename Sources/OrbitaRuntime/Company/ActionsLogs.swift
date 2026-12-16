import Foundation
import OrbitaCore

/// Quanto dos logs do GitHub Actions um turno lê.
enum ActionsLogLimits {
    /// Quantos runs a lista traz.
    static let listedRuns = 15
    /// Quantos jobs que falharam são lidos de uma vez; os outros o agente pede pelo nome.
    static let jobs = 3
    /// Quanto do log de um job o Helper guarda, do fim para o começo.
    static let logBytes = 5_000_000
    /// Quanto dos logs entra no prompt por pedido, dividido entre os jobs lidos. O resto fica no arquivo.
    static let shown = 12_000
    /// Quanto de uma linha do log entra no prompt.
    static let line = 500
    /// Quantas linhas de erro de antes do trecho são apontadas.
    static let earlierErrors = 5
    /// Quantos avisos do GitHub entram no lugar do log que não pôde ser lido.
    static let annotations = 5
}

/// Os logs do GitHub Actions, lidos com o `gh` do usuário. Só leitura: toda chamada é um `GET` da API
/// do GitHub, num caminho montado aqui com números e nomes conferidos, e nunca com texto do modelo.
struct ActionsLogs: Sendable {
    /// Um repositório no GitHub: `dono/nome`.
    struct Repository: Sendable, Hashable {
        var owner: String
        var name: String

        /// O GitHub não diferencia maiúscula.
        func matches(_ other: Repository) -> Bool {
            owner.lowercased() == other.owner.lowercased() && name.lowercased() == other.name.lowercased()
        }
    }

    /// O que o agente pediu em `run`, já entendido.
    enum Target: Sendable, Hashable {
        case latest
        case run(Int, job: Int?)
        case pullRequest(Int)
    }

    struct Run: Sendable, Equatable {
        var id: Int
        /// O nome do workflow.
        var name: String
        var title: String
        var event: String
        var branch: String
        var commit: String
        /// A conclusão, quando acabou; senão, o estado (`in_progress`).
        var state: String
        var startedAt: Date?
        var endedAt: Date?

        var hasFailed: Bool { ActionsLogs.failures.contains(state) }
    }

    struct Job: Sendable, Equatable {
        var id: Int
        var name: String
        var state: String
        var isDone: Bool
        var startedAt: Date?
        var endedAt: Date?
        /// Os passos que falharam.
        var failedSteps: [String]

        var hasFailed: Bool { ActionsLogs.failures.contains(state) }
    }

    /// O log de um job: o trecho que entra no prompt e onde está o resto.
    struct JobLog: Sendable, Equatable {
        var job: Int
        /// O trecho, do `first` ao `last` de `lines` linhas (a contar de 1).
        var text: String
        var first: Int
        var last: Int
        var lines: Int
        /// As linhas de erro que ficaram antes do trecho: o número e o texto.
        var earlierErrors: [String] = []
        /// O arquivo com o log inteiro, limpo; `nil` quando não pôde ser gravado.
        var file: String?
        /// O log passou de `logBytes`: o começo ficou de fora do arquivo também.
        var isCut = false
        /// Por que o log não veio. `text` traz então o que o GitHub anotou no job.
        var problem: String?
    }

    /// O que um pedido trouxe: a lista (de `latest` ou de um PR) e o run lido.
    struct Report: Sendable, Equatable {
        var runs: [Run] = []
        var run: Run?
        var jobs: [Job] = []
        var logs: [JobLog] = []
        /// O que o agente precisa saber além disso ("nenhum job falhou").
        var note: String?
    }

    static let failures: Set<String> = ["failure", "timed_out", "startup_failure"]

    let tools: CodeTools

    // MARK: O que o agente pediu

    /// `49854802805`, `PR 12`, `#12`, `latest`, ou o endereço de um run, de um job ou de um PR no
    /// GitHub, que diz também o repositório. `nil` quando não é nenhum deles.
    static func target(_ text: String) -> (target: Target, repository: Repository?)? {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.lowercased() == TurnOutput.LogRequest.latest { return (.latest, nil) }
        if let match = text.wholeMatch(of: /(?i)(?:run\s*#?\s*)?([0-9]+)/), let id = number(String(match.1)) { return (.run(id, job: nil), nil) }
        if let match = text.wholeMatch(of: /(?i)(?:pr|pull request)?\s*#?\s*([0-9]+)/), let id = number(String(match.1)) {
            return (.pullRequest(id), nil)
        }
        guard let url = URL(string: text), url.scheme == "https", url.host?.lowercased() == "github.com" else { return nil }
        let parts = url.path.split(separator: "/").map(String.init)
        guard parts.count >= 4, parts.prefix(2).allSatisfy(PullRequestService.isRepositoryName) else { return nil }
        let repository = Repository(owner: parts[0], name: parts[1])
        if parts[2] == "pull", let id = number(parts[3]) { return (.pullRequest(id), repository) }
        guard parts.count >= 5, parts[2] == "actions", parts[3] == "runs", let id = number(parts[4]) else { return nil }
        // `…/runs/1/job/2`, ou `…/runs/1/attempts/2`, que vale como o run.
        let job = parts.count >= 7 && parts[5] == "job" ? number(parts[6]) : nil
        return (.run(id, job: job), repository)
    }

    private static func number(_ text: String) -> Int? {
        guard !text.isEmpty, text.count <= 18, text.allSatisfy({ $0.isASCII && $0.isNumber }), let value = Int(text), value > 0 else { return nil }
        return value
    }

    /// O `origin` de uma pasta no GitHub, pelo endereço do remoto (`https`, `ssh` ou `git@`).
    static func repository(inRemote remote: String) -> Repository? {
        let remote = remote.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let match = remote.wholeMatch(of: /(?:https:\/\/(?:[^@\/]+@)?|ssh:\/\/git@|git@)github\.com[:\/]([^\/]+)\/([^\/]+?)(?:\.git)?\/?/.ignoresCase()) else {
            return nil
        }
        let repository = Repository(owner: String(match.1), name: String(match.2))
        return [repository.owner, repository.name].allSatisfy(PullRequestService.isRepositoryName) ? repository : nil
    }

    func repository(at path: String) async -> Repository? {
        guard let read = try? await tools.runner.run(
            tools.git, ["-C", path, "remote", "get-url", "origin"], in: nil, timeout: CodeWorkspace.quick
        ), read.succeeded else { return nil }
        return Self.repository(inRemote: read.text)
    }

    // MARK: Ler do GitHub

    /// Lê o que o pedido aponta. Os logs inteiros vão para arquivos em `folder`, que é de quem chama.
    func read(_ target: Target, job: String, of repository: Repository, into folder: URL?) async throws -> Report {
        switch target {
        case .latest:
            let runs = try await runs(of: repository, query: "per_page=\(ActionsLogLimits.listedRuns)")
            return Report(runs: runs, note: runs.isEmpty ? "Este repositório não tem nenhum run do GitHub Actions." : nil)
        case .pullRequest(let number):
            let pull = try await object("pulls/\(number)", of: repository, missing: "o PR \(number)")
            guard let head = (pull["head"] as? [String: Any])?["sha"] as? String, PullRequestService.isCommit(head) else {
                throw CommandFailure("O GitHub não disse qual é o último commit do PR \(number).")
            }
            let runs = try await runs(of: repository, query: "head_sha=\(head)&per_page=\(ActionsLogLimits.listedRuns)")
            // O que falhou por último é o que interessa; sem nenhum, a lista diz como cada um está.
            guard let chosen = runs.first(where: \.hasFailed) ?? (job.isEmpty ? nil : runs.first) else {
                return Report(runs: runs, note: runs.isEmpty
                    ? "O GitHub Actions não rodou nada no último commit do PR \(number)."
                    : "Nenhum run do último commit do PR \(number) falhou.")
            }
            var report = try await read(run: chosen.id, jobID: nil, job: job, of: repository, into: folder)
            report.runs = runs
            return report
        case .run(let id, let jobID):
            return try await read(run: id, jobID: jobID, job: job, of: repository, into: folder)
        }
    }

    private func read(run id: Int, jobID: Int?, job wanted: String, of repository: Repository, into folder: URL?) async throws -> Report {
        async let reading = object("actions/runs/\(id)", of: repository, missing: "o run \(id)")
        async let listing = object("actions/runs/\(id)/jobs?per_page=100", of: repository, missing: "o run \(id)")
        guard let run = Self.run(try await reading) else { throw CommandFailure("O GitHub devolveu um run que o Órbita não entende.") }
        let jobs = (try await listing["jobs"] as? [[String: Any]] ?? []).compactMap(Self.job)
        var report = Report(run: run, jobs: jobs)
        let chosen: [Job]
        if let jobID {
            chosen = jobs.filter { $0.id == jobID }
            if chosen.isEmpty { report.note = "O job do endereço não é da última tentativa deste run: peça pelo nome em \"job\"." }
        } else if !wanted.isEmpty {
            chosen = Self.jobs(named: wanted, in: jobs)
            if chosen.isEmpty { report.note = "Nenhum job deste run se chama assim: use um nome da lista." }
        } else {
            chosen = jobs.filter(\.hasFailed)
            if jobs.isEmpty {
                report.note = run.hasFailed
                    ? "O run falhou sem criar nenhum job: o problema costuma estar no arquivo do workflow."
                    : "Este run não tem nenhum job."
            } else if chosen.isEmpty {
                report.note = "Nenhum job falhou\(jobs.allSatisfy(\.isDone) ? "" : " até agora"). Para ler o log de um que terminou, peça com o nome dele em \"job\"."
            }
        }
        let read = chosen.prefix(ActionsLogLimits.jobs)
        for job in read {
            report.logs.append(try await log(of: job, in: repository, room: ActionsLogLimits.shown / read.count, into: folder))
        }
        if chosen.count > read.count {
            report.note = "São \(chosen.count) jobs, e vieram os logs dos \(read.count) primeiros: peça os outros pelo nome em \"job\"."
        }
        return report
    }

    /// O job com esse nome (ou número); sem nenhum igual, os que têm o texto no nome (uma matriz:
    /// `testes (18)`, `testes (20)`).
    static func jobs(named wanted: String, in jobs: [Job]) -> [Job] {
        let wanted = wanted.lowercased()
        let same = jobs.filter { $0.name.lowercased() == wanted || String($0.id) == wanted }
        return same.isEmpty ? jobs.filter { $0.name.lowercased().contains(wanted) } : same
    }

    /// O log de um job. O que não vem não derruba o pedido: no lugar dele vai o que o GitHub anotou
    /// no job, que é onde aparece o motivo de um job que nem começou.
    private func log(of job: Job, in repository: Repository, room: Int, into folder: URL?) async throws -> JobLog {
        func without(_ problem: String, _ text: String = "") -> JobLog {
            JobLog(job: job.id, text: text, first: 0, last: 0, lines: 0, problem: problem)
        }
        guard job.isDone else { return without("o job ainda não terminou, e o GitHub só entrega o log depois.") }
        let raw: String
        do {
            raw = try await get("actions/jobs/\(job.id)/logs", of: repository, missing: "o log deste job", tail: ActionsLogLimits.logBytes)
        } catch let failure as CommandFailure {
            let notes = try? await get("check-runs/\(job.id)/annotations", of: repository, missing: "as anotações")
            return without(failure.text, notes.map(Self.annotations) ?? "")
        }
        let isCut = raw.utf8.count >= ActionsLogLimits.logBytes
        let lines = Self.clean(raw, isCut: isCut)
        var log = Self.excerpt(of: lines, job: job.id, room: room)
        log.isCut = isCut
        if let folder, !lines.isEmpty {
            let file = folder.appendingPathComponent("job-\(job.id).log")
            let data = Data((lines.joined(separator: "\n") + "\n").utf8)
            if FileManager.default.createFile(atPath: file.path, contents: data, attributes: [.posixPermissions: 0o600]) { log.file = file.path }
        }
        return log
    }

    private func runs(of repository: Repository, query: String) async throws -> [Run] {
        let read = try await object("actions/runs?\(query)", of: repository, missing: "os runs")
        return (read["workflow_runs"] as? [[String: Any]] ?? []).compactMap(Self.run)
    }

    private func object(_ path: String, of repository: Repository, missing: String) async throws -> [String: Any] {
        // Um run traz o repositório inteiro junto: uma lista deles passa do que o executor guarda por padrão.
        let text = try await get(path, of: repository, missing: missing, tail: ActionsLogLimits.logBytes)
        guard let object = try? JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any] else {
            throw CommandFailure("O GitHub devolveu uma resposta que o Órbita não entende.")
        }
        return object
    }

    /// O único caminho até o GitHub: um `GET` em `repos/<dono>/<nome>/`.
    private func get(
        _ path: String, of repository: Repository, missing: String, tail: Int = SystemCommandRunner.outputLimit
    ) async throws -> String {
        guard let gh = tools.gh else {
            throw CommandFailure("O gh (GitHub CLI) não está instalado: sem ele o Órbita não lê os logs.")
        }
        let read = try await tools.runner.run(
            gh, ["api", "--method", "GET", "repos/\(repository.owner)/\(repository.name)/\(path)"], in: nil,
            timeout: PullRequestTimeouts.command, tail: tail
        )
        guard read.succeeded else {
            if read.error.contains("(HTTP 404)") {
                throw CommandFailure("O GitHub não achou \(missing) em \(repository.owner)/\(repository.name) com o login do gh deste Mac.")
            }
            if read.error.contains("(HTTP 410)") { throw CommandFailure("O GitHub já apagou \(missing): passou do prazo de retenção.") }
            throw CommandFailure("O gh não leu \(missing): \(read.reason)")
        }
        return read.output
    }

    // MARK: O JSON do GitHub

    static func run(_ object: [String: Any]) -> Run? {
        guard let id = object["id"] as? Int else { return nil }
        let isDone = object["status"] as? String == "completed"
        return Run(
            id: id, name: object["name"] as? String ?? "Workflow", title: object["display_title"] as? String ?? "",
            event: object["event"] as? String ?? "", branch: object["head_branch"] as? String ?? "",
            commit: String((object["head_sha"] as? String ?? "").prefix(7)), state: state(object),
            startedAt: date(object["run_started_at"]), endedAt: isDone ? date(object["updated_at"]) : nil
        )
    }

    static func job(_ object: [String: Any]) -> Job? {
        guard let id = object["id"] as? Int else { return nil }
        let steps = object["steps"] as? [[String: Any]] ?? []
        return Job(
            id: id, name: object["name"] as? String ?? "job", state: state(object), isDone: object["status"] as? String == "completed",
            startedAt: date(object["started_at"]), endedAt: date(object["completed_at"]),
            failedSteps: steps.filter { failures.contains($0["conclusion"] as? String ?? "") }.compactMap { $0["name"] as? String }
        )
    }

    private static func state(_ object: [String: Any]) -> String {
        let status = object["status"] as? String ?? ""
        return status == "completed" ? object["conclusion"] as? String ?? status : status
    }

    private static func date(_ value: Any?) -> Date? {
        (value as? String).flatMap { try? Date($0, strategy: .iso8601) }
    }

    /// As anotações de um job, os erros antes dos avisos.
    static func annotations(_ json: String) -> String {
        let items = (try? JSONSerialization.jsonObject(with: Data(json.utf8))) as? [[String: Any]] ?? []
        let messages = items.filter { $0["annotation_level"] as? String == "failure" } + items.filter { $0["annotation_level"] as? String != "failure" }
        return messages.compactMap { $0["message"] as? String }.prefix(ActionsLogLimits.annotations)
            .map { PromptText.oneLine($0, limit: ActionsLogLimits.line) }.joined(separator: "\n")
    }

    // MARK: O texto do log

    /// O log em linhas, sem o que só serve ao terminal: a hora que o GitHub põe no começo de cada
    /// uma, as cores, a marca de início do arquivo e as barras de progresso (fica o que a linha
    /// mostrava no fim). Com `isCut`, a primeira linha veio pela metade e sai.
    static func clean(_ raw: String, isCut: Bool = false) -> [String] {
        let escape: UInt8 = 0x1B, carriage: UInt8 = 0x0D
        var lines = raw.utf8.split(separator: 0x0A, omittingEmptySubsequences: false).map { line -> String in
            var line = line
            if line.starts(with: [0xEF, 0xBB, 0xBF]) { line = line.dropFirst(3) }
            line = withoutStamp(line)
            while line.last == carriage { line = line.dropLast() }
            if let last = line.lastIndex(of: carriage) { line = line[line.index(after: last)...] }
            guard line.contains(escape) else { return String(decoding: line, as: UTF8.self) }
            var kept: [UInt8] = []
            var index = line.startIndex
            while index < line.endIndex {
                guard line[index] == escape else {
                    kept.append(line[index])
                    index = line.index(after: index)
                    continue
                }
                index = line.index(after: index)
                // `ESC [ 1 ; 31 m`: vai até a letra que fecha. Outra sequência tem um caractere só.
                let isLong = index < line.endIndex && line[index] == UInt8(ascii: "[")
                if index < line.endIndex { index = line.index(after: index) }
                guard isLong else { continue }
                while index < line.endIndex, !(0x40...0x7E).contains(line[index]) { index = line.index(after: index) }
                if index < line.endIndex { index = line.index(after: index) }
            }
            return String(decoding: kept, as: UTF8.self)
        }
        if isCut, !lines.isEmpty { lines.removeFirst() }
        while lines.last?.isEmpty == true { lines.removeLast() }
        return lines
    }

    /// Sem o `2026-12-16T17:07:25.0648403Z ` do começo.
    private static func withoutStamp(_ line: Substring.UTF8View) -> Substring.UTF8View {
        guard let end = line.prefix(32).firstIndex(of: UInt8(ascii: " ")) else {
            return isStamp(line) ? line.suffix(0) : line
        }
        return isStamp(line[..<end]) ? line[line.index(after: end)...] : line
    }

    private static func isStamp(_ text: Substring.UTF8View) -> Bool {
        let bytes = Array(text.prefix(33))
        return (20...32).contains(bytes.count) && bytes[4] == UInt8(ascii: "-") && bytes[7] == UInt8(ascii: "-")
            && bytes[10] == UInt8(ascii: "T") && bytes.last == UInt8(ascii: "Z") && bytes[0..<4].allSatisfy { (0x30...0x39).contains($0) }
    }

    static let errorMark = "##[error]"
    static let cleanupMark = "Post job cleanup."
    /// Como o GitHub abre cada passo do job ("##[group]Run pnpm test").
    static let stepMark = "##[group]Run "

    /// O trecho que entra no prompt: o passo que falhou, até `room` caracteres, terminando na última
    /// linha de erro. Depois dela o log só traz a limpeza do job. Sem linha de erro, é o fim do log,
    /// até onde a limpeza começa.
    static func excerpt(of lines: [String], job: Int, room: Int) -> JobLog {
        let error = lines.lastIndex { $0.hasPrefix(errorMark) }
        let end = error.map { $0 + 1 } ?? lines.firstIndex { $0 == cleanupMark }.flatMap { $0 > 0 ? $0 : nil } ?? lines.count
        let step = error.flatMap { lines[..<$0].lastIndex { $0.hasPrefix(stepMark) } } ?? 0
        var start = end
        var used = 0
        var kept: [String] = []
        while start > step {
            let line = PromptText.oneLine(lines[start - 1], limit: ActionsLogLimits.line)
            guard used + line.count + 1 <= room else { break }
            kept.append(line)
            used += line.count + 1
            start -= 1
        }
        let earlier = lines[..<start].indices.filter { lines[$0].hasPrefix(errorMark) }.suffix(ActionsLogLimits.earlierErrors)
            .map { "\($0 + 1): \(PromptText.oneLine(lines[$0], limit: ActionsLogLimits.line))" }
        return JobLog(
            job: job, text: kept.reversed().joined(separator: "\n"), first: end == 0 ? 0 : start + 1, last: end, lines: lines.count,
            earlierErrors: earlier
        )
    }
}
