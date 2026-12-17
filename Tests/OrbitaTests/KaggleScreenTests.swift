import Foundation
import Testing
import OrbitaCore
@testable import Orbita

@MainActor
@Suite("Kaggle: o seletor nas telas")
struct KaggleScreenTests {
    private static func started(_ sample: DemoCompany.KaggleSample) async -> CompanyModel {
        let model = CompanyModel(client: DemoCompanyClient(kaggle: DemoCompany.kaggle(sample), replyDelay: .milliseconds(10)), retryDelay: .milliseconds(20))
        model.start()
        await eventually { model.isConnected && model.kaggle != nil }
        return model
    }

    @Test("Trocar entre o Claude e o Kaggle vai ao Helper e volta como ele respondeu")
    func select() async throws {
        let model = await Self.started(.ready)
        #expect(model.kaggle?.isInUse == false)
        await model.selectEngine(usesKaggle: true)
        #expect(model.kaggle?.isInUse == true && !model.isSwitchingEngine)
        await model.selectEngine(usesKaggle: false)
        #expect(model.kaggle?.isSelected == false)
        model.stop()
    }

    @Test("O cartão guarda o notebook, mostra o motivo da recusa e esquece tudo")
    func card() async throws {
        let model = await Self.started(.missing)
        #expect(await model.saveKaggle(KaggleDraft(address: "http://a.com", model: "m", token: "x")) == false)
        #expect(model.notice?.contains("https") == true)
        #expect(await model.saveKaggle(KaggleDraft(address: "a.trycloudflare.com/v1", model: "qwen2.5-coder:14b", token: "x")))
        #expect(model.notice == nil && model.kaggle?.address == "https://a.trycloudflare.com" && model.kaggle?.isConfigured == true)
        #expect(await model.removeKaggle())
        #expect(model.kaggle == KaggleStatus())
        model.stop()
    }

    @Test("O ⌥Espaço troca quem responde, e só oferece isso com o notebook configurado")
    func command() async throws {
        let empty = await Self.started(.missing)
        #expect(!CommandPaletteModel(company: empty).commands.contains { $0.kind == .engine })
        empty.stop()

        let model = await Self.started(.ready)
        let palette = CommandPaletteModel(company: model)
        palette.query = "kaggle"
        #expect(palette.selected?.title == "Usar o Kaggle")
        await palette.run(nil)
        #expect(model.kaggle?.isSelected == true)
        palette.query = "claude"
        #expect(palette.results.contains { $0.id == "modelo:claude" })
        model.stop()
    }

    @Test("As capturas aceitam cada estado do notebook")
    func options() {
        #expect(LaunchOptions(arguments: ["--demo", "--kaggle=fora-do-ar"]).kaggle == .offline)
        #expect(LaunchOptions(arguments: ["--kaggle=outro"]).kaggle == nil)
    }
}
