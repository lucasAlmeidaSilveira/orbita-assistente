import Foundation
import os
import OrbitaCore

/// Lado do Helper na conexão XPC: aceita conexões do app e liga cada uma ao `RuntimeService`.
public final class RuntimeXPCServer: NSObject, NSXPCListenerDelegate, @unchecked Sendable {
    /// Decide se uma conexão recém-chegada é aceita (ex.: checar se o processo é o app).
    public typealias PeerCheck = @Sendable (NSXPCConnection) -> Bool

    private let runtime: RuntimeService
    private let listener: NSXPCListener
    private let acceptsPeer: PeerCheck

    public init(runtime: RuntimeService, listener: NSXPCListener, acceptsPeer: @escaping PeerCheck = { _ in true }) {
        self.runtime = runtime
        self.listener = listener
        self.acceptsPeer = acceptsPeer
        super.init()
        listener.delegate = self
    }

    /// Ponto de conexão do listener (para listeners anônimos, nos testes).
    public var endpoint: NSXPCListenerEndpoint { listener.endpoint }

    public func resume() {
        listener.resume()
    }

    public func invalidate() {
        listener.invalidate()
    }

    public func listener(_ listener: NSXPCListener, shouldAcceptNewConnection connection: NSXPCConnection) -> Bool {
        guard acceptsPeer(connection) else { return false }
        let session = RuntimeXPCSession(runtime: runtime, connection: connection)
        connection.exportedInterface = NSXPCInterface(with: (any OrbitaHelperXPC).self)
        connection.remoteObjectInterface = NSXPCInterface(with: (any OrbitaAppXPC).self)
        connection.exportedObject = session
        connection.invalidationHandler = { [weak session] in session?.close() }
        connection.interruptionHandler = { [weak session] in session?.close() }
        connection.resume()
        return true
    }
}

/// Uma conexão do app. Atende pedidos e, depois de `subscribe`, empurra os avisos em ordem.
final class RuntimeXPCSession: NSObject, OrbitaHelperXPC, @unchecked Sendable {
    private let runtime: RuntimeService
    private weak var connection: NSXPCConnection?
    private let lock = NSLock()
    private var pump: Task<Void, Never>?

    private static let log = Logger(subsystem: OrbitaXPC.appBundleID, category: "xpc")

    init(runtime: RuntimeService, connection: NSXPCConnection) {
        self.runtime = runtime
        self.connection = connection
    }

    func send(_ request: Data, reply: @escaping @Sendable (Data) -> Void) {
        let runtime = runtime
        Task {
            let response: RuntimeResponse
            do {
                response = await runtime.handle(try OrbitaJSON.decode(RuntimeRequest.self, from: request))
            } catch {
                response = .failure(message: "Pedido em formato desconhecido.")
            }
            do {
                reply(try OrbitaJSON.encode(response))
            } catch {
                Self.log.error("Resposta não pôde ser codificada")
                reply(Data())
            }
        }
    }

    func subscribe(reply: @escaping @Sendable (Bool) -> Void) {
        let runtime = runtime
        lock.withLock {
            guard pump == nil else {
                reply(true)
                return
            }
            pump = Task { [weak self] in
                // Só confirma depois de registrado, para o app não perder o primeiro aviso.
                let updates = await runtime.updates()
                reply(true)
                for await update in updates {
                    guard let self, let proxy = self.connection?.remoteObjectProxy as? any OrbitaAppXPC else { return }
                    guard let data = try? OrbitaJSON.encode(update) else { continue }
                    proxy.push(data)
                }
            }
        }
    }

    func close() {
        lock.withLock {
            pump?.cancel()
            pump = nil
        }
    }
}
