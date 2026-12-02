import Foundation
import os
import OrbitaCore

/// Mantém o `whatsapp-bridge` no ar: inicia, percebe quando cai e reinicia com espera crescente.
public actor SidecarSupervisor {
    /// Chamado a cada vez que o bridge sobe (primeira vez e depois de cada queda),
    /// antes de qualquer pedido: é onde quem usa religa a sessão.
    public typealias StartHandler = @Sendable (BridgeClient) async -> Void

    public struct Backoff: Sendable, Hashable {
        public var base: Duration
        public var max: Duration
        /// Ficou de pé pelo menos isto: a próxima queda volta a esperar o mínimo.
        public var stableAfter: Duration

        public init(base: Duration = .seconds(1), max: Duration = .seconds(60), stableAfter: Duration = .seconds(30)) {
            self.base = base
            self.max = max
            self.stableAfter = stableAfter
        }

        /// 1 s, 2 s, 4 s… até `max`.
        public func delay(afterFailures failures: Int) -> Duration {
            Swift.min(base * (1 << Swift.min(Swift.max(failures - 1, 0), 16)), max)
        }
    }

    /// Notificações do bridge, de todas as encarnações do processo, numa sequência só.
    public nonisolated let notifications: AsyncStream<BridgeNotification>

    private let launcher: SidecarLauncher
    private let backoff: Backoff
    private let sleep: @Sendable (Duration) async throws -> Void
    private var onStart: StartHandler
    private let sink: AsyncStream<BridgeNotification>.Continuation

    private var current: BridgeClient?
    private var loop: Task<Void, Never>?
    private var failures = 0
    private var starts = 0

    private static let log = Logger(subsystem: OrbitaXPC.appBundleID, category: "sidecar")

    public init(
        launcher: @escaping SidecarLauncher,
        backoff: Backoff = Backoff(),
        sleep: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) },
        onStart: @escaping StartHandler = { _ in }
    ) {
        self.launcher = launcher
        self.backoff = backoff
        self.sleep = sleep
        self.onStart = onStart
        (notifications, sink) = AsyncStream.makeStream(of: BridgeNotification.self, bufferingPolicy: .bufferingNewest(1000))
    }

    /// Troca quem é avisado a cada subida do bridge. Vale a partir do próximo lançamento.
    public func setStartHandler(_ handler: @escaping StartHandler) {
        onStart = handler
    }

    /// Sobe o bridge e passa a vigiá-lo. Chamar de novo não faz nada.
    public func start() {
        guard loop == nil else { return }
        loop = Task { [weak self] in
            while !Task.isCancelled {
                guard let self else { return }
                let stayedUp = await self.runOnce()
                guard !Task.isCancelled else { return }
                guard let delay = await self.nextDelay(stayedUp: stayedUp) else { return }
                do { try await self.sleep(delay) } catch { return }
            }
        }
    }

    /// Encerra o bridge e para de reiniciar.
    public func stop() async {
        loop?.cancel()
        loop = nil
        let client = current
        current = nil
        await client?.close()
    }

    /// O bridge em execução. Lança `notRunning` se ele caiu e ainda não voltou.
    public func client() throws -> BridgeClient {
        guard let current else { throw SidecarError.notRunning }
        return current
    }

    public var isRunning: Bool { current != nil }

    /// Está vigiando o bridge (mesmo que ele esteja entre uma queda e a próxima subida).
    public var isStarted: Bool { loop != nil }

    /// Espera o bridge subir. Lança `notRunning` se não subir no prazo.
    public func waitForClient(timeout: Duration = .seconds(5)) async throws -> BridgeClient {
        let deadline = ContinuousClock.now + timeout
        while current == nil, ContinuousClock.now < deadline {
            try? await Task.sleep(for: .milliseconds(20))
        }
        return try client()
    }

    /// Quantas vezes o processo já foi iniciado (a primeira conta).
    public var startCount: Int { starts }

    /// Uma vida do processo, do lançamento até ele sair. Devolve quanto tempo ficou de pé.
    private func runOnce() async -> Duration {
        let began = ContinuousClock.now
        let client: BridgeClient
        do {
            client = BridgeClient(channel: try launcher())
        } catch {
            Self.log.error("Bridge não subiu: \(error.localizedDescription, privacy: .public)")
            return .zero
        }
        starts += 1
        current = client
        // Assina antes de avisar quem usa: nenhuma notificação se perde entre um e outro.
        let incoming = client.notifications
        await onStart(client)
        for await notification in incoming {
            sink.yield(notification)
        }
        if current != nil {
            current = nil
            // Quem ouve precisa saber que a conexão caiu junto com o processo.
            sink.yield(.status(.disconnected))
        }
        return ContinuousClock.now - began
    }

    private func nextDelay(stayedUp: Duration) -> Duration? {
        guard loop != nil else { return nil }
        failures = stayedUp >= backoff.stableAfter ? 1 : failures + 1
        let delay = backoff.delay(afterFailures: failures)
        Self.log.error("Bridge encerrou; reinício em \(delay.components.seconds, privacy: .public) s")
        return delay
    }
}
