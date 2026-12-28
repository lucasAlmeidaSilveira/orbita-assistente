import Foundation
import Testing
import OrbitaCore
@testable import OrbitaDesign

@Suite("Celular: textos do cartão dos Ajustes")
struct PhonePresentationTests {
    private static var utc: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        return calendar
    }

    @Test("Cada estado tem o símbolo e a frase, além da cor")
    func states() {
        let bot = "@orbita_bot"
        // 2026-12-02 12:10 UTC
        let until = Date(timeIntervalSince1970: 1_796_213_400)
        let off = PhoneState(), unpaired = PhoneState(stage: .unpaired, bot: bot)
        let pairing = PhoneState(stage: .pairing(code: "418207", until: until), bot: bot), on = PhoneState(stage: .on, bot: bot)
        #expect(PhonePresentation.title(off) == "○ Desligado")
        #expect(PhonePresentation.title(unpaired) == "◐ @orbita_bot sem celular")
        #expect(PhonePresentation.title(pairing) == "◐ Esperando o código")
        #expect(PhonePresentation.title(on) == "● Pareado com @orbita_bot")
        #expect(PhonePresentation.detail(off).contains("@BotFather"))
        #expect(PhonePresentation.detail(unpaired).contains("Gere um código"))
        #expect(PhonePresentation.detail(pairing, calendar: Self.utc).hasSuffix("Vale até as 12:10."))
        #expect(PhonePresentation.detail(on).contains("/pendentes"))
        #expect([off, unpaired, pairing, on].map(PhonePresentation.tone) == [.off, .waiting, .waiting, .on])
        // Com problema, o estado segue dito e o tom muda.
        let broken = PhoneState(stage: .on, bot: bot, problem: "O Telegram não respondeu.")
        #expect(PhonePresentation.tone(broken) == .problem)
        #expect(PhonePresentation.title(broken) == "● Pareado com @orbita_bot")
    }

    @Test("O código aparece em dois grupos e é dito algarismo por algarismo")
    func code() {
        #expect(PhonePresentation.code("418207") == "418 207")
        #expect(PhonePresentation.code("41820") == "41820")
        #expect(PhonePresentation.spokenCode("418207") == "4 1 8 2 0 7")
    }
}
