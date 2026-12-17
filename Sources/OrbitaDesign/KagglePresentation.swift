import Foundation
import OrbitaCore

// Como as telas dizem o estado do notebook do Kaggle. O texto mora aqui para os testes lerem o
// mesmo que a tela mostra.

extension KaggleStatus {
    public enum Tone: Sendable, Equatable {
        case ready, attention, refused, quiet
    }

    /// A linha de estado do cartão nos Ajustes.
    public func stateLine(calendar: Calendar = .current) -> (text: String, tone: Tone) {
        guard !address.isEmpty else { return ("◐ Falta o endereço do túnel.", .attention) }
        guard hasToken else { return ("◐ Falta o token: é o valor da secret OLLAMA_TOKEN do notebook.", .attention) }
        let time = checkedAt.map { " · testado às \(DayLabel.time($0, calendar: calendar))" } ?? ""
        switch health {
        case .unchecked:
            return ("◐ Ainda não testado.", .quiet)
        case .online:
            return ("● Responde, com o \(model)\(time)", .ready)
        case .offline:
            let reason = problem.map { " \($0.prefix(1).uppercased())\($0.dropFirst())." } ?? ""
            return ("✕ Fora do ar.\(reason)" + (isSelected ? " Os turnos saem pelo Claude." : ""), .refused)
        }
    }

    /// Embaixo do seletor, só com o Kaggle escolhido: quem responde de verdade agora.
    public var selectorLine: (text: String, tone: Tone)? {
        guard isSelected else { return nil }
        return isInUse ? ("● \(model)", .ready) : ("◐ Fora do ar: saindo pelo Claude", .attention)
    }

    /// Quem responde, para a barra de menus e o VoiceOver.
    public var engineText: String {
        guard isSelected else { return "Claude" }
        return isInUse ? "Kaggle" : "Kaggle fora do ar"
    }
}

/// Os textos fixos do Kaggle nas telas.
public enum KaggleTexts {
    public static let caption = "Um modelo aberto que você roda num notebook do Kaggle, no lugar do Claude. A escolha vale para o "
        + "Lume e para todos os agentes, nos turnos que começarem depois dela."
    public static let note = "Com o notebook fora do ar, os turnos saem pelo Claude, e contam no plano. O endereço muda a cada sessão do "
        + "notebook; o token fica só no Keychain. O que vai num turno (conversas, código e mensagens do WhatsApp) passa pela Cloudflare "
        + "e pelo Kaggle."
    public static let limits = "O modelo é menor que o Claude: lê 32 mil tokens por vez, não vê imagens e não pesquisa na web (abre páginas "
        + "pelo endereço). Para trabalho difícil, volte para o Claude."
    public static let selectorTip = "Quem responde nos próximos turnos: o Claude, pelo seu plano, ou o modelo do seu notebook do Kaggle"
    public static let setupTip = "O Kaggle ainda não tem endereço nem token: preencha nos Ajustes"
}
