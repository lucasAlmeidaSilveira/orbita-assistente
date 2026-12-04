import Foundation
import OrbitaCore

/// O Lume da demonstração: a conversa do Draugr de `Lancar1/2.dc.html`, roteirizada.
/// Não chama modelo nenhum; serve às capturas, às prévias e aos testes do `LaunchModel`.
enum DemoLume {
    static let producao: ContactID = "120363000000000001@g.us"

    /// O que o Lume responde à mensagem número `turn` da conversa.
    static func replies(turn: Int, text: String, previous: AgentManifest?, agents: [AgentManifest]) -> [LumeMessage] {
        switch turn {
        case 0:
            let draft = draugr(answered: false)
            return [LumeMessage(
                role: .lume,
                text: "Entendi. Vou chamá-lo de Draugr, um planeta que orbita um pulsar, uma estrela que vive emitindo sinais. "
                    + "Ele será seu radar de urgências na órbita Comunicação: lê cada nova mensagem do grupo e só te chama quando for algo real. "
                    + "Preciso de três detalhes:",
                questions: [
                    OpenQuestion(field: "source", question: "Onde ele deve escutar?", options: ["Só o grupo Produção", "Produção + conversas diretas"]),
                    OpenQuestion(field: "output", question: "Como te avisar?", options: ["Notificação", "Notificação + tarefa", "Só tarefa"]),
                    OpenQuestion(field: "filter", question: "Qual a sensibilidade?", options: ["Só urgências claras", "Qualquer menção a atraso"]),
                ],
                manifestDraft: draft, inferredFields: ["name", "trigger", "model"]
            )]
        case 1:
            let draft = draugr(answered: true)
            let kepler = agents.first { $0.id == AgentID("kepler") }
            var replies = [LumeMessage(
                role: .lume,
                text: "Pronto. Escolhi o Claude Haiku: ele roda a cada mensagem, então precisa ser rápido e barato. "
                    + "Testei com as mensagens dos últimos 7 dias do grupo, e o resultado está ao lado: 2 avisos, 1 mensagem ignorada.",
                manifestDraft: draft, replies: ["Trocar modelo", "Ajustar o que é urgente"], testResult: testItems
            )]
            if let kepler {
                replies.append(LumeMessage(
                    role: .lume,
                    text: "Uma sugestão: o Kepler, seu organizador, já distribui tarefas por projeto. Quer que as tarefas do Draugr passem por ele?",
                    manifestDraft: draft,
                    connections: [Trajectory(from: .agent(draft.id), to: kepler.id, carries: [.task])]
                ))
            }
            return replies
        default:
            return [LumeMessage(
                role: .lume, text: "Anotei. Na demonstração o rascunho fica como está; com o Helper eu ajustaria o manifesto.",
                manifestDraft: previous
            )]
        }
    }

    static func draugr(answered: Bool) -> AgentManifest {
        AgentManifest(
            id: AgentID("draugr"), planet: "Draugr", planetMeaning: "Orbita um pulsar, uma estrela que vive emitindo sinais.",
            role: "Radar de urgências", summary: "Avisa na hora quando alguém do grupo Produção fala de atraso, problema ou urgência.",
            orbit: .comunicacao, trigger: .event(.message), sources: [SourceRef(source: .whatsapp)],
            filters: answered ? [.chat(producao)] : [],
            rules: [
                Rule(kind: .create, text: "Avise quando algo parou ou vai atrasar uma entrega", origin: .lume),
                Rule(kind: .ignore, text: "Atrasos pessoais e brincadeiras", origin: .lume),
            ],
            sensitivity: answered ? .conservative : .balanced,
            model: ModelRef(provider: .anthropic, model: "claude-haiku-5-5"), autonomy: .observe,
            permissions: answered ? [.readMessages, .notify, .createTasks] : [.readMessages, .notify],
            outputs: answered ? [.alert, .task] : [.alert], isEnabled: false,
            createdAt: Date(), updatedAt: Date()
        )
    }

    /// O cartão "TESTE · 7 DIAS" do design.
    static let testItems: [PreviewItem] = {
        let today = Calendar.current.startOfDay(for: Date())
        func message(_ id: String, _ name: String, _ text: String, daysAgo: Int, _ hour: Int, _ minute: Int) -> IncomingMessage {
            IncomingMessage(
                id: id, chat: producao, chatName: "Grupo Produção", isGroup: true, sender: "\(id)@s.whatsapp.net",
                senderName: name, text: text,
                sentAt: today.addingTimeInterval(Double(-daysAgo * 86_400 + hour * 3600 + minute * 60))
            )
        }
        return [
            PreviewItem(
                message: message("t1", "Thiago", "A impressora 2 parou de novo, vamos atrasar o lote.", daysAgo: 1, 15, 12),
                verdict: .alert, detail: "Impressora parada atrasa o lote", urgency: .urgent
            ),
            PreviewItem(
                message: message("t2", "Ana", "Cliente cobrando o pedido 1043.", daysAgo: 5, 10, 40),
                verdict: .alert, detail: "Cliente cobrando pedido", urgency: .attention
            ),
            PreviewItem(
                message: message("t3", "Bruno", "Atrasei 5 min pro almoço kkk", daysAgo: 4, 12, 5),
                verdict: .ignored, detail: "Não é urgência"
            ),
        ]
    }()
}

// MARK: Conversa no painel do Lume

extension DemoLume {
    /// O que o Lume responde na conversa do painel do Lume, sem modelo: criar agente segue o roteiro
    /// do Lançar; pausar, retomar e excluir viram cartão; o resto é um resumo do sistema.
    enum AssistantReply {
        /// Segue o roteiro de criar agente.
        case create
        case message(LumeMessage)
    }

    static func assistant(text: String, agents: [AgentManifest], approvals: Int, tasks: Int) -> AssistantReply {
        let folded = text.foldedForMatching
        if ["crie", "criar", "agente novo", "novo agente", "quero um agente", "radar"].contains(where: folded.contains) {
            return .create
        }
        let named = agents.first { folded.contains($0.planet.foldedForMatching) }
        if folded.contains("paus"), let agent = named ?? agents.first(where: \.isEnabled) {
            return .message(LumeMessage(
                role: .lume, text: "Proponho pausar o \(agent.planet). Ele termina o que está fazendo e fica em eclipse.",
                replies: ["E quando eu quiser retomar?"],
                actions: [LumeActionCard(
                    kind: .pauseAgent, title: "Pausar \(agent.planet)",
                    detail: "Termina o que está fazendo e fica em eclipse até você retomar."
                )]
            ))
        }
        if folded.contains("retom"), let agent = named ?? agents.first(where: { !$0.isEnabled }) {
            return .message(LumeMessage(
                role: .lume, text: "Proponho retomar o \(agent.planet).",
                actions: [LumeActionCard(kind: .resumeAgent, title: "Retomar \(agent.planet)", detail: "Volta a orbitar e a decidir.")]
            ))
        }
        if folded.contains("exclu") || folded.contains("apag"), let agent = named {
            return .message(LumeMessage(
                role: .lume, text: "Proponho excluir o \(agent.planet). Confira antes: não dá para desfazer.",
                actions: [LumeActionCard(
                    kind: .deleteAgent, title: "Excluir \(agent.planet)",
                    detail: "Sai do sistema com as ligações dele. O log de decisões fica. Não dá para desfazer.", isDestructive: true
                )]
            ))
        }
        if folded.contains("log") || folded.contains("corrig") {
            let agent = named
            return .message(LumeMessage(
                role: .lume, text: "Corrigir uma decisão se faz no log: lá você escolhe o que deveria ter acontecido.",
                actions: [LumeActionCard(
                    kind: .open, title: agent.map { "Abrir o log de \($0.planet)" } ?? "Abrir o log de decisões", detail: "",
                    destination: .log(agent?.id)
                )]
            ))
        }
        let orbiting = agents.filter(\.isEnabled).count
        let eclipse = agents.count - orbiting
        var summary = "Hoje: \(orbiting) em órbita"
        if eclipse > 0 { summary += ", \(eclipse) em eclipse" }
        summary += ". \(approvals == 1 ? "1 pedido espera" : "\(approvals) pedidos esperam") você e há \(tasks) tarefas abertas."
        return .message(LumeMessage(
            role: .lume, text: summary,
            replies: ["Pausar o Draugr", "Criar um agente", "Corrigir a última do Proxima"]
        ))
    }
}
