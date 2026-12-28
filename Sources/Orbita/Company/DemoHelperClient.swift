import Foundation
import OrbitaCore

/// O Helper da demonstração: três órbitas em memória, cada uma com a empresa de mentira dela. Criar,
/// editar e apagar valem até fechar.
actor DemoHelperClient: HelperClient {
    private var orbits: [Orbit]
    private var revision = 0
    private var companies: [OrbitID: DemoCompanyClient]
    private var sinks: [UUID: AsyncStream<HelperUpdate>.Continuation] = [:]
    private let replyDelay: Duration
    /// O celular de mentira: os pedidos dos Ajustes mudam o estado, e nada sai do Mac.
    private var phone: PhoneState

    static let demoBot = "@orbita_demo_bot"

    static let personal = OrbitID("pessoal")
    static let study = OrbitID("estudos")

    init(
        sample: DemoCompanyClient.Sample = .team, claudeCode: ClaudeCodeStatus? = DemoCompany.connected, plan: PlanUsageState? = nil,
        phone: PhoneState = PhoneState(), replyDelay: Duration = .milliseconds(500)
    ) {
        self.replyDelay = replyDelay
        self.phone = phone
        let start = Calendar.current.startOfDay(for: Date())
        func company(_ sample: DemoCompanyClient.Sample) -> DemoCompanyClient {
            DemoCompanyClient(sample: sample, claudeCode: claudeCode, plan: plan, replyDelay: replyDelay)
        }
        guard sample == .team else {
            orbits = [Orbit(id: .origin, name: Orbit.originName, createdAt: start)]
            companies = [.origin: company(sample)]
            return
        }
        orbits = [
            Orbit(
                id: .origin, name: "Trabalho", purpose: "A loja, o painel e o app Órbita: código, pedidos e atendimento.",
                color: .cyan, symbol: .work, createdAt: start
            ),
            Orbit(
                id: Self.personal, name: "Projetos pessoais", purpose: "As contas da casa, o site da família e a viagem de julho.",
                color: .violet, symbol: .home, createdAt: start
            ),
            Orbit(id: Self.study, name: "Estudos", color: .amber, symbol: .study, createdAt: start),
        ]
        companies = [.origin: company(.team), Self.personal: company(.personal), Self.study: company(.empty)]
    }

    private var state: OrbitsState { OrbitsState(orbits: orbits, revision: revision) }

    func send(_ request: HelperRequest) async throws -> HelperResponse {
        switch request {
        case .orbits:
            return .orbits(state)
        case .createOrbit(let draft):
            if let problem = draft.problem(among: orbits) { return .failure(message: problem.message) }
            let clean = draft.normalized
            let orbit = Orbit(
                id: .new(), name: clean.name, purpose: clean.purpose, color: clean.color, symbol: clean.symbol, createdAt: Date()
            )
            orbits.append(orbit)
            companies[orbit.id] = DemoCompanyClient(sample: .empty, replyDelay: replyDelay)
            for sink in sinks.keys { relay(orbit.id, to: sink) }
            broadcast()
            return .created(orbit.id, state)
        case .updateOrbit(let id, let draft):
            guard let index = orbits.firstIndex(where: { $0.id == id }) else { return .failure(message: "Essa órbita não existe mais.") }
            if let problem = draft.problem(among: orbits, editing: id) { return .failure(message: problem.message) }
            let clean = draft.normalized
            orbits[index].name = clean.name
            orbits[index].purpose = clean.purpose
            orbits[index].color = clean.color
            orbits[index].symbol = clean.symbol
            broadcast()
            return .orbits(state)
        case .deleteOrbit(let id):
            guard id != .origin else { return .failure(message: "A órbita original não pode ser apagada.") }
            orbits.removeAll { $0.id == id }
            companies[id] = nil
            broadcast()
            return .orbits(state)
        case .company(let id, let request):
            guard let company = companies[id] else { return .failure(message: "Essa órbita não existe mais.") }
            return .company(try await company.send(request))
        case .phone(let request):
            switch request {
            case .status:
                break
            case .connect(let token):
                guard token.contains(":") else {
                    return .failure(message: "Esse texto não tem a forma de um token do @BotFather (123456:AA…).")
                }
                phone = PhoneState(stage: .unpaired, bot: Self.demoBot)
            case .pair:
                guard phone.stage != .off else { return .failure(message: "Cole primeiro o token do bot.") }
                phone.stage = .pairing(code: "418207", until: Date().addingTimeInterval(PhoneLimits.pairingWindow))
            case .disconnect:
                phone = PhoneState()
            }
            sinks.values.forEach { $0.yield(.phone(phone)) }
            return .phone(phone)
        }
    }

    func subscribe() async throws -> AsyncStream<HelperUpdate> {
        let id = UUID()
        let (stream, sink) = AsyncStream.makeStream(of: HelperUpdate.self, bufferingPolicy: .bufferingNewest(200))
        sinks[id] = sink
        sink.onTermination = { [weak self] _ in Task { await self?.drop(id) } }
        for orbit in companies.keys { relay(orbit, to: id) }
        return stream
    }

    private func drop(_ id: UUID) { sinks[id] = nil }

    private func relay(_ orbit: OrbitID, to id: UUID) {
        guard let sink = sinks[id], let company = companies[orbit] else { return }
        Task {
            guard let updates = try? await company.subscribe() else { return }
            for await update in updates {
                if case .terminated = sink.yield(.company(orbit, update)) { return }
            }
        }
    }

    private func broadcast() {
        revision += 1
        sinks.values.forEach { $0.yield(.orbits(state)) }
    }
}

/// Um Helper que nunca responde (prévias e testes).
struct DeadHelperClient: HelperClient {
    func send(_ request: HelperRequest) async throws -> HelperResponse { throw HelperClientError.unavailable }
    func subscribe() async throws -> AsyncStream<HelperUpdate> { throw HelperClientError.unavailable }
}
