import Foundation
import OrbitaCore
import OrbitaProviders

/// O prompt do planeta com ferramentas e o do chat de cada agente (`docs/AGENTS.md`).
extension PromptAssembler {
    /// O SYSTEM de sempre, mais como trabalhar com ferramentas e o que esta execução pode: as
    /// pastas (com a marca de escrita), os sites e o tempo. Tudo isso é texto do usuário ou do código.
    func toolSection(manifest: AgentManifest, access: ToolRunAccess) -> String {
        var lines: [String] = []
        lines.append("ferramentas: \(access.toolNames.joined(separator: ", "))")
        let folders = access.writeFolders.map { "- \(Self.escape($0)) (escrita)" } + access.readFolders.map { "- \(Self.escape($0)) (só leitura)" }
        lines.append(folders.isEmpty ? "pastas: nenhuma" : "pastas:\n" + folders.joined(separator: "\n"))
        lines.append(access.sites.isEmpty ? "sites: nenhum" : "sites: " + access.sites.map(Self.escape).joined(separator: ", "))
        lines.append("autonomia: \(manifest.autonomy.rawValue)")
        if let minutes = manifest.tools?.maxMinutes { lines.append("tempo: até \(minutes) min") }
        return [library.tools, tag("ferramentas", lines.joined(separator: "\n"))].joined(separator: "\n\n")
    }

    /// A execução de um planeta com ferramentas, fora do chat.
    func assembleTools(
        manifest: AgentManifest, event: OrbitEvent, context: PromptContext, access: ToolRunAccess, now: Date
    ) -> Prompt {
        Prompt(
            system: system(for: manifest, examples: context.examples) + "\n\n" + toolSection(manifest: manifest, access: access),
            systemSuffix: conditionSection(context.condition),
            user: user(for: event, context: context, now: now)
        )
    }

    /// Uma mensagem no chat: o SYSTEM do agente (com as ferramentas, se ele tem), mais como conversar;
    /// no USER, o histórico, o pedido e os dados.
    func assembleChat(
        manifest: AgentManifest, event: OrbitEvent, context: PromptContext, history: [AgentChatMessage],
        access: ToolRunAccess?, now: Date
    ) -> Prompt {
        var system = system(for: manifest, examples: context.examples)
        if let access { system += "\n\n" + toolSection(manifest: manifest, access: access) }
        system += "\n\n" + library.chat
        return Prompt(
            system: system,
            user: user(for: event, context: context, now: now, conversation: conversationLines(history, planet: manifest.planet))
        )
    }

    /// Quantas mensagens do histórico vão ao modelo, e quanto de cada uma.
    static let historyLimit = 20
    static let historyTextLimit = 1_000

    /// O histórico do chat, sem a mensagem de agora, uma fala por linha, escapado.
    func conversationLines(_ history: [AgentChatMessage], planet: String) -> String {
        history.suffix(Self.historyLimit).map { message in
            let who = switch message.role {
            case .user: "você"
            case .agent: planet
            case .system: "Órbita"
            }
            let text = Self.oneLine(message.text, limit: Self.historyTextLimit)
            return "\(who): \(Self.escape(text))"
        }.joined(separator: "\n")
    }
}
