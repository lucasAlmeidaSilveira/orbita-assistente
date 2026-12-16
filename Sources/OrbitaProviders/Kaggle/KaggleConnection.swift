import Foundation
import OrbitaCore

/// O que o runtime usa do notebook do Kaggle. A `KaggleConnection` é a de verdade; os testes do
/// runtime usam uma de mentira.
public protocol KaggleAccessing: AnyObject, Sendable {
    var status: KaggleStatus { get }
    /// O que está gravado em `settings`, ao subir e a cada mudança. O que se sabia do notebook sai.
    func configure(address: String, model: String, isSelected: Bool)
    /// Troca só a escolha entre o Claude e o Kaggle.
    func select(_ isSelected: Bool)
    /// Grava o token no Keychain; `nil` o tira.
    func setToken(_ token: String?) throws
    /// Testa agora: o endereço responde, aceita o token e tem o modelo.
    @discardableResult func check() async -> KaggleStatus
    /// Chamado quando o estado muda sem a tela pedir.
    func setOnChange(_ handler: @escaping @Sendable () async -> Void)
}

/// O notebook do Kaggle: um Ollama atrás de um proxy com token e de um túnel da Cloudflare, que só
/// existe enquanto a sessão do Kaggle roda. O endereço e o modelo vêm de `settings`; o token, do
/// Keychain, na hora de cada uso. É ela que diz ao `ClaudeCodeProvider` se o próximo turno sai por ele.
///
/// Um pedido por vez: o notebook tem uma GPU para um modelo, e dois pedidos juntos dividiriam a janela.
public final class KaggleConnection: KaggleAccessing, @unchecked Sendable {
    /// A conta do token no Keychain.
    public static let tokenAccount = "kaggle.token"

    private let secrets: any SecretStore
    private let server: any OllamaServing
    private let now: @Sendable () -> Date
    private let pause: @Sendable (TimeInterval) async throws -> Void
    private let turns = ClaudeCodeSlots(capacity: 1)
    private let lock = NSLock()
    private var current = KaggleStatus()
    /// Cada mudança de configuração troca: o teste que começou antes dela não vale mais.
    private var generation = 0
    private var lastAnswer: Date?
    private var onChange: (@Sendable () async -> Void)?

    public convenience init(secrets: any SecretStore) {
        self.init(secrets: secrets, server: OllamaClient())
    }

    init(
        secrets: any SecretStore, server: any OllamaServing, now: @escaping @Sendable () -> Date = { Date() },
        pause: @escaping @Sendable (TimeInterval) async throws -> Void = { try await Task.sleep(for: .seconds($0)) }
    ) {
        self.secrets = secrets
        self.server = server
        self.now = now
        self.pause = pause
        current.hasToken = secrets.hasSecret(for: Self.tokenAccount)
    }

    // MARK: Estado

    public var status: KaggleStatus { lock.withLock { current } }

    public func configure(address: String, model: String, isSelected: Bool) {
        lock.withLock {
            generation += 1
            lastAnswer = nil
            current = KaggleStatus(isSelected: isSelected, address: address, model: model, hasToken: current.hasToken)
        }
    }

    public func select(_ isSelected: Bool) {
        lock.withLock { current.isSelected = isSelected }
    }

    public func setToken(_ token: String?) throws {
        try secrets.setSecret(token, for: Self.tokenAccount)
        lock.withLock {
            generation += 1
            lastAnswer = nil
            current.hasToken = token != nil
            current.health = .unchecked
            current.problem = nil
        }
    }

    public func setOnChange(_ handler: @escaping @Sendable () async -> Void) {
        lock.withLock { onChange = handler }
    }

    private func changed() {
        guard let handler = lock.withLock({ onChange }) else { return }
        Task { await handler() }
    }

    /// O endereço com o token, lido do Keychain agora.
    private func endpoint() throws -> OllamaEndpoint {
        let status = status
        guard !status.address.isEmpty else { throw OllamaProblem("falta o endereço do notebook") }
        let token: String?
        do { token = try secrets.secret(for: Self.tokenAccount) } catch { throw OllamaProblem("o Keychain não deu o token do notebook") }
        guard let token, !token.isEmpty else { throw OllamaProblem("falta o token do notebook") }
        return OllamaEndpoint(address: status.address, token: token, model: status.model)
    }

    @discardableResult
    public func check() async -> KaggleStatus {
        let started = lock.withLock { generation }
        do {
            let endpoint = try endpoint()
            let models = try await server.models(at: endpoint)
            // O Ollama mostra o nome com a etiqueta: sem ela, vale `latest`.
            let has = models.contains(endpoint.model) || models.contains(endpoint.model + ":latest")
            let names = models.isEmpty ? "nenhum modelo" : models.joined(separator: ", ")
            settle(started, health: has ? .online : .offline, problem: has ? nil : "o notebook não tem o modelo \(endpoint.model) (tem \(names))", models: models)
        } catch is CancellationError {
            return status
        } catch {
            settle(started, health: .offline, problem: Self.text(of: error), models: nil)
        }
        return status
    }

    private func settle(_ generation: Int, health: KaggleStatus.Health, problem: String?, models: [String]?) {
        let moment = now()
        let isNews = lock.withLock { () -> Bool in
            guard generation == self.generation else { return false }
            let before = (current.health, current.problem, current.models)
            current.health = health
            current.problem = problem
            if let models { current.models = models }
            current.checkedAt = moment
            return before != (current.health, current.problem, current.models)
        }
        if isNews { changed() }
    }

    static func text(of error: any Error) -> String {
        (error as? OllamaProblem)?.text ?? "não deu para falar com o notebook"
    }

    // MARK: Para o provedor

    /// Quem responde ao turno que vai começar. Com o Kaggle escolhido, testa se ele responde (o teste de
    /// há pouco vale); fora do ar, o turno sai pelo Claude.
    func engine() async -> ModelEngine {
        let known = status
        guard known.isSelected, known.isConfigured else { return .claude }
        let isFresh = known.checkedAt.map { now().timeIntervalSince($0) < KaggleTimeouts.checkAge } ?? false
        let status = isFresh && known.health != .unchecked ? known : await check()
        return status.isInUse ? .kaggle(model: status.model) : .claude
    }

    /// Uma resposta do notebook, na vez dela. Um tropeço do túnel ou do Ollama ganha uma segunda
    /// tentativa; a falha que fica marca o notebook fora do ar.
    func chat(_ body: Data, window: KaggleDialogue.Limits) async throws -> OllamaAnswer {
        try await turns.acquire()
        defer { turns.release() }
        let generation = lock.withLock { self.generation }
        do {
            let endpoint = try endpoint()
            // O modelo leva cerca de um minuto para ir à GPU. Carregado antes, o pedido do turno começa a
            // responder dentro do prazo do túnel.
            if needsWarmUp() {
                _ = try await trying { try await self.server.chat(KaggleDialogue.warmUp(model: endpoint.model, limits: window), at: endpoint) }
            }
            let answer = try await trying { try await self.server.chat(body, at: endpoint) }
            lock.withLock { lastAnswer = now() }
            settle(generation, health: .online, problem: nil, models: nil)
            return answer
        } catch let problem as OllamaProblem {
            lock.withLock { lastAnswer = nil }
            settle(generation, health: .offline, problem: problem.text, models: nil)
            throw problem
        }
    }

    /// Faz tempo que o modelo não responde: ele pode ter saído da GPU.
    private func needsWarmUp() -> Bool {
        lock.withLock { lastAnswer.map { now().timeIntervalSince($0) > 25 * 60 } ?? true }
    }

    private func trying(_ body: @Sendable () async throws -> OllamaAnswer) async throws -> OllamaAnswer {
        do {
            return try await body()
        } catch let problem as OllamaProblem where problem.isPassing {
            try await pause(2)
            return try await body()
        }
    }

    func close() { turns.close() }
}
