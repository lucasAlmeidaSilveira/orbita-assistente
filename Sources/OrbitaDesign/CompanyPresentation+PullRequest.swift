import CryptoKit
import Foundation
import OrbitaCore

/// Os textos do painel Revisar PR e da faixa dos PRs na conversa da demanda.
extension CompanyPresentation {
    /// "● 3 CHECKS PASSARAM", "✕ 1 CHECK FALHOU", "◐ 2 CHECKS RODANDO", "○ SEM CHECKS". O que falhou
    /// vale sobre o que roda, e o que roda sobre o que passou.
    public static func checks(_ checks: PullRequestReview.Checks) -> (text: String, tone: Tone) {
        if !checks.failed.isEmpty {
            let count = checks.failed.count
            return ("✕ \(count) \(count == 1 ? "CHECK FALHOU" : "CHECKS FALHARAM")", .danger)
        }
        if checks.pending > 0 { return ("◐ \(checks.pending) \(checks.pending == 1 ? "CHECK RODANDO" : "CHECKS RODANDO")", .attention) }
        if checks.passed > 0 { return ("● \(checks.passed) \(checks.passed == 1 ? "CHECK PASSOU" : "CHECKS PASSARAM")", .active) }
        return ("○ SEM CHECKS", .quiet)
    }

    /// "● SEM CONFLITOS", "✕ CONFLITO COM MAIN", "◐ CONFLITOS EM CÁLCULO".
    public static func conflicts(_ review: PullRequestReview) -> (text: String, tone: Tone) {
        switch review.mergeable {
        case .clean: ("● SEM CONFLITOS", .active)
        case .conflicting: ("✕ CONFLITO COM \(review.baseBranch.uppercased())", .danger)
        case .unknown: ("◐ CONFLITOS EM CÁLCULO", .attention)
        }
    }

    /// Os selos do painel, na ordem: o estado (quando não está aberto), os checks, os conflitos, o
    /// rascunho e a proteção da branch.
    public static func reviewTags(_ review: PullRequestReview) -> [(text: String, tone: Tone)] {
        guard review.request.state == .open else {
            return [review.request.state == .merged ? ("● ACEITO", .active) : ("○ FECHADO SEM MERGE", .quiet)]
        }
        var tags = [checks(review.checks), conflicts(review)]
        if review.isDraft { tags.append(("◐ RASCUNHO", .attention)) }
        if review.isBlocked { tags.append(("✕ PROTEÇÃO DA \(review.baseBranch.uppercased())", .danger)) }
        return tags
    }

    /// "orbita-assistente · fix/corrige-o-login → main · aberto por Io". Sem a leitura, sem a base.
    public static func reviewPlace(_ request: PullRequestRef, base: String? = nil, agent: String? = nil) -> String {
        var parts: [String] = []
        if !request.repository.isEmpty { parts.append(request.repository) }
        parts.append(base.map { "\(request.branch) → \($0)" } ?? request.branch)
        if let agent { parts.append("aberto por \(agent)") }
        return parts.joined(separator: " · ")
    }

    /// "1 commit · 2 arquivos".
    public static func reviewSize(_ review: PullRequestReview) -> String {
        let commits = review.commits == 1 ? "1 commit" : "\(review.commits) commits"
        let files = review.changedFiles == 1 ? "1 arquivo" : "\(review.changedFiles) arquivos"
        return "\(commits) · \(files)"
    }

    /// O aviso dos checks antes do merge, que não impede: "1 check falhou: build." `nil` sem aviso.
    public static func mergeWarning(_ review: PullRequestReview) -> String? {
        guard review.request.state == .open, review.blocker == nil else { return nil }
        if !review.checks.failed.isEmpty {
            let names = list(review.checks.failed.prefix(3).map { "“\($0)”" })
            let more = review.checks.failed.count > 3 ? " e mais \(review.checks.failed.count - 3)" : ""
            let verb = review.checks.failed.count == 1 ? "falhou" : "falharam"
            return "Check \(verb): \(names)\(more). O merge sai mesmo assim, se você quiser."
        }
        if review.checks.pending > 0 {
            return review.checks.pending == 1 ? "Um check ainda roda." : "\(review.checks.pending) checks ainda rodam."
        }
        if review.mergeable == .unknown { return "O GitHub ainda calcula se há conflito: se houver, ele recusa o merge." }
        return nil
    }

    /// O que acontece com o clique: "Vai para a main com merge commit. Depois, Io conclui a d6."
    public static func mergeOutcome(_ review: PullRequestReview, method: MergeMethod, demand: String, assignee: String?) -> String {
        let how = "Vai para a \(review.baseBranch) com \(method.label.lowercased())."
        guard let assignee else { return how }
        return "\(how) Com todos os PRs aceitos, \(assignee) é avisado para concluir a \(demand)."
    }

    /// O nome do botão do merge: com check falhando, o aviso vai no nome.
    public static func mergeButton(_ review: PullRequestReview) -> String {
        review.checks.failed.isEmpty ? "Fazer merge" : "Fazer merge assim mesmo"
    }

    /// "+22", "−7": os números do diff, com o sinal de menos tipográfico.
    public static func diffCount(additions: Int, deletions: Int) -> (added: String, removed: String) {
        ("+\(additions)", "−\(deletions)")
    }

    /// O que o VoiceOver diz do tamanho de um arquivo: "10 linhas entram, 7 saem".
    public static func spokenDiffCount(additions: Int, deletions: Int) -> String {
        let added = additions == 1 ? "1 linha entra" : "\(additions) linhas entram"
        let removed = deletions == 1 ? "1 sai" : "\(deletions) saem"
        return "\(added), \(removed)"
    }

    /// Por que um arquivo aparece sem diff.
    public static func missingDiff(_ file: PullRequestReview.File) -> String? {
        guard file.patch.isEmpty else { return file.isCut ? "O diff deste arquivo parou aqui: o resto está no GitHub." : nil }
        if file.isBinary { return "Arquivo binário: sem diff para mostrar." }
        if file.isCut { return "O diff deste arquivo não coube: veja no GitHub." }
        return "Sem mudança de conteúdo (só renomeado ou de permissão)."
    }

    /// Um caminho longo com o meio cortado: "Sources/…/CompanyShell.swift".
    public static func shortPath(_ path: String, keeping limit: Int = 64) -> String {
        guard path.count > limit else { return path }
        let parts = path.split(separator: "/").map(String.init)
        guard parts.count > 2 else { return "…" + path.suffix(limit - 1) }
        var tail = [parts[parts.count - 1]]
        var index = parts.count - 2
        while index > 0, (([parts[0], "…"] + [parts[index]] + tail).joined(separator: "/")).count <= limit {
            tail.insert(parts[index], at: 0)
            index -= 1
        }
        return ([parts[0], "…"] + tail).joined(separator: "/")
    }

    /// Como cada linha do diff é desenhada.
    public enum DiffLine: Sendable, Equatable {
        /// `@@ -10,6 +10,9 @@`
        case hunk
        case added
        case removed
        case context
        /// `\ No newline at end of file`
        case note
    }

    public static func diffLine(_ line: Substring) -> DiffLine {
        switch line.first {
        case "@": .hunk
        case "+": .added
        case "-": .removed
        case "\\": .note
        default: .context
        }
    }

    /// A mensagem que o "Pedir mudanças" manda na conversa da demanda: chama quem abriu o PR.
    public static func changeRequest(_ text: String, request: PullRequestRef, agent: String?) -> String {
        let body = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let agent else { return "Sobre o \(request.title): \(body)" }
        return "@\(agent), sobre o \(request.title): \(body)"
    }

    /// A linha de um PR aberto na faixa da conversa da demanda. O `id` sai do endereço do PR, e é o
    /// mesmo a cada desenho (`pullRequestID`).
    public static func pullRequestAsk(_ request: PullRequestRef) -> AskLine {
        let place = request.repository.isEmpty ? request.branch : request.repository
        return AskLine(
            id: pullRequestID(request), tag: request.title, title: place, detail: "\(request.branch) · espera a sua revisão",
            action: "Revisar PR", spoken: "\(request.title) em \(place), espera a sua revisão", hint: "Abre a revisão do PR"
        )
    }

    /// Um identificador estável do PR, tirado do endereço.
    public static func pullRequestID(_ request: PullRequestRef) -> UUID {
        let bytes = Array(Insecure.MD5.hash(data: Data(request.url.utf8)))
        return UUID(uuid: (
            bytes[0], bytes[1], bytes[2], bytes[3], bytes[4], bytes[5], bytes[6], bytes[7],
            bytes[8], bytes[9], bytes[10], bytes[11], bytes[12], bytes[13], bytes[14], bytes[15]
        ))
    }
}
