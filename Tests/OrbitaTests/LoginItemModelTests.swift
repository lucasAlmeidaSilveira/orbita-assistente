import Foundation
import Testing
@testable import Orbita

private struct Refused: LocalizedError {
    var errorDescription: String? { "Operação não permitida." }
}

@MainActor
@Suite("Abrir ao iniciar sessão")
struct LoginItemModelTests {
    @Test("O interruptor registra e tira o item, e o estado é o que o sistema diz")
    func toggles() {
        let service = MemoryLoginItem()
        let model = LoginItemModel(service: service)
        #expect(!model.isOn)
        model.toggle()
        #expect(model.isOn)
        model.toggle()
        #expect(!model.isOn)
        #expect(service.calls == ["register", "unregister"])
    }

    @Test("O sistema recusou: o estado fica o de antes e o motivo aparece; o próximo pedido bom o tira")
    func refusal() {
        let service = MemoryLoginItem()
        let model = LoginItemModel(service: service)
        service.failure = Refused()
        model.setEnabled(true)
        #expect(!model.isOn)
        #expect(model.problem == "O macOS não deixou abrir o Órbita ao iniciar sessão: Operação não permitida.")
        service.failure = nil
        model.setEnabled(true)
        #expect(model.isOn)
        #expect(model.problem == nil)
    }

    @Test("Mudou por Ajustes do Sistema: reler mostra; esperando aprovação, a linha leva aos Ajustes")
    func reloadAndApproval() {
        let service = MemoryLoginItem()
        let model = LoginItemModel(service: service)
        service.status = .requiresApproval
        #expect(model.status == .off, "o estado só muda ao reler")
        model.reload()
        #expect(model.status == .requiresApproval)
        #expect(!model.isOn)
        model.openSystemSettings()
        #expect(service.calls == ["settings"])
    }

    @Test("Fora do pacote .app não há item de início: nada é pedido ao sistema")
    func unsupported() {
        let service = MemoryLoginItem(status: .on)
        let model = LoginItemModel(service: service, isSupported: false)
        #expect(!model.isOn)
        model.toggle()
        model.setEnabled(true)
        #expect(service.calls.isEmpty)
        #expect(!model.isOn)
    }

    @Test("O painel da barra, nos testes e nas prévias, usa um item de início só na memória")
    func menuBarDefault() async {
        let system = SystemModel(client: DemoRuntimeClient(sample: .design))
        let menu = MenuBarModel(system: system)
        menu.loginItem.toggle()
        #expect(menu.loginItem.isOn)
        #expect(menu.loginItem.isSupported)
    }
}
