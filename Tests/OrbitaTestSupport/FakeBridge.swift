import Foundation
import OrbitaCore
import OrbitaConnectors

public let ana: ContactID = "5511900000001@s.whatsapp.net"
public let thiago: ContactID = "5511900000002@s.whatsapp.net"
public let grupo: ContactID = "120363000000000001@g.us"
public let familia: ContactID = "120363000000000009@g.us"
public let noon = Date(timeIntervalSince1970: 1_796_212_800) // 2026-12-02T12:00:00Z

/// Bridge de mentira em memória: fala o mesmo JSON-RPC do bridge de verdade, sem processo nem WhatsApp.
/// Guarda os pedidos recebidos e responde o que o teste preparou.
public final class FakeBridge: @unchecked Sendable {
    public init() {}

    private let lock = NSLock()
    private var out: AsyncStream<Data>.Continuation?
    private var received: [(method: String, params: [String: Any])] = []
    private var status: [String: Any] = ["state": "disconnected", "me": NSNull(), "lastSyncAt": NSNull()]
    private var chats: [[String: Any]] = []
    private var history: [String: [[String: Any]]] = [:]
    /// Métodos que não respondem (para testar tempo limite).
    public var silent: Set<String> = []
    /// Erro devolvido por método.
    public var errors: [String: (code: Int, message: String)] = [:]

    public var requests: [String] { lock.withLock { received.map(\.method) } }

    public func params(of method: String) -> [String: Any]? {
        lock.withLock { received.last { $0.method == method }?.params }
    }

    public func setStatus(state: String, me: String? = nil) {
        lock.withLock { status = ["state": state, "me": me ?? NSNull() as Any, "lastSyncAt": NSNull()] }
    }

    public func setChats(_ list: [[String: Any]]) {
        lock.withLock { chats = list }
    }

    public func setHistory(_ chat: String, _ messages: [[String: Any]]) {
        lock.withLock { history[chat] = messages }
    }

    /// Abre um canal novo, como se o processo tivesse acabado de subir.
    public func open() -> SidecarChannel {
        let (lines, sink) = AsyncStream.makeStream(of: Data.self, bufferingPolicy: .unbounded)
        lock.withLock {
            out?.finish()
            out = sink
        }
        return SidecarChannel(
            lines: lines,
            send: { [weak self] line in self?.handle(line, sink: sink) },
            close: { sink.finish() }
        )
    }

    public var launcher: SidecarLauncher { { [self] in open() } }

    /// Derruba o "processo": o canal atual fecha.
    public func crash() {
        lock.withLock {
            out?.finish()
            out = nil
        }
    }

    public func notify(_ method: String, _ params: [String: Any]) {
        let sink = lock.withLock { out }
        sink?.yield(Self.line(["jsonrpc": "2.0", "method": method, "params": params]))
    }

    public func emit(_ message: [String: Any]) {
        notify("message", message)
    }

    /// Escreve uma linha qualquer no "stdout" do bridge.
    public func write(raw: String) {
        let sink = lock.withLock { out }
        sink?.yield(Data(raw.utf8))
    }

    private func handle(_ line: Data, sink: AsyncStream<Data>.Continuation) {
        guard let request = try? JSONSerialization.jsonObject(with: line) as? [String: Any],
              let method = request["method"] as? String, let id = request["id"] else { return }
        let params = request["params"] as? [String: Any] ?? [:]
        let (isSilent, error, result): (Bool, (code: Int, message: String)?, Any) = lock.withLock {
            received.append((method, params))
            let result: Any = switch method {
            case "status": status
            case "listChats": chats
            case "history": history[params["chat"] as? String ?? ""] ?? []
            default: ["ok": true]
            }
            return (silent.contains(method), errors[method], result)
        }
        guard !isSilent else { return }
        if let error {
            sink.yield(Self.line(["jsonrpc": "2.0", "id": id, "error": ["code": error.code, "message": error.message]]))
        } else {
            sink.yield(Self.line(["jsonrpc": "2.0", "id": id, "result": result]))
        }
    }

    private static func line(_ object: [String: Any]) -> Data {
        (try? JSONSerialization.data(withJSONObject: object)) ?? Data()
    }
}

/// `Message` do contrato, como o bridge manda.
public func wireMessage(
    _ id: String, chat: ContactID = ana, chatName: String = "Ana", isGroup: Bool = false,
    sender: ContactID? = nil, senderName: String = "Ana", text: String, mentionsMe: Bool = false,
    sentAt: String = "2026-12-02T12:00:00.000Z"
) -> [String: Any] {
    [
        "id": id, "chat": chat, "chatName": chatName, "isGroup": isGroup, "sender": sender ?? chat,
        "senderName": senderName, "text": text, "mentionsMe": mentionsMe, "quoted": NSNull(),
        "attachments": [[String: Any]](), "audioPath": NSNull(), "sentAt": sentAt,
    ]
}

/// Espera uma condição ficar verdadeira, sem dormir mais que o necessário.
public func eventually(seconds: Double = 5, _ condition: @Sendable () async -> Bool) async -> Bool {
    let deadline = ContinuousClock.now + .seconds(seconds)
    while ContinuousClock.now < deadline {
        if await condition() { return true }
        try? await Task.sleep(for: .milliseconds(10))
    }
    return await condition()
}

/// Guarda valores vindos de outras tarefas.
public actor Collector<Value: Sendable> {
    public private(set) var values: [Value] = []
    public init() {}
    public func add(_ value: Value) { values.append(value) }
    public var count: Int { values.count }
}
