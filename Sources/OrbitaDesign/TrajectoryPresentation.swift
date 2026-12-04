import Foundation
import OrbitaCore

// Textos das ligações entre planetas no Sistema: o arraste de ligar e o inspetor da trajetória
// (fase 5, decisões 5, 8, 9 e 15). Puros, para teste.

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
        case .action: ["a pasta", "o arquivo ou o comando"]
        }
    }

    /// Campo a mais, em cinza, depois dos fixos.
    public var payloadExtra: String? {
        self == .message ? "+ anexos" : nil
    }

    /// Frases prontas do menu de condição.
    /// São as de `ConditionPreset`: o runtime confere essas em código, sem chamar o modelo.
    public var conditionPresets: [String] {
        ConditionPreset.presets(for: self).map(\.rawValue)
    }
}

public enum TrajectoryText {
    /// Frase do cabeçalho do inspetor: "Cada tarefa de Draugr chega a Kepler." Sem artigo, porque o
    /// nome do planeta não diz o gênero. Linha que só leva dado diz quando ele é lido.
    public static func sentence(from origin: String, to destination: AgentManifest?, destinationName: String, kinds: Set<PayloadKind>) -> String {
        let list = TrajectoryRules.list(kinds)
        if let destination, !kinds.contains(where: { destination.trigger == .event($0) }) {
            return "\(destinationName) lê cada \(list) de \(origin) quando roda (\(destination.trigger.displayName.lowercasedFirst))."
        }
        return "Cada \(list) de \(origin) chega a \(destinationName)."
    }

    /// Rótulo do VoiceOver de uma ligação no céu: "Trajetória de Draugr para Kepler, tarefa, pausada".
    public static func spokenEdge(from origin: String, to destination: String, kinds: Set<PayloadKind>, isPaused: Bool) -> String {
        var parts = ["Trajetória de \(origin) para \(destination)", TrajectoryRules.list(kinds)]
        if isPaused { parts.append("pausada") }
        return parts.joined(separator: ", ")
    }

    /// "3 esperando a entrega das 16:30".
    public static func pending(_ pending: PendingDelivery, timeZone: TimeZone = .current) -> String {
        let style = Date.FormatStyle(locale: Locale(identifier: "pt_BR"), timeZone: timeZone)
        let time = pending.deliverAt.formatted(style.hour(.twoDigits(amPM: .omitted)).minute(.twoDigits))
        return "\(pending.count) esperando a entrega das \(time)"
    }

    /// Balão do arraste: "Solte num planeta para ligar" e o que o planeta sob o cursor aceita.
    public static func dropHint(destination: String?, accepts: Set<PayloadKind>) -> (title: String, detail: String?) {
        let title = "Solte num planeta para ligar"
        guard let destination else { return (title, nil) }
        let detail = accepts.isEmpty
            ? "\(destination) não recebe eventos por trajetória"
            : "\(destination) aceita: \(PayloadKind.allCases.filter(accepts.contains).map(\.singularName).joined(separator: ", "))"
        return (title, detail)
    }
}

extension String {
    /// "Sexta 18:00" vira "sexta 18:00" no meio de uma frase.
    var lowercasedFirst: String {
        prefix(1).lowercased() + dropFirst()
    }
}
