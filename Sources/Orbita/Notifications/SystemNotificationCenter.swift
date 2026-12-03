import AppKit
import Foundation
import UserNotifications

/// A central de notificações do macOS. Só existe com o app empacotado: sem `.app`
/// (`swift run`, `.build/debug/Orbita`) a `UNUserNotificationCenter` não tem a quem pertencer.
@MainActor
final class SystemNotificationCenter: NotificationCenterClient {
    private let center = UNUserNotificationCenter.current()
    private let delegate: Delegate

    /// `nil` quando o processo não tem pacote: aí não há notificação.
    static func make(onResponse: @escaping @MainActor (String, NotificationAction, [String: String]) async -> Void) -> SystemNotificationCenter? {
        guard Bundle.main.bundleIdentifier != nil else { return nil }
        return SystemNotificationCenter(onResponse: onResponse)
    }

    private init(onResponse: @escaping @MainActor (String, NotificationAction, [String: String]) async -> Void) {
        delegate = Delegate(onResponse: onResponse)
        center.delegate = delegate
        let approve = UNNotificationAction(identifier: NotificationAction.approve.rawValue, title: "Aprovar", options: [])
        let reject = UNNotificationAction(identifier: NotificationAction.reject.rawValue, title: "Recusar", options: [])
        center.setNotificationCategories([
            UNNotificationCategory(identifier: OrbitaNotification.Category.approval.rawValue, actions: [approve, reject], intentIdentifiers: []),
            UNNotificationCategory(identifier: OrbitaNotification.Category.alert.rawValue, actions: [], intentIdentifiers: []),
        ])
    }

    func requestAuthorization() async -> Bool {
        (try? await center.requestAuthorization(options: [.alert, .sound])) ?? false
    }

    func post(_ notification: OrbitaNotification) {
        let content = UNMutableNotificationContent()
        content.title = notification.title
        content.body = notification.body
        content.categoryIdentifier = notification.category.rawValue
        content.userInfo = notification.info
        if notification.hasSound { content.sound = .default }
        let request = UNNotificationRequest(identifier: notification.id, content: content, trigger: nil)
        // Sem permissão o sistema descarta: não há o que tratar, então nada de bloco de resposta
        // (ele rodaria fora da main thread).
        center.add(request, withCompletionHandler: nil)
    }

    func remove(_ ids: [String]) {
        center.removeDeliveredNotifications(withIdentifiers: ids)
        center.removePendingNotificationRequests(withIdentifiers: ids)
    }

    /// Recebe as respostas do sistema, que chegam fora da main thread.
    private final class Delegate: NSObject, UNUserNotificationCenterDelegate, Sendable {
        private let onResponse: @MainActor (String, NotificationAction, [String: String]) async -> Void

        init(onResponse: @escaping @MainActor (String, NotificationAction, [String: String]) async -> Void) {
            self.onResponse = onResponse
        }

        func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse) async {
            let id = response.notification.request.identifier
            let action: NotificationAction? = switch response.actionIdentifier {
            case UNNotificationDefaultActionIdentifier: .open
            case UNNotificationDismissActionIdentifier: nil
            default: NotificationAction(rawValue: response.actionIdentifier)
            }
            guard let action else { return }
            var info: [String: String] = [:]
            for (key, value) in response.notification.request.content.userInfo {
                if let key = key as? String, let value = value as? String { info[key] = value }
            }
            await onResponse(id, action, info)
        }

        /// Com o app na frente, o pedido já está na tela: vai só para a lista da Central.
        /// O alerta urgente aparece sempre.
        func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification) async -> UNNotificationPresentationOptions {
            let isAlert = notification.request.content.categoryIdentifier == OrbitaNotification.Category.alert.rawValue
            if isAlert { return [.banner, .list, .sound] }
            let isActive = await MainActor.run { NSApp.isActive }
            return isActive ? [.list] : [.banner, .list]
        }
    }
}
