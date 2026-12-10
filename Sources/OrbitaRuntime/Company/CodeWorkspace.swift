import Darwin
import Foundation
import OrbitaCore

/// Onde ficam o `git` e o `gh` e quem os roda. Sempre pelo caminho absoluto, com argumentos fixos.
public struct CodeTools: Sendable {
    public var runner: any CommandRunning
    public var git: String
    /// `nil` quando o `gh` não está instalado: o PR não abre, e a conversa diz por quê.
    public var gh: String?
    /// Como uma pasta de trabalho sai quando a liberação termina: para o Lixo, de onde dá para tirar.
    public var discard: @Sendable (URL) throws -> Void = { try FileManager.default.trashItem(at: $0, resultingItemURL: nil) }

    public init(runner: any CommandRunning, git: String = "/usr/bin/git", gh: String?) {
        self.runner = runner
        self.git = git
        self.gh = gh
    }

    static let ghCandidates = ["/opt/homebrew/bin/gh", "/usr/local/bin/gh", "/usr/bin/gh"]

    public static var system: CodeTools {
        CodeTools(
            runner: SystemCommandRunner(),
            gh: ghCandidates.first { FileManager.default.isExecutableFile(atPath: $0) }
        )
    }
}

/// As pastas de trabalho do código: um clone local do repositório (`git clone --shared`) por demanda
/// liberada, numa pasta irmã, na branch `orbita/<planeta>/<demanda>` que sai da branch padrão do
/// `origin`. O agente escreve só nesse clone; nada dele escreve no repositório do usuário.
///
/// O Helper é quem traz os commits do clone para a branch no repositório (só para a frente), confere
/// e sobe. Não existe caminho para a branch padrão, para forçar o push nem para merge. Depois de o
/// clone ser entregue ao agente, o Helper não roda mais o `git` dentro dele.
public struct CodeWorkspace: Sendable {
    public struct Prepared: Sendable, Hashable {
        public var folder: String
        public var branch: String
        public var baseBranch: String
    }

    /// Um commit da branch, para conferir antes de subir.
    public struct Commit: Sendable, Hashable {
        public var hash: String
        public var authorEmail: String
        public var committerEmail: String
        public var message: String
    }

    let tools: CodeTools

    public init(tools: CodeTools) {
        self.tools = tools
    }

    static let quick: TimeInterval = 30
    static let network: TimeInterval = 120

    @discardableResult
    private func git(_ repository: String, _ arguments: [String], timeout: TimeInterval = quick) async throws -> CommandResult {
        try await tools.runner.run(tools.git, ["-C", repository] + arguments, in: nil, timeout: timeout)
    }

    /// O mesmo, mas a falha vira erro com o motivo.
    @discardableResult
    private func checked(_ repository: String, _ arguments: [String], timeout: TimeInterval = quick, or message: String) async throws -> CommandResult {
        let result = try await git(repository, arguments, timeout: timeout)
        guard result.succeeded else { throw CommandFailure("\(message): \(result.reason)") }
        return result
    }

    /// O caminho real (sem links), ou o próprio quando não existe.
    static func realPath(_ path: String) -> String {
        guard let resolved = Darwin.realpath(path, nil) else { return path }
        defer { free(resolved) }
        return String(cString: resolved)
    }

    /// Só letras minúsculas, números e hífen: o que entra no nome da branch e da pasta.
    static func isSlug(_ text: String) -> Bool {
        !text.isEmpty && text.allSatisfy { $0.isASCII && ($0.isLowercase || $0.isNumber || $0 == "-") } && text.first != "-"
    }

    /// A pasta é a raiz de um repositório git (não uma subpasta dele).
    public func isRepository(_ path: String) async -> Bool {
        guard let result = try? await git(path, ["rev-parse", "--show-toplevel"]), result.succeeded else { return false }
        return Self.realPath(result.text) == Self.realPath(path)
    }

    /// O nome e o e-mail com que o git assina os commits neste repositório; `nil` sem um dos dois.
    public func identity(in repository: String) async -> (name: String, email: String)? {
        guard let name = try? await git(repository, ["config", "user.name"]), name.succeeded, !name.text.isEmpty,
              let email = try? await git(repository, ["config", "user.email"]), email.succeeded, !email.text.isEmpty else {
            return nil
        }
        return (name.text, email.text)
    }

    /// A branch padrão do `origin` ("main").
    func defaultBranch(of repository: String) async throws -> String {
        let local = try await git(repository, ["symbolic-ref", "--quiet", "--short", "refs/remotes/origin/HEAD"])
        if local.succeeded, local.text.hasPrefix("origin/") { return String(local.text.dropFirst("origin/".count)) }
        // O clone não guardou qual é: pergunta ao remoto.
        let remote = try await git(repository, ["ls-remote", "--symref", "origin", "HEAD"], timeout: Self.network)
        for line in remote.output.split(whereSeparator: \.isNewline) where line.hasPrefix("ref: refs/heads/") {
            let name = line.dropFirst("ref: refs/heads/".count).prefix { !$0.isWhitespace }
            if !name.isEmpty { return String(name) }
        }
        throw CommandFailure("Não achei a branch padrão do origin.")
    }

    /// Atualiza o repositório (`git fetch`), cria nele a branch da demanda a partir da branch padrão do
    /// `origin` (a que já existe é aproveitada) e clona para a pasta irmã, já nessa branch e com a
    /// mesma identidade do git. Tudo isto roda antes de o agente tocar na pasta.
    public func prepare(repository: String, planet: String, demand: String) async throws -> Prepared {
        guard Self.isSlug(planet), Self.isSlug(demand) else {
            throw CommandFailure("O nome do agente não serve para nome de branch.")
        }
        let repository = Self.realPath(repository)
        guard await isRepository(repository) else { throw CommandFailure("\(repository) não é a raiz de um repositório git.") }
        guard let identity = await identity(in: repository) else {
            throw CommandFailure("O git não tem nome e e-mail configurados neste repositório (git config user.name e user.email).")
        }
        try await checked(repository, ["remote", "get-url", "origin"], or: "O repositório não tem o remoto origin")
        try await checked(repository, ["fetch", "origin"], timeout: Self.network, or: "O git fetch falhou")
        let base = try await defaultBranch(of: repository)
        try await checked(
            repository, ["rev-parse", "--verify", "--quiet", "refs/remotes/origin/\(base)"],
            or: "O origin não tem a branch \(base)"
        )
        let branch = CodeGrant.branch(planet: planet, demand: demand)
        let name = (repository as NSString).lastPathComponent
        let folder = ((repository as NSString).deletingLastPathComponent as NSString)
            .appendingPathComponent("\(name)-\(planet)-\(demand)")
        guard !FileManager.default.fileExists(atPath: folder) else {
            throw CommandFailure("A pasta \(folder) já existe: tire-a antes de aprovar de novo.")
        }
        if try await !git(repository, ["rev-parse", "--verify", "--quiet", "refs/heads/\(branch)"]).succeeded {
            try await checked(
                repository, ["branch", "--no-track", branch, "refs/remotes/origin/\(base)"], or: "A branch \(branch) não pôde ser criada"
            )
        }
        let clone = try await tools.runner.run(
            tools.git, ["clone", "--shared", "--branch", branch, repository, folder], in: nil, timeout: Self.network
        )
        guard clone.succeeded else { throw CommandFailure("A pasta de trabalho não pôde ser criada: \(clone.reason)") }
        // A identidade pode estar só na configuração do repositório, que o clone não copia. É a mesma.
        try await checked(folder, ["config", "user.name", identity.name], or: "A identidade do git não pôde ser gravada")
        try await checked(folder, ["config", "user.email", identity.email], or: "A identidade do git não pôde ser gravada")
        try await checked(folder, ["config", "commit.gpgsign", "false"], or: "A configuração do clone não pôde ser gravada")
        return Prepared(folder: Self.realPath(folder), branch: branch, baseBranch: base)
    }

    /// Traz os commits que o agente fez no clone para a branch da liberação no repositório. O que já
    /// subiu para o `origin` nunca é reescrito: se o clone não continua dali, o motivo volta. O que
    /// ainda não subiu pode ter sido refeito (uma mensagem de commit corrigida), e a branch acompanha.
    public func collect(_ grant: CodeGrant) async throws {
        guard grant.branch.hasPrefix(CodeGrant.branchPrefix), grant.branch != grant.baseBranch else {
            throw CommandFailure("O Órbita só mexe em branches \(CodeGrant.branchPrefix)…, nunca na padrão.")
        }
        guard FileManager.default.fileExists(atPath: grant.folder) else {
            throw CommandFailure("A pasta de trabalho \(grant.folder) não existe mais.")
        }
        let repository = grant.repositoryPath
        let branch = "refs/heads/\(grant.branch)"
        // A branch aberta no repositório do usuário não é mexida por baixo dele.
        let list = try await checked(repository, ["worktree", "list", "--porcelain"], or: "O git não listou as pastas do repositório")
        guard !list.output.split(whereSeparator: \.isNewline).contains(where: { $0 == "branch \(branch)" }) else {
            throw CommandFailure("A branch \(grant.branch) está aberta no seu repositório: saia dela para o Órbita trazer os commits.")
        }
        // Chega primeiro numa referência de passagem, que não é branch de ninguém.
        let incoming = "refs/orbita/chegando/\(grant.id.uuidString.lowercased())"
        _ = try await git(repository, ["update-ref", "-d", incoming])
        try await checked(
            repository, ["fetch", "--no-tags", grant.folder, "\(branch):\(incoming)"], timeout: Self.network,
            or: "Os commits da pasta de trabalho não puderam ser trazidos (a branch \(grant.branch) ainda existe nela?)"
        )
        let pushed = "refs/remotes/origin/\(grant.branch)"
        if try await git(repository, ["rev-parse", "--verify", "--quiet", pushed]).succeeded {
            guard try await git(repository, ["merge-base", "--is-ancestor", pushed, incoming]).succeeded else {
                _ = try await git(repository, ["update-ref", "-d", incoming])
                throw CommandFailure("Os commits que já subiram foram reescritos na pasta de trabalho. Faça commits novos em cima do que está no PR.")
            }
        }
        try await checked(repository, ["update-ref", branch, incoming], or: "A branch \(grant.branch) não pôde ser atualizada")
        _ = try await git(repository, ["update-ref", "-d", incoming])
    }

    /// Como a branch da liberação está diante da base do GitHub.
    public struct BaseStatus: Sendable, Hashable {
        /// A base veio do GitHub agora (`false`: vale a última cópia do repositório).
        public var fetched: Bool
        /// Quantos commits da base a branch ainda não tem.
        public var behind: Int
        /// Os arquivos em que o merge da base na branch dá conflito; `nil` quando não deu para saber.
        public var conflicts: [String]?
    }

    /// Antes de um turno na pasta de trabalho: traz os commits do clone, atualiza a base do GitHub
    /// no repositório do usuário (`refs/remotes/origin/<base>`, a mesma referência que o `git fetch`
    /// de sempre atualiza) e vê se o merge dela na branch dá conflito, sem mexer em nada
    /// (`git merge-tree`). O agente traz a base para o clone a partir dessa referência: o `origin` do
    /// clone é o repositório do usuário, e o turno não tem rede para o GitHub. `nil` quando a branch
    /// não foi lida.
    public func baseStatus(_ grant: CodeGrant) async -> BaseStatus? {
        guard grant.branch.hasPrefix(CodeGrant.branchPrefix), grant.branch != grant.baseBranch,
              FileManager.default.fileExists(atPath: grant.folder) else { return nil }
        let repository = grant.repositoryPath
        try? await collect(grant)
        let base = "refs/remotes/origin/\(grant.baseBranch)"
        // Com o nome da branch, o git atualiza `origin/<base>` pela configuração do remoto, como o `git fetch` de sempre.
        let fetch = try? await git(repository, ["fetch", "--no-tags", "origin", grant.baseBranch], timeout: Self.network)
        let branch = "refs/heads/\(grant.branch)"
        guard let counted = try? await git(repository, ["rev-list", "--count", "\(branch)..\(base)"]), counted.succeeded,
              let behind = Int(counted.text) else { return nil }
        var status = BaseStatus(fetched: fetch?.succeeded == true, behind: behind, conflicts: [])
        guard behind > 0 else { return status }
        // Sai com 0 sem conflito e com 1 com conflito: a primeira linha é a árvore, depois um arquivo por linha.
        guard let merged = try? await git(repository, ["merge-tree", "--write-tree", "--name-only", "--no-messages", branch, base]),
              merged.status == 0 || merged.status == 1 else {
            status.conflicts = nil
            return status
        }
        if merged.status == 1 {
            var files: [String] = []
            for line in merged.output.split(separator: "\n", omittingEmptySubsequences: false).dropFirst() {
                if line.isEmpty { break }
                if !files.contains(String(line)) { files.append(String(line)) }
            }
            status.conflicts = files
        }
        return status
    }

    /// Traz o que falta e tira a pasta de trabalho (para o Lixo). A branch fica no repositório.
    /// Devolve por que a pasta ficou, quando ficou.
    public func remove(_ grant: CodeGrant) async -> String? {
        guard FileManager.default.fileExists(atPath: grant.folder) else { return nil }
        try? await collect(grant)
        do {
            try tools.discard(URL(fileURLWithPath: grant.folder, isDirectory: true))
            return nil
        } catch {
            return "não pôde ser tirada"
        }
    }

    // MARK: O que a branch tem

    private func count(_ repository: String, _ range: String) async throws -> Int {
        let result = try await checked(repository, ["rev-list", "--count", range], or: "O git não contou os commits")
        return Int(result.text) ?? 0
    }

    /// Quantos commits a branch tem à frente da branch padrão do `origin`.
    public func ahead(_ grant: CodeGrant) async throws -> Int {
        try await count(grant.repositoryPath, "refs/remotes/origin/\(grant.baseBranch)..refs/heads/\(grant.branch)")
    }

    /// Quantos commits da branch ainda não subiram.
    public func unpushed(_ grant: CodeGrant) async throws -> Int {
        let remote = "refs/remotes/origin/\(grant.branch)"
        guard try await git(grant.repositoryPath, ["rev-parse", "--verify", "--quiet", remote]).succeeded else {
            return try await ahead(grant)
        }
        return try await count(grant.repositoryPath, "\(remote)..refs/heads/\(grant.branch)")
    }

    /// Os commits da branch à frente da padrão, do mais novo para o mais antigo.
    public func commits(_ grant: CodeGrant) async throws -> [Commit] {
        let result = try await checked(
            grant.repositoryPath,
            ["log", "--format=%h%x1f%ae%x1f%ce%x1f%B%x1e", "refs/remotes/origin/\(grant.baseBranch)..refs/heads/\(grant.branch)"],
            or: "O git não listou os commits"
        )
        return result.output.split(separator: "\u{1e}").compactMap { record in
            let fields = record.trimmingCharacters(in: .whitespacesAndNewlines).components(separatedBy: "\u{1f}")
            guard fields.count == 4 else { return nil }
            return Commit(hash: fields[0], authorEmail: fields[1], committerEmail: fields[2], message: fields[3])
        }
    }

    /// Sobe a branch da liberação para o `origin`, com o mesmo nome. Nunca a padrão, nunca fora de
    /// `orbita/` e nunca forçando: se o `origin` recusar, o motivo volta.
    public func push(_ grant: CodeGrant) async throws {
        guard grant.branch.hasPrefix(CodeGrant.branchPrefix), grant.branch != grant.baseBranch else {
            throw CommandFailure("O Órbita só sobe branches \(CodeGrant.branchPrefix)…, nunca a padrão.")
        }
        let ref = "refs/heads/\(grant.branch)"
        try await checked(
            grant.repositoryPath, ["push", "origin", "\(ref):\(ref)"], timeout: Self.network, or: "O git push falhou"
        )
    }
}
