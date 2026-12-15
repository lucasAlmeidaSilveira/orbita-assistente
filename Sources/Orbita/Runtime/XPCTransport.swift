import Foundation
import OrbitaCore

/// Por que um pedido ao Helper não teve resposta.
enum HelperClientError: LocalizedError, Equatable {
    case unavailable
    case badReply

    var errorDescription: String? {
        switch self {
        case .unavailable: "O Helper do Órbita não respondeu."
        case .badReply: "O Helper respondeu em um formato que esta versão não entende."
        }
    }
}

/// O Helper respondeu que não, com o motivo.
struct HelperRefusal: LocalizedError {
    let reason: String
    var errorDescription: String? { reason }
}

/// A conexão XPC com o Helper, em JSON: mantém uma conexão, reaberta sob demanda depois de uma
/// queda. O `XPCHelperClient` fala por ela, com os tipos do Helper.
final class XPCTransport: @unchecked Sendable {
    enum Target: @unchecked Sendable {
        /// O LaunchAgent registrado pelo app.
        case machService(String)
        /// Listener anônimo, usado nos testes.
        case endpoint(NSXPCListenerEndpoint)
    }

    private let target: Target
    private let timeout: Duration
    private let lock = NSLock()
    private var connection: NSXPCConnection?
    private var generation = 0
    private var sinks: [UUID: AsyncStream<Data>.Continuation] = [:]

    /// - Parameter timeout: quanto esperar uma resposta. Quase todo pedido é rápido (as decisões dos
    ///   agentes correm dentro do Helper, fora do pedido); passar disso é Helper travado.
    ///   As exceções passam o prazo delas em `send`.
    init(target: Target = .machService(OrbitaXPC.machServiceName), timeout: Duration = .seconds(10)) {
        self.target = target
        self.timeout = timeout
    }

    deinit {
        connection?.invalidate()
    }

    /// Manda um pedido já codificado e devolve a resposta como veio. `patience`: o prazo deste
    /// pedido, quando ele espera mais que o normal.
    func send(_ payload: Data, patience: Duration? = nil) async throws -> Data {
        try await call(timeout: patience ?? timeout) { proxy, answer in
            proxy.send(payload) { answer.succeed($0) }
        }
    }

    /// Passa a receber os avisos do Helper, como chegam. A sequência termina quando a conexão cai.
    func subscribe() async throws -> AsyncStream<Data> {
        let id = UUID()
        let (stream, sink) = AsyncStream.makeStream(of: Data.self, bufferingPolicy: .bufferingNewest(200))
        sink.onTermination = { [weak self] _ in self?.removeSink(id) }
        do {
            // O destino dos avisos é registrado junto com a conexão em uso: se ela cair, ele é encerrado.
            let accepted: Bool = try await call(register: (id, sink)) { proxy, answer in
                proxy.subscribe { answer.succeed($0) }
            }
            guard accepted else { throw HelperClientError.unavailable }
            return stream
        } catch {
            sink.finish()
            throw error
        }
    }

    /// Encerra a conexão atual; a próxima chamada abre outra.
    func disconnect() {
        let current = lock.withLock { generation }
        drop(current)
    }

    // MARK: Conexão

    /// Faz um pedido e espera a resposta, o erro da conexão ou o tempo limite: o que vier primeiro.
    private func call<Value: Sendable>(
        register sink: (UUID, AsyncStream<Data>.Continuation)? = nil,
        timeout: Duration? = nil,
        _ body: (any OrbitaHelperXPC, Answer<Value>) -> Void
    ) async throws -> Value {
        let timeout = timeout ?? self.timeout
        return try await withCheckedThrowingContinuation { continuation in
            let answer = Answer(continuation)
            let opened = withProxy(register: sink, onError: { _ in answer.fail() }) { proxy in
                body(proxy, answer)
            }
            DispatchQueue.global().asyncAfter(deadline: .now() + .milliseconds(Int(timeout / .milliseconds(1)))) { [weak self] in
                // Sem resposta no prazo: a conexão é descartada e a próxima chamada abre outra.
                if answer.fail() { self?.drop(opened) }
            }
        }
    }

    @discardableResult
    private func withProxy(
        register sink: (UUID, AsyncStream<Data>.Continuation)? = nil,
        onError: @escaping @Sendable (any Error) -> Void,
        _ body: (any OrbitaHelperXPC) -> Void
    ) -> Int {
        let (connection, opened): (NSXPCConnection, Int) = lock.withLock {
            let current = self.connection ?? open()
            if let sink { sinks[sink.0] = sink.1 }
            return (current, generation)
        }
        guard let proxy = connection.remoteObjectProxyWithErrorHandler(onError) as? any OrbitaHelperXPC else {
            onError(HelperClientError.unavailable)
            return opened
        }
        body(proxy)
        return opened
    }

    /// Chamado com o `lock` tomado.
    private func open() -> NSXPCConnection {
        let new: NSXPCConnection = switch target {
        case .machService(let name): NSXPCConnection(machServiceName: name, options: [])
        case .endpoint(let endpoint): NSXPCConnection(listenerEndpoint: endpoint)
        }
        generation += 1
        let opened = generation
        new.remoteObjectInterface = NSXPCInterface(with: (any OrbitaHelperXPC).self)
        new.exportedInterface = NSXPCInterface(with: (any OrbitaAppXPC).self)
        new.exportedObject = UpdateReceiver { [weak self] in self?.receive($0) }
        // Queda do Helper (interrupção) apaga a assinatura do lado de lá: tratamos como conexão encerrada.
        new.interruptionHandler = { [weak self] in self?.drop(opened) }
        new.invalidationHandler = { [weak self] in self?.drop(opened) }
        new.resume()
        connection = new
        return new
    }

    private func drop(_ dead: Int) {
        let (old, finished): (NSXPCConnection?, [AsyncStream<Data>.Continuation]) = lock.withLock {
            guard generation == dead, let connection else { return (nil, []) }
            self.connection = nil
            let finished = Array(sinks.values)
            sinks.removeAll()
            return (connection, finished)
        }
        old?.invalidationHandler = nil
        old?.interruptionHandler = nil
        old?.invalidate()
        finished.forEach { $0.finish() }
    }

    private func receive(_ data: Data) {
        let targets = lock.withLock { Array(sinks.values) }
        targets.forEach { $0.yield(data) }
    }

    private func removeSink(_ id: UUID) {
        lock.withLock { _ = sinks.removeValue(forKey: id) }
    }
}

extension XPCTransport {
    /// Os avisos decodificados. O que esta versão não entende é pulado; a sequência termina com a
    /// conexão, e encerrar o que sai encerra a leitura do que entra.
    static func decoded<Update: Decodable & Sendable>(_ pushes: AsyncStream<Data>) -> AsyncStream<Update> {
        let (stream, sink) = AsyncStream.makeStream(of: Update.self, bufferingPolicy: .bufferingNewest(200))
        let pump = Task {
            for await data in pushes {
                guard let update = try? OrbitaJSON.decode(Update.self, from: data) else { continue }
                sink.yield(update)
            }
            sink.finish()
        }
        sink.onTermination = { _ in pump.cancel() }
        return stream
    }
}

/// Resposta de um pedido, entregue uma vez só: vale o primeiro entre resposta, erro e tempo limite.
private final class Answer<Value: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<Value, any Error>?

    init(_ continuation: CheckedContinuation<Value, any Error>) {
        self.continuation = continuation
    }

    func succeed(_ value: Value) {
        take()?.resume(returning: value)
    }

    /// Devolve `true` se foi esta chamada que encerrou o pedido.
    @discardableResult
    func fail() -> Bool {
        guard let continuation = take() else { return false }
        continuation.resume(throwing: HelperClientError.unavailable)
        return true
    }

    private func take() -> CheckedContinuation<Value, any Error>? {
        lock.withLock {
            defer { continuation = nil }
            return continuation
        }
    }
}

/// Objeto que o app exporta na conexão para o Helper empurrar avisos.
private final class UpdateReceiver: NSObject, OrbitaAppXPC, @unchecked Sendable {
    private let onPush: @Sendable (Data) -> Void

    init(onPush: @escaping @Sendable (Data) -> Void) {
        self.onPush = onPush
    }

    func push(_ update: Data) {
        onPush(update)
    }
}
