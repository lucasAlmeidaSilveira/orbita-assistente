import SwiftUI
import OrbitaCore

// Como os tipos do domínio aparecem na tela: nomes, cores e textos de estado.
// Todo estado tem texto além da cor.

extension Orbit {
    public var displayName: String {
        switch self {
        case .comunicacao: "Comunicação"
        case .projetos: "Projetos"
        case .maquina: "Máquina"
        }
    }

    public var color: Color {
        switch self {
        case .comunicacao: Tokens.Colors.orbitComunicacao
        case .projetos: Tokens.Colors.orbitProjetos
        case .maquina: Tokens.Colors.orbitMaquina
        }
    }

    /// Opacidade do traço do anel, do mais interno ao mais externo.
    public var ringOpacity: Double {
        switch self {
        case .comunicacao: Tokens.Opacity.ringComunicacao
        case .projetos: Tokens.Opacity.ringProjetos
        case .maquina: Tokens.Opacity.ringMaquina
        }
    }
}

extension Autonomy {
    public var displayName: String {
        switch self {
        case .observe: "Observar"
        case .suggest: "Sugerir"
        case .act: "Agir"
        }
    }
}

extension AgentStatus {
    /// Símbolo que acompanha o texto do estado.
    public var symbol: String {
        switch self {
        case .orbiting: "●"
        case .waitingForYou: "◐"
        case .eclipse: "○"
        case .failing: "✕"
        }
    }

    /// Texto do estado em caixa alta, como nos labels de HUD.
    public var label: String {
        switch self {
        case .orbiting: "EM ÓRBITA"
        case .waitingForYou: "PEDE VOCÊ"
        case .eclipse: "ECLIPSE"
        case .failing: "FALHANDO"
        }
    }

    /// Texto do estado para o VoiceOver.
    public var spokenLabel: String {
        switch self {
        case .orbiting: "em órbita"
        case .waitingForYou: "aguardando você"
        case .eclipse: "em eclipse, pausado"
        case .failing(let reason): "falhando: \(reason)"
        }
    }

    public func color(in orbit: Orbit) -> Color {
        switch self {
        case .orbiting: orbit.color
        case .waitingForYou: Tokens.Colors.attention
        case .eclipse: Tokens.Colors.textMuted
        case .failing: Tokens.Colors.danger
        }
    }
}

extension ModelRef {
    /// Nome curto para a tela: "Claude Sonnet".
    public var displayName: String {
        switch provider {
        case .anthropic:
            let family = model.split(separator: "-").dropFirst().first.map { $0.capitalized }
            return family.map { "Claude \($0)" } ?? "Claude"
        case .openai:
            return model.uppercased().hasPrefix("GPT") ? model.uppercased() : "OpenAI · \(model)"
        case .local:
            return "Local · \(model)"
        case .agentSDK:
            return "Agent SDK"
        }
    }

    /// Marca do provedor em caixa alta, para a linha de estado do planeta: "CLAUDE".
    public var familyTag: String {
        switch provider {
        case .anthropic: "CLAUDE"
        case .openai: "GPT"
        case .local: "LOCAL"
        case .agentSDK: "AGENT SDK"
        }
    }
}

extension PayloadKind {
    /// Nome do tipo como saída ("lua") de um agente.
    public var outputName: String {
        switch self {
        case .message: "Mensagens"
        case .task: "Tarefas"
        case .alert: "Alertas"
        case .metric: "Métricas"
        case .summary: "Resumos"
        case .codePrompt: "Prompts de código"
        case .tick: "Tiques"
        case .action: "Ações"
        }
    }

    /// Nome da saída no editor do planeta: "Tarefa", "Prompt de código".
    public var choiceName: String {
        switch self {
        case .message: "Mensagem"
        case .task: "Tarefa"
        case .alert: "Alerta"
        case .metric: "Métrica"
        case .summary: "Resumo"
        case .codePrompt: "Prompt de código"
        case .tick: "Tique"
        case .action: "Ação"
        }
    }
}

extension Permission {
    /// O que a permissão deixa o planeta fazer, no editor: "Ler mensagens".
    public var displayName: String {
        switch self {
        case .readMessages: "Ler mensagens"
        case .readSystemMetrics: "Ler métricas do sistema"
        case .readRepository: "Ler o repositório"
        case .createTasks: "Criar tarefas"
        case .createNotes: "Criar notas"
        case .notify: "Notificar"
        case .createCodePrompt: "Escrever prompt de código"
        case .editSystem: "Editar o sistema"
        case .useWeb: "Pesquisar na web"
        case .readFiles: "Ler arquivos"
        case .writeFiles: "Criar e editar arquivos"
        case .runCommands: "Rodar comandos"
        }
    }
}

extension Trigger {
    /// Descrição curta do gatilho: "Nova mensagem", "Sexta 18:00", "A cada 1 min".
    public var displayName: String {
        switch self {
        case .event(let kind):
            switch kind {
            case .message: return "Nova mensagem"
            case .task: return "Nova tarefa"
            case .alert: return "Novo alerta"
            case .metric: return "Nova métrica"
            case .summary: return "Novo resumo"
            case .codePrompt: return "Novo prompt"
            case .tick: return "Tique"
            case .action: return "Ação"
            }
        case .schedule(let cron):
            return Self.describe(cron: cron)
        case .continuous(let seconds):
            if seconds % 3600 == 0 { return "A cada \(seconds / 3600) h" }
            if seconds % 60 == 0 { return "A cada \(seconds / 60) min" }
            return "A cada \(seconds) s"
        case .manual:
            return "Manual"
        }
    }

    /// Lê os crons mais comuns ("0 18 * * 5" vira "Sexta 18:00"); o resto aparece como está.
    static func describe(cron: String) -> String {
        let fields = cron.split(separator: " ").map(String.init)
        guard fields.count == 5, let minute = Int(fields[0]), let hour = Int(fields[1]),
              fields[2] == "*", fields[3] == "*"
        else { return "Cron \(cron)" }
        let time = String(format: "%02d:%02d", hour, minute)
        if fields[4] == "*" { return "Todo dia \(time)" }
        let weekdays = ["Domingo", "Segunda", "Terça", "Quarta", "Quinta", "Sexta", "Sábado", "Domingo"]
        guard let weekday = Int(fields[4]), weekdays.indices.contains(weekday) else { return "Cron \(cron)" }
        return "\(weekdays[weekday]) \(time)"
    }
}

extension AgentManifest {
    /// Linha de estado do planeta no grafo: "● ESCUTA WHATSAPP · CLAUDE", "○ RESUMO DA ANA · ECLIPSE".
    public func stateLine(_ status: AgentStatus) -> String {
        let detail: String = switch status {
        case .orbiting: model.familyTag
        default: status.label
        }
        return "\(status.symbol) \(role.uppercased()) · \(detail)"
    }

    /// Rótulo completo do VoiceOver: "Proxima, escuta WhatsApp, em órbita"; recém-lançado,
    /// "…, em órbita, novo".
    public func spokenLabel(_ status: AgentStatus, isSelected: Bool = false, isNew: Bool = false) -> String {
        let role = role.prefix(1).lowercased() + role.dropFirst()
        return "\(planet), \(role), \(status.spokenLabel)" + (isNew ? ", novo" : "") + (isSelected ? ", selecionado" : "")
    }
}

extension SourceID {
    public var displayName: String {
        switch self {
        case .whatsapp: "WhatsApp"
        case .system: "Sistema"
        case .claudeCode: "Claude Code"
        default: rawValue.capitalized
        }
    }
}

extension Filter {
    /// Texto da pílula em "Escutando". Os nomes dos contatos chegam com o conector do WhatsApp;
    /// até lá a pílula mostra o fim do número.
    public var chipTitle: String {
        switch self {
        case .chat(let contact):
            contact.hasSuffix("@g.us") ? "Grupo · \(Self.short(contact))" : "Conversa · \(Self.short(contact))"
        case .groupSenders(let group, let senders):
            "Grupo · \(Self.short(group)) · \(senders.count) pessoas"
        case .never(let contact):
            "Nunca ler · \(Self.short(contact))"
        case .keyword(let keyword):
            "“\(keyword)”"
        }
    }

    private static func short(_ contact: ContactID) -> String {
        let number = contact.split(separator: "@").first.map(String.init) ?? contact
        return "…" + number.suffix(4)
    }
}

extension Verdict {
    /// Como a decisão aparece em "Raciocínio recente".
    public var title: String {
        switch self {
        case .task: "Tarefa criada"
        case .ignored: "Ignorada"
        case .alert: "Alerta"
        case .summary: "Resumo"
        case .metric: "Métrica"
        case .needsApproval: "Pede você"
        case .reclassified: "Reclassificada"
        case .promptGenerated: "Prompt gerado"
        case .failed: "Falhou"
        case .acted: "Agiu"
        }
    }
}

extension ProviderID {
    /// Aviso no menu de modelo quando falta a chave: "Falta a chave da Anthropic". O local não usa chave.
    public var missingKeyText: String? {
        switch self {
        case .anthropic, .agentSDK: "Falta a chave da Anthropic"
        case .openai: "Falta a chave da OpenAI"
        case .local: nil
        }
    }

    /// Nome do provedor na tela Modelos.
    public var screenName: String {
        switch self {
        case .anthropic: "Anthropic · Claude"
        case .openai: "OpenAI"
        case .local: "Local · Ollama"
        case .agentSDK: "Claude Agent SDK"
        }
    }
}
