import Foundation

/// Trabalhos repetidos por chave (a leitura dos limites do Claude Code): cada um é uma `Task`
/// dormindo até a próxima vez, com tolerância para o sistema agrupar os despertares. Nada roda
/// entre uma vez e outra.
actor RepeatingWork {
    /// Um trabalho repetido: faz a sua parte e diz quanto dormir até a próxima vez; `nil` para.
    typealias Work = @Sendable () async -> Duration?

    /// O `id` deixa a tarefa que terminou sozinha tirar a própria chave, e não a de quem a trocou.
    private var repeating: [String: (id: UUID, task: Task<Void, Never>)] = [:]
    private let sleep: @Sendable (Duration) async throws -> Void

    init(sleep: @escaping @Sendable (Duration) async throws -> Void = { duration in
        try await Task.sleep(for: duration, tolerance: duration / 10)
    }) {
        self.sleep = sleep
    }

    /// Dorme `first` (nada, se zero), roda `work` e dorme o que ele devolver, até ele devolver `nil`
    /// ou a chave ser cancelada. Agendar de novo com a mesma chave troca o anterior: é assim que
    /// uma leitura pedida fora de hora faz a próxima contar a partir dela.
    func repeatWork(_ key: String, after first: Duration, _ work: @escaping Work) {
        cancelWork(key)
        let id = UUID()
        let task = Task { [sleep, weak self] in
            var delay = first
            while !Task.isCancelled {
                if delay > .zero {
                    do { try await sleep(delay) } catch { break }
                }
                guard !Task.isCancelled, let next = await work() else { break }
                delay = next
            }
            await self?.finished(key, id: id)
        }
        repeating[key] = (id, task)
    }

    func cancelWork(_ key: String) {
        repeating.removeValue(forKey: key)?.task.cancel()
    }

    func cancelAll() {
        repeating.values.forEach { $0.task.cancel() }
        repeating.removeAll()
    }

    private func finished(_ key: String, id: UUID) {
        guard repeating[key]?.id == id else { return }
        repeating.removeValue(forKey: key)
    }

    func isRepeating(_ key: String) -> Bool {
        repeating[key] != nil
    }
}
