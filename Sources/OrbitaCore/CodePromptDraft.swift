import Foundation

/// O que o modelo devolve num item `codePrompt` (`AGENTS.md`, Galileo). O runtime completa com os
/// ids das lacunas, a tarefa e os valores do contexto para formar um `CodePromptPayload`.
public struct CodePromptDraft: Codable, Sendable, Hashable {
    public struct GapDraft: Codable, Sendable, Hashable {
        public var question: String
        public var options: [String]
        /// O mesmo marcador que aparece no markdown: "⟨local da arte: aguardando você⟩".
        public var placeholder: String

        public init(question: String, options: [String], placeholder: String) {
            self.question = question
            self.options = options
            self.placeholder = placeholder
        }
    }

    public var markdown: String
    public var gaps: [GapDraft]
    /// O que o modelo diz ter usado, do que o runtime forneceu.
    public var context: [ContextKind]

    public init(markdown: String, gaps: [GapDraft] = [], context: [ContextKind] = []) {
        self.markdown = markdown
        self.gaps = gaps
        self.context = context
    }
}

/// A tarefa que recebe o prompt e o contexto que o runtime pôs no pedido ao modelo.
public struct CodePromptTarget: Sendable, Hashable {
    public var taskID: UUID
    public var supplied: [ContextRef]

    public init(taskID: UUID, supplied: [ContextRef] = []) {
        self.taskID = taskID
        self.supplied = supplied
    }
}

/// Saída que decodifica mas não serve: vira decisão `failed`, sem conserto.
public enum AgentOutputError: Error, LocalizedError, Hashable, Sendable {
    case promptWithoutTask
    case invalidPrompt(String)

    public var errorDescription: String? {
        switch self {
        case .promptWithoutTask: "Prompt recusado: não há tarefa aberta para recebê-lo."
        case .invalidPrompt(let reason): "Prompt recusado: \(reason)"
        }
    }
}

extension CodePrompt {
    /// As seções de todo prompt, na ordem (`AGENTS.md`, Galileo).
    public static let sections = ["Contexto", "Objetivo", "Critérios de aceite", "Pontos de atenção", "Como trabalhar"]
    public static let maxGaps = 3
    public static let gapOptions = 2...4

    /// Marcadores de lacuna no texto: "⟨descrição curta: aguardando você⟩".
    public static func markers(in markdown: String) -> [String] {
        markdown.matches(of: /⟨[^⟨⟩\n]*⟩/).map { String($0.output) }
    }

    /// Títulos de primeiro nível, fora de blocos de código.
    public static func headings(in markdown: String) -> [String] {
        var headings: [String] = []
        var isInCode = false
        for line in markdown.split(separator: "\n", omittingEmptySubsequences: false) {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("```") || trimmed.hasPrefix("~~~") {
                isInCode.toggle()
            } else if !isInCode, line.hasPrefix("# ") {
                headings.append(String(line.dropFirst(2)).trimmingCharacters(in: .whitespaces))
            }
        }
        return headings
    }
}

extension CodePromptDraft {
    /// Confere o que o schema não consegue dizer. Devolve o primeiro problema, ou `nil`.
    ///
    /// - Parameter supplied: os tipos de contexto que o runtime de fato forneceu.
    public func problem(supplied: Set<ContextKind>) -> String? {
        let headings = CodePrompt.headings(in: markdown)
        guard headings == CodePrompt.sections else {
            let expected = CodePrompt.sections.map { "# \($0)" }.joined(separator: ", ")
            return "o texto precisa ter exatamente as seções \(expected), nessa ordem."
        }
        guard markdown.trimmingCharacters(in: .whitespacesAndNewlines).hasPrefix("# \(CodePrompt.sections[0])") else {
            return "o texto precisa começar pela seção # \(CodePrompt.sections[0])."
        }
        guard gaps.count <= CodePrompt.maxGaps else {
            return "há \(gaps.count) lacunas; o máximo é \(CodePrompt.maxGaps)."
        }
        for gap in gaps {
            guard !gap.question.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                return "há uma lacuna sem pergunta."
            }
            guard CodePrompt.gapOptions.contains(gap.options.count) else {
                return "a lacuna “\(gap.question)” precisa de 2 a 4 opções."
            }
            guard CodePrompt.markers(in: gap.placeholder) == [gap.placeholder] else {
                return "o marcador da lacuna “\(gap.question)” não tem a forma ⟨…⟩."
            }
            guard markdown.contains(gap.placeholder) else {
                return "o marcador da lacuna “\(gap.question)” não aparece no texto."
            }
        }
        let placeholders = gaps.map(\.placeholder)
        guard Set(placeholders).count == placeholders.count else {
            return "duas lacunas usam o mesmo marcador."
        }
        if let orphan = CodePrompt.markers(in: markdown).first(where: { !placeholders.contains($0) }) {
            return "o marcador \(orphan) está no texto sem uma lacuna correspondente."
        }
        if let foreign = context.first(where: { !supplied.contains($0) }) {
            return "o contexto “\(foreign.rawValue)” não foi fornecido."
        }
        return nil
    }

    /// O prompt pronto para anexar à tarefa. A versão e o modo plano são do runtime, na hora de anexar.
    public func payload(for target: CodePromptTarget) throws -> CodePromptPayload {
        if let problem = problem(supplied: Set(target.supplied.map(\.kind))) {
            throw AgentOutputError.invalidPrompt(problem)
        }
        let used = Set(context)
        return CodePromptPayload(
            taskID: target.taskID,
            prompt: CodePrompt(
                markdown: markdown,
                gaps: gaps.map { Gap(question: $0.question, options: $0.options, placeholder: $0.placeholder) },
                context: target.supplied.filter { used.contains($0.kind) }
            )
        )
    }
}
