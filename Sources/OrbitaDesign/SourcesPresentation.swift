import Foundation
import OrbitaCore

/// Os textos da tela Fontes (fase 7): o estado de cada fonte, a hora da próxima leitura e quem
/// recebe os limites do Claude Code. Funções puras, para os testes e as prévias.
public enum SourcesPresentation {
    /// O estado no canto do cartão: "● Conectado". O tom vira cor na tela; o símbolo e o texto
    /// garantem que o estado não dependa só dela.
    public struct Status: Equatable, Sendable {
        public enum Tone: Sendable { case success, attention, danger, muted }
        public let text: String
        public let tone: Tone

        public init(_ text: String, _ tone: Tone) {
            self.text = text
            self.tone = tone
        }
    }

    /// Uma ligação que sai do Claude Code e entrega agora: o planeta e o limiar da condição.
    public struct Link: Equatable, Sendable {
        public let planet: String
        public let threshold: ConditionPreset?

        public init(planet: String, threshold: ConditionPreset?) {
            self.planet = planet
            self.threshold = threshold
        }
    }

    public static let title = "Fontes"
    public static let lede = "De onde vem o que os agentes recebem. As fontes só leem: o Órbita não manda nada por elas."

    // MARK: Claude Code

    public static let claudeCodeConnected = "Os limites do seu plano, lidos com o login que o Claude Code já salvou neste Mac."
    public static let claudeCodeDisconnected =
        "Veja na barra de menus quanto da sessão e da semana do seu plano já foi usado. O Órbita usa o login que o Claude Code já salvou neste Mac para consultar o uso na Anthropic."
    public static let privacy = "Só leitura. O token vai só para api.anthropic.com e nunca sai da memória do Helper."
    public static let ringHint = "Sem esse limite na leitura, o anel segue o mais alto."

    /// Desconectado; conectado sem leitura e com erro ("Sem leitura"); ou conectado, com ou sem
    /// os números de uma leitura que falhou depois (o motivo aparece no lugar de "Atualizado há").
    public static func claudeCodeStatus(_ state: PlanUsageState) -> Status {
        guard state.isConnected else { return Status("○ Desconectado", .muted) }
        if state.usage == nil, state.error != nil { return Status("✕ Sem leitura", .danger) }
        return Status("● Conectado", .success)
    }

    /// "Atualizado há 1 min · a próxima leitura é às 14:28". `nil` sem leitura.
    public static func freshness(_ state: PlanUsageState, now: Date, calendar: Calendar = .current) -> String? {
        guard let usage = state.usage else { return nil }
        let updated = PlanUsagePresentation.updated(usage.fetchedAt, now: now)
        guard let next = state.nextReadAt else { return updated }
        return "\(updated) · \(nextRead(next, now: now, calendar: calendar))"
    }

    /// "a próxima leitura é às 14:28"; noutro dia, "a próxima leitura é sáb. 00:10"; já na hora,
    /// "a próxima leitura sai agora".
    public static func nextRead(_ date: Date, now: Date, calendar: Calendar = .current) -> String {
        guard date > now else { return "a próxima leitura sai agora" }
        let clock = PlanUsagePresentation.clock(date, now: now, calendar: calendar)
        return calendar.isDate(date, inSameDayAs: now) ? "a próxima leitura é às \(clock)" : "a próxima leitura é \(clock)"
    }

    /// Os intervalos de "Atualizar a cada": "1 min", "2 min", "5 min", "15 min".
    public static func interval(_ seconds: Int) -> String {
        "\(seconds / 60) min"
    }

    public static func ringMetric(_ metric: PlanRingMetric) -> String {
        switch metric {
        case .session: "Sessão"
        case .weekly: "Semana"
        case .highest: "O mais alto"
        }
    }

    /// Quem recebe os limites. Sem ligação: "Nenhum agente recebe os limites. Um agente ligado a
    /// esta fonte só recebe a leitura que passar de 70% ou de 90%." Com ligações, uma frase por
    /// limiar: "Vigia recebe a leitura que passar de 90%. Kepler e Galileo recebem a que passar de 70%."
    public static func routes(_ links: [Link]) -> String {
        guard !links.isEmpty else {
            return "Nenhum agente recebe os limites. Um agente ligado a esta fonte só recebe a leitura que passar de 70% ou de 90%."
        }
        var groups: [(threshold: ConditionPreset?, planets: [String])] = []
        for link in links {
            if let index = groups.firstIndex(where: { $0.threshold == link.threshold }) {
                if !groups[index].planets.contains(link.planet) { groups[index].planets.append(link.planet) }
            } else {
                groups.append((link.threshold, [link.planet]))
            }
        }
        return groups.enumerated().map { index, group in
            let verb = group.planets.count == 1 ? "recebe" : "recebem"
            let what = index == 0 ? "a leitura" : "a"
            let limit = group.threshold?.threshold.map { "que passar de \(Int($0))%" } ?? "que a condição deixar passar"
            return "\(names(group.planets)) \(verb) \(what) \(limit)."
        }.joined(separator: " ")
    }

    /// "Vigia", "Vigia e Kepler", "Vigia, Kepler e Galileo".
    static func names(_ list: [String]) -> String {
        guard list.count > 1, let last = list.last else { return list.first ?? "" }
        return "\(list.dropLast().joined(separator: ", ")) e \(last)"
    }

    // MARK: WhatsApp

    /// `nil` enquanto o estado não chegou (Helper fora do ar ou lendo).
    public static func whatsappStatus(_ status: WhatsAppStatus?) -> Status? {
        switch status?.state {
        case .connected: Status("● Conectado", .success)
        case .connecting: Status("◐ Conectando", .attention)
        case .waitingForQR: Status("◐ Esperando o código", .attention)
        case .disconnected: Status("○ Desconectado", .muted)
        case nil: nil
        }
    }

    /// O texto do cartão: de quem são as mensagens e onde fica a conexão.
    public static func whatsappDetail(listener: String?) -> String {
        guard let listener else {
            return "Nenhum agente escuta o WhatsApp. A conexão, o QR code e quem escutar ficam na configuração do agente que escuta, criado em Lançar agente."
        }
        return "As mensagens das pessoas e dos grupos que o \(listener) escuta. A conexão, o QR code e quem escutar ficam na configuração do \(listener)."
    }

    public static func whatsappButton(listener: String) -> String {
        "Abrir a conexão do \(listener)"
    }
}
