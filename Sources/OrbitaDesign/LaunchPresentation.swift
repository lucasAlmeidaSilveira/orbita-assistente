import Foundation
import OrbitaCore

/// Os textos do Lançar tirados do manifesto, sem modelo (fase 4, decisões 10 e 21).
public struct LaunchPresentation: Sendable {
    /// Conversas que o Lume conhece, para mostrar "Grupo Produção" em vez do número.
    public var chats: [ChatSummary]
    /// Agentes que existem, para "→ Kepler" nas conexões.
    public var agents: [AgentManifest]

    public init(chats: [ChatSummary] = [], agents: [AgentManifest] = []) {
        self.chats = chats
        self.agents = agents
    }

    public static let denied = ["Enviar mensagens ou ler outras conversas"]

    // MARK: Linhas do manifesto

    public func value(of field: ManifestField, in manifest: AgentManifest, connections: [Trajectory] = []) -> String {
        switch field {
        case .name: manifest.planet
        case .role: manifest.role
        case .orbit: manifest.orbit.displayName
        case .source: sourceText(manifest)
        case .trigger: manifest.trigger == .event(.message) ? "Cada nova mensagem" : manifest.trigger.displayName
        case .filter: filterText(manifest)
        case .model: manifest.model.displayName
        case .output: outputText(manifest, connections: connections)
        case .autonomy: Self.autonomyText(manifest.autonomy)
        }
    }

    /// A fonte ainda não diz quais conversas ("WhatsApp · ?").
    public func isPending(_ field: ManifestField, in manifest: AgentManifest) -> Bool {
        field == .source && manifest.sources.contains { $0.source == .whatsapp } && listened(manifest).isEmpty
    }

    /// O estado da linha: problema, pergunta aberta, deduzindo, deduzido ou definido.
    public static func state(
        of field: ManifestField, hasDraft: Bool, isThinking: Bool, inferred: Set<ManifestField>,
        asking: Set<ManifestField>, userDefined: Set<ManifestField>, issues: [ManifestIssue]
    ) -> ManifestFieldRow.State {
        if let issue = issues.first(where: { Self.field(forIssue: $0.field) == field }) { return .problem(issue.message) }
        if asking.contains(field) { return .answer }
        if !hasDraft { return isThinking ? .inferring : .answer }
        if inferred.contains(field), !userDefined.contains(field) { return .inferred }
        return .defined
    }

    /// O valor de um campo que espera sua resposta: o que já se sabe e "?" no lugar do resto
    /// ("Sensibilidade · ?", "Notificação · ?").
    public static func asked(_ field: ManifestField, _ value: String) -> String {
        if value.hasSuffix("?") { return value }
        if field == .filter { return "Sensibilidade · ?" }
        return value.isEmpty ? "?" : "\(value) · ?"
    }

    /// A linha do painel a que cada campo do validador pertence.
    public static func field(forIssue name: String) -> ManifestField? {
        switch name {
        case "planet", "planetMeaning", "planetSource", "id": .name
        case "role", "summary": .role
        case "orbit": .orbit
        case "sources": .source
        case "trigger": .trigger
        case "filters", "rules", "sensitivity": .filter
        case "model": .model
        case "outputs", "permissions": .output
        case "autonomy": .autonomy
        default: nil
        }
    }

    public static func autonomyText(_ autonomy: Autonomy) -> String {
        switch autonomy {
        case .observe: "Observar (só leitura)"
        case .suggest: "Sugerir (você confirma)"
        case .act: "Agir (sozinho)"
        }
    }

    // MARK: Permissões

    /// O que o agente pode fazer, em frases ("Ler mensagens do grupo Produção").
    public func allowed(_ manifest: AgentManifest) -> [String] {
        var lines: [String] = []
        if manifest.permissions.contains(.readMessages) {
            let chats = listened(manifest).map(readPhrase)
            lines.append(chats.isEmpty ? "Ler mensagens das conversas escolhidas" : "Ler mensagens " + Self.list(chats))
        }
        if manifest.permissions.contains(.readSystemMetrics) { lines.append("Ler métricas do Mac") }
        if manifest.permissions.contains(.readRepository) { lines.append("Ler o repositório do projeto") }
        let creates: [(Permission, String)] = [
            (.createTasks, "tarefas"), (.notify, "notificações"), (.createNotes, "notas"), (.createCodePrompt, "prompts de código"),
        ]
        let made = creates.filter { manifest.permissions.contains($0.0) }.map(\.1)
        if !made.isEmpty { lines.append("Criar " + Self.list(made)) }
        return lines
    }

    /// "Como ele trabalha" para os formatos que herdam comportamento do runtime (fase 3).
    public static func howItWorks(_ manifest: AgentManifest) -> String? {
        if manifest.trigger == .event(.task), manifest.outputs.contains(.task) {
            return "Organiza tarefas: recebe as abertas com projeto, decide o projeto em definitivo e só move ou junta tarefas com sua confirmação."
        }
        if manifest.outputs.contains(.codePrompt) {
            return "Escreve prompts: recebe a tarefa, o repositório e a conversa de origem, e deixa lacunas para você responder."
        }
        return nil
    }

    // MARK: Teste

    /// A "interface gerada" (decisão 17): `.stack([.list(…)])` com o título "Draugr · Grupo Produção ·
    /// TESTE · 7 DIAS" e uma linha por mensagem reproduzida.
    public func testWidget(_ manifest: AgentManifest, items: [PreviewItem], days: Int, timeZone: TimeZone = .current) -> WidgetSpec {
        .stack([.list(title: "\(testTitle(manifest)) · TESTE · \(days) DIAS", items: testItems(items, timeZone: timeZone))])
    }

    /// Cada linha: o texto citado, "Thiago · ter 15:12 · virou aviso" e a etiqueta (URGENTE, TAREFA…).
    /// Para quem recebe tarefas, o título da tarefa; quem e quando vêm da mensagem de origem, se ela veio.
    public func testItems(_ items: [PreviewItem], timeZone: TimeZone = .current) -> [ListItem] {
        items.map { item in
            let outcome: String = switch item.verdict {
            case .task: "virou tarefa"
            case .alert: "virou aviso"
            case .ignored, .failed: Self.lowerFirst(item.detail)
            default: item.detail
            }
            var meta: [String] = []
            if let message = item.message {
                meta += [message.senderName, Self.moment(message.sentAt, timeZone: timeZone)]
            } else if let hint = item.task?.projectHint {
                meta.append(hint)
            }
            meta.append(outcome)
            let quoted = item.task?.title ?? item.message?.text ?? ""
            return ListItem(
                title: "“\(quoted)”", detail: meta.filter { !$0.isEmpty }.joined(separator: " · "),
                tag: item.verdict.tagStyle(urgency: item.urgency).title
            )
        }
    }

    /// "Draugr · Grupo Produção".
    public func testTitle(_ manifest: AgentManifest) -> String {
        if manifest.trigger == .event(.task) { return "\(manifest.planet) · Tarefas dos agentes" }
        let chats = listened(manifest).map(chatTitle)
        return ([manifest.planet] + chats.prefix(2)).joined(separator: " · ")
    }

    public func emptyTestText(_ manifest: AgentManifest, days: Int) -> String {
        if manifest.trigger == .event(.task) {
            return "Nenhuma tarefa publicada pelos agentes nos últimos \(days) dias: o teste conta como feito."
        }
        guard manifest.trigger == .event(.message) else {
            return "Este gatilho não tem mensagens para reproduzir: o teste conta como feito."
        }
        let chats = listened(manifest).map(chatTitle)
        return "Nenhuma mensagem nos últimos \(days) dias em \(chats.isEmpty ? "conversas escutadas" : Self.list(chats))."
    }

    // MARK: Apoio

    /// Conversas escutadas, sem as de "Nunca ler".
    func listened(_ manifest: AgentManifest) -> [ContactID] {
        var seen: [ContactID] = []
        for filter in manifest.filters {
            switch filter {
            case .chat(let id), .groupSenders(let id, _):
                if !seen.contains(id) { seen.append(id) }
            case .never, .keyword:
                break
            }
        }
        return seen
    }

    /// O aviso depois do lançamento: "escutando Grupo Produção". `nil` para quem não escuta conversa.
    public func launchedDetail(_ manifest: AgentManifest) -> String {
        let chats = listened(manifest).map(chatTitle)
        return chats.isEmpty ? "entrou em órbita" : "entrou em órbita · escutando \(chats.joined(separator: ", "))"
    }

    /// "Grupo Produção", "Ana" ou, sem nome conhecido, o fim do número.
    public func chatTitle(_ id: ContactID) -> String {
        guard let chat = chats.first(where: { $0.id == id }) else { return Filter.chat(id).chipTitle }
        return chat.isGroup && !Self.namesItself(chat) ? "Grupo \(chat.name)" : chat.name
    }

    private func readPhrase(_ id: ContactID) -> String {
        guard let chat = chats.first(where: { $0.id == id }) else { return "de \(Filter.chat(id).chipTitle)" }
        guard chat.isGroup else { return "de \(chat.name)" }
        return Self.namesItself(chat) ? "do \(chat.name)" : "do grupo \(chat.name)"
    }

    /// Grupo que já se chama "Grupo …": sem repetir a palavra.
    private static func namesItself(_ chat: ChatSummary) -> Bool {
        chat.name.foldedForMatching.hasPrefix("grupo ")
    }

    private func sourceText(_ manifest: AgentManifest) -> String {
        let sources = manifest.sources.map(\.source.displayName)
        let head = sources.isEmpty ? "Nenhuma fonte" : sources.joined(separator: ", ")
        guard manifest.sources.contains(where: { $0.source == .whatsapp }) else { return head }
        let chats = listened(manifest).map(chatTitle)
        return "\(head) · \(chats.isEmpty ? "?" : chats.joined(separator: ", "))"
    }

    private func filterText(_ manifest: AgentManifest) -> String {
        let keywords = manifest.filters.compactMap { filter -> String? in
            if case .keyword(let word) = filter { return "“\(word)”" }
            return nil
        }
        return (["Sensibilidade · \(manifest.sensitivity.displayName)"] + keywords).joined(separator: " · ")
    }

    private func outputText(_ manifest: AgentManifest, connections: [Trajectory]) -> String {
        let order: [PayloadKind] = [.alert, .task, .summary, .metric, .codePrompt]
        let names = order.filter(manifest.outputs.contains).map(Self.outputWord)
        var text = names.isEmpty ? "Nenhuma" : (names.first.map { $0.prefix(1).uppercased() + $0.dropFirst() } ?? "")
            + names.dropFirst().map { " + \($0)" }.joined()
        let targets = connections.filter { $0.from == .agent(manifest.id) }
            .compactMap { trajectory in agents.first { $0.id == trajectory.to }?.planet }
        if !targets.isEmpty { text += " → " + targets.joined(separator: ", ") }
        return text
    }

    private static func outputWord(_ kind: PayloadKind) -> String {
        switch kind {
        case .alert: "notificação"
        case .task: "tarefa"
        case .summary: "resumo"
        case .metric: "métrica"
        case .codePrompt: "prompt de código"
        case .action: "ação"
        case .message, .tick: kind.rawValue
        }
    }

    /// "a, b e c".
    static func list(_ items: [String]) -> String {
        guard items.count > 1, let last = items.last else { return items.first ?? "" }
        return items.dropLast().joined(separator: ", ") + " e " + last
    }

    private static func lowerFirst(_ text: String) -> String {
        guard let first = text.first else { return text }
        return first.lowercased() + text.dropFirst()
    }

    /// "ter 15:12".
    static func moment(_ date: Date, timeZone: TimeZone) -> String {
        var style = Date.FormatStyle(locale: Locale(identifier: "pt_BR"), timeZone: timeZone)
        style = style.weekday(.abbreviated).hour(.twoDigits(amPM: .omitted)).minute(.twoDigits)
        return date.formatted(style).replacingOccurrences(of: ".", with: "").replacingOccurrences(of: ",", with: "")
    }
}
