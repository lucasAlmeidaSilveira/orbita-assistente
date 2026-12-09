import Foundation

/// A fila das chamadas pelo Claude Code: no máximo `capacity` ao mesmo tempo, por ordem
/// de chegada. Quem é cancelado enquanto espera sai da fila sem rodar; ao liberar, a vaga passa
/// direto para o primeiro da fila. A empresa usa a mesma fila para a vez dos turnos com ferramentas.
///
/// Quem espera com prioridade (a fala do usuário) fica na frente de quem espera sem ela, por ordem
/// de chegada entre si. Prioridade só muda a ordem da espera: quem já tem a vaga segue até devolver.
public final class ClaudeCodeSlots: @unchecked Sendable {
    private struct Waiter {
        let id: UUID
        var isPriority: Bool
        let continuation: CheckedContinuation<Void, any Error>
    }

    public let capacity: Int
    private let lock = NSLock()
    private var inUse = 0
    private var waiting: [Waiter] = []
    /// Cancelados antes de entrar na fila: o cancelamento chegou primeiro.
    private var abandoned: Set<UUID> = []
    /// Quem ganhou prioridade antes de entrar na fila: entra já na frente.
    private var preferred: Set<UUID> = []
    private var isClosed = false

    public init(capacity: Int) {
        self.capacity = max(1, capacity)
    }

    /// Quantos esperam vaga.
    public var waitingCount: Int {
        lock.withLock { waiting.count }
    }

    /// Quantos esperam com prioridade.
    public var priorityCount: Int {
        lock.withLock { waiting.filter(\.isPriority).count }
    }

    /// Pega uma vaga só se ela está livre agora, sem esperar. Com alguém na fila nunca há vaga
    /// livre (a que é devolvida passa direto ao primeiro), então isto não fura a fila.
    public func tryAcquire() -> Bool {
        lock.withLock {
            guard !isClosed, inUse < capacity else { return false }
            inUse += 1
            return true
        }
    }

    /// Passa quem espera com este `id` para a frente de quem espera sem prioridade. Se ele ainda
    /// não entrou na fila, entra já na frente.
    public func prioritize(_ id: UUID) {
        lock.withLock {
            guard let index = waiting.firstIndex(where: { $0.id == id }) else {
                preferred.insert(id)
                return
            }
            guard !waiting[index].isPriority else { return }
            var waiter = waiting.remove(at: index)
            waiter.isPriority = true
            waiting.insert(waiter, at: waiting.firstIndex { !$0.isPriority } ?? waiting.count)
        }
    }

    /// Esquece a prioridade guardada para um `id` que não vai mais esperar: ela pode ter chegado
    /// entre a vaga ser entregue e quem a pediu saber disso.
    public func forget(_ id: UUID) {
        lock.withLock { _ = preferred.remove(id) }
    }

    /// Quantas prioridades estão guardadas para quem ainda não entrou na fila.
    var preferredCount: Int {
        lock.withLock { preferred.count }
    }

    /// Espera uma vaga. Toda vaga recebida volta por `release`. `id` é como `prioritize` acha quem espera.
    public func acquire(id: UUID = UUID(), priority: Bool = false) async throws {
        defer { lock.withLock { abandoned.remove(id); preferred.remove(id) } }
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
                    let isPriority = priority || preferred.contains(id)
                    let waiter = Waiter(id: id, isPriority: isPriority, continuation: continuation)
                    // Com prioridade, depois dos outros com prioridade e antes de todos os sem.
                    waiting.insert(waiter, at: isPriority ? (waiting.firstIndex { !$0.isPriority } ?? waiting.count) : waiting.count)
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
