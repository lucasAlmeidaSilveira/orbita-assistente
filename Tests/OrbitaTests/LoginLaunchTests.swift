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
}
