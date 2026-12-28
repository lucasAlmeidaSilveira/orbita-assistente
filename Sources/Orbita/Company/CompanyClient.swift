import Foundation
import OrbitaCore

/// A porta da interface para a empresa no Helper (`docs/ARCHITECTURE.md`). Views e modelos de tela
/// nunca falam com banco, provedor ou sidecar: pedem por aqui.
protocol CompanyClient: Sendable {
    func send(_ request: CompanyRequest) async throws -> CompanyResponse
    /// Passa a receber os avisos do Helper. A sequência termina quando a conexão cai.
    func subscribe() async throws -> AsyncStream<CompanyUpdate>
}

/// A porta da interface para o Helper inteiro: as órbitas, e a empresa de cada uma.
protocol HelperClient: Sendable {
    func send(_ request: HelperRequest) async throws -> HelperResponse
    /// Os avisos de todas as órbitas. A sequência termina quando a conexão cai.
    func subscribe() async throws -> AsyncStream<HelperUpdate>
}

/// Cliente XPC: os tipos do Helper por cima do `XPCTransport`.
final class XPCHelperClient: HelperClient, @unchecked Sendable {
    private let transport: XPCTransport

    init(target: XPCTransport.Target = .machService(OrbitaXPC.machServiceName), timeout: Duration = .seconds(10)) {
        transport = XPCTransport(target: target, timeout: timeout)
    }

    func send(_ request: HelperRequest) async throws -> HelperResponse {
        let reply = try await transport.send(try OrbitaJSON.encode(request), patience: Self.patience(for: request))
        do {
            return try OrbitaJSON.decode(HelperResponse.self, from: reply)
        } catch {
            throw HelperClientError.badReply
        }
    }

    static func patience(for request: HelperRequest) -> Duration? {
        switch request {
        case .company(_, let request): patience(for: request)
        // Criar abre um banco novo; apagar espera a mudança em andamento na equipe e tira as pastas de trabalho.
        case .createOrbit: .seconds(30)
        case .deleteOrbit: .seconds(120)
        case .orbits, .updateOrbit: nil
        // Conferir o token fala com o Telegram dentro do pedido.
        case .phone(.connect): .seconds(PhoneLimits.timeout + 10)
        case .phone: nil
        }
    }

    /// Os poucos pedidos que esperam a rede ou o `claude` dentro do próprio pedido. As respostas
    /// dos agentes e do Lume não esperam aqui: chegam por aviso.
    static func patience(for request: CompanyRequest) -> Duration? {
        switch request {
        case .planUsageRefresh: .seconds(PlanUsageTimeouts.read + 10)
        case .refreshClaudeCode, .claudeCodeLogin, .setClaudeCodeReserve: .seconds(ClaudeCodeTimeouts.read + 10)
        // O CLI do skills.sh roda dentro do pedido: baixa o pacote e fala com a rede.
        case .searchSkills, .removeSkill: .seconds(SkillsTimeouts.search + 10)
        case .installSkill, .updateSkill: .seconds(SkillsTimeouts.install + 10)
        // O gh fala com o GitHub dentro do pedido: a revisão lê três coisas ao mesmo tempo; o merge
        // faz, lê o estado e apaga a branch, um depois do outro.
        case .pullRequestReview: .seconds(PullRequestTimeouts.command + 10)
        case .mergePullRequest: .seconds(PullRequestTimeouts.command * 3 + 10)
        // Entrar num conector e ler as ferramentas fala com o servidor dele; renovar o login, que não
        // se interrompe, pode passar um pouco do prazo.
        case .saveConnector, .connectConnector, .refreshConnector: .seconds(ConnectorLimits.setupTimeout + 30)
        default: nil
        }
    }

    func subscribe() async throws -> AsyncStream<HelperUpdate> {
        XPCTransport.decoded(try await transport.subscribe())
    }

    func disconnect() {
        transport.disconnect()
    }
}

/// A conexão com o Helper dividida entre as órbitas: uma assinatura só, e cada aviso vai à empresa dele.
actor HelperFeed {
    nonisolated let helper: any HelperClient
    /// `nil` no fim da conexão.
    private var sinks: [UUID: @Sendable (HelperUpdate?) -> Void] = [:]
    private var opening: Task<AsyncStream<HelperUpdate>, any Error>?
    private var pump: Task<Void, Never>?

    init(_ helper: any HelperClient) { self.helper = helper }

    nonisolated func client(for orbit: OrbitID) -> any CompanyClient { OrbitClient(feed: self, orbit: orbit) }

    /// As mudanças na lista de órbitas.
    func orbits() async throws -> AsyncStream<OrbitsState> {
        try await subscribe { if case .orbits(let state) = $0 { state } else { nil } }
    }

    /// As mudanças no celular do usuário.
    func phone() async throws -> AsyncStream<PhoneState> {
        try await subscribe { if case .phone(let state) = $0 { state } else { nil } }
    }

    func updates(of orbit: OrbitID) async throws -> AsyncStream<CompanyUpdate> {
        try await subscribe { if case .company(orbit, let update) = $0 { update } else { nil } }
    }

    private func subscribe<Value: Sendable>(_ pick: @escaping @Sendable (HelperUpdate) -> Value?) async throws -> AsyncStream<Value> {
        let id = UUID()
        let (stream, sink) = AsyncStream.makeStream(of: Value.self, bufferingPolicy: .bufferingNewest(200))
        sinks[id] = { update in
            guard let update else { return sink.finish() }
            if let value = pick(update) { sink.yield(value) }
        }
        sink.onTermination = { [weak self] _ in Task { await self?.drop(id) } }
        do {
            try await connect()
        } catch {
            sink.finish()
            throw error
        }
        return stream
    }

    private func connect() async throws {
        guard pump == nil else { return }
        let task = opening ?? Task { [helper] in try await helper.subscribe() }
        opening = task
        defer { opening = nil }
        let updates = try await task.value
        // Quem esperava junto já pode ter ligado.
        guard pump == nil else { return }
        pump = Task { [weak self] in
            for await update in updates { await self?.deliver(update) }
            await self?.ended()
        }
    }

    private func deliver(_ update: HelperUpdate) { sinks.values.forEach { $0(update) } }

    private func ended() {
        pump = nil
        let finished = sinks.values
        sinks.removeAll()
        finished.forEach { $0(nil) }
    }

    private func drop(_ id: UUID) { sinks[id] = nil }
}

/// A empresa de uma órbita, pela conexão de todas.
private struct OrbitClient: CompanyClient {
    let feed: HelperFeed
    let orbit: OrbitID

    func send(_ request: CompanyRequest) async throws -> CompanyResponse {
        switch try await feed.helper.send(.company(orbit, request)) {
        case .company(let response): return response
        case .failure(let message): return .failure(message: message)
        case .orbits, .created, .phone: throw HelperClientError.badReply
        }
    }

    func subscribe() async throws -> AsyncStream<CompanyUpdate> { try await feed.updates(of: orbit) }
}
