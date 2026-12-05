import Foundation
import OrbitaCore

/// Lado do Helper na conexão XPC: aceita conexões do app e liga cada uma à porta que recebeu
/// (o `RuntimeService` ou a `Company`).
public final class RuntimeXPCServer: NSObject, NSXPCListenerDelegate, @unchecked Sendable {
    /// Decide se uma conexão recém-chegada é aceita (ex.: checar se o processo é o app).
    public typealias PeerCheck = @Sendable (NSXPCConnection) -> Bool

    private let port: any XPCPort
    private let listener: NSXPCListener
    private let acceptsPeer: PeerCheck

    public convenience init(runtime: RuntimeService, listener: NSXPCListener, acceptsPeer: @escaping PeerCheck = { _ in true }) {
        self.init(port: runtime, listener: listener, acceptsPeer: acceptsPeer)
    }

    public init(port: any XPCPort, listener: NSXPCListener, acceptsPeer: @escaping PeerCheck = { _ in true }) {
        self.port = port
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
        let session = RuntimeXPCSession(port: port, connection: connection)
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
    private let port: any XPCPort
    private weak var connection: NSXPCConnection?
    private let lock = NSLock()
    private var pump: Task<Void, Never>?

    init(port: any XPCPort, connection: NSXPCConnection) {
        self.port = port
        self.connection = connection
    }

    func send(_ request: Data, reply: @escaping @Sendable (Data) -> Void) {
        let port = port
        Task { reply(await port.respond(to: request)) }
    }

    func subscribe(reply: @escaping @Sendable (Bool) -> Void) {
        let port = port
        lock.withLock {
            guard pump == nil else {
                reply(true)
                return
            }
            pump = Task { [weak self] in
                // Só confirma depois de registrado, para o app não perder o primeiro aviso.
                let pushes = await port.pushes()
                reply(true)
                for await data in pushes {
                    guard let self, let proxy = self.connection?.remoteObjectProxy as? any OrbitaAppXPC else { return }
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
