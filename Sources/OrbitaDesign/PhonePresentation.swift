import Foundation
import OrbitaCore

/// Os textos do cartão Celular dos Ajustes. Todo estado tem o símbolo e a frase, além da cor.
public enum PhonePresentation {
    public enum Tone: Sendable, Hashable {
        case off, waiting, on, problem
    }

    public static let caption = "As propostas e as demandas que pedem você chegam num bot privado do Telegram, e você responde por lá: "
        + "aprova, recusa, comenta e fala na conversa delas. Por ele você também fala com o Lume e com os agentes. Vale para todas as órbitas."

    public static let note = "O token do bot fica no Keychain, e só o celular pareado é ouvido. Merge e fichas "
        + "continuam só no Mac, e cada mensagem ao Lume ou a um agente é um turno, como na tela. O texto que saiu de um turno com mensagens do WhatsApp não vai ao Telegram. "
        + "Com o Mac dormindo, nada chega nem é respondido."

    public static let tokenPrompt = "123456:AA…"

    public static func tone(_ state: PhoneState) -> Tone {
        if state.problem != nil { return .problem }
        switch state.stage {
        case .off: return .off
        case .unpaired, .pairing: return .waiting
        case .on: return .on
        }
    }

    public static func title(_ state: PhoneState) -> String {
        let bot = state.bot ?? "o bot"
        switch state.stage {
        case .off: return "○ Desligado"
        case .unpaired: return "◐ \(bot) sem celular"
        case .pairing: return "◐ Esperando o código"
        case .on: return "● Pareado com \(bot)"
        }
    }

    public static func detail(_ state: PhoneState, calendar: Calendar = .current) -> String {
        let bot = state.bot ?? "o bot"
        switch state.stage {
        case .off:
            return "No Telegram, fale com o @BotFather, mande /newbot e cole aqui o token que ele der."
        case .unpaired:
            return "Gere um código e mande a \(bot), pelo Telegram do celular que vai responder."
        case .pairing(_, let until):
            let time = calendar.dateComponents([.hour, .minute], from: until)
            return "Abra a conversa com \(bot) no Telegram e mande este código. Vale até as "
                + String(format: "%02d:%02d", time.hour ?? 0, time.minute ?? 0) + "."
        case .on:
            return "Propostas, demandas que pedem você e conversas pausadas chegam no Telegram. Escreva ao bot para falar com o Lume, “/agente <nome> <mensagem>” para falar com um agente e “/pendentes” para receber de novo o que espera."
        }
    }

    /// "418 207": o código em dois grupos, para ler e digitar.
    public static func code(_ code: String) -> String {
        guard code.count == 6 else { return code }
        return "\(code.prefix(3)) \(code.suffix(3))"
    }

    /// Como o leitor de tela diz o código: algarismo por algarismo.
    public static func spokenCode(_ code: String) -> String {
        code.map(String.init).joined(separator: " ")
    }
}
