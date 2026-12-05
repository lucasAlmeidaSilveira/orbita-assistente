import CoreGraphics
import Foundation
import Testing
@testable import OrbitaDesign

/// O balão de ajuda e o menu suspenso do Órbita: onde abrem, como o teclado anda no menu e como
/// as opções se montam.
@Suite("Balão e menu · posição")
struct FloatingPlacementTests {
    /// Uma tela de 1440 × 900 (área útil), em coordenadas do AppKit (origem embaixo).
    private let screen = CGRect(x: 0, y: 0, width: 1440, height: 900)

    @Test("O menu abre embaixo do gatilho, alinhado à esquerda dele, a 4 pt")
    func menuBelow() {
        let anchor = CGRect(x: 300, y: 600, width: 160, height: 28)
        let frame = FloatingPlacement.menu(anchor: anchor, size: CGSize(width: 240, height: 200), screen: screen)
        #expect(frame == CGRect(x: 300, y: 396, width: 240, height: 200))
    }

    @Test("Sem espaço embaixo e com mais em cima, o menu abre para cima")
    func menuAbove() {
        let anchor = CGRect(x: 300, y: 60, width: 160, height: 28)
        let frame = FloatingPlacement.menu(anchor: anchor, size: CGSize(width: 240, height: 200), screen: screen)
        #expect(frame.minY == anchor.maxY + 4)
        #expect(frame.height == 200)
    }

    @Test("Maior que o espaço dos dois lados, o menu fica no lado maior e encolhe (a lista rola)")
    func menuShrinks() {
        let anchor = CGRect(x: 300, y: 500, width: 160, height: 28)
        let frame = FloatingPlacement.menu(anchor: anchor, size: CGSize(width: 240, height: 700), screen: screen)
        // Embaixo: 500 - 4 - 8 = 488. Em cima: 900 - 8 - 532 = 360.
        #expect(frame.height == 488)
        #expect(frame.minY == 8)
    }

    @Test("Perto da borda direita, o menu volta para dentro da tela")
    func menuClampsX() {
        let anchor = CGRect(x: 1360, y: 600, width: 60, height: 28)
        let frame = FloatingPlacement.menu(anchor: anchor, size: CGSize(width: 240, height: 100), screen: screen)
        #expect(frame.maxX == 1432)
    }

    @Test("O balão fica embaixo do alvo, centrado no mouse, sem sair da largura do alvo")
    func tipCenteredOnCursor() {
        let anchor = CGRect(x: 400, y: 500, width: 200, height: 30)
        let size = CGSize(width: 120, height: 30)
        let atCursor = FloatingPlacement.tip(anchor: anchor, cursorX: 450, size: size, screen: screen)
        #expect(atCursor == CGRect(x: 390, y: 464, width: 120, height: 30))
        // O mouse além da ponta do alvo (acabou de sair): o balão para na ponta.
        let pastEdge = FloatingPlacement.tip(anchor: anchor, cursorX: 900, size: size, screen: screen)
        #expect(pastEdge.midX == anchor.maxX)
    }

    @Test("Sem espaço embaixo, o balão sobe; e nunca sai da tela")
    func tipFlipsAndClamps() {
        let low = CGRect(x: 400, y: 20, width: 100, height: 30)
        let size = CGSize(width: 280, height: 40)
        let above = FloatingPlacement.tip(anchor: low, cursorX: 450, size: size, screen: screen)
        #expect(above.minY == low.maxY + 6)
        let corner = CGRect(x: 0, y: 500, width: 40, height: 30)
        let clamped = FloatingPlacement.tip(anchor: corner, cursorX: 10, size: size, screen: screen)
        #expect(clamped.minX == 8)
    }
}

@Suite("Menu · opções e teclado")
@MainActor
struct OrbitaMenuEntryTests {
    private func sample(checked: String? = "Sonnet") -> [OrbitaMenuEntry] {
        [
            .note("◐ Falta a chave da Anthropic", tone: .attention),
            .header("Modelo"),
            .item("Haiku", isChecked: checked == "Haiku") {},
            .item("Sonnet", isChecked: checked == "Sonnet") {},
            .divider,
            .item("Indisponível", isEnabled: false) {},
            .item("Fable", isChecked: checked == "Fable") {},
        ]
    }

    @Test("O menu abre com a opção escolhida destacada; sem escolhida, sem destaque")
    func initialHighlight() {
        #expect(sample().initialHighlight == 3)
        #expect(sample(checked: nil).initialHighlight == nil)
    }

    @Test("↓ e ↑ pulam título, aviso, divisória e opção desligada, e dão a volta")
    func stepping() {
        let entries = sample()
        #expect(entries.step(from: nil, by: 1) == 2)
        #expect(entries.step(from: nil, by: -1) == 6)
        #expect(entries.step(from: 3, by: 1) == 6)
        #expect(entries.step(from: 6, by: 1) == 2)
        #expect(entries.step(from: 2, by: -1) == 6)
        #expect([OrbitaMenuEntry.header("Só título")].step(from: nil, by: 1) == nil)
    }

    @Test("A coluna da marca aparece quando alguma opção é de escolha; menu de ações fica sem ela")
    func checkColumn() {
        #expect(sample().showsChecks)
        #expect(![OrbitaMenuEntry.item("Restaurar v2", trailing: "ontem 18:40") {}].showsChecks)
    }

    @Test("O montador aceita if, for e listas prontas")
    func builder() {
        @OrbitaMenuBuilder func build(warning: Bool, names: [String]) -> [OrbitaMenuEntry] {
            if warning { OrbitaMenuEntry.note("◐ aviso", tone: .attention) }
            OrbitaMenuEntry.header("Pessoas")
            for name in names { OrbitaMenuEntry.item(name) {} }
            [OrbitaMenuEntry.divider, OrbitaMenuEntry.item("Fim") {}]
        }
        #expect(build(warning: true, names: ["Ana", "Thiago"]).count == 6)
        #expect(build(warning: false, names: []).compactMap(\.item?.title) == ["Fim"])
    }

    @Test("O VoiceOver ouve o título, o detalhe, o que fica à direita e o estado")
    func spoken() throws {
        let entry = OrbitaMenuEntry.item("Claude Haiku", detail: "rápido e barato", trailing: "US$ 1 / 5", isChecked: true) {}
        #expect(try #require(entry.item).spoken == "Claude Haiku, rápido e barato, US$ 1 / 5, escolhido")
        let off = OrbitaMenuEntry.item("Fable", isEnabled: false) {}
        #expect(try #require(off.item).spoken == "Fable, indisponível")
    }

    @Test("A linha sob o mouse é a do quadro que contém o ponto, só entre as que se escolhem")
    func rowUnderMouse() {
        let state = MenuState()
        state.entries = sample()
        state.rowFrames = [1: CGRect(x: 0, y: 0, width: 200, height: 24), 2: CGRect(x: 0, y: 24, width: 200, height: 30), 5: CGRect(x: 0, y: 54, width: 200, height: 30)]
        #expect(state.row(at: CGPoint(x: 10, y: 30)) == 2)
        // O título e a opção desligada não se escolhem.
        #expect(state.row(at: CGPoint(x: 10, y: 10)) == nil)
        #expect(state.row(at: CGPoint(x: 10, y: 60)) == nil)
    }
}

/// Regra do app: dica e menu suspenso são os do Órbita (`orbitaTip`, `OrbitaMenu`), nunca os do
/// sistema. Este teste lê o código-fonte para a regra não depender de revisão.
@Suite("Balão e menu do Órbita, pelo código-fonte")
struct FloatingSourceTests {
    private static let sources = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("Sources")

    @Test("Nenhuma tela usa a dica (.help) nem o menu suspenso (Menu) do sistema")
    func noSystemTipsOrMenus() throws {
        let files = try #require(FileManager.default.enumerator(at: Self.sources, includingPropertiesForKeys: nil))
        let swift = try files.compactMap { $0 as? URL }.filter { $0.pathExtension == "swift" }.map {
            (name: $0.lastPathComponent, text: try String(contentsOf: $0, encoding: .utf8))
        }
        #expect(swift.count > 40)
        // `Menu {` e `Menu(` só como palavra: `OrbitaMenu`, `PromptVersionMenu(` e `.contextMenu {` passam.
        let forbidden = [#"\.help\("#, #"(?<![A-Za-z])Menu\s*[({]"#, #"\.menuStyle\("#, #"\.menuIndicator\("#]
            .map { try! NSRegularExpression(pattern: $0) }
        for file in swift {
            // Sem os comentários, que citam a regra.
            let code = file.text.split(separator: "\n", omittingEmptySubsequences: false)
                .map { line in line.range(of: "//").map { String(line[..<$0.lowerBound]) } ?? String(line) }
                .joined(separator: "\n")
            for pattern in forbidden {
                let hits = pattern.numberOfMatches(in: code, range: NSRange(code.startIndex..., in: code))
                #expect(hits == 0, "\(file.name) usa \(pattern.pattern)")
            }
        }
    }
}
