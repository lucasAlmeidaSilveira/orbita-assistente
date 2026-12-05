import AppKit
import Foundation
import Observation
import OrbitaDesign
import ServiceManagement

/// Abrir o Órbita ao iniciar sessão, pelo `SMAppService.mainApp`: com ele, o
/// anel aparece na barra depois de reiniciar o Mac sem você abrir o app. Quem manda é o sistema
/// (dá para mudar também em Ajustes do Sistema), então o estado é relido, não guardado. Veio do
/// `LoginItemModel` do Orbita antigo.
@Observable
@MainActor
final class LoginItemModel {
    enum Status: Equatable, Sendable {
        case off, on
        /// Registrado, mas o macOS espera a sua aprovação em Ajustes do Sistema › Geral › Itens de Início.
        case requiresApproval
    }

    private(set) var status: Status = .off
    /// O motivo do último pedido que o sistema recusou.
    private(set) var problem: String?
    /// Item de início só existe para um pacote `.app` de verdade (não para o `swift run`).
    let isSupported: Bool
    @ObservationIgnored private let service: any LoginItemService

    init(service: any LoginItemService, isSupported: Bool = true) {
        self.service = service
        self.isSupported = isSupported
        reload()
    }

    var isOn: Bool { status == .on }

    func reload() {
        status = isSupported ? service.status : .off
    }

    func toggle() {
        setEnabled(!isOn)
    }

    func setEnabled(_ enabled: Bool) {
        guard isSupported else { return }
        do {
            if enabled { try service.register() } else { try service.unregister() }
            problem = nil
        } catch {
            problem = enabled
                ? "O macOS não deixou abrir o Órbita ao iniciar sessão: \(error.localizedDescription)"
                : "O macOS não deixou tirar o Órbita dos itens de início: \(error.localizedDescription)"
        }
        // Falhando, o estado continua o que o sistema diz.
        reload()
    }

    /// Ajustes do Sistema › Geral › Itens de Início, onde se aprova o item.
    func openSystemSettings() {
        service.openSystemSettings()
    }

    /// O item de início de verdade. Fora do pacote `.app`, a linha fica apagada.
    static func system() -> LoginItemModel {
        LoginItemModel(service: SystemLoginItem(), isSupported: Bundle.main.bundleURL.pathExtension == "app")
    }

    /// Um item só na memória: a demonstração, as prévias e os testes nunca tocam nos itens de início.
    static func inMemory(_ status: Status = .off) -> LoginItemModel {
        LoginItemModel(service: MemoryLoginItem(status: status))
    }
}

/// O que o app usa do `SMAppService.mainApp`.
@MainActor
protocol LoginItemService: AnyObject {
    var status: LoginItemModel.Status { get }
    func register() throws
    func unregister() throws
    func openSystemSettings()
}

@MainActor
final class SystemLoginItem: LoginItemService {
    var status: LoginItemModel.Status {
        switch SMAppService.mainApp.status {
        case .enabled: .on
        case .requiresApproval: .requiresApproval
        default: .off
        }
    }

    func register() throws { try SMAppService.mainApp.register() }
    func unregister() throws { try SMAppService.mainApp.unregister() }
    func openSystemSettings() { SMAppService.openSystemSettingsLoginItems() }
}

/// O item de início de mentira: guarda o estado na memória e anota cada pedido.
@MainActor
final class MemoryLoginItem: LoginItemService {
    var status: LoginItemModel.Status
    /// O erro que o próximo pedido devolve, para ver a recusa do sistema.
    var failure: (any Error)?
    /// Cada pedido, na ordem: "register", "unregister", "settings".
    private(set) var calls: [String] = []

    init(status: LoginItemModel.Status = .off) {
        self.status = status
    }

    func register() throws {
        calls.append("register")
        if let failure { throw failure }
        status = .on
    }

    func unregister() throws {
        calls.append("unregister")
        if let failure { throw failure }
        status = .off
    }

    func openSystemSettings() {
        calls.append("settings")
    }
}

extension LoginItemModel {
    var presentationState: LoginItemPresentation.State {
        guard isSupported else { return .unsupported }
        return switch status {
        case .off: .off
        case .on: .on
        case .requiresApproval: .needsApproval
        }
    }
}
