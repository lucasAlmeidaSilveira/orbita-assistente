import AppKit
import Foundation
import Observation
import OrbitaCore
import OrbitaDesign

/// O Orbita antigo (`/Applications/Orbita.app`, `io.github.lucasalmeidasilveira.orbita`) e a saída
/// dele (fase 7, decisão 9). Ele é achado pelo bundle id, nunca pelo nome do processo: os dois apps
/// se chamam Orbita. Nada encerra nem vai para o Lixo sem o seu clique na confirmação.
///
/// O aviso fica no alto de Fontes até "Agora não"; depois, uma linha no fim da tela com o mesmo
/// botão. Na primeira abertura com o antigo presente, a janela abre em Fontes; depois que o aviso
/// apareceu, não abre mais por ele.
@Observable
@MainActor
final class LegacyAppModel {
    enum Phase: Equatable, Sendable {
        case idle, working
        case failed(String)
        /// Foi para o Lixo: o aviso vira o recado do Lixo até o app fechar.
        case trashed
    }

    enum Key {
        static let dismissed = "legacyApp.dismissed"
        static let noticeShown = "legacyApp.noticeShown"
    }

    /// Quanto o antigo tem para encerrar antes de desistirmos (e nada ir para o Lixo).
    static let quitTimeout: Duration = .seconds(5)

    /// O app antigo achado; `nil` sem ele.
    private(set) var presence: LegacyAppPresence?
    private(set) var phase: Phase
    /// "Agora não".
    private(set) var isDismissed: Bool
    /// O aviso já apareceu numa janela.
    private(set) var hasShownNotice: Bool

    @ObservationIgnored private let control: any LegacyAppControl
    /// Onde "Agora não" e "já apareceu" ficam guardados. `nil` na demonstração e nas capturas.
    @ObservationIgnored private let defaults: UserDefaults?

    init(control: any LegacyAppControl, defaults: UserDefaults?, phase: Phase = .idle, isDismissed: Bool = false) {
        self.control = control
        self.defaults = defaults
        self.phase = phase
        self.isDismissed = isDismissed || defaults?.bool(forKey: Key.dismissed) == true
        self.hasShownNotice = defaults?.bool(forKey: Key.noticeShown) == true
        presence = phase == .trashed ? nil : control.find()
    }

    /// Sem app antigo: as prévias e os testes que não falam dele.
    static func absent() -> LegacyAppModel {
        LegacyAppModel(control: MemoryLegacyApp(presence: nil), defaults: nil)
    }

    /// O aviso no alto de Fontes.
    var showsNotice: Bool { presence != nil && !isDismissed && phase != .trashed }
    /// A linha no fim de Fontes, depois de "Agora não".
    var showsLine: Bool { presence != nil && isDismissed && phase != .trashed }
    var showsTrashedNote: Bool { phase == .trashed }

    /// Para o aviso e a linha.
    var noticePhase: LegacyAppPhase {
        switch phase {
        case .idle, .trashed: .idle
        case .working: .working
        case .failed(let reason): .failed(reason)
        }
    }

    /// O caminho que vai para o Lixo, na confirmação.
    var path: String { presence?.url.path ?? SystemLegacyApp.installedURL.path }

    /// Procura de novo (ao abrir Fontes): ele pode ter sido apagado à mão.
    func refresh() {
        guard phase != .working, phase != .trashed else { return }
        presence = control.find()
    }

    /// Na abertura do app (não pelo login nem numa captura): abrir a janela em Fontes? Só com o
    /// antigo presente e enquanto o aviso não apareceu.
    func opensSourcesAtLaunch() -> Bool {
        refresh()
        return showsNotice && !hasShownNotice
    }

    /// O aviso apareceu numa janela: a janela não abre mais sozinha por ele.
    func noticeDidAppear() {
        guard showsNotice, !hasShownNotice else { return }
        hasShownNotice = true
        defaults?.set(true, forKey: Key.noticeShown)
    }

    /// "Agora não": o aviso sai do alto e fica a linha no fim de Fontes.
    func dismiss() {
        guard phase != .working else { return }
        isDismissed = true
        defaults?.set(true, forKey: Key.dismissed)
        if case .failed = phase { phase = .idle }
    }

    /// Depois da confirmação: pede ao antigo que encerre (como o ⌘Q dele), espera até 5 s e só
    /// então move o app para o Lixo. Se ele não encerrar, nada vai para o Lixo e o motivo aparece.
    func retire() async {
        guard let presence, phase != .working else { return }
        phase = .working
        guard await control.quit(timeout: Self.quitTimeout) else {
            phase = .failed(LegacyAppPresentation.didNotQuit)
            return
        }
        do {
            try control.moveToTrash(presence.url)
            self.presence = nil
            phase = .trashed
        } catch {
            phase = .failed(LegacyAppPresentation.trashFailed(error.localizedDescription))
        }
    }
}

/// O Orbita antigo achado.
struct LegacyAppPresence: Equatable, Sendable {
    /// O pacote que vai para o Lixo: `/Applications/Orbita.app`.
    let url: URL
    let isRunning: Bool

    static let sample = LegacyAppPresence(url: SystemLegacyApp.installedURL, isRunning: true)
}

/// O que o app faz com o Orbita antigo. O de verdade é o `SystemLegacyApp`; testes, prévias e a
/// demonstração usam o `MemoryLegacyApp`, que nunca toca no app de verdade.
@MainActor
protocol LegacyAppControl: AnyObject {
    func find() -> LegacyAppPresence?
    /// Pede a cada cópia aberta que encerre e diz se todas saíram dentro do prazo.
    func quit(timeout: Duration) async -> Bool
    func moveToTrash(_ url: URL) throws
}

/// O Orbita antigo de verdade. Só o bundle id identifica o app e o processo: o nome do processo é
/// o mesmo deste app.
@MainActor
final class SystemLegacyApp: LegacyAppControl {
    nonisolated static let bundleIdentifier = LegacyPlanSettings.domain
    nonisolated static let installedURL = URL(fileURLWithPath: "/Applications/Orbita.app")

    /// Instalado é `/Applications/Orbita.app` com o bundle id antigo, lido do Info.plist (o
    /// `Bundle` guarda em cache e continuaria vendo o pacote depois do Lixo).
    func find() -> LegacyAppPresence? {
        let info = Self.installedURL.appending(path: "Contents/Info.plist")
        guard let plist = NSDictionary(contentsOf: info), plist["CFBundleIdentifier"] as? String == Self.bundleIdentifier else {
            return nil
        }
        return LegacyAppPresence(url: Self.installedURL, isRunning: !running().isEmpty)
    }

    private func running() -> [NSRunningApplication] {
        NSRunningApplication.runningApplications(withBundleIdentifier: Self.bundleIdentifier)
    }

    /// `terminate()` é o pedido normal de encerrar, o mesmo do ⌘Q dele: nunca à força.
    func quit(timeout: Duration) async -> Bool {
        let apps = running()
        for app in apps { app.terminate() }
        let deadline = ContinuousClock.now + timeout
        while apps.contains(where: { !$0.isTerminated }) {
            guard ContinuousClock.now < deadline else { return false }
            try? await Task.sleep(for: .milliseconds(100))
        }
        return true
    }

    /// Para o Lixo, de onde dá para tirar.
    func moveToTrash(_ url: URL) throws {
        try FileManager.default.trashItem(at: url, resultingItemURL: nil)
    }
}

/// Um Orbita antigo de mentira: testes, prévias e demonstração.
@MainActor
final class MemoryLegacyApp: LegacyAppControl {
    var presence: LegacyAppPresence?
    /// Se ele encerra quando pedido.
    var quits: Bool
    var trashError: (any Error)?
    /// O que foi pedido, na ordem: "quit" e "trash <caminho>".
    private(set) var calls: [String] = []

    init(presence: LegacyAppPresence? = .sample, quits: Bool = true, trashError: (any Error)? = nil) {
        self.presence = presence
        self.quits = quits
        self.trashError = trashError
    }

    func find() -> LegacyAppPresence? { presence }

    func quit(timeout: Duration) async -> Bool {
        calls.append("quit")
        if quits, let presence { self.presence = LegacyAppPresence(url: presence.url, isRunning: false) }
        return quits
    }

    func moveToTrash(_ url: URL) throws {
        calls.append("trash \(url.path)")
        if let trashError { throw trashError }
        presence = nil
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

    /// A oferta no aviso do Orbita antigo, ligada a este item.
    var offer: LoginOffer {
        LoginOffer(state: presentationState, problem: problem, toggle: { [self] in toggle() }, approve: { [self] in openSystemSettings() })
    }
}
