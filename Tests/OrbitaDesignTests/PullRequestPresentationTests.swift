import Foundation
import Testing
import OrbitaCore
@testable import OrbitaDesign

@Suite("Revisar PR: textos de estado")
struct PullRequestPresentationTests {
    static let request = PullRequestRef(
        url: "https://github.com/lucas/orbita-assistente/pull/12", number: 12, branch: "orbita/io/d6", repository: "orbita-assistente"
    )

    static func review(
        checks: PullRequestReview.Checks = .init(passed: 3), mergeable: PullRequestReview.Mergeable = .clean,
        state: PullRequestRef.State = .open, isDraft: Bool = false, isBlocked: Bool = false
    ) -> PullRequestReview {
        var ref = request
        ref.state = state
        return PullRequestReview(
            demandID: UUID(), request: ref, title: "T", baseBranch: "main", headCommit: String(repeating: "a", count: 40), commits: 1,
            additions: 22, deletions: 7, changedFiles: 2, isDraft: isDraft, mergeable: mergeable, isBlocked: isBlocked, checks: checks
        )
    }

    @Test("Os selos: checks, conflitos, rascunho, proteção e o PR que já não está aberto")
    func tags() {
        #expect(CompanyPresentation.checks(.init(passed: 3)) == ("● 3 CHECKS PASSARAM", .active))
        #expect(CompanyPresentation.checks(.init(passed: 1)) == ("● 1 CHECK PASSOU", .active))
        #expect(CompanyPresentation.checks(.init(passed: 2, pending: 1)) == ("◐ 1 CHECK RODANDO", .attention))
        #expect(CompanyPresentation.checks(.init(passed: 2, pending: 1, failed: ["a", "b"])) == ("✕ 2 CHECKS FALHARAM", .danger))
        #expect(CompanyPresentation.checks(.init()) == ("○ SEM CHECKS", .quiet))
        #expect(CompanyPresentation.conflicts(Self.review(mergeable: .conflicting)) == ("✕ CONFLITO COM MAIN", .danger))
        #expect(CompanyPresentation.conflicts(Self.review(mergeable: .unknown)) == ("◐ CONFLITOS EM CÁLCULO", .attention))
        #expect(CompanyPresentation.reviewTags(Self.review(isDraft: true, isBlocked: true)).map(\.text)
            == ["● 3 CHECKS PASSARAM", "● SEM CONFLITOS", "◐ RASCUNHO", "✕ PROTEÇÃO DA MAIN"])
        #expect(CompanyPresentation.reviewTags(Self.review(state: .merged)).map(\.text) == ["● ACEITO"])
        #expect(CompanyPresentation.reviewTags(Self.review(state: .closed)).map(\.text) == ["○ FECHADO SEM MERGE"])
    }

    @Test("O lugar, o tamanho, o aviso dos checks, o que o clique faz e o nome do botão")
    func lines() {
        #expect(CompanyPresentation.reviewPlace(Self.request) == "orbita-assistente · orbita/io/d6")
        #expect(CompanyPresentation.reviewPlace(Self.request, base: "main", agent: "Io") == "orbita-assistente · orbita/io/d6 → main · aberto por Io")
        #expect(CompanyPresentation.reviewSize(Self.review()) == "1 commit · 2 arquivos")
        #expect(CompanyPresentation.mergeWarning(Self.review()) == nil)
        #expect(CompanyPresentation.mergeWarning(Self.review(checks: .init(failed: ["build"])))
            == "Check falhou: “build”. O merge sai mesmo assim, se você quiser.")
        #expect(CompanyPresentation.mergeWarning(Self.review(checks: .init(failed: ["a", "b", "c", "d"])))
            == "Check falharam: “a”, “b” e “c” e mais 1. O merge sai mesmo assim, se você quiser.")
        #expect(CompanyPresentation.mergeWarning(Self.review(checks: .init(pending: 2))) == "2 checks ainda rodam.")
        // Com o merge impedido, o motivo vale mais que o aviso.
        #expect(CompanyPresentation.mergeWarning(Self.review(checks: .init(failed: ["build"]), mergeable: .conflicting)) == nil)
        #expect(CompanyPresentation.mergeOutcome(Self.review(), method: .squash, demand: "d6", assignee: "Io")
            == "Vai para a main com squash. Com todos os PRs aceitos, Io é avisado para concluir a d6.")
        #expect(CompanyPresentation.mergeButton(Self.review()) == "Fazer merge")
        #expect(CompanyPresentation.mergeButton(Self.review(checks: .init(failed: ["build"]))) == "Fazer merge assim mesmo")
    }

    @Test("O diff: o tipo de cada linha, os números, o caminho longo e o arquivo sem diff")
    func diff() {
        #expect(CompanyPresentation.diffLine("@@ -1 +1 @@") == .hunk)
        #expect(CompanyPresentation.diffLine("+novo") == .added)
        #expect(CompanyPresentation.diffLine("-velho") == .removed)
        #expect(CompanyPresentation.diffLine(" igual") == .context)
        #expect(CompanyPresentation.diffLine("\\ No newline at end of file") == .note)
        #expect(CompanyPresentation.diffCount(additions: 22, deletions: 7) == ("+22", "−7"))
        #expect(CompanyPresentation.spokenDiffCount(additions: 1, deletions: 0) == "1 linha entra, 0 saem")
        #expect(CompanyPresentation.shortPath("Sources/Orbita/Company/CompanyShell.swift") == "Sources/Orbita/Company/CompanyShell.swift")
        let long = "Sources/OrbitaRuntime/Company/Muito/Fundo/Mesmo/Dentro/De/Pastas/CompanyShell+Revisao.swift"
        let short = CompanyPresentation.shortPath(long, keeping: 48)
        #expect(short.hasPrefix("Sources/…/") && short.hasSuffix("/CompanyShell+Revisao.swift") && short.count <= 48)
        #expect(CompanyPresentation.missingDiff(.init(path: "a.png", additions: 0, deletions: 0, isBinary: true)) == "Arquivo binário: sem diff para mostrar.")
        #expect(CompanyPresentation.missingDiff(.init(path: "a", additions: 900, deletions: 0, isCut: true)) == "O diff deste arquivo não coube: veja no GitHub.")
        #expect(CompanyPresentation.missingDiff(.init(path: "a", additions: 1, deletions: 0, patch: "@@\n+x\n")) == nil)
    }

    @Test("Pedir mudanças chama quem abriu o PR; a linha da faixa abre a revisão, com o mesmo id a cada desenho")
    func asks() {
        #expect(CompanyPresentation.changeRequest("  Falta o teste. ", request: Self.request, agent: "Io") == "@Io, sobre o PR #12: Falta o teste.")
        #expect(CompanyPresentation.changeRequest("Falta o teste.", request: Self.request, agent: nil) == "Sobre o PR #12: Falta o teste.")
        let line = CompanyPresentation.pullRequestAsk(Self.request)
        #expect(line.tag == "PR #12" && line.title == "orbita-assistente" && line.action == "Revisar PR")
        #expect(line.detail == "orbita/io/d6 · espera a sua revisão" && line.hint == "Abre a revisão do PR")
        #expect(line.id == CompanyPresentation.pullRequestAsk(Self.request).id)
        var other = Self.request
        other.url = "https://github.com/lucas/orbita-assistente/pull/13"
        #expect(CompanyPresentation.pullRequestID(other) != line.id)
    }
}
