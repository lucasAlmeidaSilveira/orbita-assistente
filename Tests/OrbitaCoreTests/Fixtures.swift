import Foundation
@testable import OrbitaCore

enum Fixtures {
    /// Raiz do repositório, a partir deste arquivo de teste.
    static let repositoryRoot = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()

    static let date = Date(timeIntervalSince1970: 1_796_212_800) // 2026-12-02T12:00:00Z

    static func manifest(
        id: String = "proxima",
        planet: String = "Proxima",
        trigger: Trigger = .event(.message),
        sources: [SourceRef] = [SourceRef(source: .whatsapp)],
        filters: [Filter] = [.chat("5511900000001@s.whatsapp.net")],
        permissions: Set<Permission> = [.readMessages, .createTasks],
        outputs: Set<PayloadKind> = [.task]
    ) -> AgentManifest {
        AgentManifest(
            id: AgentID(id), planet: planet, planetMeaning: "Sempre perto das suas conversas",
            role: "Escuta WhatsApp", summary: "Lê mensagens e cria tarefas.",
            orbit: .comunicacao, trigger: trigger, sources: sources, filters: filters,
            rules: [Rule(kind: .create, text: "Crie tarefa quando houver um pedido.")],
            model: ModelRef(provider: .anthropic, model: "claude-sonnet-5-5"),
            autonomy: .suggest, permissions: permissions, outputs: outputs,
            isEnabled: true, createdAt: date, updatedAt: date
        )
    }

    static func message(text: String = "Consegue me mandar o orçamento até amanhã?") -> IncomingMessage {
        IncomingMessage(
            id: "MSG1", chat: "5511900000001@s.whatsapp.net", chatName: "Ana", isGroup: false,
            sender: "5511900000001@s.whatsapp.net", senderName: "Ana", text: text, sentAt: date
        )
    }
}
