import Foundation
import OrbitaCore

/// Notificação vinda do sidecar (mensagem sem `id`).
public struct JSONRPCNotification: Sendable, Hashable {
    public let method: String
    /// Os `params` como JSON.
    public let params: Data
}

/// Cliente JSON-RPC 2.0, uma mensagem por linha (CONTRACTS.md, seção 9). O Helper é o cliente.
public actor JSONRPCClient {
    public nonisolated let notifications: AsyncStream<JSONRPCNotification>

    private let channel: SidecarChannel
    private let sink: AsyncStream<JSONRPCNotification>.Continuation
    private var nextID = 1
    private var pending: [Int: CheckedContinuation<Data, any Error>] = [:]
    private var isClosed = false

    public init(channel: SidecarChannel) {
        self.channel = channel
        (notifications, sink) = AsyncStream.makeStream(of: JSONRPCNotification.self, bufferingPolicy: .bufferingNewest(1000))
        let lines = channel.lines
        Task { [weak self] in
            for await line in lines {
                await self?.receive(line)
            }
            await self?.didClose()
        }
    }

    /// Faz um pedido e devolve o `result` como JSON.
    public func call(_ method: String, params: some Encodable & Sendable, timeout: Duration = .seconds(20)) async throws -> Data {
        guard !isClosed else { throw SidecarError.closed }
        let id = nextID
        nextID += 1
        let request = try OrbitaJSON.encode(Request(id: id, method: method, params: params))
        return try await withCheckedThrowingContinuation { continuation in
            pending[id] = continuation
            do {
                try channel.send(request)
            } catch {
                pending.removeValue(forKey: id)?.resume(throwing: SidecarError.closed)
                return
            }
            Task { [weak self] in
                try? await Task.sleep(for: timeout)
                await self?.fail(id, with: .timeout(method: method))
            }
        }
    }

    public func call(_ method: String, timeout: Duration = .seconds(20)) async throws -> Data {
        try await call(method, params: [String: String](), timeout: timeout)
    }

    /// Encerra o sidecar. Os pedidos em aberto falham com `.closed`.
    public func close() {
        channel.close()
        didClose()
    }

    public var closed: Bool { isClosed }

    private func receive(_ line: Data) {
        guard let object = try? JSONSerialization.jsonObject(with: line) as? [String: Any] else { return }
        if let method = object["method"] as? String {
            let params = object["params"] ?? NSNull()
            guard let data = try? JSONSerialization.data(withJSONObject: params, options: [.fragmentsAllowed]) else { return }
            sink.yield(JSONRPCNotification(method: method, params: data))
            return
        }
        guard let id = object["id"] as? Int, let continuation = pending.removeValue(forKey: id) else { return }
        if let error = object["error"] as? [String: Any] {
            continuation.resume(throwing: SidecarError.rpc(
                code: error["code"] as? Int ?? 0,
                message: error["message"] as? String ?? "Erro na ponte do WhatsApp."
            ))
        } else if let result = object["result"],
                  let data = try? JSONSerialization.data(withJSONObject: result, options: [.fragmentsAllowed]) {
            continuation.resume(returning: data)
        } else {
            continuation.resume(throwing: SidecarError.badReply)
        }
    }

    private func fail(_ id: Int, with error: SidecarError) {
        pending.removeValue(forKey: id)?.resume(throwing: error)
    }

    private func didClose() {
        guard !isClosed else { return }
        isClosed = true
        let waiting = pending
        pending.removeAll()
        waiting.values.forEach { $0.resume(throwing: SidecarError.closed) }
        sink.finish()
    }

    private struct Request<Params: Encodable>: Encodable {
        let jsonrpc = "2.0"
        let id: Int
        let method: String
        let params: Params
    }
}
