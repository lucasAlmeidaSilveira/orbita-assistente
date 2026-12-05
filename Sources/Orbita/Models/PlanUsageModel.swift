import Foundation
import Observation
import OrbitaCore
import OrbitaDesign

/// O que o `PlanUsageModel` pede a quem fala com o Helper.
enum PlanUsageRequest: Sendable, Hashable {
    case status, connect, disconnect
    case refresh(maxAge: TimeInterval)
    case setPreferences(PlanUsagePreferences)
}

/// O modelo que fala com o Helper, visto pelos limites do plano: se está conectado, os avisos de
/// leitura nova, o que rodar a cada conexão e os pedidos.
@MainActor
protocol PlanUsageLink: AnyObject {
    var isHelperConnected: Bool { get }
    func planUsageUpdates() -> AsyncStream<PlanUsageState>
    /// Roda `handler` a cada conexão com o Helper, e já agora se estiver conectado.
    func onHelperConnect(_ handler: @escaping @MainActor () async -> Void)
    /// O estado novo, ou o motivo da recusa.
    func sendPlanUsage(_ request: PlanUsageRequest) async -> Result<PlanUsageState, PlanUsageRefusal>
}

struct PlanUsageRefusal: Error, Hashable {
    let message: String
}

/// Os limites do Claude Code no app: o estado que o Helper lê, a hora que os textos e o
/// ícone usam e os pedidos da barra e dos Ajustes. Leve por construção: nenhum relógio roda com o
/// painel e Fontes fechados. A hora só anda numa leitura nova, ao abrir um dos dois, a cada 30 s
/// com um deles aberto e uma vez na hora em que um limite zera (para o anel esvaziar sem esperar
/// a leitura).
@Observable
@MainActor
final class PlanUsageModel {
    @ObservationIgnored private let link: any PlanUsageLink
    @ObservationIgnored private let clock: @MainActor () -> Date
    @ObservationIgnored private let sleep: @Sendable (Duration) async throws -> Void

    private(set) var state = PlanUsageState.disconnected
    /// A hora dos textos ("Reinicia em…", "Atualizado há…") e do anel.
    private(set) var now: Date
    /// Um pedido ao Helper espera resposta: o botão de atualizar fica apagado.
    private(set) var isRequesting = false
    /// O motivo de um pedido recusado pelo Helper.
    private(set) var notice: String?

    /// Quem mostra os limites com a hora andando.
    enum Viewer: Hashable, Sendable { case panel, sources }
    private(set) var viewers: Set<Viewer> = []
    var isPanelOpen: Bool { viewers.contains(.panel) }

    @ObservationIgnored private var listener: Task<Void, Never>?
    @ObservationIgnored private var ticker: Task<Void, Never>?
    @ObservationIgnored private var resetTick: (target: Date, task: Task<Void, Never>)?

    /// Com o painel aberto, o texto se refaz a cada 30 s.
    static let panelTick: Duration = .seconds(30)
    /// Abrir o painel pede uma leitura se a última tem mais que isto.
    static let staleAfter: TimeInterval = 30

    init(
        link: any PlanUsageLink,
        clock: @escaping @MainActor () -> Date = { Date() },
        sleep: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) }
    ) {
        self.link = link
        self.clock = clock
        self.sleep = sleep
        now = clock()
    }

    /// Passa a ouvir os avisos do Helper e pede o estado a cada conexão.
    func start() {
        guard listener == nil else { return }
        let updates = link.planUsageUpdates()
        listener = Task { [weak self] in
            for await fresh in updates { self?.adopt(fresh) }
        }
        link.onHelperConnect { [weak self] in await self?.load() }
    }

    func load() async {
        await send(.status, marksBusy: false)
    }

    // MARK: Leitura

    /// O limite que o anel segue agora; `nil` sem leitura, desconectado ou com o Helper fora.
    var ringLimit: PlanLimit? {
        guard link.isHelperConnected else { return nil }
        return state.ringLimit(at: now)
    }

    func adopt(_ fresh: PlanUsageState) {
        state = fresh
        now = clock()
        scheduleResetTick()
    }

    // MARK: Painel e Fontes

    /// O painel da barra abriu: o texto acerta a hora, a leitura velha é refeita e o relógio de
    /// 30 s anda até ele (e Fontes) fechar.
    func panelDidOpen() { open(.panel) }
    func panelDidClose() { close(.panel) }
    /// O mesmo para a tela Fontes.
    func sourcesDidOpen() { open(.sources) }
    func sourcesDidClose() { close(.sources) }

    private func open(_ viewer: Viewer) {
        guard !viewers.contains(viewer) else { return }
        viewers.insert(viewer)
        now = clock()
        if ticker == nil {
            ticker = Task { [weak self, sleep] in
                while !Task.isCancelled {
                    do { try await sleep(Self.panelTick) } catch { return }
                    guard let self, !Task.isCancelled else { return }
                    self.now = self.clock()
                    self.scheduleResetTick()
                }
            }
        }
        Task { await refreshIfStale() }
    }

    private func close(_ viewer: Viewer) {
        viewers.remove(viewer)
        guard viewers.isEmpty else { return }
        ticker?.cancel()
        ticker = nil
    }

    // MARK: Pedidos

    /// Lê de novo se a última leitura passou de 30 s (ou falhou). Desconectada, nem pergunta.
    func refreshIfStale() async {
        guard state.isConnected, link.isHelperConnected else { return }
        if state.error == nil, let usage = state.usage, clock().timeIntervalSince(usage.fetchedAt) < Self.staleAfter { return }
        await send(.refresh(maxAge: Self.staleAfter))
    }

    /// "Atualizar agora" e "Tentar de novo".
    func refreshNow() async {
        guard state.isConnected else { return }
        await send(.refresh(maxAge: 0))
    }

    func connect() async {
        await send(.connect)
    }

    func disconnect() async {
        await send(.disconnect)
    }

    func setPreferences(_ preferences: PlanUsagePreferences) async {
        await send(.setPreferences(preferences), marksBusy: false)
    }

    private func send(_ request: PlanUsageRequest, marksBusy: Bool = true) async {
        if marksBusy { isRequesting = true }
        defer { if marksBusy { isRequesting = false } }
        switch await link.sendPlanUsage(request) {
        case .success(let fresh):
            notice = nil
            adopt(fresh)
        case .failure(let refusal):
            notice = refusal.message
        }
    }

    // MARK: Hora em que um limite zera

    /// Uma tarefa só, dormindo até o próximo limite zerar: aí a hora anda e o anel esvazia.
    private func scheduleResetTick() {
        let target = state.isConnected ? state.usage?.nextReset(after: clock()) : nil
        guard target != resetTick?.target else { return }
        resetTick?.task.cancel()
        resetTick = nil
        guard let target else { return }
        // Um segundo depois da hora, para o limite já contar como vencido.
        let delay = max(target.timeIntervalSince(clock()), 0) + 1
        let task = Task { [weak self, sleep] in
            do { try await sleep(.milliseconds(Int64(delay * 1000))) } catch { return }
            guard let self, !Task.isCancelled else { return }
            self.resetTick = nil
            self.now = self.clock()
            self.scheduleResetTick()
        }
        resetTick = (target, task)
    }

    /// De 0 a 1, para o anel do ícone da barra; `nil` mostra a estrela sem anel.
    var ringFraction: Double? { ringLimit.map { min(max($0.fraction, 0), 1) } }

    /// "42%" ao lado do anel, se a preferência pede.
    var ringText: String? {
        guard let ringLimit, state.preferences.showsPercent else { return nil }
        return PlanUsagePresentation.ringText(ringLimit)
    }

    /// Para os testes: a hora em que o anel vai se refazer sozinho.
    var nextResetTick: Date? { resetTick?.target }
}

/// A casca antiga (a demonstração dela) ainda lê os limites pelo `SystemModel`.
extension PlanUsageModel {
    convenience init(
        system: SystemModel,
        clock: @escaping @MainActor () -> Date = { Date() },
        sleep: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) }
    ) {
        self.init(link: system, clock: clock, sleep: sleep)
    }
}

extension SystemModel: PlanUsageLink {
    var isHelperConnected: Bool { connection == .connected }

    func planUsageUpdates() -> AsyncStream<PlanUsageState> {
        let updates = hub.stream()
        return AsyncStream { continuation in
            let task = Task {
                for await update in updates {
                    if case .planUsage(let fresh) = update { continuation.yield(fresh) }
                }
                continuation.finish()
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    func onHelperConnect(_ handler: @escaping @MainActor () async -> Void) {
        onConnect(handler)
    }

    func sendPlanUsage(_ request: PlanUsageRequest) async -> Result<PlanUsageState, PlanUsageRefusal> {
        let message: RuntimeRequest = switch request {
        case .status: .planUsageStatus
        case .connect: .planUsageConnect
        case .disconnect: .planUsageDisconnect
        case .refresh(let maxAge): .planUsageRefresh(maxAge: maxAge)
        case .setPreferences(let preferences): .setPlanUsagePreferences(preferences)
        }
        do {
            switch try await client.send(message) {
            case .planUsage(let fresh): return .success(fresh)
            case .failure(let reason): return .failure(PlanUsageRefusal(message: reason))
            default: return .failure(PlanUsageRefusal(message: "Resposta inesperada do Helper."))
            }
        } catch {
            return .failure(PlanUsageRefusal(message: error.localizedDescription))
        }
    }
}
