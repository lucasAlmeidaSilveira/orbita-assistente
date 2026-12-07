import Foundation
import Testing
import OrbitaCore
@testable import OrbitaRuntime

/// O que o painel Revisar PR lê do `gh`: o diff arquivo por arquivo, os checks, o estado, os jeitos
/// de merge e o endereço; e o que impede o merge.
@Suite("Revisar PR: o que o gh devolve")
struct PullRequestReviewTests {
    static let diff = """
        diff --git a/Sources/App.swift b/Sources/App.swift
        index 1111111..2222222 100644
        --- a/Sources/App.swift
        +++ b/Sources/App.swift
        @@ -1,3 +1,3 @@
         import SwiftUI
        -let nome = "velho"
        +let nome = "novo"
        +++ esta linha entrou e começa com dois mais
        diff --git a/novo.md b/novo.md
        new file mode 100644
        index 0000000..3333333
        --- /dev/null
        +++ b/novo.md
        @@ -0,0 +1 @@
        +oi
        diff --git a/velho.md b/velho.md
        deleted file mode 100644
        index 4444444..0000000
        --- a/velho.md
        +++ /dev/null
        @@ -1 +0,0 @@
        -tchau
        diff --git a/a.txt b/pasta/b.txt
        similarity index 100%
        rename from a.txt
        rename to pasta/b.txt
        diff --git a/logo.png b/logo.png
        index 5555555..6666666 100644
        Binary files a/logo.png and b/logo.png differ

        """

    @Test("O diff unificado vira um pedaço por arquivo: editado, novo, apagado, renomeado e binário")
    func patches() {
        let patches = PullRequestService.patches(in: Self.diff)
        #expect(patches.map(\.path) == ["Sources/App.swift", "novo.md", "velho.md", "pasta/b.txt", "logo.png"])
        // Dentro do trecho, a linha que começa com "+++" é conteúdo, não cabeçalho.
        #expect(patches[0].lines == "@@ -1,3 +1,3 @@\n import SwiftUI\n-let nome = \"velho\"\n+let nome = \"novo\"\n+++ esta linha entrou e começa com dois mais\n")
        #expect(patches[0].additions == 2 && patches[0].deletions == 1)
        #expect(patches[1].lines == "@@ -0,0 +1 @@\n+oi\n")
        #expect(patches[2].lines == "@@ -1 +0,0 @@\n-tchau\n" && patches[2].deletions == 1)
        #expect(patches[3].lines.isEmpty && !patches[3].isBinary)
        #expect(patches[4].lines.isEmpty && patches[4].isBinary)
    }

    @Test("O diff entra nos arquivos listados, cortado por arquivo e no total")
    func attach() {
        let listed = [
            PullRequestReview.File(path: "grande.txt", additions: 5_000, deletions: 0),
            PullRequestReview.File(path: "pequeno.txt", additions: 1, deletions: 0),
            PullRequestReview.File(path: "sem-diff.txt", additions: 0, deletions: 0),
        ]
        let big = "@@ -0,0 +1,5000 @@\n" + String(repeating: "+" + String(repeating: "x", count: 59) + "\n", count: 5_000)
        let patches = [
            PullRequestService.Patch(path: "grande.txt", lines: big, isBinary: false, additions: 5_000, deletions: 0),
            PullRequestService.Patch(path: "pequeno.txt", lines: "@@ -0,0 +1 @@\n+oi\n", isBinary: false, additions: 1, deletions: 0),
            PullRequestService.Patch(path: "so-no-diff.txt", lines: "@@ -1 +1 @@\n-a\n+b\n", isBinary: false, additions: 1, deletions: 1),
        ]
        let (files, isCut) = PullRequestService.attach(patches, to: listed, outputWasCut: false)
        #expect(files.map(\.path) == ["grande.txt", "pequeno.txt", "sem-diff.txt", "so-no-diff.txt"])
        // O arquivo grande para no tamanho, numa quebra de linha.
        #expect(files[0].isCut && files[0].patch.utf8.count <= PullRequestReview.fileDiffLimit && files[0].patch.hasSuffix("\n"))
        #expect(files[1].patch == "@@ -0,0 +1 @@\n+oi\n" && !files[1].isCut)
        #expect(files[2].patch.isEmpty && !files[2].isCut)
        #expect(files[3].additions == 1 && files[3].deletions == 1)
        #expect(!isCut)

        // Quando o PR inteiro passa do total, os arquivos que não cabem ficam sem diff.
        let many = (0..<6).map { PullRequestService.Patch(path: "f\($0).txt", lines: big, isBinary: false, additions: 5_000, deletions: 0) }
        let (cut, isTotalCut) = PullRequestService.attach(many, to: [], outputWasCut: false)
        #expect(isTotalCut)
        #expect(cut.map(\.patch.utf8.count).reduce(0, +) <= PullRequestReview.diffLimit)
        #expect(cut.last?.patch.isEmpty == true && cut.last?.isCut == true)

        // A saída do gh parou no limite: o último arquivo com diff fica marcado como cortado.
        let (stopped, isStopped) = PullRequestService.attach([patches[1]], to: listed, outputWasCut: true)
        #expect(isStopped && stopped[1].isCut && stopped[0].isCut && stopped[0].patch.isEmpty)
    }

    @Test("Os checks contam o que passou, o que roda e o nome do que falhou")
    func checks() {
        let rollup: [[String: Any]] = [
            ["__typename": "CheckRun", "name": "build", "status": "COMPLETED", "conclusion": "SUCCESS"],
            ["__typename": "CheckRun", "name": "lint", "status": "COMPLETED", "conclusion": "SKIPPED"],
            ["__typename": "CheckRun", "name": "testes", "status": "COMPLETED", "conclusion": "FAILURE"],
            ["__typename": "CheckRun", "name": "deploy", "status": "IN_PROGRESS", "conclusion": ""],
            ["__typename": "StatusContext", "context": "ci/externo", "state": "ERROR"],
            ["__typename": "StatusContext", "context": "ci/fila", "state": "PENDING"],
            ["__typename": "StatusContext", "context": "ci/ok", "state": "SUCCESS"],
        ]
        #expect(PullRequestService.checks(in: rollup) == PullRequestReview.Checks(passed: 3, pending: 2, failed: ["testes", "ci/externo"]))
        #expect(PullRequestService.checks(in: []).total == 0)
    }

    @Test("O estado, o conflito e a proteção saem do gh pr view; sem o commit, não há leitura")
    func read() throws {
        let head = String(repeating: "a", count: 40)
        let json = """
            {"state":"OPEN","title":"T","baseRefName":"main","headRefOid":"\(head)","mergeable":"CONFLICTING","mergeStateStatus":"BLOCKED",
             "additions":3,"deletions":1,"changedFiles":2,"isDraft":true,"commits":[{},{}],"files":[{"path":"a","additions":3,"deletions":1}],
             "statusCheckRollup":[]}
            """
        let read = try #require(PullRequestService.read(json))
        #expect(read.state == .open && read.headCommit == head && read.commits == 2 && read.isDraft)
        #expect(read.mergeable == .conflicting && read.isBlocked && read.changedFiles == 2)
        #expect(read.files == [PullRequestReview.File(path: "a", additions: 3, deletions: 1)])
        #expect(PullRequestService.read(#"{"state":"OPEN"}"#) == nil)
        #expect(PullRequestService.read(#"{"state":"DRAFTY","headRefOid":"x"}"#) == nil)
        let behind = try #require(PullRequestService.read(#"{"state":"OPEN","headRefOid":"\#(head)","mergeable":"UNKNOWN","mergeStateStatus":"BEHIND"}"#))
        #expect(behind.isBlocked && behind.mergeable == .unknown)
    }

    @Test("Os jeitos de merge são os que o repositório aceita, com o padrão dele quando vale")
    func repositorySettings() throws {
        var read = try #require(PullRequestService.read(#"{"state":"OPEN","headRefOid":"x"}"#))
        PullRequestService.apply(
            repositorySettings: #"{"mergeCommitAllowed":false,"squashMergeAllowed":true,"rebaseMergeAllowed":true,"viewerDefaultMergeMethod":"MERGE","deleteBranchOnMerge":true}"#,
            to: &read
        )
        #expect(read.methods == [.squash, .rebase] && read.preferredMethod == .squash && read.deletesBranchOnMerge)
        PullRequestService.apply(repositorySettings: #"{"viewerDefaultMergeMethod":"REBASE"}"#, to: &read)
        #expect(read.methods == MergeMethod.allCases && read.preferredMethod == .rebase && !read.deletesBranchOnMerge)
    }

    @Test("Só endereço de PR do GitHub, só hash de commit inteiro e só nome de branch sem truque")
    func addresses() {
        let place = PullRequestService.repository(of: "https://github.com/dona/projeto/pull/12")
        #expect(place?.owner == "dona" && place?.name == "projeto")
        #expect(PullRequestService.repositoryURL(of: "https://github.com/dona/projeto/pull/12") == "https://github.com/dona/projeto")
        for bad in [
            "http://github.com/dona/projeto/pull/12", "https://github.com/dona/projeto/pull/12/files", "https://github.com/dona/projeto/issues/12",
            "https://github.com/dona/../pull/12", "https://github.com/dona/.git/pull/1", "https://github.com/dona/projeto/pull/x", "--admin",
        ] {
            #expect(PullRequestService.repositoryURL(of: bad) == nil, "\(bad)")
        }
        #expect(PullRequestService.isCommit(String(repeating: "f", count: 40)))
        #expect(!PullRequestService.isCommit(String(repeating: "F", count: 40)))
        #expect(!PullRequestService.isCommit("--admin"))
        #expect(!PullRequestService.isCommit(String(repeating: "a", count: 39)))
        #expect(PullRequestService.isBranchName("orbita/io/d12"))
        #expect(!PullRequestService.isBranchName("orbita/../main") && !PullRequestService.isBranchName("orbita/io d1"))
    }

    @Test("O que impede o merge: o estado, o rascunho, o conflito e a proteção; checks não impedem")
    func blocker() {
        func review(state: PullRequestRef.State = .open, isDraft: Bool = false, mergeable: PullRequestReview.Mergeable = .clean,
                    isBlocked: Bool = false, failed: [String] = [], methods: [MergeMethod] = MergeMethod.allCases) -> PullRequestReview {
            PullRequestReview(
                demandID: UUID(), request: PullRequestRef(url: "https://github.com/d/r/pull/1", number: 1, state: state, branch: "orbita/io/d1"),
                title: "T", baseBranch: "main", headCommit: String(repeating: "a", count: 40), commits: 1, additions: 1, deletions: 0,
                changedFiles: 1, isDraft: isDraft, mergeable: mergeable, isBlocked: isBlocked, checks: .init(failed: failed), methods: methods
            )
        }
        #expect(review().blocker == nil)
        #expect(review(failed: ["build"]).blocker == nil)
        #expect(review(mergeable: .unknown).blocker == nil)
        #expect(review(state: .merged).blocker == "O merge deste PR já foi feito.")
        #expect(review(state: .closed).blocker == "Este PR foi fechado sem merge.")
        #expect(review(isDraft: true).blocker?.hasPrefix("É um rascunho") == true)
        #expect(review(mergeable: .conflicting).blocker?.hasPrefix("A branch tem conflito com main") == true)
        #expect(review(isBlocked: true).blocker?.contains("O Órbita não passa por cima dela") == true)
        #expect(review(methods: []).blocker == "O repositório não aceita nenhum jeito de merge.")
    }
}
