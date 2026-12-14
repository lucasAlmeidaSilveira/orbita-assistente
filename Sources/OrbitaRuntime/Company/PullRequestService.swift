import Foundation
import OrbitaCore

/// O PR de uma liberação de código: confere a branch, sobe e abre (ou atualiza) o PR com o `gh`,
/// lê como ele está no GitHub e, para o painel Revisar PR, o diff e os checks. O merge é do usuário:
/// `merge` é o único lugar do Órbita que o faz, e só é chamado pelo clique dele (`mergePullRequest`),
/// nunca pela saída de um turno.
public struct PullRequestService: Sendable {
    public struct Opened: Sendable, Hashable {
        public var ref: PullRequestRef
        /// `false` quando o PR já existia e só ganhou os commits novos.
        public var created: Bool
        /// Quantos commits a branch tem à frente da padrão.
        public var commits: Int
    }

    let tools: CodeTools
    let workspaces: CodeWorkspace

    public init(tools: CodeTools) {
        self.tools = tools
        workspaces = CodeWorkspace(tools: tools)
    }

    static let timeout = PullRequestTimeouts.command

    func gh(_ arguments: [String], in directory: String?) async throws -> CommandResult {
        guard let gh = tools.gh else {
            throw CommandFailure("O gh (GitHub CLI) não está instalado: sem ele o Órbita não abre o PR.")
        }
        return try await tools.runner.run(gh, arguments, in: directory, timeout: Self.timeout)
    }

    // MARK: Textos

    /// O título numa linha só, sem passar do tamanho.
    static func cleanTitle(_ title: String) -> String {
        let line = title.split(whereSeparator: \.isNewline).joined(separator: " ").trimmingCharacters(in: .whitespaces)
        return String(line.prefix(TurnOutput.PullRequest.maxTitle))
    }

    /// Uma linha de assinatura de ferramenta: coautoria ou "gerado com".
    static func isAttribution(_ line: String) -> Bool {
        let text = line.lowercased()
        if text.contains("co-authored-by:") { return true }
        return text.contains("generated with") && (text.contains("claude") || text.contains("anthropic"))
    }

    /// A descrição sem linha de assinatura, cortada no tamanho.
    static func cleanBody(_ body: String) -> String {
        let lines = body.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline).filter { !isAttribution(String($0)) }
        let text = lines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
        return String(text.prefix(TurnOutput.PullRequest.maxBody))
    }

    // MARK: Conferir e subir

    /// Confere o que vai subir: a branch tem commits à frente da padrão, todos com a identidade do
    /// git do usuário e sem linha de coautoria. Devolve quantos são.
    func verify(_ grant: CodeGrant) async throws -> Int {
        guard CodeWorkspace.isGranted(grant) else {
            throw CommandFailure("O Órbita só sobe a branch de uma liberação (\(CodeGrant.branchShape)), nunca a padrão.")
        }
        // Os commits que o agente fez no clone entram na branch do repositório, só para a frente.
        try await workspaces.collect(grant)
        let commits = try await workspaces.commits(grant)
        guard !commits.isEmpty else {
            throw CommandFailure("A branch \(grant.branch) não tem commits à frente de \(grant.baseBranch). Faça o commit na pasta de trabalho antes de pedir o PR.")
        }
        guard let identity = await workspaces.identity(in: grant.repositoryPath)?.email else {
            throw CommandFailure("O git não tem nome e e-mail configurados neste repositório.")
        }
        for commit in commits {
            guard commit.authorEmail == identity, commit.committerEmail == identity else {
                throw CommandFailure("O commit \(commit.hash) não saiu com a identidade do git do usuário. Refaça o commit sem mudar o autor.")
            }
            if commit.message.split(whereSeparator: \.isNewline).contains(where: { Self.isAttribution(String($0)) }) {
                throw CommandFailure("O commit \(commit.hash) tem linha de coautoria ou de assinatura de ferramenta. Refaça a mensagem sem ela.")
            }
        }
        return commits.count
    }

    /// Sobe os commits novos da branch, depois de conferir. Devolve quantos subiram (0: nada novo).
    public func push(_ grant: CodeGrant) async throws -> Int {
        _ = try await verify(grant)
        let pending = try await workspaces.unpushed(grant)
        guard pending > 0 else { return 0 }
        try await workspaces.push(grant)
        return pending
    }

    /// Sobe a branch e abre o PR para a branch padrão. Com um PR aberto dessa branch, só sobe os
    /// commits novos e devolve o que já existe.
    public func open(_ grant: CodeGrant, title: String, body: String, now: Date) async throws -> Opened {
        let title = Self.cleanTitle(title)
        guard !title.isEmpty else { throw CommandFailure("O PR precisa de um título.") }
        let commits = try await verify(grant)
        guard tools.gh != nil else {
            throw CommandFailure("O gh (GitHub CLI) não está instalado: sem ele o Órbita não abre o PR.")
        }
        try await workspaces.push(grant)

        let view = try await gh(["pr", "view", grant.branch, "--json", "url,number,state"], in: grant.repositoryPath)
        if view.succeeded, var existing = Self.reference(in: view.output, branch: grant.branch, now: now), existing.state == .open {
            existing.repository = grant.repository
            return Opened(ref: existing, created: false, commits: commits)
        }
        let created = try await gh(
            ["pr", "create", "--head", grant.branch, "--base", grant.baseBranch, "--title", title, "--body", Self.cleanBody(body)],
            in: grant.repositoryPath
        )
        guard created.succeeded else { throw CommandFailure("O gh não abriu o PR: \(created.reason)") }
        let lines = created.output.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }
        guard let url = lines.last(where: { $0.hasPrefix("https://") }) else {
            throw CommandFailure("O gh abriu o PR, mas não devolveu o link.")
        }
        let ref = PullRequestRef(
            url: url, number: PullRequestRef.number(in: url), state: .open, branch: grant.branch, repository: grant.repository, checkedAt: now
        )
        return Opened(ref: ref, created: true, commits: commits)
    }

    /// Como o PR está no GitHub agora.
    public func state(of ref: PullRequestRef) async throws -> PullRequestRef.State {
        let view = try await gh(["pr", "view", ref.url, "--json", "url,number,state"], in: nil)
        guard view.succeeded else { throw CommandFailure("O gh não leu o PR: \(view.reason)") }
        guard let read = Self.reference(in: view.output, branch: ref.branch, now: Date()) else {
            throw CommandFailure("O gh devolveu um estado de PR que o Órbita não conhece.")
        }
        return read.state
    }

    /// `{"number":12,"state":"OPEN","url":"https://…"}`
    static func reference(in json: String, branch: String, now: Date) -> PullRequestRef? {
        guard let object = try? JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any],
              let url = object["url"] as? String, let raw = object["state"] as? String,
              let state = PullRequestRef.State(rawValue: raw.lowercased()) else { return nil }
        return PullRequestRef(
            url: url, number: object["number"] as? Int ?? PullRequestRef.number(in: url), state: state, branch: branch, checkedAt: now
        )
    }
}

// MARK: Revisar e fazer merge

extension PullRequestService {
    /// O que a leitura do GitHub traz para o painel; a demanda e quem abriu a `Company` completa.
    public struct Read: Sendable, Hashable {
        public var state: PullRequestRef.State
        public var title: String
        public var baseBranch: String
        public var headCommit: String
        public var commits: Int
        public var additions: Int
        public var deletions: Int
        public var changedFiles: Int
        public var isDraft: Bool
        public var mergeable: PullRequestReview.Mergeable
        public var isBlocked: Bool
        public var checks: PullRequestReview.Checks
        public var methods: [MergeMethod]
        public var preferredMethod: MergeMethod
        public var deletesBranchOnMerge: Bool
        public var files: [PullRequestReview.File]
        public var isDiffCut: Bool
    }

    static let reviewFields = [
        "number", "url", "state", "title", "isDraft", "baseRefName", "headRefOid", "mergeable", "mergeStateStatus",
        "additions", "deletions", "changedFiles", "commits", "files", "statusCheckRollup",
    ].joined(separator: ",")

    static let repositoryFields = "mergeCommitAllowed,squashMergeAllowed,rebaseMergeAllowed,viewerDefaultMergeMethod,deleteBranchOnMerge"

    /// Lê o PR para a revisão: os dados, o diff e os jeitos de merge do repositório, nas três
    /// chamadas ao mesmo tempo. Só lê.
    public func review(of request: PullRequestRef) async throws -> Read {
        guard let repository = Self.repositoryURL(of: request.url) else { throw CommandFailure("O endereço do PR não é do GitHub.") }
        async let viewing = gh(["pr", "view", request.url, "--json", Self.reviewFields], in: nil)
        async let diffing = gh(["pr", "diff", request.url], in: nil)
        async let settings = gh(["repo", "view", repository, "--json", Self.repositoryFields], in: nil)
        let view = try await viewing
        guard view.succeeded else { throw CommandFailure("O gh não leu o PR: \(view.reason)") }
        guard var read = Self.read(view.output) else { throw CommandFailure("O gh devolveu um PR que o Órbita não entende.") }
        let diff = try? await diffing
        if let diff, diff.succeeded {
            let cut = diff.output.utf8.count >= SystemCommandRunner.outputLimit
            (read.files, read.isDiffCut) = Self.attach(Self.patches(in: diff.output), to: read.files, outputWasCut: cut)
        } else {
            // O GitHub não manda o diff de PR grande demais: os arquivos aparecem sem ele.
            read.files = read.files.map { var file = $0; file.isCut = true; return file }
            read.isDiffCut = true
        }
        if let repo = try? await settings, repo.succeeded { Self.apply(repositorySettings: repo.output, to: &read) }
        return read
    }

    /// Faz o merge do PR, amarrado ao commit que o usuário viu (`--match-head-commit`): se a branch
    /// andou depois, o GitHub recusa. Só PR de branch com o formato das do Órbita (a `Company` já
    /// conferiu que ele saiu de uma liberação da demanda), sem `--admin` nem `--auto`: a proteção da
    /// branch base vale. Devolve o estado lido depois e, feito o merge, o commit dele
    /// na base, de onde sai o deploy.
    public func merge(
        _ request: PullRequestRef, method: MergeMethod, headCommit: String
    ) async throws -> (state: PullRequestRef.State, commit: String?) {
        guard CodeGrant.isWorkBranch(request.branch) else {
            throw CommandFailure("O Órbita só faz o merge dos PRs que ele abriu (branches \(CodeGrant.branchShape)).")
        }
        guard Self.repositoryURL(of: request.url) != nil else { throw CommandFailure("O endereço do PR não é do GitHub.") }
        guard Self.isCommit(headCommit) else { throw CommandFailure("O commit do PR não veio na leitura: abra a revisão de novo.") }
        let merged = try await gh(["pr", "merge", request.url, "--\(method.rawValue)", "--match-head-commit", headCommit], in: nil)
        guard merged.succeeded else { throw CommandFailure("O GitHub não fez o merge: \(merged.reason)") }
        // O gh saiu bem: o merge foi feito, ou o PR entrou na fila de merge do repositório.
        guard let view = try? await gh(["pr", "view", request.url, "--json", "url,number,state,mergeCommit"], in: nil), view.succeeded,
              let read = Self.reference(in: view.output, branch: request.branch, now: Date()) else { return (.merged, nil) }
        return (read.state, read.state == .merged ? Self.mergeCommit(in: view.output) : nil)
    }

    /// Apaga no GitHub a branch de um PR do Órbita que já teve merge. A branch do repositório
    /// local fica.
    public func deleteBranch(of request: PullRequestRef) async throws {
        guard CodeGrant.isWorkBranch(request.branch), Self.isBranchName(request.branch),
              let (owner, name) = Self.repository(of: request.url) else {
            throw CommandFailure("O Órbita só apaga as branches que ele subiu (\(CodeGrant.branchShape)).")
        }
        let deleted = try await gh(["api", "--method", "DELETE", "repos/\(owner)/\(name)/git/refs/heads/\(request.branch)"], in: nil)
        // Já tinha saído (o repositório apaga sozinho): está como devia.
        guard deleted.succeeded || (deleted.error + deleted.output).contains("Reference does not exist") else {
            throw CommandFailure(deleted.reason)
        }
    }

    // MARK: Ler o que o gh devolve

    /// `https://github.com/dono/repo/pull/12` → `("dono", "repo")`.
    static func repository(of url: String) -> (owner: String, name: String)? {
        guard let parsed = URL(string: url), parsed.scheme == "https", parsed.host != nil else { return nil }
        let parts = parsed.path.split(separator: "/").map(String.init)
        guard parts.count == 4, parts[2] == "pull", Int(parts[3]) != nil,
              [parts[0], parts[1]].allSatisfy(isRepositoryName) else { return nil }
        return (parts[0], parts[1])
    }

    /// `https://github.com/dono/repo`, para o `gh repo view`.
    static func repositoryURL(of url: String) -> String? {
        guard let (owner, name) = repository(of: url), let host = URL(string: url)?.host else { return nil }
        return "https://\(host)/\(owner)/\(name)"
    }

    static func isRepositoryName(_ text: String) -> Bool {
        !text.isEmpty && !text.hasPrefix(".") && text.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || "-_.".contains($0)) }
    }

    static func isBranchName(_ text: String) -> Bool {
        !text.contains("..") && !text.hasSuffix("/")
            && text.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || "-_./".contains($0)) }
    }

    /// Um hash de commit inteiro, como o GitHub devolve.
    static func isCommit(_ text: String) -> Bool {
        text.count == 40 && text.allSatisfy { $0.isHexDigit && !$0.isUppercase }
    }

    /// O JSON do `gh pr view` com `reviewFields`.
    static func read(_ json: String) -> Read? {
        guard let object = try? JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any],
              let rawState = object["state"] as? String, let state = PullRequestRef.State(rawValue: rawState.lowercased()),
              let head = object["headRefOid"] as? String else { return nil }
        let files = (object["files"] as? [[String: Any]] ?? []).compactMap { file -> PullRequestReview.File? in
            guard let path = file["path"] as? String else { return nil }
            return PullRequestReview.File(path: path, additions: file["additions"] as? Int ?? 0, deletions: file["deletions"] as? Int ?? 0)
        }
        let mergeable: PullRequestReview.Mergeable = switch object["mergeable"] as? String ?? "" {
        case "MERGEABLE": .clean
        case "CONFLICTING": .conflicting
        default: .unknown
        }
        let mergeState = object["mergeStateStatus"] as? String ?? ""
        return Read(
            state: state, title: object["title"] as? String ?? "", baseBranch: object["baseRefName"] as? String ?? "",
            headCommit: head, commits: (object["commits"] as? [Any])?.count ?? 0,
            additions: object["additions"] as? Int ?? 0, deletions: object["deletions"] as? Int ?? 0,
            changedFiles: object["changedFiles"] as? Int ?? files.count, isDraft: object["isDraft"] as? Bool ?? false,
            mergeable: mergeable, isBlocked: mergeState == "BLOCKED" || mergeState == "BEHIND",
            checks: checks(in: object["statusCheckRollup"] as? [[String: Any]] ?? []),
            methods: MergeMethod.allCases, preferredMethod: .merge, deletesBranchOnMerge: false, files: files, isDiffCut: false
        )
    }

    /// Os checks do último commit: os do GitHub Actions (`CheckRun`) e os de status (`StatusContext`).
    static func checks(in rollup: [[String: Any]]) -> PullRequestReview.Checks {
        var checks = PullRequestReview.Checks()
        for item in rollup {
            let name = item["name"] as? String ?? item["context"] as? String ?? "check"
            if item["__typename"] as? String == "StatusContext" {
                switch item["state"] as? String ?? "" {
                case "SUCCESS": checks.passed += 1
                case "FAILURE", "ERROR": checks.failed.append(name)
                default: checks.pending += 1
                }
            } else if item["status"] as? String != "COMPLETED" {
                checks.pending += 1
            } else if ["SUCCESS", "NEUTRAL", "SKIPPED"].contains(item["conclusion"] as? String ?? "") {
                checks.passed += 1
            } else {
                checks.failed.append(name)
            }
        }
        return checks
    }

    /// O JSON do `gh repo view` com `repositoryFields`: os jeitos de merge que valem e o padrão.
    static func apply(repositorySettings json: String, to read: inout Read) {
        guard let object = try? JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any] else { return }
        let allowed: [(MergeMethod, String)] = [(.merge, "mergeCommitAllowed"), (.squash, "squashMergeAllowed"), (.rebase, "rebaseMergeAllowed")]
        read.methods = allowed.filter { object[$0.1] as? Bool ?? true }.map(\.0)
        let preferred = (object["viewerDefaultMergeMethod"] as? String).flatMap { MergeMethod(rawValue: $0.lowercased()) }
        read.preferredMethod = preferred.flatMap { read.methods.contains($0) ? $0 : nil } ?? read.methods.first ?? .merge
        read.deletesBranchOnMerge = object["deleteBranchOnMerge"] as? Bool ?? false
    }

    /// Um arquivo do `gh pr diff`.
    struct Patch: Sendable, Hashable {
        var path: String
        /// Do primeiro `@@` em diante.
        var lines: String
        var isBinary: Bool
        var additions: Int
        var deletions: Int
    }

    /// O diff unificado, arquivo por arquivo. O caminho é o novo (o antigo, quando o arquivo saiu).
    static func patches(in diff: String) -> [Patch] {
        var patches: [Patch] = []
        var current: Patch?
        var oldPath: String?
        var inHunks = false
        func close() {
            if var patch = current {
                if patch.path.isEmpty { patch.path = oldPath ?? "" }
                // A última linha do diff termina com a quebra: não vira uma linha vazia.
                while patch.lines.hasSuffix("\n\n") { patch.lines.removeLast() }
                if !patch.path.isEmpty { patches.append(patch) }
            }
            current = nil
            oldPath = nil
            inHunks = false
        }
        for line in diff.split(separator: "\n", omittingEmptySubsequences: false) {
            if line.hasPrefix("diff --git ") {
                close()
                // `diff --git a/x b/x`: o caminho fica para o caso de não vir `+++` (binário, só renomeado).
                let path = line.range(of: " b/", options: .backwards).map { String(line[$0.upperBound...]) } ?? ""
                current = Patch(path: path, lines: "", isBinary: false, additions: 0, deletions: 0)
                continue
            }
            guard current != nil else { continue }
            if inHunks {
                current?.lines += line + "\n"
                if line.hasPrefix("+") { current?.additions += 1 } else if line.hasPrefix("-") { current?.deletions += 1 }
            } else if line.hasPrefix("@@") {
                inHunks = true
                current?.lines += line + "\n"
            } else if line.hasPrefix("+++ ") {
                let path = line.dropFirst(4)
                if path != "/dev/null" { current?.path = String(path.hasPrefix("b/") ? path.dropFirst(2) : path) } else { current?.path = "" }
            } else if line.hasPrefix("--- ") {
                let path = line.dropFirst(4)
                if path != "/dev/null" { oldPath = String(path.hasPrefix("a/") ? path.dropFirst(2) : path) }
            } else if line.hasPrefix("rename to ") {
                current?.path = String(line.dropFirst("rename to ".count))
            } else if line.hasPrefix("Binary files ") {
                current?.isBinary = true
            }
        }
        close()
        return patches
    }

    /// Junta o diff aos arquivos que o `gh pr view` listou, cortando no tamanho: cada arquivo até
    /// `fileDiffLimit`, o PR inteiro até `diffLimit`. O arquivo que só aparece no diff entra no fim.
    static func attach(_ patches: [Patch], to listed: [PullRequestReview.File], outputWasCut: Bool) -> ([PullRequestReview.File], Bool) {
        var files = listed
        for patch in patches where !files.contains(where: { $0.path == patch.path }) {
            files.append(PullRequestReview.File(path: patch.path, additions: patch.additions, deletions: patch.deletions))
        }
        var used = 0
        var isCut = outputWasCut
        for index in files.indices {
            guard let patch = patches.first(where: { $0.path == files[index].path }) else {
                // Sem diff: o arquivo só foi renomeado, ou a saída do gh parou antes dele.
                files[index].isCut = outputWasCut
                continue
            }
            files[index].isBinary = patch.isBinary
            var text = patch.lines
            if text.utf8.count > PullRequestReview.fileDiffLimit {
                text = cut(text, to: PullRequestReview.fileDiffLimit)
                files[index].isCut = true
            }
            guard used + text.utf8.count <= PullRequestReview.diffLimit else {
                files[index].isCut = true
                isCut = true
                continue
            }
            used += text.utf8.count
            files[index].patch = text
        }
        if outputWasCut, let last = files.lastIndex(where: { !$0.patch.isEmpty }) { files[last].isCut = true }
        return (files, isCut)
    }

    /// O texto até `limit` bytes, parando no fim de uma linha.
    static func cut(_ text: String, to limit: Int) -> String {
        var kept = ""
        var used = 0
        for line in text.split(separator: "\n", omittingEmptySubsequences: false) {
            let size = line.utf8.count + 1
            guard used + size <= limit else { break }
            kept += line + "\n"
            used += size
        }
        return kept
    }
}
