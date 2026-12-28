import Foundation
import Observation
import OrbitaCore
import OrbitaDesign

/// As órbitas na janela: a lista que o Helper guarda, qual está aberta e a empresa de cada uma.
/// Todas ficam ligadas ao Helper enquanto o app viver: os selos, a barra de menus e as notificações
/// falam das que não estão na tela também.
@Observable
@MainActor
final class OrbitsModel {
    struct Entry: Identifiable {
        let id: OrbitID
        let company: CompanyModel
        /// Onde a janela estava nela, com os rascunhos.
        let memory: ShellMemory
    }

    enum Editor: Hashable, Identifiable, Sendable {
        case create
        case edit(OrbitID)
        var id: Self { self }
    }

    /// Vazia até o Helper responder.
    private(set) var orbits: [Orbit] = []
    private(set) var problems: [OrbitID: String] = [:]
    private(set) var currentID: OrbitID
    private(set) var entries: [OrbitID: Entry] = [:]
    /// A folha de criar ou editar, por cima da janela.
    var editor: Editor?
    /// A órbita que espera a confirmação de apagar.
    var deleting: OrbitID?
    /// A que está sendo apagada.
    private(set) var leaving: OrbitID?
    /// A última ação que não deu certo, em frase.
    var notice: String?
    /// O celular do usuário (o bot do Telegram): um só para todas as órbitas.
    let phone: PhoneModel

    @ObservationIgnored private let feed: HelperFeed
    @ObservationIgnored private let makeCompany: @MainActor (OrbitID, any CompanyClient) -> CompanyModel
    @ObservationIgnored private let defaults: UserDefaults?
    @ObservationIgnored private let retryDelay: Duration
    @ObservationIgnored private var listening: Task<Void, Never>?
    @ObservationIgnored private var phoneListening: Task<Void, Never>?
    @ObservationIgnored private var isRunning = false
    @ObservationIgnored private var revision = 0
    /// Chamados quando uma órbita passa a existir na janela e quando sai, para as notificações.
    @ObservationIgnored var onAdd: (@MainActor (Entry) -> Void)?
    @ObservationIgnored var onRemove: (@MainActor (OrbitID) -> Void)?

    static let currentKey = "orbita.aberta"

    /// - Parameters:
    ///   - defaults: onde a órbita aberta e a ordem de cada equipe ficam. `nil` na demonstração e nos testes.
    ///   - opening: a órbita em que a janela abre; sem ela, a última aberta.
    ///   - makeCompany: monta o modelo da empresa de uma órbita.
    init(
        helper: any HelperClient, defaults: UserDefaults? = nil, opening: OrbitID? = nil, retryDelay: Duration = .seconds(2),
        makeCompany: (@MainActor (OrbitID, any CompanyClient) -> CompanyModel)? = nil
    ) {
        feed = HelperFeed(helper)
        phone = PhoneModel(helper: helper)
        self.defaults = defaults
        self.retryDelay = retryDelay
        self.makeCompany = makeCompany ?? { id, client in
            CompanyModel(client: client, retryDelay: retryDelay, orderDefaults: defaults, orderKey: TeamOrder.defaultsKey(for: id))
        }
        currentID = opening ?? defaults?.string(forKey: Self.currentKey).map { OrbitID($0) } ?? .origin
        // A original e a última aberta existem antes de a lista chegar: a janela já abre na certa.
        for id in Set([OrbitID.origin, currentID]) { entries[id] = entry(for: id) }
    }

    private func entry(for id: OrbitID) -> Entry {
        Entry(id: id, company: makeCompany(id, feed.client(for: id)), memory: ShellMemory())
    }

    // MARK: Leitura

    /// A empresa da órbita original, por onde passam os limites do plano.
    var origin: Entry { entries[.origin]! }
    var current: Entry { entries[currentID] ?? origin }

    func orbit(_ id: OrbitID) -> Orbit? { orbits.first { $0.id == id } }
    var currentOrbit: Orbit? { orbit(currentID) }

    /// Os textos que citam a órbita só fazem falta quando há mais de uma.
    var hasSeveral: Bool { orbits.count > 1 }

    var canCreate: Bool { !orbits.isEmpty && orbits.count < Orbit.maxCount }

    /// A cor de cada agente, na ordem de criação: os planetas do sistema desenhado.
    func planets(of id: OrbitID) -> [PlanetColor] { entries[id]?.company.snapshot.agents.map(\.color) ?? [] }

    /// O rascunho de uma nova: a primeira cor que nenhuma usa.
    var suggestion: OrbitDraft {
        let used = Set(orbits.map(\.color))
        return OrbitDraft(color: PlanetColor.allCases.first { !used.contains($0) } ?? .violet)
    }

    func facts(of id: OrbitID) -> OrbitPresentation.Facts {
        guard let company = entries[id]?.company else { return .init(problem: problems[id], isLoading: true) }
        let snapshot = company.snapshot
        return .init(
            agents: snapshot.agents.count, working: snapshot.activity.values.filter { $0 == .working }.count, asking: company.askingCount,
            openDemands: snapshot.demands.count, shiftIsOn: snapshot.shiftIsOn, problem: problems[id], isLoading: !company.isConnected
        )
    }

    /// Quantas coisas esperam o usuário nas órbitas que não estão na tela.
    var askingElsewhere: Int {
        orbits.filter { $0.id != currentID }.reduce(0) { $0 + (entries[$1.id]?.company.askingCount ?? 0) }
    }

    /// As propostas esperando em todas, para o ícone da barra de menus.
    var proposalCount: Int { entries.values.reduce(0) { $0 + $1.company.snapshot.proposals.count } }

    // MARK: Conexão

    func start() {
        guard !isRunning else { return }
        isRunning = true
        for entry in entries.values {
            onAdd?(entry)
            entry.company.start()
        }
        // A lista é relida a cada conexão da original com o Helper.
        origin.company.onHelperConnect { [weak self] in await self?.load() }
    }

    func stop() {
        isRunning = false
        listening?.cancel()
        phoneListening?.cancel()
        entries.values.forEach { $0.company.stop() }
    }

    private func load() async {
        while isRunning {
            do {
                let changes = try await feed.orbits()
                guard case .orbits(let state) = try await feed.helper.send(.orbits) else { throw HelperClientError.badReply }
                // O Helper pode ter reaberto, com a contagem do zero: a leitura inteira sempre vale.
                revision = 0
                adopt(state)
                listening?.cancel()
                listening = Task { [weak self] in
                    for await state in changes { self?.adopt(state) }
                }
                await loadPhone()
                return
            } catch {
                // Se a conexão caiu, a da original volta e chama de novo.
                try? await Task.sleep(for: retryDelay)
                guard origin.company.isConnected else { return }
            }
        }
    }

    /// O celular é relido a cada conexão, como a lista. Um Helper sem o canal só não responde.
    private func loadPhone() async {
        phoneListening?.cancel()
        guard let changes = try? await feed.phone() else { return }
        await phone.load()
        phoneListening = Task { [weak self] in
            for await state in changes { self?.phone.adopt(state) }
        }
    }

    private func adopt(_ state: OrbitsState) {
        guard !state.orbits.isEmpty, state.revision >= revision else { return }
        revision = state.revision
        orbits = state.orbits
        problems = state.problems
        let known = Set(orbits.map(\.id))
        for id in known where entries[id] == nil {
            let entry = entry(for: id)
            entries[id] = entry
            guard isRunning else { continue }
            onAdd?(entry)
            entry.company.start()
        }
        if !known.contains(currentID) { select(.origin) }
        for id in entries.keys where !known.contains(id) && id != .origin {
            entries.removeValue(forKey: id)?.company.stop()
            defaults?.removeObject(forKey: TeamOrder.defaultsKey(for: id))
            onRemove?(id)
        }
    }

    // MARK: Trocar

    func select(_ id: OrbitID) {
        guard entries[id] != nil, id != currentID else { return }
        // Quem saiu pela tela Órbitas não volta para ela: volta para a conversa.
        if current.memory.route == .orbits { current.memory.route = .lume }
        currentID = id
        defaults?.set(id.rawValue, forKey: Self.currentKey)
    }

    // MARK: Criar, mudar e apagar

    /// Devolve o motivo quando não dá. A órbita nova abre na conversa com o Lume dela.
    func create(_ draft: OrbitDraft) async -> String? {
        await change(.createOrbit(draft)) { [self] response in
            guard case .created(let id, let state) = response else { return }
            adopt(state)
            select(id)
        }
    }

    func update(_ id: OrbitID, with draft: OrbitDraft) async -> String? {
        await change(.updateOrbit(id, draft)) { [self] response in
            if case .orbits(let state) = response { adopt(state) }
        }
    }

    func delete(_ id: OrbitID) async {
        guard leaving == nil else { return }
        leaving = id
        defer { leaving = nil }
        notice = await change(.deleteOrbit(id)) { [self] response in
            if case .orbits(let state) = response { adopt(state) }
        }
    }

    private func change(_ request: HelperRequest, then apply: (HelperResponse) -> Void) async -> String? {
        notice = nil
        do {
            let response = try await feed.helper.send(request)
            if case .failure(let message) = response { return message }
            apply(response)
            return nil
        } catch {
            return error.localizedDescription
        }
    }
}
