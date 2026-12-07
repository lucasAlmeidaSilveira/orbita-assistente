import Foundation

/// Quanto cada comando do `gh` pode demorar. O app espera o pedido um pouco mais.
public enum PullRequestTimeouts {
    public static let command: TimeInterval = 60
}

/// Os jeitos de fazer o merge que o GitHub oferece. O repositório diz quais valem.
public enum MergeMethod: String, Codable, Sendable, CaseIterable {
    case merge, squash, rebase

    public var label: String {
        switch self {
        case .merge: "Merge commit"
        case .squash: "Squash"
        case .rebase: "Rebase"
        }
    }

    /// O que cada jeito faz, numa linha.
    public var detail: String {
        switch self {
        case .merge: "Junta a branch com um commit de merge"
        case .squash: "Junta os commits num só"
        case .rebase: "Põe os commits em cima da base, um a um"
        }
    }
}

/// Um PR como o painel Revisar PR mostra: lido no GitHub na hora em que o painel abre. É o que o
/// usuário vê antes de fazer o merge, e o `headCommit` amarra o merge a isso.
public struct PullRequestReview: Codable, Sendable, Hashable {
    /// Um arquivo do PR, com o diff dele.
    public struct File: Codable, Sendable, Hashable, Identifiable {
        public var path: String
        public var additions: Int
        public var deletions: Int
        /// As linhas do diff, do primeiro `@@` em diante. Vazio quando não há o que mostrar: arquivo
        /// binário, só renomeado ou fora do que coube (`isCut`).
        public var patch: String
        public var isBinary: Bool
        /// O diff deste arquivo passou do tamanho e parou no meio, ou nem coube.
        public var isCut: Bool

        public var id: String { path }

        public init(path: String, additions: Int, deletions: Int, patch: String = "", isBinary: Bool = false, isCut: Bool = false) {
            self.path = path
            self.additions = additions
            self.deletions = deletions
            self.patch = patch
            self.isBinary = isBinary
            self.isCut = isCut
        }
    }

    /// Os checks do último commit, contados.
    public struct Checks: Codable, Sendable, Hashable {
        public var passed: Int
        public var pending: Int
        /// Os nomes dos que falharam.
        public var failed: [String]

        public init(passed: Int = 0, pending: Int = 0, failed: [String] = []) {
            self.passed = passed
            self.pending = pending
            self.failed = failed
        }

        public var total: Int { passed + pending + failed.count }
    }

    /// Se a branch entra na base sem conflito. O GitHub calcula depois de cada commit, e pode ainda
    /// não saber.
    public enum Mergeable: String, Codable, Sendable {
        case clean, conflicting, unknown
    }

    public var demandID: UUID
    /// O PR como a demanda guarda, com o estado lido agora.
    public var request: PullRequestRef
    /// O título no GitHub.
    public var title: String
    /// Quem abriu, pela liberação da branch. `nil` quando a liberação não existe mais.
    public var agent: AgentID?
    public var baseBranch: String
    /// O último commit da branch, como o GitHub o viu nesta leitura.
    public var headCommit: String
    public var commits: Int
    public var additions: Int
    public var deletions: Int
    /// O número de arquivos que o GitHub diz que o PR muda (pode passar de `files.count`).
    public var changedFiles: Int
    public var isDraft: Bool
    public var mergeable: Mergeable
    /// A proteção da branch base pede algo que falta (revisão aprovada, check obrigatório). O
    /// Órbita não passa por cima dela.
    public var isBlocked: Bool
    public var checks: Checks
    /// Os jeitos de merge que o repositório aceita, na ordem do GitHub.
    public var methods: [MergeMethod]
    /// O que o GitHub usa por padrão para você neste repositório.
    public var preferredMethod: MergeMethod
    /// O repositório já apaga a branch sozinho depois do merge.
    public var deletesBranchOnMerge: Bool
    public var files: [File]
    /// O diff passou do que o Órbita traz: o resto está no GitHub.
    public var isDiffCut: Bool
    public var readAt: Date

    public init(
        demandID: UUID, request: PullRequestRef, title: String, agent: AgentID? = nil, baseBranch: String, headCommit: String,
        commits: Int, additions: Int, deletions: Int, changedFiles: Int, isDraft: Bool = false, mergeable: Mergeable = .clean,
        isBlocked: Bool = false, checks: Checks = Checks(), methods: [MergeMethod] = MergeMethod.allCases,
        preferredMethod: MergeMethod = .merge, deletesBranchOnMerge: Bool = false, files: [File] = [], isDiffCut: Bool = false,
        readAt: Date = Date()
    ) {
        self.demandID = demandID
        self.request = request
        self.title = title
        self.agent = agent
        self.baseBranch = baseBranch
        self.headCommit = headCommit
        self.commits = commits
        self.additions = additions
        self.deletions = deletions
        self.changedFiles = changedFiles
        self.isDraft = isDraft
        self.mergeable = mergeable
        self.isBlocked = isBlocked
        self.checks = checks
        self.methods = methods
        self.preferredMethod = preferredMethod
        self.deletesBranchOnMerge = deletesBranchOnMerge
        self.files = files
        self.isDiffCut = isDiffCut
        self.readAt = readAt
    }

    /// Por que o merge não pode sair agora; `nil` quando pode. Checks falhando ou rodando não
    /// impedem: o painel avisa e o usuário decide.
    public var blocker: String? {
        guard request.state == .open else {
            return request.state == .merged ? "O merge deste PR já foi feito." : "Este PR foi fechado sem merge."
        }
        if isDraft { return "É um rascunho no GitHub: marque como pronto lá antes do merge." }
        if mergeable == .conflicting { return "A branch tem conflito com \(baseBranch). Peça para trazer a \(baseBranch) para a branch." }
        if isBlocked {
            return "A proteção da \(baseBranch) pede algo que falta (revisão aprovada ou check obrigatório). O Órbita não passa por cima dela."
        }
        if methods.isEmpty { return "O repositório não aceita nenhum jeito de merge." }
        return nil
    }

    /// O tamanho que o diff do PR ocupa, no máximo, na resposta à tela.
    public static let diffLimit = 150_000
    /// O tamanho do diff de um arquivo, no máximo.
    public static let fileDiffLimit = 40_000
}

/// O merge que o usuário pediu no painel. O Helper só faz com o clique dele: não existe merge na
/// saída de um turno.
public struct PullRequestMerge: Codable, Sendable, Hashable {
    /// O endereço do PR, um dos da demanda.
    public var url: String
    public var method: MergeMethod
    /// O commit que o painel mostrou. Se a branch andou depois, o GitHub recusa o merge.
    public var headCommit: String
    /// Apagar a branch no GitHub depois do merge.
    public var deletesBranch: Bool

    public init(url: String, method: MergeMethod, headCommit: String, deletesBranch: Bool) {
        self.url = url
        self.method = method
        self.headCommit = headCommit
        self.deletesBranch = deletesBranch
    }
}
