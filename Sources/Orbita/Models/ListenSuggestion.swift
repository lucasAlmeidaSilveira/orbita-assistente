import CryptoKit
import Foundation
import OrbitaCore

/// "Lume sugere: escutar Fulano" (fase 6, decisão 13): alguém de um projeto que este agente não
/// escuta nem bloqueia e com quem você conversou nos últimos 7 dias. É calculada em código, sem modelo
/// e sem ler conversa não escutada: só entram a lista de conversas (nome e hora da última
/// mensagem), os projetos e os filtros do agente.
struct ListenSuggestion: Hashable, Identifiable {
    /// "Esta semana": os últimos 7 dias.
    static let window: TimeInterval = 7 * 86_400

    let contact: ContactID
    let name: String
    let project: String

    var id: ContactID { contact }

    /// O que vem depois de "Lume sugere:".
    /// "Vocês conversaram", e não "falou com você": a hora que a lista de conversas dá é a da
    /// última mensagem, que pode ter sido sua.
    var text: String { "\(name) está no projeto \(project) e vocês conversaram esta semana. Escutar também?" }

    /// O botão leva só o primeiro nome ("Escutar Carlos"); o VoiceOver ouve o nome inteiro.
    var shortName: String { name.split(separator: " ").first.map(String.init) ?? name }

    /// A sugestão do momento. Uma só: a de quem falou por último.
    static func pick(
        chats: [ChatSummary], projects: [Project], isListening: (ContactID) -> Bool, isBlocked: (ContactID) -> Bool,
        isDismissed: (ContactID) -> Bool, now: Date
    ) -> ListenSuggestion? {
        let recent = chats
            .compactMap { chat -> (chat: ChatSummary, last: Date)? in
                // Grupo não é "Fulano": quem escutar dentro dele se escolhe na linha do grupo.
                guard !chat.isGroup, let last = chat.lastMessageAt, now.timeIntervalSince(last) <= window else { return nil }
                return (chat, last)
            }
            .sorted { $0.last > $1.last }
        for (chat, _) in recent {
            guard !isListening(chat.id), !isBlocked(chat.id), !isDismissed(chat.id),
                  let project = projects.first(where: { $0.people.contains(chat.id) }) else { continue }
            return ListenSuggestion(contact: chat.id, name: chat.name, project: project.name)
        }
        return nil
    }
}

/// Quem recebeu "Agora não": a sugestão dessa pessoa descansa 7 dias para este agente. Fica nas
/// preferências do app, e a pessoa entra só como resumo (SHA-256), para o arquivo de preferências
/// não ganhar uma lista de números de telefone.
struct SuggestionDismissals {
    static let key = "lume.sugestoes.dispensadas"
    static let rest: TimeInterval = 7 * 86_400

    private let load: () -> [String: Double]
    private let save: ([String: Double]) -> Void

    init(defaults: UserDefaults) {
        load = { defaults.dictionary(forKey: Self.key) as? [String: Double] ?? [:] }
        save = { defaults.set($0, forKey: Self.key) }
    }

    /// Só na memória: testes e prévias não gravam preferência nenhuma.
    static func inMemory() -> SuggestionDismissals {
        let box = Box()
        return SuggestionDismissals(load: { box.value }, save: { box.value = $0 })
    }

    private init(load: @escaping () -> [String: Double], save: @escaping ([String: Double]) -> Void) {
        self.load = load
        self.save = save
    }

    private final class Box {
        var value: [String: Double] = [:]
    }

    /// O que fica guardado: uma chave por agente e pessoa, nunca o número.
    var storedKeys: [String] { Array(load().keys) }

    func isDismissed(_ contact: ContactID, for agent: AgentID, now: Date) -> Bool {
        guard let since = load()[Self.token(contact, agent)] else { return false }
        return now.timeIntervalSince1970 - since < Self.rest
    }

    func dismiss(_ contact: ContactID, for agent: AgentID, now: Date) {
        // Aproveita para tirar o que já venceu: a lista não cresce para sempre.
        var all = load().filter { now.timeIntervalSince1970 - $0.value < Self.rest }
        all[Self.token(contact, agent)] = now.timeIntervalSince1970
        save(all)
    }

    static func token(_ contact: ContactID, _ agent: AgentID) -> String {
        SHA256.hash(data: Data("\(agent.rawValue)|\(contact)".utf8)).map { String(format: "%02x", $0) }.joined()
    }
}
