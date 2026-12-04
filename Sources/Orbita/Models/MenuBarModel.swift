import Foundation
import Observation
import OrbitaCore
import OrbitaDesign

/// O painel da barra de menus (fase 6, decisão 2): o estado do Lume, os limites do Claude Code
/// (fase 7), os agentes e os pedidos que esperam você. O sistema sai do `SystemModel` e os
/// limites do `PlanUsageModel`, os mesmos da janela.
@Observable
@MainActor
final class MenuBarModel {
    /// As seções do painel, na ordem.
    enum Section: Hashable, Sendable {
        case lume, claudeCode, agents, approvals
    }

    enum LumeState: Equatable, Sendable {
        case online, connecting
        case offline(String)
    }

    struct AgentRow: Identifiable, Hashable {
        let manifest: AgentManifest
        let status: AgentStatus
        var id: AgentID { manifest.id }
    }

    /// Pedidos com botão no painel; o resto fica atrás de "Ver todos".
    static let approvalLimit = 3
    /// Agentes listados; além disso, "+ N agentes" leva à janela.
    static let agentLimit = 10

    @ObservationIgnored let system: SystemModel
    @ObservationIgnored let plan: PlanUsageModel
    /// "Abrir ao iniciar sessão", no rodapé do painel.
    @ObservationIgnored let loginItem: LoginItemModel
    /// `true` quando o sistema recusou o registro do ⌥Espaço: o painel de comando segue abrindo
    /// por aqui, e a linha do rodapé avisa.
    var shortcutUnavailable = false

    /// Sem `plan`, cria um e já o põe para ouvir; sem `loginItem`, um só na memória (os testes e
    /// as prévias nunca tocam nos itens de início).
    init(system: SystemModel, plan: PlanUsageModel? = nil, loginItem: LoginItemModel? = nil) {
        self.system = system
        self.loginItem = loginItem ?? .inMemory()
        if let plan {
            self.plan = plan
        } else {
            let own = PlanUsageModel(system: system)
            own.start()
            self.plan = own
        }
    }

    var lume: LumeState {
        switch system.connection {
        case .connected: .online
        case .connecting: .connecting
        case .unavailable(let reason): .offline(reason)
        }
    }

    var isOnline: Bool { lume == .online }

    /// "3 em órbita · 1 em eclipse"; fora do ar, o motivo.
    var lumeDetail: String {
        switch lume {
        case .connecting:
            return "Conectando ao Helper…"
        case .offline(let reason):
            return reason
        case .online:
            let counts = system.orbitCounts
            var parts = ["\(counts.active) em órbita"]
            if counts.paused > 0 { parts.append("\(counts.paused) em eclipse") }
            if counts.stopped > 0 { parts.append("\(counts.stopped) sem orçamento") }
            return parts.joined(separator: " · ")
        }
    }

    var sections: [Section] {
        guard isOnline else { return [.lume] }
        var list: [Section] = [.lume, .claudeCode]
        if !system.agents.isEmpty { list.append(.agents) }
        if pendingCount > 0 { list.append(.approvals) }
        return list
    }

    // MARK: Agentes

    /// Quem precisa de você primeiro: pede você, falhando, sem orçamento; depois os em órbita e
    /// os em eclipse. Dentro de cada grupo, a ordem do sistema.
    private var sortedAgents: [AgentRow] {
        let rows = system.agents.map { AgentRow(manifest: $0, status: system.status(of: $0.id)) }
        return rows.enumerated().sorted { left, right in
            let (a, b) = (Self.rank(left.element.status), Self.rank(right.element.status))
            return a == b ? left.offset < right.offset : a < b
        }.map(\.element)
    }

    var agents: [AgentRow] { Array(sortedAgents.prefix(Self.agentLimit)) }
    var hiddenAgents: Int { max(0, system.agents.count - Self.agentLimit) }

    private static func rank(_ status: AgentStatus) -> Int {
        switch status {
        case .waitingForYou: 0
        case .failing: 1
        case .budgetExceeded: 2
        case .orbiting: 3
        case .eclipse: 4
        }
    }

    // MARK: Aguardando você

    var pendingCount: Int { system.snapshot.pendingApprovals.count }
    var approvals: [ApprovalRequest] { Array(system.snapshot.pendingApprovals.prefix(Self.approvalLimit)) }
    var hiddenApprovals: Int { max(0, pendingCount - Self.approvalLimit) }

    /// Os pedidos ao lado do ícone da barra: "◐ 2", o símbolo de "pede você", para o número não
    /// se confundir com a porcentagem do anel. `nil` sem pedidos.
    var badge: String? { pendingCount > 0 ? "◐ \(pendingCount)" : nil }

    // MARK: Anel do Claude Code

    /// O limite que o anel do ícone segue; `nil` mostra a estrela sem anel.
    var ringLimit: PlanLimit? { isOnline ? plan.ringLimit : nil }

    /// De 0 a 1; `nil` sem leitura.
    var ringFraction: Double? { ringLimit.map { min(max($0.fraction, 0), 1) } }

    /// "42%" ao lado do anel, se a preferência pede.
    var ringText: String? {
        guard let ringLimit, plan.state.preferences.showsPercent else { return nil }
        return PlanUsagePresentation.ringText(ringLimit)
    }

    /// O que o VoiceOver lê no ícone da barra: "Órbita, sessão do Claude Code 42 por cento usada,
    /// 2 pedidos aguardando você".
    var spokenStatus: String {
        switch lume {
        case .connecting: return "Órbita, conectando"
        case .offline: return "Órbita, Helper fora do ar"
        case .online:
            var parts = ["Órbita"]
            if let ringLimit { parts.append(PlanUsagePresentation.spokenRing(ringLimit)) }
            parts.append(pendingCount == 0 ? lumeDetail
                : "\(pendingCount) \(pendingCount == 1 ? "pedido aguardando" : "pedidos aguardando") você")
            return parts.joined(separator: ", ")
        }
    }

    func planet(of approval: ApprovalRequest) -> String {
        system.agents.first { $0.id == approval.agent }?.planet ?? approval.agent.rawValue.capitalized
    }

    func isBusy(_ approval: ApprovalRequest) -> Bool {
        system.busy.contains(approval.agent)
    }

    /// O mesmo pedido do botão do app: aprovar pelo menu tem o mesmo efeito.
    func resolve(_ approval: ApprovalRequest, approve: Bool) async {
        await system.resolve(approval, approve: approve)
    }

    /// Abre a janela com o planeta selecionado.
    func select(_ agent: AgentID) {
        system.selection = agent
    }
}
