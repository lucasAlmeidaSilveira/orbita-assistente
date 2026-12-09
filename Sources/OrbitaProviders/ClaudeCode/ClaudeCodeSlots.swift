import Foundation

/// A fila das chamadas pelo Claude Code: no máximo `capacity` ao mesmo tempo, por ordem
/// de chegada. Quem é cancelado enquanto espera sai da fila sem rodar; ao liberar, a vaga passa
/// direto para o primeiro da fila. A empresa usa a mesma fila para a vez dos turnos com ferramentas.
public final class ClaudeCodeSlots: @unchecked Sendable {
    private struct Waiter {
        let id: UUID
        let continuation: CheckedContinuation<Void, any Error>
    }

    public let capacity: Int
    private let lock = NSLock()
    private var inUse = 0
    private var waiting: [Waiter] = []
    /// Cancelados antes de entrar na fila: o cancelamento chegou primeiro.
    private var abandoned: Set<UUID> = []
    private var isClosed = false

    public init(capacity: Int) {
        self.capacity = max(1, capacity)
    }

    /// Quantos esperam vaga.
    public var waitingCount: Int {
        lock.withLock { waiting.count }
    }

    /// Espera uma vaga. Toda vaga recebida volta por `release`.
    public func acquire() async throws {
        let id = UUID()
        defer { _ = lock.withLock { abandoned.remove(id) } }
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
                let outcome = lock.withLock { () -> Result<Void, any Error>? in
                    if isClosed || abandoned.remove(id) != nil || Task.isCancelled {
                        return .failure(CancellationError())
                    }
                    if inUse < capacity {
                        inUse += 1
                        return .success(())
                    }
                    waiting.append(Waiter(id: id, continuation: continuation))
                    return nil
                }
                if let outcome { continuation.resume(with: outcome) }
            }
        } onCancel: {
            let waiter = lock.withLock { () -> Waiter? in
                guard let index = waiting.firstIndex(where: { $0.id == id }) else {
                    abandoned.insert(id)
                    return nil
                }
                return waiting.remove(at: index)
            }
            waiter?.continuation.resume(throwing: CancellationError())
        }
    }

    public func release() {
        let next = lock.withLock { () -> Waiter? in
            guard waiting.isEmpty else { return waiting.removeFirst() }
            inUse -= 1
            return nil
        }
        next?.continuation.resume()
    }

    /// O Helper está parando: quem espera sai com `CancellationError`, e ninguém mais entra.
    public func close() {
        let waiters = lock.withLock { () -> [Waiter] in
            isClosed = true
            defer { waiting = [] }
            return waiting
        }
        waiters.forEach { $0.continuation.resume(throwing: CancellationError()) }
    }
}
