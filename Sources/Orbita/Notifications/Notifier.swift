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

    static func id(of approval: ApprovalRequest.ID) -> String { "pedido:\(approval.uuidString)" }
    static func id(of alert: AlertNotice) -> String { "alerta:\(alert.id.uuidString)" }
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

/// Decide o que vira notificação e o que cada resposta faz (fase 6, decisão 4).
///
/// - Pedido novo em "Aguardando você": notificação com Aprovar e Recusar. Resolvido em outro
///   lugar, a notificação sai. Os pedidos que já esperavam quando o app abriu não notificam:
///   aparecem na barra de menus e na janela.
/// - Alerta publicado: só o nível URGENTE notifica, com o título e sem o corpo.
/// - Aprovar e Recusar mandam o mesmo `resolveApproval` do botão do app.
@MainActor
final class Notifier {
    private let system: SystemModel
    private let center: any NotificationCenterClient
    private let navigate: @MainActor (AppDestination) -> Void
    /// Os pedidos pendentes na última conferência. `nil` até a primeira conexão.
    private var known: Set<ApprovalRequest.ID>?
    private var listener: Task<Void, Never>?
    private var isRunning = false
    /// Quanto esperar o Helper quando a resposta chega antes da conexão (app recém-aberto pela notificação).
    private let connectTimeout: Duration

    init(
        system: SystemModel, center: any NotificationCenterClient, connectTimeout: Duration = .seconds(15),
        navigate: @escaping @MainActor (AppDestination) -> Void
    ) {
        self.system = system
        self.center = center
        self.connectTimeout = connectTimeout
        self.navigate = navigate
    }

    /// Pede a permissão e passa a acompanhar os pedidos e os alertas.
    func start() {
        guard !isRunning else { return }
        isRunning = true
        let updates = system.hub.stream()
        listener = Task { [weak self] in
            _ = await self?.center.requestAuthorization()
            for await update in updates {
                guard let self else { return }
                if case .alertRaised(let alert) = update { self.raise(alert) }
            }
        }
        sync()
        watch()
    }

    func stop() {
        isRunning = false
        listener?.cancel()
        listener = nil
    }

    // MARK: Pedidos

    /// Refaz a conferência toda vez que os pedidos ou a conexão mudam.
    private func watch() {
        withObservationTracking {
            _ = system.snapshot.pendingApprovals
            _ = system.connection
        } onChange: { [weak self] in
            Task { @MainActor in
                guard let self, self.isRunning else { return }
                self.sync()
                self.watch()
            }
        }
    }

    private func sync() {
        guard system.connection == .connected else { return }
        let pending = system.snapshot.pendingApprovals
        let ids = Set(pending.map(\.id))
        guard let known else {
            // Primeira conexão: o que já esperava não notifica.
            self.known = ids
            return
        }
        for approval in pending where !known.contains(approval.id) {
            center.post(notification(for: approval))
        }
        let gone = known.subtracting(ids)
        if !gone.isEmpty { center.remove(gone.map(OrbitaNotification.id(of:)).sorted()) }
        self.known = ids
    }

    private func planet(of agent: AgentID?) -> String {
        guard let agent else { return "Órbita" }
        return system.agents.first { $0.id == agent }?.planet ?? agent.rawValue.capitalized
    }

    func notification(for approval: ApprovalRequest) -> OrbitaNotification {
        OrbitaNotification(
            id: OrbitaNotification.id(of: approval.id), category: .approval,
            title: "\(planet(of: approval.agent)) pede",
            body: [approval.title, approval.notice].compactMap { $0 }.joined(separator: "\n")
        )
    }

    // MARK: Alertas

    private func raise(_ alert: AlertNotice) {
        // ATENÇÃO fica no log; só o URGENTE interrompe.
        guard alert.level == .urgent else { return }
        center.post(notification(for: alert))
    }

    func notification(for alert: AlertNotice) -> OrbitaNotification {
        var info = ["correlacao": alert.correlationID.uuidString]
        if let agent = alert.agent { info["agente"] = agent.rawValue }
        // Só o título: o corpo do alerta pode trazer o texto da mensagem, e a notificação
        // aparece com a tela bloqueada.
        return OrbitaNotification(
            id: OrbitaNotification.id(of: alert), category: .alert,
            title: "\(planet(of: alert.agent)) · urgente", body: alert.title, info: info, hasSound: true
        )
    }

    // MARK: Respostas

    /// Você respondeu a uma notificação: pelo botão (Aprovar, Recusar) ou clicando no corpo.
    func respond(to id: String, action: NotificationAction, info: [String: String] = [:]) async {
        if id.hasPrefix("pedido:") {
            guard let approval = UUID(uuidString: String(id.dropFirst("pedido:".count))) else { return }
            switch action {
            case .open:
                navigate(.route(.aguardando))
            case .approve, .reject:
                await resolve(approval, approve: action == .approve)
            }
        } else if id.hasPrefix("alerta:"), action == .open {
            navigate(.decision(agent: info["agente"].map { AgentID($0) }, correlation: info["correlacao"].flatMap { UUID(uuidString: $0) }))
        }
    }

    private func resolve(_ id: ApprovalRequest.ID, approve: Bool) async {
        // O app pode ter acabado de abrir por causa da notificação: espera o Helper.
        let deadline = ContinuousClock.now + connectTimeout
        while system.connection != .connected, ContinuousClock.now < deadline {
            try? await Task.sleep(for: .milliseconds(50))
        }
        guard let approval = system.snapshot.pendingApprovals.first(where: { $0.id == id }) else {
            // Já resolvido em outro lugar (ou o Helper não respondeu): a notificação não vale mais.
            center.remove([OrbitaNotification.id(of: id)])
            if system.connection != .connected { navigate(.route(.aguardando)) }
            return
        }
        await system.resolve(approval, approve: approve)
        // O Helper recusou: a janela abre no pedido, com o motivo.
        if system.snapshot.pendingApprovals.contains(where: { $0.id == id }) { navigate(.route(.aguardando)) }
    }
}
