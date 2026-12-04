import AppKit
import Testing
@testable import Orbita

@MainActor
@Suite("Aberto pelo login")
struct LoginLaunchTests {
    private func openEvent(_ id: AEEventID = AEEventID(kAEOpenApplication), loginItem: Bool) -> NSAppleEventDescriptor {
        let event = NSAppleEventDescriptor(
            eventClass: AEEventClass(kCoreEventClass), eventID: id, targetDescriptor: nil,
            returnID: AEReturnID(kAutoGenerateReturnID), transactionID: AETransactionID(kAnyTransactionID)
        )
        if loginItem {
            event.setParam(NSAppleEventDescriptor(enumCode: OSType(keyAELaunchedAsLogInItem)), forKeyword: AEKeyword(keyAEPropData))
        }
        return event
    }

    @Test("Só a abertura com o sinal de item de início conta como login")
    func detectsLoginItemLaunch() {
        #expect(LoginLaunch.isLoginLaunch(openEvent(loginItem: true)))
        // Finder, Dock e `open` mandam a abertura sem o sinal.
        #expect(!LoginLaunch.isLoginLaunch(openEvent(loginItem: false)))
        // Reabrir o app que já está aberto não é login, mesmo com o sinal.
        #expect(!LoginLaunch.isLoginLaunch(openEvent(AEEventID(kAEReopenApplication), loginItem: true)))
        #expect(!LoginLaunch.isLoginLaunch(nil))
    }

    @Test("Fecha só a primeira janela que aparece sozinha; a que você pede fica, mesmo sem janela antes")
    func hidesOnlyTheFirstUnaskedWindow() {
        var hiding = LoginLaunch.Hiding()
        let unarmed = hiding.shouldHide()
        #expect(!unarmed, "aberto sem ser pelo login, nenhuma janela fecha")

        hiding.arm()
        let first = hiding.shouldHide()
        let second = hiding.shouldHide()
        #expect(first, "a janela que o SwiftUI cria sozinho fecha")
        #expect(!second, "só a primeira")

        // O SwiftUI não criou a janela (estava fechada quando o app saiu) e você a pede pelo painel.
        hiding.arm()
        hiding.userOpened()
        let asked = hiding.shouldHide()
        #expect(!asked)
    }
}
