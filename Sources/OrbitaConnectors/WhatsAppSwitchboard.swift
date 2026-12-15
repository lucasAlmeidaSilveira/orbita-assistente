import Foundation
import OrbitaCore

/// O WhatsApp como a empresa o vê: a fonte inteira (`WhatsAppSource`) ou a linha de uma órbita
/// (`WhatsAppSwitchboard`). Somente leitura: não há, nem pode haver, um jeito de enviar.
public protocol WhatsAppLine: Sendable {
    /// Estado da conexão e mensagens já filtradas, em ordem.
    var events: AsyncStream<WhatsAppSource.Event> { get }
    func start() async
    func stop() async
    func configure(listeners: [WhatsAppSource.Listener], blocked: Set<ContactID>) async
    func transcriptionStatus() async -> TranscriptionStatus
    @discardableResult
    func setTranscription(_ isOn: Bool, asking: Bool) async -> TranscriptionStatus
    func currentStatus() async -> WhatsAppStatus
    func connect() async throws
    func disconnect() async throws
    func listChats(query: String?, limit: Int) async throws -> [ChatSummary]
}

extension WhatsAppLine {
    @discardableResult
    public func setTranscription(_ isOn: Bool) async -> TranscriptionStatus { await setTranscription(isOn, asking: false) }
    public func listChats(query: String?) async throws -> [ChatSummary] { try await listChats(query: query, limit: 50) }
}

extension WhatsAppSource: WhatsAppLine {
    public func currentStatus() async -> WhatsAppStatus { status }
}

/// Um WhatsApp só para várias órbitas. Cada uma tem a sua linha, com quem escuta o quê nela; a
/// fonte recebe a soma, e cada mensagem vai só às linhas em que alguém escuta a conversa.
public actor WhatsAppSwitchboard {
    private struct Extension {
        let sink: AsyncStream<WhatsAppSource.Event>.Continuation
        var listeners: [WhatsAppSource.Listener] = []
        var blocked: Set<ContactID> = []

        func hears(_ chat: ContactID) -> Bool {
            !blocked.contains(chat) && listeners.contains { $0.chats.contains(chat) }
        }
    }

    private let source: any WhatsAppLine
    private var extensions: [UUID: Extension] = [:]
    private var pump: Task<Void, Never>?

    public init(source: any WhatsAppLine) {
        self.source = source
    }

    /// A linha de uma órbita. Vale até o `stop` dela.
    public func line() -> any WhatsAppLine {
        let id = UUID()
        let (events, sink) = AsyncStream.makeStream(of: WhatsAppSource.Event.self, bufferingPolicy: .bufferingNewest(1000))
        extensions[id] = Extension(sink: sink)
        return Line(id: id, events: events, switchboard: self)
    }

    /// Passa a ouvir a fonte. Só depois de todas as órbitas dizerem quem escuta o quê: o que chega
    /// antes disso e ninguém escuta é descartado, e não volta.
    public func start() async {
        guard pump == nil else { return }
        let events = source.events
        pump = Task { [weak self] in
            for await event in events { await self?.deliver(event) }
        }
        await source.start()
    }

    public func stop() async {
        pump?.cancel()
        pump = nil
        extensions.values.forEach { $0.sink.finish() }
        extensions.removeAll()
        await source.stop()
    }

    private func deliver(_ event: WhatsAppSource.Event) {
        for line in extensions.values {
            guard case .message(let delivery) = event else {
                line.sink.yield(event)
                continue
            }
            let chat = delivery.message.chat
            guard line.hears(chat) else { continue }
            // O id de um agente só vale na órbita dele: cada linha recebe os seus.
            let own = Set(line.listeners.filter { $0.chats.contains(chat) }.map(\.agent))
            line.sink.yield(.message(WhatsAppSource.Delivery(
                message: delivery.message, agents: delivery.agents.filter { own.contains($0) }.reduce(into: []) {
                    if !$0.contains($1) { $0.append($1) }
                }, isMine: delivery.isMine, images: delivery.images
            )))
        }
    }

    private func configure(_ id: UUID, listeners: [WhatsAppSource.Listener], blocked: Set<ContactID>) async {
        guard extensions[id] != nil else { return }
        extensions[id]?.listeners = listeners
        extensions[id]?.blocked = blocked
        await configureSource()
    }

    private func configureSource() async {
        // "Nunca ler" vale para o app inteiro: basta uma linha bloquear.
        await source.configure(
            listeners: extensions.values.flatMap(\.listeners),
            blocked: extensions.values.reduce(into: []) { $0.formUnion($1.blocked) }
        )
    }

    private func close(_ id: UUID) async {
        extensions.removeValue(forKey: id)?.sink.finish()
        await configureSource()
    }

    /// A sessão é uma só: as outras órbitas também apagam o que leram dela.
    private func disconnect(from id: UUID) async throws {
        try await source.disconnect()
        for (other, line) in extensions where other != id { line.sink.yield(.sessionEnded) }
    }

    private struct Line: WhatsAppLine {
        let id: UUID
        let events: AsyncStream<WhatsAppSource.Event>
        let switchboard: WhatsAppSwitchboard

        /// Quem sobe e encerra a fonte é o `WhatsAppSwitchboard`, para todas.
        func start() async {}
        func stop() async { await switchboard.close(id) }
        func configure(listeners: [WhatsAppSource.Listener], blocked: Set<ContactID>) async {
            await switchboard.configure(id, listeners: listeners, blocked: blocked)
        }
        func transcriptionStatus() async -> TranscriptionStatus { await switchboard.source.transcriptionStatus() }
        func setTranscription(_ isOn: Bool, asking: Bool) async -> TranscriptionStatus {
            await switchboard.source.setTranscription(isOn, asking: asking)
        }
        func currentStatus() async -> WhatsAppStatus { await switchboard.source.currentStatus() }
        func connect() async throws { try await switchboard.source.connect() }
        func disconnect() async throws { try await switchboard.disconnect(from: id) }
        func listChats(query: String?, limit: Int) async throws -> [ChatSummary] {
            try await switchboard.source.listChats(query: query, limit: limit)
        }
    }
}
