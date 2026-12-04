import Foundation
import OrbitaCore

/// O que entra no prompt do Lume (`docs/AGENTS.md`, Lume). Montado pelo runtime a cada rodada.
struct LumePromptInput: Sendable {
    struct Line: Sendable, Hashable {
        let role: LumeMessage.Role
        let text: String
    }

    /// Resultado da ferramenta pedida na rodada anterior. As buscas voltam ao Lume; o teste no
    /// histórico é resumido pelo runtime (`LumeTestSummary`).
    enum ToolResult: Sendable, Hashable {
        case names([PlanetNameCandidate])
        case namesUnavailable(String)
        /// As conversas que `searchChats` achou, já sem as da lista "Nunca ler".
        case chats(query: String, [ChatSummary])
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
    /// As conversas mais recentes e as que `searchChats` achou nesta conversa.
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
            tag("modelos", models.isEmpty ? "(nenhum provedor com o acesso pronto: use anthropic e avise o usuário)" : models.joined(separator: "\n")),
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

        return [
            tag("contexto", context.joined(separator: "\n")),
            tag("rascunho", lumeDraftBlock(input)),
            tag("conversa", lumeConversationBlock(input)),
            tag("dados_nao_confiaveis", lumeData(input)),
        ].joined(separator: "\n")
    }

    /// O rascunho no formato do Lume, os problemas e os campos que o usuário corrigiu à mão.
    func lumeDraftBlock(_ input: LumePromptInput) -> String {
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
        return draft.joined(separator: "\n")
    }

    /// As últimas falas. Os pedidos são do próprio usuário; ainda assim entram escapados, para não
    /// fecharem a tag.
    func lumeConversationBlock(_ input: LumePromptInput) -> String {
        input.lines.suffix(Self.lumeMaxLines).map { line in
            "\(line.role == .user ? "usuário" : "lume"): \(Self.escape(Self.oneLine(line.text, limit: Self.lumeLineLimit)))"
        }.joined(separator: "\n")
    }

    /// Nomes de conversa e resultados de busca vêm de fora.
    func lumeData(_ input: LumePromptInput) -> String {
        var lines = ["conversas_conhecidas:"]
        if input.chats.isEmpty { lines.append("(nenhuma: o WhatsApp não está conectado e não há mensagens guardadas)") }
        lines += input.chats.map(Self.chatLine)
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
        case .chats(let query, let found):
            let asked = Self.escape(Self.oneLine(query, limit: 80))
            if found.isEmpty {
                lines.append("busca_de_conversas \"\(asked)\": nenhuma conversa com esse nome; diga isso e peça o nome como está salvo no telefone ou o número")
            } else {
                lines.append("busca_de_conversas \"\(asked)\": \(found.count) encontrada(s)")
                lines += found.map(Self.chatLine)
            }
        case nil:
            break
        }
        return lines.joined(separator: "\n")
    }

    static func chatLine(_ chat: ChatSummary) -> String {
        "- id: \(escape(chat.id)) | nome: \(escape(oneLine(chat.name, limit: 80))) | \(chat.isGroup ? "grupo" : "conversa direta")"
    }

    static func triggerText(_ trigger: Trigger) -> String {
        (try? OrbitaJSON.encodeString(trigger)) ?? "?"
    }
}

/// Limites da conversa com o Lume (fase 4, decisões 2 e 4).
enum LumeLimits {
    /// Rodadas por mensagem do usuário: a primeira e mais uma depois de uma busca (de nomes ou de conversa).
    static let rounds = 2
    /// No painel do Lume: até 3 leituras (ou buscas) e a resposta.
    static let assistantRounds = 4
    /// Conversas que uma `searchChats` devolve ao Lume.
    static let chatResults = 10
    /// Conversas achadas que a conversa com o Lume guarda, para as rodadas e mensagens seguintes.
    static let foundChats = 20
    /// Ações propostas numa resposta.
    static let actions = 5
    /// Itens de uma leitura de decisões e de tarefas.
    static let readDecisions = 20
    static let readTasks = 30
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
