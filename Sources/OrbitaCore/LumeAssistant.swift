import Foundation

// MARK: Conversa com o Lume (o painel do Lume)

/// Uma mudança que o Lume propõe na conversa. Ela só roda quando você clica em Confirmar no
/// cartão (`RuntimeRequest.lumeConfirm`): o modelo propõe, o código confere e executa pelo mesmo
/// caminho das telas.
///
/// É plana de propósito, como o turno do Lançar: cada ação usa só alguns campos, e o que não se
/// aplica vem vazio ("", 0, false). O que cada tipo lê está em `CONTRACTS.md`, seção 2.
public struct LumeAction: Codable, Sendable, Hashable {
    public enum Kind: String, Codable, Sendable, CaseIterable, Hashable {
        // Agentes
        case pauseAgent, resumeAgent, editAgent, deleteAgent
        /// Roda agora um planeta com ferramentas, com um pedido (`text`).
        case runAgent
        // Ligações
        case connect, disconnect, pauseConnection, resumeConnection
        // Pedidos em "Aguardando você"
        case approve, decline
        // Tarefas
        case completeTask, reopenTask, renameTask, moveTask, regeneratePrompt, openInClaudeCode
        // Projetos
        case createProject, renameProject, deleteProject
        // Ajustes
        case setLumeModel, setRetention, setTranscription, disconnectWhatsApp
        /// Abre uma tela do app. Não muda nada: é o caminho para o que o Lume não faz.
        case open
    }

    public var kind: Kind
    /// O agente (ou, numa ligação, quem emite: um agente ou uma fonte como "whatsapp").
    public var agent: String
    /// O outro lado: o agente de destino, a tarefa, o projeto, o pedido ou a tela de `open`.
    public var target: String
    /// O tipo que a ligação leva (`connect`).
    public var carries: String
    /// Título, nome, id de projeto ou de modelo.
    public var text: String
    /// Dias de retenção.
    public var number: Int
    /// Ligar ou desligar (`setTranscription`).
    public var flag: Bool

    public init(
        kind: Kind, agent: String = "", target: String = "", carries: String = "", text: String = "",
        number: Int = 0, flag: Bool = false
    ) {
        self.kind = kind
        self.agent = agent
        self.target = target
        self.carries = carries
        self.text = text
        self.number = number
        self.flag = flag
    }
}

/// As telas que `open` abre.
public enum LumeDestination: Codable, Sendable, Hashable {
    case sistema, aguardando, fontes, modelos
    /// Tarefas; com uma tarefa, já aberta nela.
    case tarefas(TaskItem.ID?)
    /// O log de decisões; com um agente, já filtrado nele.
    case log(AgentID?)
    /// A configuração de um agente.
    case config(AgentID)
}

/// A ação como o app mostra: o texto é escrito em código, nunca pelo modelo.
public struct LumeActionCard: Codable, Sendable, Hashable, Identifiable {
    public enum State: String, Codable, Sendable, Hashable {
        /// Espera o seu clique.
        case pending
        case done
        case declined
        /// Não deu para fazer: o pedido do Lume não valia ou o Helper recusou. `error` diz o motivo.
        case failed
    }

    public let id: UUID
    public let kind: LumeAction.Kind
    /// "Pausar Kepler".
    public let title: String
    /// O que acontece, em uma frase ("Ele termina o que está fazendo e fica em eclipse.").
    public let detail: String
    /// Excluir, desconectar: o botão fica na cor de perigo.
    public let isDestructive: Bool
    /// Só em `open`.
    public let destination: LumeDestination?
    public var state: State
    public var error: String?

    public init(
        id: UUID = UUID(), kind: LumeAction.Kind, title: String, detail: String, isDestructive: Bool = false,
        destination: LumeDestination? = nil, state: State = .pending, error: String? = nil
    ) {
        self.id = id
        self.kind = kind
        self.title = title
        self.detail = detail
        self.isDestructive = isDestructive
        self.destination = destination
        self.state = state
        self.error = error
    }
}

/// O que o Lume devolve a cada rodada na conversa do painel do Lume. A parte de criar agente é a
/// mesma do Lançar (`LumeTurn`); a mais, a leitura pedida e as ações propostas.
public struct LumeAssistantTurn: Codable, Sendable, Hashable {
    public var text: String
    /// Uma leitura por rodada; o resultado volta na rodada seguinte.
    public var read: Read
    /// As mudanças propostas. Só as da última rodada viram cartão.
    public var actions: [LumeAction]
    /// O rascunho do agente novo ou, com uma ação `editAgent`, o manifesto editado daquele agente.
    public var draft: AgentManifestDraft?
    public var connections: [LumeTurn.Connection]
    public var replies: [String]
    public var nameOptions: [PlanetNameCandidate]
    public var tool: LumeTurn.Tool
    public var idea: String?

    public struct Read: Codable, Sendable, Hashable {
        public enum Kind: String, Codable, Sendable, Hashable {
            case none
            /// O manifesto inteiro de um agente.
            case agent
            /// Decisões dos últimos dias, de um agente ou de todos.
            case decisions
            /// Tarefas, com busca por texto.
            case tasks
            /// O que passou hoje por cada ligação e o que cada agente publicou.
            case activity
        }

        public var kind: Kind
        public var agent: String
        public var search: String
        public var days: Int

        public init(kind: Kind = .none, agent: String = "", search: String = "", days: Int = 0) {
            self.kind = kind
            self.agent = agent
            self.search = search
            self.days = days
        }

        public static let none = Read()
    }

    public init(
        text: String, read: Read = .none, actions: [LumeAction] = [], draft: AgentManifestDraft? = nil,
        connections: [LumeTurn.Connection] = [], replies: [String] = [], nameOptions: [PlanetNameCandidate] = [],
        tool: LumeTurn.Tool = .none, idea: String? = nil
    ) {
        self.text = text
        self.read = read
        self.actions = actions
        self.draft = draft
        self.connections = connections
        self.replies = replies
        self.nameOptions = nameOptions
        self.tool = tool
        self.idea = idea
    }

    /// O rascunho é de uma edição, não de um agente novo.
    public var editsAgent: Bool {
        actions.contains { $0.kind == .editAgent }
    }

    /// A parte de criar agente, no formato do Lançar: o rascunho de uma edição não entra.
    public var creation: LumeTurn {
        LumeTurn(
            text: text, draft: editsAgent ? nil : draft, connections: editsAgent ? [] : connections, replies: replies,
            nameOptions: nameOptions, tool: tool, idea: idea
        )
    }
}

extension ModelCatalog {
    /// O modelo da conversa no painel do Lume quando você não escolheu outro em Modelos.
    public static let lumeConversation = ModelRef(provider: .anthropic, model: "claude-sonnet-5-5")
}
