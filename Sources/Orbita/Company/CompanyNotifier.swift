import Foundation
import Observation
import OrbitaCore
import OrbitaDesign

/// As notificações da empresa: uma proposta nova (com Aprovar e Recusar), uma conversa que a
/// trava pausou e o fim do deploy de um PR que teve merge pelo Órbita. O que já esperava quando o app abriu não notifica: está na barra lateral e na
/// barra de menus. Aprovar e Recusar mandam a mesma resposta do cartão.
@MainActor
final class CompanyNotifier {
    private let model: CompanyModel
    private let navigate: @MainActor (AppDestination) -> Void
    private var center: (any NotificationCenterClient)?
    /// As propostas que notificaram e ainda esperam.
    private var posted: Set<UUID> = []
    /// Dessas, as que o retrato já mostrou esperando: o aviso da proposta chega antes do retrato
    /// que a traz, e só a que já foi vista some quando deixa de esperar.
    private var seen: Set<UUID> = []
    private var isRunning = false
    /// A órbita da empresa, que vai com cada notificação para a resposta voltar a ela.
    private let orbit: OrbitID
    /// O nome dela no título, quando há mais de uma.
    private let orbitName: @MainActor () -> String?
    /// Quanto esperar o Helper quando a resposta chega antes da conexão (app recém-aberto pela notificação).
    private let connectTimeout: Duration

    static func id(of proposal: UUID) -> String { "proposta:\(proposal.uuidString)" }
    static func id(ofPaused conversation: UUID) -> String { "pausa:\(conversation.uuidString)" }
    static func id(ofDeploy url: String) -> String { "deploy:\(url)" }

    /// A órbita de uma notificação. As de antes de haver várias são da original.
    static func orbit(in info: [String: String]) -> OrbitID { info[orbitKey].map { OrbitID($0) } ?? .origin }
    private static let orbitKey = "orbita"

    init(
        model: CompanyModel, orbit: OrbitID = .origin, orbitName: @escaping @MainActor () -> String? = { nil },
        connectTimeout: Duration = .seconds(15), navigate: @escaping @MainActor (AppDestination) -> Void
    ) {
        self.model = model
        self.orbit = orbit
        self.orbitName = orbitName
        self.connectTimeout = connectTimeout
        self.navigate = navigate
    }

    /// Pede a permissão e passa a ouvir as propostas e as pausas.
    func start(center: any NotificationCenterClient) {
        guard !isRunning else { return }
        isRunning = true
        self.center = center
        Task { _ = await center.requestAuthorization() }
        model.onProposal = { [weak self] proposal in self?.raise(proposal) }
        model.onPaused = { [weak self] conversation in self?.raise(paused: conversation) }
        model.onDeploy = { [weak self] report in self?.raise(deploy: report) }
        watch()
    }

    func stop() {
        isRunning = false
        model.onProposal = nil
        model.onPaused = nil
        model.onDeploy = nil
    }

    /// A órbita foi apagada: nada dela espera mais resposta.
    func retire() {
        stop()
        center?.remove(posted.map(Self.id(of:)).sorted())
    }

    // MARK: O que notifica

    private func post(id: String, category: OrbitaNotification.Category, title: String, body: String, conversation: UUID) {
        var info = ["conversa": conversation.uuidString]
        if orbit != .origin { info[Self.orbitKey] = orbit.rawValue }
        center?.post(OrbitaNotification(
            id: id, category: category, title: orbitName().map { "\(title) · \($0)" } ?? title, body: body, info: info
        ))
    }

    private func raise(_ proposal: Proposal) {
        guard isRunning, proposal.state == .pending else { return }
        let author = CompanyPresentation.origin(proposal.author) { self.model.agent($0)?.planet }
        // Na decisão o título é fixo e a pergunta está no detalhe.
        let isDecision: Bool = if case .decision = proposal.kind { true } else { false }
        posted.insert(proposal.id)
        post(
            id: Self.id(of: proposal.id), category: .approval, title: "\(author) pede você",
            body: isDecision ? proposal.detail : proposal.title, conversation: proposal.conversationID
        )
    }

    private func raise(paused conversation: Conversation) {
        guard isRunning else { return }
        post(
            id: Self.id(ofPaused: conversation.id), category: .alert, title: "Conversa pausada",
            body: "# \(conversation.topic ?? "Conversa"): \(Conversation.streakLimit) mensagens seguidas da equipe sem proposta. Escreva nela ou continue.",
            conversation: conversation.id
        )
    }

    /// O deploy terminou (ou o Órbita parou de ler). O clique abre a conversa da demanda.
    private func raise(deploy report: DeployReport) {
        guard isRunning, let text = CompanyPresentation.deployNotification(report) else { return }
        post(
            id: Self.id(ofDeploy: report.request.url), category: .alert, title: text.title, body: text.body,
            conversation: report.conversationID
        )
    }

    /// Proposta respondida em outro lugar (o cartão, a tela Propostas): a notificação sai.
    private func watch() {
        withObservationTracking {
            _ = model.snapshot.proposals
        } onChange: { [weak self] in
            Task { @MainActor in
                guard let self, self.isRunning else { return }
                self.sync()
                self.watch()
            }
        }
    }

    private func sync() {
        guard model.isConnected else { return }
        let pending = Set(model.snapshot.proposals.map(\.id))
        seen.formUnion(posted.intersection(pending))
        let gone = seen.subtracting(pending)
        guard !gone.isEmpty else { return }
        posted.subtract(gone)
        seen.subtract(gone)
        center?.remove(gone.map(Self.id(of:)).sorted())
    }

    // MARK: Respostas

    /// Você respondeu a uma notificação: pelo botão (Aprovar, Recusar) ou clicando no corpo.
    func respond(to id: String, action: NotificationAction, info: [String: String] = [:]) async {
        let conversation = info["conversa"].flatMap { UUID(uuidString: $0) }
        if id.hasPrefix("proposta:"), let proposal = UUID(uuidString: String(id.dropFirst("proposta:".count))) {
            switch action {
            case .open: navigate(.proposals)
            case .approve, .reject: await answer(proposal, with: action == .approve ? .approve : .reject)
            }
        } else if id.hasPrefix("pausa:") || id.hasPrefix("deploy:"), action == .open, let conversation {
            navigate(.conversation(conversation))
        }
    }

    private func answer(_ id: UUID, with answer: ProposalAnswer) async {
        // O app pode ter acabado de abrir por causa da notificação: espera o Helper.
        let deadline = ContinuousClock.now + connectTimeout
        while !model.isConnected, ContinuousClock.now < deadline {
            try? await Task.sleep(for: .milliseconds(50))
        }
        guard let proposal = model.snapshot.proposals.first(where: { $0.id == id }) else {
            // Já respondida em outro lugar (ou o Helper não respondeu): a notificação não vale mais.
            posted.remove(id)
            seen.remove(id)
            center?.remove([Self.id(of: id)])
            if !model.isConnected { navigate(.proposals) }
            return
        }
        await model.answer(proposal, with: answer)
        // A resposta do Helper traz a conversa com a proposta como ficou (o retrato chega depois,
        // por aviso). Recusou, ou a aprovação não deu: a janela abre nas propostas, com o motivo.
        let state = model.conversations[proposal.conversationID]?.proposal(id)?.state
        if state == nil || state == .pending || state == .failed { navigate(.proposals) }
    }
}
