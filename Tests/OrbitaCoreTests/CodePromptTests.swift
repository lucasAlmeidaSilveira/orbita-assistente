import Foundation
import Testing
@testable import OrbitaCore

/// O prompt do design (`Tarefa.dc.html`), com uma lacuna.
let samplePromptMarkdown = """
    # Contexto
    Projeto Loja — Next.js + Tailwind, em ~/dev/loja.
    Pedido da Ana no WhatsApp (hoje, 16:05): “trocar o banner da home”.

    # Objetivo
    1. Substituir o banner principal da home pela nova arte: ⟨local da arte: aguardando você⟩
    2. Exibir uma faixa “Frete grátis acima de R$ 199” no topo do site.

    # Critérios de aceite
    - Banner responsivo (desktop e mobile), com alt text descritivo.

    # Pontos de atenção
    - Não alterar o cálculo de frete do checkout.

    # Como trabalhar
    Leia a estrutura do projeto e proponha um plano antes de editar.
    """

let sampleGap = CodePromptDraft.GapDraft(
    question: "Onde está a arte nova do banner?",
    options: ["Na pasta public/", "Vou enviar depois"],
    placeholder: "⟨local da arte: aguardando você⟩"
)

@Suite("Prompt para Claude Code")
struct CodePromptTests {
    private let everything = Set(ContextKind.allCases)

    private func draft(
        _ markdown: String = samplePromptMarkdown, gaps: [CodePromptDraft.GapDraft] = [sampleGap],
        context: [ContextKind] = [.repository, .stack]
    ) -> CodePromptDraft {
        CodePromptDraft(markdown: markdown, gaps: gaps, context: context)
    }

    // MARK: JSON

    @Test("O item codePrompt decodifica na forma que o Galileo devolve")
    func decodesItem() throws {
        let text = """
        {
          "verdict": "promptGenerated", "confidence": "high", "summary": "Prompt para trocar o banner",
          "steps": [], "rulesApplied": [],
          "outputs": [{ "kind": "codePrompt", "codePrompt": {
            "markdown": "# Contexto\\nx",
            "gaps": [{ "question": "Onde?", "options": ["A", "B"], "placeholder": "⟨onde: aguardando você⟩" }],
            "context": ["repository", "claudeMD"]
          } }]
        }
        """
        let output = try OrbitaJSON.decode(AgentOutput.self, from: text)
        guard case .codePrompt(let draft) = output.outputs.first else {
            Issue.record("a saída deveria ser um prompt")
            return
        }
        #expect(draft.gaps.first?.placeholder == "⟨onde: aguardando você⟩")
        #expect(draft.context == [.repository, .claudeMD])
        #expect(output.outputs.map(\.kind) == [.codePrompt])
        #expect(try OrbitaJSON.decode(AgentOutput.self, from: OrbitaJSON.encode(output)) == output)
    }

    @Test("ContextRef tem forma JSON fixa", arguments: [
        (ContextRef.repository(path: "~/dev/loja"), #"{"path":"~\/dev\/loja","type":"repository"}"#),
        (ContextRef.claudeMD(path: "CLAUDE.md"), #"{"path":"CLAUDE.md","type":"claudeMD"}"#),
        (ContextRef.stack("Next.js + Tailwind"), #"{"stack":"Next.js + Tailwind","type":"stack"}"#),
        (
            ContextRef.conversation(correlationID: UUID(uuidString: "5A7E0C10-0000-4000-8000-000000000001")!),
            #"{"correlationID":"5A7E0C10-0000-4000-8000-000000000001","type":"conversation"}"#
        ),
    ])
    func contextRefJSON(ref: ContextRef, json: String) throws {
        #expect(try OrbitaJSON.encodeString(ref).replacingOccurrences(of: "\\/", with: "/") == json.replacingOccurrences(of: "\\/", with: "/"))
        #expect(try OrbitaJSON.decode(ContextRef.self, from: json) == ref)
    }

    @Test("TaskDraft sem replaces (evento antigo) decodifica com a lista vazia")
    func replacesDefaultsToEmpty() throws {
        let old = #"{"title":"Enviar orçamento","needsCode":false,"sourceMessageIDs":["MSG1"]}"#
        #expect(try OrbitaJSON.decode(TaskDraft.self, from: old).replaces.isEmpty)

        let id = UUID()
        let draft = TaskDraft(title: "Mover", projectHint: "Loja", replaces: [id])
        #expect(try OrbitaJSON.decode(TaskDraft.self, from: OrbitaJSON.encode(draft)).replaces == [id])
    }

    // MARK: Validação

    @Test("Prompt com as 5 seções na ordem e lacuna marcada é aceito")
    func acceptsValid() throws {
        #expect(draft().problem(supplied: everything) == nil)
        #expect(draft(samplePromptMarkdown.replacingOccurrences(of: ": ⟨local da arte: aguardando você⟩", with: "."), gaps: []).problem(supplied: everything) == nil)
    }

    @Test("Seção faltando, fora de ordem, a mais ou texto antes da primeira é recusado")
    func rejectsWrongSections() {
        let missing = samplePromptMarkdown.replacingOccurrences(of: "# Pontos de atenção\n", with: "")
        let swapped = samplePromptMarkdown
            .replacingOccurrences(of: "# Objetivo", with: "# X")
            .replacingOccurrences(of: "# Critérios de aceite", with: "# Objetivo")
            .replacingOccurrences(of: "# X", with: "# Critérios de aceite")
        let extra = samplePromptMarkdown + "\n\n# Observações\nlivre"
        let preface = "Segue o prompt:\n\n" + samplePromptMarkdown
        for markdown in [missing, swapped, extra, preface] {
            #expect(draft(markdown).problem(supplied: everything) != nil)
        }
    }

    @Test("Um # dentro de bloco de código não conta como seção")
    func ignoresHeadingsInCode() {
        let withCode = samplePromptMarkdown.replacingOccurrences(
            of: "Leia a estrutura", with: "```sh\n# instala as dependências\npnpm install\n```\nLeia a estrutura"
        )
        #expect(draft(withCode).problem(supplied: everything) == nil)
    }

    @Test("Marcador sem lacuna e lacuna sem marcador no texto são recusados")
    func rejectsUnmatchedMarkers() {
        #expect(draft(gaps: []).problem(supplied: everything)?.contains("sem uma lacuna") == true)
        let other = CodePromptDraft.GapDraft(question: "Qual cor?", options: ["Azul", "Verde"], placeholder: "⟨cor: aguardando você⟩")
        #expect(draft(gaps: [sampleGap, other]).problem(supplied: everything)?.contains("não aparece no texto") == true)
    }

    @Test("Lacunas demais, opções de menos ou de mais e marcador fora da forma são recusados")
    func rejectsBadGaps() {
        var markdown = samplePromptMarkdown
        var gaps = [sampleGap]
        for index in 1...3 {
            markdown += "\n⟨extra \(index): aguardando você⟩"
            gaps.append(.init(question: "Extra \(index)?", options: ["Sim", "Não"], placeholder: "⟨extra \(index): aguardando você⟩"))
        }
        #expect(draft(markdown, gaps: gaps).problem(supplied: everything)?.contains("máximo") == true)

        var few = sampleGap
        few.options = ["Só uma"]
        #expect(draft(gaps: [few]).problem(supplied: everything)?.contains("2 a 4") == true)
        var many = sampleGap
        many.options = ["1", "2", "3", "4", "5"]
        #expect(draft(gaps: [many]).problem(supplied: everything)?.contains("2 a 4") == true)

        var loose = sampleGap
        loose.placeholder = "local da arte"
        #expect(draft(samplePromptMarkdown + "\nlocal da arte", gaps: [loose]).problem(supplied: everything)?.contains("⟨…⟩") == true)
    }

    @Test("Contexto que o runtime não forneceu é recusado")
    func rejectsForeignContext() {
        #expect(draft(context: [.repository, .claudeMD]).problem(supplied: [.repository, .stack])?.contains("claudeMD") == true)
    }

    // MARK: Conversão

    @Test("O prompt vira payload com a tarefa, ids nas lacunas e só o contexto usado")
    func convertsToPayload() throws {
        let task = UUID()
        let correlation = UUID()
        let target = CodePromptTarget(taskID: task, supplied: [
            .repository(path: "~/dev/loja"), .claudeMD(path: "CLAUDE.md"),
            .stack("Next.js + Tailwind"), .conversation(correlationID: correlation),
        ])
        let item = AgentOutput.Item.codePrompt(draft(context: [.stack, .repository]))
        guard case .codePrompt(let payload) = try item.payload(codeTask: target) else {
            Issue.record("deveria ser um prompt")
            return
        }
        #expect(payload.taskID == task)
        #expect(payload.prompt.markdown == samplePromptMarkdown)
        #expect(payload.prompt.gaps.map(\.question) == [sampleGap.question])
        #expect(payload.prompt.gaps.first?.answer == nil)
        #expect(payload.prompt.context == [.repository(path: "~/dev/loja"), .stack("Next.js + Tailwind")])
    }

    @Test("Prompt sem tarefa, ou fora das regras, não vira payload")
    func refusesConversion() {
        let item = AgentOutput.Item.codePrompt(draft())
        #expect(throws: AgentOutputError.promptWithoutTask) { try item.payload() }
        let broken = AgentOutput.Item.codePrompt(draft(gaps: []))
        #expect(throws: AgentOutputError.self) { try broken.payload(codeTask: CodePromptTarget(taskID: UUID())) }
    }
}
