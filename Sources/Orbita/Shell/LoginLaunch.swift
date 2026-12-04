import AppKit

/// Saber se o app foi aberto pelo login (fase 7, decisão 8): aberto como item de início, ele sobe
/// só na barra de menus, sem janela. O sinal é o evento de abertura que o macOS manda ao item de
/// início (`keyAELaunchedAsLogInItem`). Aberto pelo Finder, pelo Dock ou por `open`, o evento não
/// tem esse sinal e a janela abre como sempre. Se um dia o macOS deixar de mandá-lo no login, a
/// janela abre também, que é o de antes: nada quebra.
enum LoginLaunch {
    /// Só vale durante `applicationDidFinishLaunching`, enquanto o evento de abertura é o atual.
    @MainActor
    static func isLoginLaunch(_ event: NSAppleEventDescriptor? = NSAppleEventManager.shared().currentAppleEvent) -> Bool {
        guard let event, event.eventClass == AEEventClass(kCoreEventClass), event.eventID == AEEventID(kAEOpenApplication) else {
            return false
        }
        return event.paramDescriptor(forKeyword: AEKeyword(keyAEPropData))?.enumCodeValue == OSType(keyAELaunchedAsLogInItem)
    }
}
