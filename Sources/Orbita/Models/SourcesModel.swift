import Foundation
import Observation
import OrbitaCore
import OrbitaDesign

/// A tela Fontes (fase 7): o Claude Code (pelo `PlanUsageModel`, o mesmo da barra de menus), o
/// estado do WhatsApp, cuja conexão continua na configuração do agente que escuta, e o aviso do
/// Orbita antigo (com a oferta de abrir ao iniciar sessão, o mesmo item do painel da barra). Só pede
/// ao Helper: nada aqui lê credencial ou chama modelo.
@Observable
@MainActor
final class SourcesModel {
    @ObservationIgnored let system: SystemModel
    @ObservationIgnored let plan: PlanUsageModel
    @ObservationIgnored let legacy: LegacyAppModel
    @ObservationIgnored let loginItem: LoginItemModel
    /// `nil` enquanto o estado não chegou.
    private(set) var whatsapp: WhatsAppStatus?

    init(system: SystemModel, plan: PlanUsageModel, legacy: LegacyAppModel? = nil, loginItem: LoginItemModel? = nil) {
        self.system = system
        self.plan = plan
        self.legacy = legacy ?? .absent()
        self.loginItem = loginItem ?? .inMemory()
    }

    // MARK: WhatsApp

    func loadWhatsApp() async {
        guard system.connection == .connected else { return }
        if case .whatsapp(let fresh)? = try? await system.client.send(.whatsappStatus) { whatsapp = fresh }
    }

    /// Acompanha os avisos do Helper enquanto a tela está aberta.
    func follow(_ updates: AsyncStream<RuntimeUpdate>) async {
        for await update in updates {
            if case .whatsapp(let fresh) = update { whatsapp = fresh }
        }
    }

    /// O agente que escuta o WhatsApp: o botão do cartão abre a conexão na configuração dele.
    var whatsappListener: AgentManifest? {
        system.agents.first { $0.sources.contains { $0.source == .whatsapp } }
    }

    // MARK: Claude Code

    /// As ligações que saem do Claude Code e entregam agora: não pausadas e com o agente em órbita.
    var claudeCodeLinks: [SourcesPresentation.Link] {
        system.snapshot.trajectories.compactMap { trajectory in
            guard trajectory.from == .source(.claudeCode), !trajectory.isPaused,
                  let agent = system.agents.first(where: { $0.id == trajectory.to }), agent.isEnabled
            else { return nil }
            return SourcesPresentation.Link(planet: agent.planet, threshold: TrajectoryRules.threshold(of: trajectory))
        }
    }

    var routes: String { SourcesPresentation.routes(claudeCodeLinks) }

    func connect() async { await plan.connect() }
    func disconnect() async { await plan.disconnect() }
    func refreshNow() async { await plan.refreshNow() }
    func setPreferences(_ preferences: PlanUsagePreferences) async { await plan.setPreferences(preferences) }
}
