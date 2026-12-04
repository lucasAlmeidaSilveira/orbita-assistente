import Foundation

/// As condições prontas do menu Condição do inspetor da trajetória. O texto é o que fica gravado
/// na trajetória; por ser
/// frase conhecida, o runtime confere o campo em código em vez de perguntar ao modelo.
/// Condição escrita à mão continua sendo avaliada pelo agente de destino.
public enum ConditionPreset: String, CaseIterable, Sendable {
    case urgentTask = "Só quando a urgência for URGENTE"
    case codeTask = "Só tarefas que exigem código"
    case datedTask = "Só tarefas com prazo"
    case urgentAlert = "Só quando o nível for URGENTE"
    case mention = "Só mensagens que me mencionam"
    case above70 = "Só quando passar de 70%"
    case above90 = "Só quando passar de 90%"

    /// O tipo de evento que a frase olha.
    public var kind: PayloadKind {
        switch self {
        case .urgentTask, .codeTask, .datedTask: .task
        case .urgentAlert: .alert
        case .mention: .message
        case .above70, .above90: .metric
        }
    }

    /// O limiar das frases de métrica, em %: 70 ou 90. `nil` nas outras.
    public var threshold: Double? {
        switch self {
        case .above70: PlanLimit.Severity.elevatedThreshold
        case .above90: PlanLimit.Severity.criticalThreshold
        default: nil
        }
    }

    /// A leitura cruzou o limiar subindo: a anterior do mesmo limite estava abaixo, e esta está no
    /// limiar ou acima. Sem leitura anterior não há cruzamento: a primeira só serve de base. É o que
    /// a fonte Claude Code confere na entrega, porque publica a cada leitura (fase 7).
    public func crossed(from previous: Double?, to value: Double) -> Bool {
        guard let threshold, let previous else { return false }
        return previous < threshold && value >= threshold
    }

    /// As frases oferecidas para uma trajetória que leva este tipo.
    public static func presets(for kind: PayloadKind) -> [ConditionPreset] {
        allCases.filter { $0.kind == kind }
    }

    /// A frase pronta com este texto, sem contar maiúsculas, acentos e espaços nas pontas.
    public init?(text: String) {
        let folded = text.trimmingCharacters(in: .whitespacesAndNewlines).foldedForMatching
        guard let match = Self.allCases.first(where: { $0.rawValue.foldedForMatching == folded }) else { return nil }
        self = match
    }

    /// Se a condição vale para o evento. `nil` quando o evento não é do tipo que a frase olha:
    /// aí o código não tem o que conferir, e quem avalia é o modelo. As de métrica olham o nível da
    /// leitura; o cruzamento, a fonte Claude Code confere antes, na entrega (`crossed(from:to:)`).
    public func holds(for payload: EventPayload) -> Bool? {
        switch (self, payload) {
        case (.urgentTask, .task(let task)): task.urgency == .urgent
        case (.codeTask, .task(let task)): task.needsCode
        case (.datedTask, .task(let task)): task.due != nil
        case (.urgentAlert, .alert(let alert)): alert.level == .urgent
        case (.mention, .message(let message)): message.mentionsMe
        // Métrica que não é porcentagem: o código não sabe comparar, quem avalia é o modelo.
        case (.above70, .metric(let sample)), (.above90, .metric(let sample)):
            sample.unit == "%" ? sample.value >= threshold ?? 0 : nil
        default: nil
        }
    }

    /// Por que não vale, para o log: "tarefa sem prazo".
    public var unmet: String {
        switch self {
        case .urgentTask: "tarefa sem urgência URGENTE"
        case .codeTask: "tarefa que não exige código"
        case .datedTask: "tarefa sem prazo"
        case .urgentAlert: "alerta sem nível URGENTE"
        case .mention: "mensagem que não me menciona"
        case .above70: "leitura abaixo de 70%"
        case .above90: "leitura abaixo de 90%"
        }
    }
}

extension IncomingMessage {
    /// Tem algo para o modelo ler: alguma letra, número ou pontuação no texto, ou um anexo com
    /// nome de arquivo. Figurinha, emoji solto, mídia sem legenda e áudio sem transcrição não têm.
    public var hasReadableContent: Bool {
        if text.contains(where: { $0.isLetter || $0.isNumber || $0.isPunctuation }) { return true }
        return attachments.contains { !($0.fileName ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    }

    /// O que a mensagem sem conteúdo é, para o resumo do log: "Figurinha", "Áudio sem transcrição".
    public var emptyContentLabel: String {
        switch attachments.first?.type {
        case "sticker"?: "Figurinha"
        case "audio"?: "Áudio sem transcrição"
        case "image"?: "Imagem sem legenda"
        case "video"?: "Vídeo sem legenda"
        case "location"?: "Localização sem texto"
        case .some: "Anexo sem texto"
        case nil: text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "Mensagem sem texto" : "Só emoji"
        }
    }
}

extension Decision {
    /// Decidida pelo runtime, sem chamar o modelo: não gastou token nenhum. Não diz nada sobre o
    /// provedor estar no ar, então não tira o agente do estado "falhando".
    public var isFromCode: Bool {
        verdict != .failed && usage.inputTokens == 0 && usage.outputTokens == 0
    }
}
