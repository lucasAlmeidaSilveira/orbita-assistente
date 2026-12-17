import Foundation
import Testing
import OrbitaCore
@testable import OrbitaDesign

@Suite("Kaggle: o que as telas dizem")
struct KagglePresentationTests {
    private static let calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "America/Sao_Paulo")!
        return calendar
    }()
    /// 2026-12-02, 9h em São Paulo.
    private static let checked = Date(timeIntervalSince1970: 1_796_212_800)

    private static func status(_ health: KaggleStatus.Health, selected: Bool = false, problem: String? = nil) -> KaggleStatus {
        KaggleStatus(isSelected: selected, address: "https://a.trycloudflare.com", hasToken: true, health: health, problem: problem, checkedAt: checked)
    }

    @Test("A linha do cartão diz o que falta, a hora do teste e por que está fora do ar")
    func line() {
        #expect(KaggleStatus().stateLine().text == "◐ Falta o endereço do túnel.")
        #expect(KaggleStatus(address: "https://a.com").stateLine().text.hasPrefix("◐ Falta o token"))
        let ready = Self.status(.online).stateLine(calendar: Self.calendar)
        #expect(ready.text == "● Responde, com o qwen2.5-coder:14b · testado às 09:00" && ready.tone == .ready)
        let down = Self.status(.offline, selected: true, problem: "o túnel não está no ar").stateLine(calendar: Self.calendar)
        #expect(down.text == "✕ Fora do ar. O túnel não está no ar. Os turnos saem pelo Claude." && down.tone == .refused)
        #expect(Self.status(.offline).stateLine().text == "✕ Fora do ar.")
    }

    @Test("Embaixo do seletor só há linha com o Kaggle escolhido, e ela diz quem responde de verdade")
    func selector() {
        #expect(Self.status(.online).selectorLine == nil)
        #expect(Self.status(.online, selected: true).selectorLine?.text == "● qwen2.5-coder:14b")
        #expect(Self.status(.offline, selected: true).selectorLine?.text == "◐ Fora do ar: saindo pelo Claude")
        #expect(Self.status(.offline).engineText == "Claude")
        #expect(Self.status(.offline, selected: true).engineText == "Kaggle fora do ar")
    }
}
