import Foundation
import Testing
import OrbitaCore
@testable import OrbitaConnectors

/// Uma fonte de mentira: entrega o que o teste mandar e guarda o que pediram a ela.
private actor FakeLine: WhatsAppLine {
    nonisolated let events: AsyncStream<WhatsAppSource.Event>
    nonisolated let sink: AsyncStream<WhatsAppSource.Event>.Continuation
    private(set) var listeners: [WhatsAppSource.Listener] = []
    private(set) var blocked: Set<ContactID> = []
    private(set) var starts = 0
    private(set) var stops = 0
    private(set) var disconnects = 0

    init() { (events, sink) = AsyncStream.makeStream() }

    func start() { starts += 1 }
    func stop() { stops += 1 }
    func configure(listeners: [WhatsAppSource.Listener], blocked: Set<ContactID>) {
        self.listeners = listeners
        self.blocked = blocked
    }
    func transcriptionStatus() -> TranscriptionStatus { TranscriptionStatus(state: .ready) }
    func setTranscription(_ isOn: Bool, asking: Bool) -> TranscriptionStatus { transcriptionStatus() }
    func currentStatus() -> WhatsAppStatus { WhatsAppStatus(state: .connected) }
    func connect() {}
    func disconnect() { disconnects += 1 }
    func listChats(query: String?, limit: Int) -> [ChatSummary] { [] }
}

@Suite("Órbitas: um WhatsApp para todas")
struct WhatsAppSwitchboardTests {
    private static let store = ContactID("loja@g.us"), family = ContactID("familia@g.us"), bank = ContactID("banco@c.us")
    private static let ceres = AgentID("ceres"), io = AgentID("io")

    private static func delivery(_ chat: ContactID, _ agents: [AgentID]) -> WhatsAppSource.Event {
        .message(WhatsAppSource.Delivery(
            message: IncomingMessage(
                id: UUID().uuidString, chat: chat, chatName: "x", isGroup: true, sender: ContactID("1@c.us"), senderName: "y",
                text: "oi", sentAt: Date(timeIntervalSince1970: 0)
            ), agents: agents, isMine: false
        ))
    }

    /// O que a linha recebeu até o estado que o teste põe no fim.
    private static func received(_ line: any WhatsAppLine) async -> [(chat: ContactID, agents: [AgentID])] {
        var found: [(ContactID, [AgentID])] = []
        for await event in line.events {
            switch event {
            case .message(let delivery): found.append((delivery.message.chat, delivery.agents))
            case .status: return found
            case .sessionEnded: continue
            }
        }
        return found
    }

    @Test("Cada mensagem vai só às órbitas que escutam a conversa, com os agentes dela, mesmo com o mesmo id nas duas")
    func routes() async {
        let source = FakeLine()
        let board = WhatsAppSwitchboard(source: source)
        let work = await board.line(), home = await board.line()
        await work.configure(listeners: [.init(agent: Self.ceres, chats: [Self.store]), .init(agent: Self.io, chats: [Self.bank])], blocked: [])
        await home.configure(listeners: [.init(agent: Self.ceres, chats: [Self.family, Self.bank])], blocked: [])
        // A fonte escuta a soma.
        #expect(Set(await source.listeners.flatMap(\.chats)) == [Self.store, Self.family, Self.bank])

        await board.start()
        source.sink.yield(Self.delivery(Self.store, [Self.ceres]))
        source.sink.yield(Self.delivery(Self.family, [Self.ceres]))
        source.sink.yield(Self.delivery(Self.bank, [Self.io, Self.ceres]))
        source.sink.yield(.status(WhatsAppStatus(state: .connected)))
        let atWork = await Self.received(work), atHome = await Self.received(home)
        #expect(atWork.map(\.chat) == [Self.store, Self.bank])
        #expect(atWork.map(\.agents) == [[Self.ceres], [Self.io]])
        #expect(atHome.map(\.chat) == [Self.family, Self.bank])
        #expect(atHome.map(\.agents) == [[Self.ceres], [Self.ceres]])
    }

    @Test("“Nunca ler” de uma linha vale para a fonte; a linha que sai leva a escuta dela, e só o quadro encerra a fonte")
    func leaving() async {
        let source = FakeLine()
        let board = WhatsAppSwitchboard(source: source)
        let work = await board.line(), home = await board.line()
        await work.configure(listeners: [.init(agent: Self.ceres, chats: [Self.store])], blocked: [Self.bank])
        await home.configure(listeners: [.init(agent: Self.io, chats: [Self.family])], blocked: [])
        #expect(await source.blocked == [Self.bank])

        await home.stop()
        #expect(await source.listeners.map(\.agent) == [Self.ceres])
        #expect(await source.stops == 0)
        await board.stop()
        #expect(await source.stops == 1)
    }

    @Test("Desconectar numa órbita faz as outras apagarem o que leram, e não a que pediu")
    func disconnect() async throws {
        let source = FakeLine()
        let board = WhatsAppSwitchboard(source: source)
        let work = await board.line(), home = await board.line()
        try await work.disconnect()
        #expect(await source.disconnects == 1)
        var events = home.events.makeAsyncIterator()
        #expect(await events.next() == .sessionEnded)
        await board.stop()
        var own = work.events.makeAsyncIterator()
        #expect(await own.next() == nil)
    }
}
