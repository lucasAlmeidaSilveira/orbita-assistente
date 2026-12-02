import Foundation
import OrbitaCore

/// Transforma gatilhos `schedule` e `continuous` em tarefas que disparam um tique sintético.
///
/// Leve por construção: cada agente agendado é uma `Task` dormindo até o próximo disparo,
/// com tolerância para o sistema agrupar os despertares. Nada roda entre um tique e outro.
public actor Scheduler {
    public typealias Fire = @Sendable (AgentID, ScheduledTick) async -> Void

    private var jobs: [AgentID: Task<Void, Never>] = [:]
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
    }

    public func isScheduled(_ agent: AgentID) -> Bool {
        jobs[agent] != nil
    }
}
