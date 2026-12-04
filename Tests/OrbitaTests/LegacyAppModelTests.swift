import Foundation
import Testing
import OrbitaDesign
@testable import Orbita

@MainActor
@Suite("Orbita antigo · aviso, confirmação e Lixo (com um app antigo de mentira)")
struct LegacyAppModelTests {
    /// Um domínio de preferências só deste teste, apagado no fim.
    private static func withDefaults(_ body: (UserDefaults) throws -> Void) throws {
        let name = "orbita-tests.legacy.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        try body(defaults)
    }

    @Test("Sem o app antigo, nada aparece e a janela não abre em Fontes")
    func absent() {
        let model = LegacyAppModel(control: MemoryLegacyApp(presence: nil), defaults: nil)
        #expect(model.presence == nil)
        #expect(!model.showsNotice && !model.showsLine && !model.showsTrashedNote)
        #expect(!model.opensSourcesAtLaunch())
    }

    @Test("Com ele, o aviso fica no alto; a janela abre em Fontes até o aviso aparecer uma vez")
    func opensOnce() throws {
        try Self.withDefaults { defaults in
            let model = LegacyAppModel(control: MemoryLegacyApp(), defaults: defaults)
            #expect(model.showsNotice && !model.showsLine)
            #expect(model.opensSourcesAtLaunch())
            model.noticeDidAppear()
            #expect(!model.opensSourcesAtLaunch())

            // Na próxima abertura do app, o aviso continua no alto, mas a janela não abre mais por ele.
            let next = LegacyAppModel(control: MemoryLegacyApp(), defaults: defaults)
            #expect(next.showsNotice)
            #expect(!next.opensSourcesAtLaunch())
        }
    }

    @Test("Agora não: o aviso sai do alto e fica a linha no fim; vale para as próximas aberturas")
    func dismiss() throws {
        try Self.withDefaults { defaults in
            let model = LegacyAppModel(control: MemoryLegacyApp(), defaults: defaults)
            model.dismiss()
            #expect(!model.showsNotice && model.showsLine)
            #expect(!model.opensSourcesAtLaunch())

            let next = LegacyAppModel(control: MemoryLegacyApp(), defaults: defaults)
            #expect(next.isDismissed && next.showsLine)
            #expect(!next.opensSourcesAtLaunch())
        }
    }

    @Test("Confirmar encerra o app e só depois manda para o Lixo")
    func retire() async {
        let control = MemoryLegacyApp()
        let model = LegacyAppModel(control: control, defaults: nil)
        await model.retire()
        #expect(control.calls == ["quit", "trash /Applications/Orbita.app"])
        #expect(model.phase == .trashed)
        #expect(model.presence == nil)
        #expect(model.showsTrashedNote && !model.showsNotice && !model.showsLine)
        // Procurar de novo não traz o aviso de volta.
        model.refresh()
        #expect(model.showsTrashedNote)
    }

    @Test("Se ele não encerra, nada vai para o Lixo e o motivo aparece")
    func didNotQuit() async {
        let control = MemoryLegacyApp(quits: false)
        let model = LegacyAppModel(control: control, defaults: nil)
        await model.retire()
        #expect(control.calls == ["quit"])
        #expect(model.phase == .failed(LegacyAppPresentation.didNotQuit))
        #expect(model.noticePhase == .failed(LegacyAppPresentation.didNotQuit))
        #expect(model.showsNotice, "o aviso continua, com o motivo e o botão para tentar de novo")

        // Tentar de novo depois de encerrar pelo menu dele.
        control.quits = true
        await model.retire()
        #expect(control.calls == ["quit", "quit", "trash /Applications/Orbita.app"])
        #expect(model.phase == .trashed)
    }

    @Test("O macOS recusa o Lixo: o motivo aparece e o app continua onde estava")
    func trashRefused() async {
        struct Refused: LocalizedError { var errorDescription: String? { "Você não tem permissão." } }
        let control = MemoryLegacyApp(trashError: Refused())
        let model = LegacyAppModel(control: control, defaults: nil)
        await model.retire()
        #expect(control.calls == ["quit", "trash /Applications/Orbita.app"])
        #expect(model.phase == .failed(LegacyAppPresentation.trashFailed("Você não tem permissão.")))
        #expect(model.presence != nil)
    }

    @Test("Agora não depois de uma falha limpa o motivo")
    func dismissAfterFailure() async {
        let model = LegacyAppModel(control: MemoryLegacyApp(quits: false), defaults: nil)
        await model.retire()
        model.dismiss()
        #expect(model.phase == .idle)
        #expect(model.showsLine)
    }

    @Test("A demonstração tem o app antigo só com --antigo, em cada estado")
    func demo() {
        #expect(LaunchOptions(arguments: ["--demo"]).demoLegacy().presence == nil)
        let notice = LaunchOptions(arguments: ["--demo", "--antigo=aviso"]).demoLegacy()
        #expect(notice.showsNotice)
        #expect(LaunchOptions(arguments: ["--demo", "--antigo=dispensado"]).demoLegacy().showsLine)
        #expect(LaunchOptions(arguments: ["--demo", "--antigo=falha"]).demoLegacy().noticePhase == .failed(LegacyAppPresentation.didNotQuit))
        #expect(LaunchOptions(arguments: ["--demo", "--antigo=lixo"]).demoLegacy().showsTrashedNote)
    }

    @Test("A oferta do aviso segue o item de início do painel da barra")
    func loginOffer() {
        #expect(LoginItemModel.inMemory(.off).offer.state == .off)
        #expect(LoginItemModel.inMemory(.on).offer.state == .on)
        #expect(LoginItemModel.inMemory(.requiresApproval).offer.state == .needsApproval)
        #expect(LoginItemModel(service: MemoryLoginItem(status: .on), isSupported: false).offer.state == .unsupported)

        let item = LoginItemModel.inMemory(.off)
        item.offer.toggle()
        #expect(item.isOn, "ligar no aviso liga o mesmo item do painel")
    }
}

/// Regra do projeto e da fase 7: o Orbita antigo tem o mesmo nome de processo deste app. Nada
/// encerra processo pelo nome; este teste lê o código para a regra não depender de revisão.
@Suite("Orbita antigo · nada encerra processo pelo nome, pelo código-fonte")
struct ProcessByNameSourceTests {
    private static let root = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()

    private static func files(in folder: String, extension ext: String) throws -> [(name: String, text: String)] {
        let url = root.appendingPathComponent(folder)
        let items = try #require(FileManager.default.enumerator(at: url, includingPropertiesForKeys: nil))
        return try items.compactMap { $0 as? URL }.filter { $0.pathExtension == ext }.map {
            (name: $0.lastPathComponent, text: try String(contentsOf: $0, encoding: .utf8))
        }
    }

    /// O código sem os comentários: a regra é citada em comentários.
    private static func code(_ text: String, comment: String) -> String {
        text.split(separator: "\n", omittingEmptySubsequences: false)
            .map { line in line.range(of: comment).map { String(line[..<$0.lowerBound]) } ?? String(line) }
            .joined(separator: "\n")
    }

    @Test("O Swift não procura nem encerra app pelo nome; o antigo sai só pelo bundle id, sem força")
    func swiftCode() throws {
        let files = try Self.files(in: "Sources", extension: "swift")
        #expect(files.count > 40)
        for file in files {
            let code = Self.code(file.text, comment: "//")
            for banned in ["pkill", "killall", "forceTerminate", "localizedName", "processName", "NSWorkspace.shared.runningApplications"] {
                #expect(!code.contains(banned), "\(file.name) usa \(banned)")
            }
            if code.contains("NSRunningApplication") && code.contains(".terminate()") {
                #expect(file.name == "LegacyAppModel.swift", "\(file.name) encerra outro app")
            }
        }
        let legacy = try #require(files.first { $0.name == "LegacyAppModel.swift" })
        #expect(legacy.text.contains("NSRunningApplication.runningApplications(withBundleIdentifier: Self.bundleIdentifier)"))
    }

    @Test("Os scripts encerram só pelo caminho deste pacote ou pelo rótulo do launchd")
    func scripts() throws {
        let scripts = try Self.files(in: "Scripts", extension: "sh")
        #expect(!scripts.isEmpty)
        for script in scripts {
            let code = Self.code(script.text, comment: "#")
            #expect(!code.contains("killall"), "\(script.name) usa killall")
            for line in code.split(separator: "\n") where line.contains("pkill") {
                #expect(line.contains("pkill -f") && line.contains("$APP/Contents/MacOS/"), "\(script.name): \(line)")
            }
        }
    }
}
