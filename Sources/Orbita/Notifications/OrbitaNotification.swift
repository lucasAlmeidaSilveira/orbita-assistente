import Foundation
import Observation
import OrbitaCore

/// Uma notificação do Órbita, antes de virar notificação do sistema.
struct OrbitaNotification: Hashable, Sendable {
    /// "PEDIDO" tem as ações Aprovar e Recusar; "ALERTA" só abre o log.
    enum Category: String, Sendable {
        case approval = "PEDIDO"
        case alert = "ALERTA"
    }

    /// "pedido:<id do pedido>" ou "alerta:<id do evento>": é por ele que a notificação é retirada.
    let id: String
    let category: Category
    let title: String
    let body: String
    /// O que a resposta precisa para saber aonde ir, mesmo depois de o app reabrir.
    var info: [String: String] = [:]
    var hasSound = false
}

/// O que você fez com a notificação.
enum NotificationAction: String, Sendable {
    case approve = "APROVAR"
    case reject = "RECUSAR"
    /// Clicou no corpo.
    case open
}

/// O que o app pede à central de notificações. A de verdade é a do sistema
/// (`SystemNotificationCenter`); os testes usam uma de mentira.
@MainActor
protocol NotificationCenterClient: AnyObject {
    /// Pede a permissão (na primeira vez, o sistema pergunta). Devolve se pode notificar.
    func requestAuthorization() async -> Bool
    func post(_ notification: OrbitaNotification)
    func remove(_ ids: [String])
}
