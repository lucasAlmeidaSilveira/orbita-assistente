import Foundation
import OrbitaCore

// Textos do modo Fluxo (fase 5, decisões 4, 5, 8, 9 e 15). Puros, para teste.

extension PayloadKind {
    /// "CARGA · O QUE VIAJA": os campos que um evento deste tipo leva.
    public var payloadFields: [String] {
        switch self {
        case .message: ["texto da mensagem", "remetente", "conversa"]
        case .task: ["título", "projeto sugerido", "prazo", "urgência", "código"]
        case .alert: ["título", "texto", "nível"]
        case .summary: ["título", "tópicos", "período"]
        case .codePrompt: ["o prompt", "as lacunas"]
        case .metric: ["nome", "valor", "unidade"]
        case .tick: ["hora"]
        }
    }

    /// Campo a mais, em cinza, depois dos fixos.
    public var payloadExtra: String? {
        self == .message ? "+ anexos" : nil
    }

    /// Frases prontas do menu de condição.
    public var conditionPresets: [String] {
        switch self {
        case .task: ["Só quando a urgência for URGENTE", "Só tarefas que exigem código", "Só tarefas com prazo"]
        case .alert: ["Só quando o nível for URGENTE"]
        case .message: ["Só mensagens que me mencionam"]
        case .metric, .summary, .codePrompt, .tick: []
        }
    }
}

extension ModelRef {
    /// Modelo em caixa alta para o cartão do Fluxo: "HAIKU", "SONNET".
    public var shortTag: String {
        guard provider == .anthropic else { return familyTag }
        return model.split(separator: "-").dropFirst().first.map { $0.uppercased() } ?? familyTag
    }
}

public enum FlowText {
    /// Linha de estado do cartão: "● EM ÓRBITA · HAIKU", "○ ECLIPSE · HAIKU", "◐ PEDE VOCÊ".
    public static func cardState(_ manifest: AgentManifest, status: AgentStatus) -> String {
        switch status {
        case .orbiting, .eclipse: "\(status.symbol) \(status.label) · \(manifest.model.shortTag)"
        case .waitingForYou, .failing, .budgetExceeded: "\(status.symbol) \(status.label)"
        }
    }

    /// Frase do cabeçalho do inspetor: "Cada tarefa de Draugr chega a Kepler." Sem artigo, porque o
    /// nome do planeta não diz o gênero. Linha que só leva dado diz quando ele é lido.
    public static func sentence(from origin: String, to destination: AgentManifest?, destinationName: String, kinds: Set<PayloadKind>) -> String {
        let list = TrajectoryRules.list(kinds)
        if let destination, !kinds.contains(where: { destination.trigger == .event($0) }) {
            return "\(destinationName) lê cada \(list) de \(origin) quando roda (\(destination.trigger.displayName.lowercasedFirst))."
        }
        return "Cada \(list) de \(origin) chega a \(destinationName)."
    }

    /// Rótulo do VoiceOver: "Trajetória de Draugr para Kepler, tarefa, 2 hoje, pausada".
    public static func spokenEdge(from origin: String, to destination: String, kinds: Set<PayloadKind>, count: Int?, isPaused: Bool) -> String {
        var parts = ["Trajetória de \(origin) para \(destination)", TrajectoryRules.list(kinds)]
        if let count { parts.append("\(count) hoje") }
        if isPaused { parts.append("pausada") }
        return parts.joined(separator: ", ")
    }

    /// Ligação fixa a uma saída: "Saída de Galileo para Tarefas, prompt, 3 hoje".
    public static func spokenOutput(from origin: String, to output: FlowOutput, kinds: Set<PayloadKind>, count: Int?) -> String {
        var parts = ["Saída de \(origin) para \(output.title)", TrajectoryRules.list(kinds)]
        if let count { parts.append("\(count) hoje") }
        return parts.joined(separator: ", ")
    }

    /// "3 esperando a entrega das 16:30".
    public static func pending(_ pending: PendingDelivery, timeZone: TimeZone = .current) -> String {
        let style = Date.FormatStyle(locale: Locale(identifier: "pt_BR"), timeZone: timeZone)
        let time = pending.deliverAt.formatted(style.hour(.twoDigits(amPM: .omitted)).minute(.twoDigits))
        return "\(pending.count) esperando a entrega das \(time)"
    }

    /// Balão do arraste: "Solte numa entrada para conectar" e o que o destino em foco aceita.
    public static func dropHint(destination: String?, accepts: Set<PayloadKind>) -> (title: String, detail: String?) {
        guard let destination else { return ("Solte numa entrada para conectar", nil) }
        let detail = accepts.isEmpty
            ? "\(destination) não recebe eventos por trajetória"
            : "\(destination) aceita: \(PayloadKind.allCases.filter(accepts.contains).map(\.singularName).joined(separator: ", "))"
        return ("Solte numa entrada para conectar", detail)
    }
}

extension String {
    /// "Sexta 18:00" vira "sexta 18:00" no meio de uma frase.
    var lowercasedFirst: String {
        prefix(1).lowercased() + dropFirst()
    }
}
