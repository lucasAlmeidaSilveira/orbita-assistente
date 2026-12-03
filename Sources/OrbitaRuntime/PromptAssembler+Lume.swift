import Foundation
import OrbitaCore

/// O que entra no prompt do Lume (`docs/AGENTS.md`, Lume). Montado pelo runtime a cada rodada.
struct LumePromptInput: Sendable {
    struct Line: Sendable, Hashable {
        let role: LumeMessage.Role
        let text: String
    }

    /// Resultado da ferramenta pedida na rodada anterior.
    enum ToolResult: Sendable, Hashable {
        case names([PlanetNameCandidate])
        case namesUnavailable(String)
        case test([PreviewItem])
        case testUnavailable(String)
    }

    var namesInUse: [String]
    var models: [ModelCatalog.Entry]
    var agents: [AgentManifest]
    var projects: [Project]
    var questionsLeft: Int
    var draft: AgentManifest?
    var inferred: [ManifestField]
    var questions: [OpenQuestion]
    var issues: [ManifestIssue]
    var userDefined: Set<ManifestField>
    var lines: [Line]
    var chats: [ChatSummary]
    /// Todos os nomes pesquisados nesta conversa: é deles que saem os `nameOptions`.
    var candidates: [PlanetNameCandidate]
    var toolResult: ToolResult?
    var round: Int

    /// O rascunho no formato do Lume, com os campos deduzidos e as perguntas ainda abertas.
    func draftWithMarks(_ manifest: AgentManifest) -> AgentManifestDraft {
        var draft = AgentManifestDraft(manifest)
        draft.inferredFields = inferred
        draft.openQuestions = questions
        return draft
    }
}

extension PromptAssembler {
    /// Conversa no prompt: as últimas falas, para o prompt não crescer sem limite. O rascunho já
    /// carrega o que foi combinado antes, então poucas falas bastam.
    static let lumeMaxLines = 12
    static let lumeLineLimit = 600

    func lume(_ input: LumePromptInput, now: Date) -> Prompt {
        Prompt(system: lumeSystem(input), user: lumeUser(input, now: now))
    }

    private func lumeSystem(_ input: LumePromptInput) -> String {
        let suggested = PlanetNames.available(excluding: input.namesInUse)
            .map { "- \($0.name): \($0.meaning)" }
        let models = input.models.map { "- provider \($0.model.provider.rawValue), model \($0.model.model): \($0.note)" }
        let agents = input.agents.map { agent in
            let outputs = agent.outputs.map(\.rawValue).sorted().joined(separator: ", ")
            return "- id \(agent.id.rawValue) · \(Self.oneLine(agent.planet, limit: 40)) · \(Self.oneLine(agent.role, limit: 60))"
                + " · gatilho \(Self.triggerText(agent.trigger)) · saídas \(outputs.isEmpty ? "nenhuma" : outputs)"
                + (agent.isEnabled ? "" : " · em eclipse")
        }
        return [
            library.lume,
            tag("nomes_em_uso", input.namesInUse.isEmpty ? "(nenhum)" : input.namesInUse.joined(separator: ", ")),
            tag("nomes_sugeridos", suggested.isEmpty ? "(a lista de partida está toda em uso)" : suggested.joined(separator: "\n")),
            tag("modelos", models.isEmpty ? "(nenhum provedor com chave: use anthropic e avise o usuário)" : models.joined(separator: "\n")),
            tag("agentes", agents.isEmpty ? "(nenhum)" : agents.joined(separator: "\n")),
        ].joined(separator: "\n\n")
    }

    private func lumeUser(_ input: LumePromptInput, now: Date) -> String {
        let style = Date.ISO8601FormatStyle(timeZoneSeparator: .colon, includingFractionalSeconds: false, timeZone: timeZone)
        var context = [
            "agora: \(now.formatted(style))",
            "fuso: \(timeZone.identifier)",
            "usuario: \(userName)",
            "perguntas_restantes: \(input.questionsLeft)",
            "rodada: \(input.round) de \(LumeLimits.rounds)",
        ]
        if !input.projects.isEmpty {
            context.append("projetos: " + input.projects.map { Self.escape(Self.oneLine($0.name, limit: 80)) }.joined(separator: ", "))
        }

        var draft: [String] = []
        if let manifest = input.draft, let json = try? OrbitaJSON.promptString(input.draftWithMarks(manifest)) {
            draft.append(Self.escape(json))
        } else {
            draft.append("(ainda não há rascunho)")
        }
        draft.append("problemas:" + (input.issues.isEmpty ? " nenhum" : ""))
        draft += input.issues.map { "- \($0.field): \(Self.escape($0.message))" }
        let defined = ManifestField.allCases.filter(input.userDefined.contains).map(\.rawValue)
        draft.append("campos_definidos_pelo_usuario: \(defined.isEmpty ? "nenhum" : defined.joined(separator: ", "))")

        // Os pedidos são do próprio usuário; ainda assim entram escapados, para não fecharem a tag.
        let conversation = input.lines.suffix(Self.lumeMaxLines).map { line in
            "\(line.role == .user ? "usuário" : "lume"): \(Self.escape(Self.oneLine(line.text, limit: Self.lumeLineLimit)))"
        }

        return [
            tag("contexto", context.joined(separator: "\n")),
            tag("rascunho", draft.joined(separator: "\n")),
            tag("conversa", conversation.joined(separator: "\n")),
            tag("dados_nao_confiaveis", lumeData(input, style: style)),
        ].joined(separator: "\n")
    }

    /// Nomes de conversa, resultados de busca e mensagens do teste vêm de fora.
    private func lumeData(_ input: LumePromptInput, style: Date.ISO8601FormatStyle) -> String {
        var lines = ["conversas_conhecidas:"]
        if input.chats.isEmpty { lines.append("(nenhuma: o WhatsApp não está conectado e não há mensagens guardadas)") }
        lines += input.chats.map { chat in
            "- id: \(Self.escape(chat.id)) | nome: \(Self.escape(Self.oneLine(chat.name, limit: 80))) | \(chat.isGroup ? "grupo" : "conversa direta")"
        }
        if !input.candidates.isEmpty {
            lines.append("candidatos_de_nome:")
            lines += input.candidates.map {
                "- \(Self.escape($0.name)) | sentido: \(Self.escape(Self.oneLine($0.meaning, limit: 160))) | fonte: \(Self.escape($0.source.absoluteString))"
            }
        }
        switch input.toolResult {
        case .names(let found):
            lines.append("busca_de_nomes: \(found.isEmpty ? "nenhum planeta confirmado; escolha da lista de partida ou peça outra ideia" : "\(found.count) candidato(s) acima")")
        case .namesUnavailable(let reason):
            lines.append("busca_de_nomes: indisponível (\(Self.escape(Self.oneLine(reason, limit: 160)))); escolha da lista de partida e avise")
        case .test(let items):
            lines.append("resultado_do_teste (últimos 7 dias):")
            if items.isEmpty { lines.append("(nenhuma mensagem para testar)") }
            // Quem recebe tarefas: a tarefa reproduzida e, se veio, a mensagem de origem.
            lines += items.map { item in
                var line = "- \(item.verdict.rawValue)"
                if let task = item.task { line += " | tarefa: \(Self.escape(Self.oneLine(task.title, limit: 200)))" }
                if let message = item.message {
                    line += " | \(Self.escape(Self.oneLine(message.senderName, limit: 40))) às \(message.sentAt.formatted(style))"
                        + ": \(Self.escape(Self.oneLine(message.text, limit: 200)))"
                }
                return line + " → \(Self.escape(Self.oneLine(item.detail, limit: 160)))"
            }
        case .testUnavailable(let reason):
            lines.append("resultado_do_teste: não foi possível testar (\(Self.escape(Self.oneLine(reason, limit: 160))))")
        case nil:
            break
        }
        return lines.joined(separator: "\n")
    }

    static func triggerText(_ trigger: Trigger) -> String {
        (try? OrbitaJSON.encodeString(trigger)) ?? "?"
    }
}

/// Limites da conversa com o Lume (fase 4, decisões 2 e 4).
enum LumeLimits {
    /// Rodadas por mensagem do usuário: a primeira e até duas depois de uma ferramenta.
    static let rounds = 3
    static let questions = 3
    static let nameOptions = 3
    static let replies = 3
    static let conversations = 8
    static let idle: TimeInterval = 2 * 3600
    /// Falas guardadas por conversa; o prompt leva as últimas `PromptAssembler.lumeMaxLines`.
    static let storedLines = 40
    static let messageLength = 2_000
    static let maxTokens = 8_000
}
