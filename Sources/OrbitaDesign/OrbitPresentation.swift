import Foundation
import OrbitaCore

extension OrbitSymbol {
    public var systemName: String {
        switch self {
        case .star: "sparkle"
        case .work: "briefcase.fill"
        case .home: "house.fill"
        case .store: "bag.fill"
        case .code: "chevron.left.forwardslash.chevron.right"
        case .design: "paintbrush.pointed.fill"
        case .study: "book.fill"
        case .health: "heart.fill"
        case .money: "creditcard.fill"
        case .music: "music.note"
        case .travel: "airplane"
        case .lab: "flask.fill"
        }
    }

    /// Para o balão de ajuda e o VoiceOver.
    public var label: String {
        switch self {
        case .star: "Estrela"
        case .work: "Trabalho"
        case .home: "Casa"
        case .store: "Loja"
        case .code: "Código"
        case .design: "Design"
        case .study: "Estudos"
        case .health: "Saúde"
        case .money: "Finanças"
        case .music: "Música"
        case .travel: "Viagem"
        case .lab: "Laboratório"
        }
    }
}

/// Os textos de uma órbita, para o seletor, os cartões, a barra de menus, o VoiceOver e os testes
/// dizerem a mesma coisa.
public enum OrbitPresentation {
    /// O que a tela sabe de uma órbita agora.
    public struct Facts: Sendable, Hashable {
        public var agents: Int
        public var working: Int
        public var asking: Int
        public var openDemands: Int
        public var shiftIsOn: Bool
        /// Por que ela não abriu.
        public var problem: String?
        public var isLoading: Bool

        public init(
            agents: Int = 0, working: Int = 0, asking: Int = 0, openDemands: Int = 0, shiftIsOn: Bool = false,
            problem: String? = nil, isLoading: Bool = false
        ) {
            self.agents = agents
            self.working = working
            self.asking = asking
            self.openDemands = openDemands
            self.shiftIsOn = shiftIsOn
            self.problem = problem
            self.isLoading = isLoading
        }
    }

    /// "4 agentes, 1 trabalhando".
    public static func team(_ facts: Facts) -> String {
        if facts.isLoading { return "Conectando…" }
        return facts.working > 0 ? "\(team(facts.agents)), \(facts.working) trabalhando" : team(facts.agents)
    }

    static func team(_ count: Int) -> String {
        switch count {
        case 0: "Só o Lume"
        case 1: "1 agente"
        default: "\(count) agentes"
        }
    }

    /// "2 pedem você"; `nil` quando ninguém pede.
    public static func asking(_ count: Int) -> String? {
        count == 0 ? nil : count == 1 ? "1 pede você" : "\(count) pedem você"
    }

    /// O aviso do seletor quando outra órbita pede você: "Outra pede você (5)".
    public static func elsewhere(_ count: Int) -> String? { count == 0 ? nil : "Outra pede você (\(count))" }

    /// A segunda linha do seletor e do menu: "◐ 2 pedem você", "4 agentes, 1 trabalhando".
    public static func line(_ facts: Facts) -> (text: String, isAttention: Bool) {
        if facts.problem != nil { return ("✕ Não abriu", true) }
        if facts.isLoading { return ("Conectando…", false) }
        if let asking = asking(facts.asking) { return ("◐ \(asking)", true) }
        return (team(facts), false)
    }

    /// A linha de números do cartão.
    public static func summary(_ facts: Facts) -> String {
        if facts.isLoading { return "Conectando…" }
        var parts = [team(facts)]
        if facts.openDemands > 0 { parts.append(facts.openDemands == 1 ? "1 demanda aberta" : "\(facts.openDemands) demandas abertas") }
        return parts.joined(separator: " · ")
    }

    public static func shift(_ facts: Facts) -> String { facts.shiftIsOn ? "Expediente ligado" : "Expediente desligado" }

    /// O que o VoiceOver diz de um cartão ou do seletor.
    public static func spoken(_ name: String, _ facts: Facts, isCurrent: Bool) -> String {
        var parts = ["Órbita \(name)"]
        if isCurrent { parts.append("aberta agora") }
        if let problem = facts.problem {
            parts.append(problem)
        } else {
            parts.append(summary(facts).replacingOccurrences(of: " · ", with: ", "))
            if !facts.isLoading { parts.append(shift(facts).lowercased()) }
            if let asking = asking(facts.asking) { parts.append(asking) }
        }
        return parts.joined(separator: ", ")
    }

    /// O que se perde ao apagar, na confirmação.
    public static func deletionWarning(_ facts: Facts) -> String {
        let team = facts.agents == 0 ? "As conversas com o Lume" : facts.agents == 1 ? "O agente, as conversas" : "Os \(facts.agents) agentes, as conversas"
        return "\(team), as demandas, os aprendizados, o manual e as chaves desta órbita saem do Órbita, e não dá para desfazer por aqui. "
            + "O trabalho em andamento para. A pasta dela vai para o Lixo do Mac; as branches e os PRs ficam nos seus repositórios."
    }
}
