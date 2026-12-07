import Foundation
import OrbitaCore

/// O PR de uma liberação de código: confere a branch, sobe e abre (ou atualiza) o PR com o `gh`,
/// e lê como ele está no GitHub. O merge é do usuário: aqui não existe função para isso.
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

    static let timeout: TimeInterval = 60

    private func gh(_ arguments: [String], in directory: String?) async throws -> CommandResult {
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
        guard grant.branch.hasPrefix(CodeGrant.branchPrefix), grant.branch != grant.baseBranch else {
            throw CommandFailure("O Órbita só sobe branches \(CodeGrant.branchPrefix)…, nunca a padrão.")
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
