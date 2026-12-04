import Foundation
import OrbitaCore

/// Transforma gatilhos `schedule` e `continuous` em tarefas que disparam um tique sintético.
///
/// Leve por construção: cada agente agendado é uma `Task` dormindo até o próximo disparo,
/// com tolerância para o sistema agrupar os despertares. Nada roda entre um tique e outro.
public actor Scheduler {
    public typealias Fire = @Sendable (AgentID, ScheduledTick) async -> Void
    /// Um trabalho repetido: faz a sua parte e diz quanto dormir até a próxima vez; `nil` para.
    public typealias Work = @Sendable () async -> Duration?

    private var jobs: [AgentID: Task<Void, Never>] = [:]
    /// Trabalhos que não são de agente (fase 7: a leitura dos limites do Claude Code), por chave.
    /// O `id` deixa a tarefa que terminou sozinha tirar a própria chave, e não a de quem a trocou.
    private var repeating: [String: (id: UUID, task: Task<Void, Never>)] = [:]
    private let fire: Fire
    private let now: @Sendable () -> Date
    private let sleep: @Sendable (Duration) async throws -> Void
    private let calendar: Calendar

    /// Dormir em trechos curtos faz o cron acompanhar mudanças de relógio e de fuso.
    private static let longestNap: Duration = .seconds(15 * 60)

    public init(
        calendar: Calendar = .current,
        now: @escaping @Sendable () -> Date = { Date() },
        sleep: @escaping @Sendable (Duration) async throws -> Void = { duration in
            try await Task.sleep(for: duration, tolerance: duration / 10)
        },
        fire: @escaping Fire
    ) {
        self.calendar = calendar
        self.now = now
        self.sleep = sleep
        self.fire = fire
    }

    /// (Re)agenda o agente conforme o manifesto. Pausado ou sem gatilho de tempo, só cancela.
    public func schedule(_ manifest: AgentManifest) {
        cancel(manifest.id)
        guard manifest.isEnabled else { return }

        let agent = manifest.id
        switch manifest.trigger {
        case .schedule(let text):
            guard let cron = CronExpression(text) else { return }
            jobs[agent] = Task { [fire, now, sleep, calendar] in
                while !Task.isCancelled {
                    guard let next = cron.next(after: now(), calendar: calendar) else { return }
                    do {
                        while now() < next {
                            let remaining = Duration.milliseconds(Int(next.timeIntervalSince(now()) * 1000) + 1)
                            try await sleep(min(remaining, Self.longestNap))
                        }
                    } catch { return }
                    guard !Task.isCancelled else { return }
                    await fire(agent, ScheduledTick(firedAt: next, label: "agendado · \(cron.source)"))
                }
            }
        case .continuous(let seconds):
            guard seconds >= 10 else { return }
            jobs[agent] = Task { [fire, now, sleep] in
                while !Task.isCancelled {
                    do { try await sleep(.seconds(seconds)) } catch { return }
                    guard !Task.isCancelled else { return }
                    await fire(agent, ScheduledTick(firedAt: now(), label: "a cada \(seconds) s"))
                }
            }
        case .event, .manual:
            break
        }
    }

    public func cancel(_ agent: AgentID) {
        jobs.removeValue(forKey: agent)?.cancel()
    }

    public func cancelAll() {
        jobs.values.forEach { $0.cancel() }
        jobs.removeAll()
        repeating.values.forEach { $0.task.cancel() }
        repeating.removeAll()
    }

    public func isScheduled(_ agent: AgentID) -> Bool {
        jobs[agent] != nil
    }

    // MARK: Trabalho repetido

    /// Dorme `first` (nada, se zero), roda `work` e dorme o que ele devolver, até ele devolver `nil`
    /// ou a chave ser cancelada. Agendar de novo com a mesma chave troca o anterior: é assim que
    /// uma leitura pedida fora de hora faz a próxima contar a partir dela.
    public func repeatWork(_ key: String, after first: Duration, _ work: @escaping Work) {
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

    public func cancelWork(_ key: String) {
        repeating.removeValue(forKey: key)?.task.cancel()
    }

    private func finished(_ key: String, id: UUID) {
        guard repeating[key]?.id == id else { return }
        repeating.removeValue(forKey: key)
    }

    public func isRepeating(_ key: String) -> Bool {
        repeating[key] != nil
    }
}
