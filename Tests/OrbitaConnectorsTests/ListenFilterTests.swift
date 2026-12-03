import Foundation
import Testing
import OrbitaCore
import OrbitaTestSupport
@testable import OrbitaConnectors

private let carlos: ContactID = "5511900000003@s.whatsapp.net"
private let me: ContactID = "5511999990000@s.whatsapp.net"

private func message(_ id: String = "M1", chat: ContactID, sender: ContactID? = nil, text: String = "texto") -> IncomingMessage {
    IncomingMessage(
        id: id, chat: chat, chatName: "Conversa", isGroup: chat.hasSuffix("@g.us"),
        sender: sender ?? chat, senderName: "Alguém", text: text, sentAt: noon
    )
}

@Suite("ListenFilter")
struct ListenFilterTests {
    @Test("sem a conversa em chat, nada passa")
    func requiresChat() {
        let filter = ListenFilter([.chat(ana)])
        #expect(filter.allows(message(chat: ana)))
        #expect(!filter.allows(message(chat: thiago)))
        #expect(!filter.allows(message(chat: grupo, sender: ana)))
        #expect(!ListenFilter([]).allows(message(chat: ana)))
    }

    @Test("grupo escutado sem groupSenders ouve todos")
    func wholeGroup() {
        let filter = ListenFilter([.chat(grupo)])
        #expect(filter.allows(message(chat: grupo, sender: ana)))
        #expect(filter.allows(message(chat: grupo, sender: carlos)))
    }

    @Test("groupSenders restringe o grupo às pessoas listadas")
    func groupSenders() {
        let filter = ListenFilter([.chat(grupo), .groupSenders(group: grupo, senders: [thiago, ana])])
        #expect(filter.allows(message(chat: grupo, sender: thiago)))
        #expect(filter.allows(message(chat: grupo, sender: ana)))
        #expect(!filter.allows(message(chat: grupo, sender: carlos)))
    }

    @Test("groupSenders sozinho não libera o grupo: chat vem antes")
    func groupSendersNeedsChat() {
        let filter = ListenFilter([.groupSenders(group: grupo, senders: [thiago])])
        #expect(!filter.allows(message(chat: grupo, sender: thiago)))
    }

    @Test("groupSenders de um grupo não afeta outro nem conversa direta")
    func groupSendersIsPerGroup() {
        let filter = ListenFilter([.chat(grupo), .chat(familia), .chat(carlos), .groupSenders(group: grupo, senders: [thiago])])
        #expect(filter.allows(message(chat: familia, sender: carlos)))
        #expect(filter.allows(message(chat: carlos)))
        #expect(!filter.allows(message(chat: grupo, sender: carlos)))
    }

    @Test("never vence chat e groupSenders, para a conversa e para o remetente")
    func neverWins() {
        let blockedChat = ListenFilter([.chat(familia), .never(familia)])
        #expect(!blockedChat.allows(message(chat: familia, sender: ana)))
        #expect(!blockedChat.listens(to: familia))

        let blockedSender = ListenFilter([.chat(grupo), .groupSenders(group: grupo, senders: [carlos, ana]), .never(carlos)])
        #expect(!blockedSender.allows(message(chat: grupo, sender: carlos)))
        #expect(blockedSender.allows(message(chat: grupo, sender: ana)))

        let blockedPerson = ListenFilter([.chat(carlos), .never(carlos)])
        #expect(!blockedPerson.allows(message(chat: carlos)))
    }

    @Test("bloqueio de outro agente vale para todos")
    func globalBlock() {
        let filter = ListenFilter([.chat(familia)], blocked: [familia])
        #expect(!filter.allows(message(chat: familia, sender: ana)))
    }

    @Test("keyword não libera conversa nenhuma")
    func keywordDoesNotOpen() {
        let filter = ListenFilter([.keyword("orçamento")])
        #expect(!filter.allows(message(chat: ana, text: "manda o orçamento")))
    }
}

@Suite("WhatsAppSource")
struct WhatsAppSourceTests {
    /// Fonte ligada a um bridge de mentira, já conectada e com os eventos coletados.
    private func makeSource(
        listeners: [WhatsAppSource.Listener], blocked: Set<ContactID> = []
    ) async throws -> (source: WhatsAppSource, bridge: FakeBridge, events: Collector<WhatsAppSource.Event>, folder: URL) {
        let bridge = FakeBridge()
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("orbita-fonte-\(UUID().uuidString)")
        let supervisor = SidecarSupervisor(launcher: bridge.launcher, sleep: { _ in })
        let source = WhatsAppSource(supervisor: supervisor, sessionDirectory: folder)
        await source.configure(listeners: listeners, blocked: blocked)
        let events = Collector<WhatsAppSource.Event>()
        Task { for await event in source.events { await events.add(event) } }
        await source.start()
        try await source.connect()
        bridge.notify("status", ["state": "connected", "me": me, "lastSyncAt": NSNull()])
        #expect(await eventually { await source.status.state == .connected })
        return (source, bridge, events, folder)
    }

    private func deliveries(_ events: Collector<WhatsAppSource.Event>) async -> [WhatsAppSource.Delivery] {
        await events.values.compactMap { if case .message(let delivery) = $0 { delivery } else { nil } }
    }

    @Test("sem sessão em disco o processo do bridge não sobe sozinho")
    func staysDownWithoutSession() async throws {
        let bridge = FakeBridge()
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("orbita-fonte-\(UUID().uuidString)")
        let supervisor = SidecarSupervisor(launcher: bridge.launcher, sleep: { _ in })
        let source = WhatsAppSource(supervisor: supervisor, sessionDirectory: folder)
        await source.start()
        try await Task.sleep(for: .milliseconds(50))
        #expect(await supervisor.startCount == 0)
        #expect(await source.status.state == .disconnected)
        await source.stop()
    }

    @Test("com sessão em disco, sobe o bridge e reconecta sem ninguém pedir")
    func reconnectsStoredSession() async throws {
        let bridge = FakeBridge()
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("orbita-fonte-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data("x".utf8).write(to: folder.appendingPathComponent("creds.enc"))
        defer { try? FileManager.default.removeItem(at: folder) }
        let source = WhatsAppSource(supervisor: SidecarSupervisor(launcher: bridge.launcher, sleep: { _ in }), sessionDirectory: folder)
        await source.start()
        #expect(await eventually { bridge.requests.contains("connect") })
        #expect(bridge.params(of: "connect")?["sessionDir"] as? String == folder.path)

        // O processo caiu: ao voltar, a fonte religa a sessão.
        bridge.crash()
        #expect(await eventually { bridge.requests.filter { $0 == "connect" }.count == 2 })
        await source.stop()
    }

    @Test("QR e estado chegam como WhatsAppStatus; o QR some ao conectar")
    func statusAndQR() async throws {
        let (source, bridge, events, _) = try await makeSource(listeners: [])
        bridge.notify("qr", ["code": "2@codigo"])
        #expect(await eventually { await source.status.qrCode == "2@codigo" })
        #expect(await source.status.state == .waitingForQR)
        bridge.notify("status", ["state": "connected", "me": me, "lastSyncAt": "2026-12-02T12:00:00.000Z"])
        #expect(await eventually { await source.status.qrCode == nil })
        let status = await source.status
        #expect(status == WhatsAppStatus(state: .connected, qrCode: nil, me: me, lastSyncAt: noon))
        // O aviso sai logo depois de o estado mudar: com a máquina ocupada, chega um instante depois.
        #expect(await eventually { await events.values.contains(.status(status)) })
        await source.stop()
    }

    @Test("fila da fonte cheia: o que não coube é contado, sem conteúdo")
    func fullQueueIsCounted() async throws {
        let bridge = FakeBridge()
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("orbita-fonte-\(UUID().uuidString)")
        let source = WhatsAppSource(supervisor: SidecarSupervisor(launcher: bridge.launcher, sleep: { _ in }), sessionDirectory: folder)
        await source.configure(listeners: [.init(agent: AgentID("proxima"), filters: [.chat(ana)])], blocked: [])
        // Ninguém lê a fila da fonte: é o runtime parado numa rajada.
        await source.start()
        try await source.connect()
        bridge.notify("status", ["state": "connected", "me": me, "lastSyncAt": NSNull()])
        #expect(await eventually { await source.status.state == .connected })
        #expect(await source.overflowed == 0)

        // Em lotes, e cada lote só sai depois de a fonte ter lido o anterior: os dois repasses antes
        // dela (cliente JSON-RPC e supervisor) também têm teto, e uma rajada só poderia transbordar
        // neles antes de chegar aqui. O marcador é uma mensagem de conversa não escutada, que a fonte
        // descarta e conta: a ordem é a de chegada, então ele passou depois do lote inteiro.
        for batch in 0..<10 {
            for index in 0..<101 { bridge.emit(wireMessage("M\(batch)-\(index)", chat: ana, text: "mensagem \(index)")) }
            bridge.emit(wireMessage("fim-\(batch)", chat: thiago, senderName: "Thiago", text: "marcador"))
            #expect(await eventually { await source.discarded == batch + 1 })
        }
        // 1.010 mensagens escutadas: 1.000 cabem (contando os avisos de estado que já estavam lá) e
        // o resto é contado, uma a uma.
        let overflowed = await source.overflowed
        #expect(overflowed >= 10)
        #expect(overflowed <= 20)
        await source.stop()
    }

    @Test("mensagem de conversa não escutada é descartada em memória")
    func dropsUnlistened() async throws {
        let (source, bridge, events, _) = try await makeSource(listeners: [.init(agent: AgentID("proxima"), filters: [.chat(ana)])])
        bridge.emit(wireMessage("M1", chat: thiago, senderName: "Thiago", text: "segredo que ninguém escuta"))
        bridge.emit(wireMessage("M2", chat: ana, text: "Consegue me mandar o orçamento?"))
        #expect(await eventually { await self.deliveries(events).count == 1 })
        let delivered = await deliveries(events)
        #expect(delivered.map(\.message.id) == ["M2"])
        #expect(delivered[0].agents == [AgentID("proxima")])
        #expect(await source.discarded == 1)
        await source.stop()
    }

    @Test("cada agente recebe só o que o filtro dele deixa passar")
    func routesPerAgent() async throws {
        let proxima = AgentID("proxima"), hypatia = AgentID("hypatia")
        let (source, bridge, events, _) = try await makeSource(listeners: [
            .init(agent: proxima, filters: [.chat(ana), .chat(grupo), .groupSenders(group: grupo, senders: [thiago])]),
            .init(agent: hypatia, filters: [.chat(ana)]),
        ])
        bridge.emit(wireMessage("M1", chat: ana, text: "oi"))
        bridge.emit(wireMessage("M2", chat: grupo, chatName: "Grupo Produção", isGroup: true, sender: thiago, senderName: "Thiago", text: "subi o layout"))
        bridge.emit(wireMessage("M3", chat: grupo, chatName: "Grupo Produção", isGroup: true, sender: ana, text: "não sou escutada no grupo"))
        #expect(await eventually { await self.deliveries(events).count == 2 })
        let delivered = await deliveries(events)
        #expect(delivered.map(\.agents) == [[proxima, hypatia], [proxima]])
        #expect(await source.discarded == 1)
        await source.stop()
    }

    @Test("bloqueio global descarta mesmo com a conversa em chat")
    func globalBlockDrops() async throws {
        let (source, bridge, events, _) = try await makeSource(
            listeners: [.init(agent: AgentID("hypatia"), filters: [.chat(familia)])], blocked: [familia]
        )
        bridge.emit(wireMessage("M1", chat: familia, chatName: "Família", isGroup: true, sender: ana, text: "almoço domingo"))
        #expect(await eventually { await source.discarded == 1 })
        #expect(await deliveries(events).isEmpty)
        await source.stop()
    }

    @Test("mensagem minha em conversa escutada é só contexto; fora dela, some")
    func ownMessages() async throws {
        let (source, bridge, events, _) = try await makeSource(listeners: [.init(agent: AgentID("proxima"), filters: [.chat(ana)])])
        bridge.emit(wireMessage("M1", chat: ana, sender: me, senderName: "Você", text: "mando amanhã"))
        bridge.emit(wireMessage("M2", chat: thiago, chatName: "Thiago", sender: me, senderName: "Você", text: "conversa que ninguém escuta"))
        #expect(await eventually { await self.deliveries(events).count == 1 })
        let delivered = await deliveries(events)
        #expect(delivered[0].isMine)
        #expect(delivered[0].agents.isEmpty)
        // M2 pode chegar depois de M1 ser entregue: espera o descarte em vez de conferir na hora.
        #expect(await eventually { await source.discarded == 1 })
        await source.stop()
    }

    @Test("history só devolve o que o filtro do rascunho escuta")
    func historyIsFiltered() async throws {
        let (source, bridge, _, _) = try await makeSource(listeners: [])
        bridge.setHistory(grupo, [
            wireMessage("G1", chat: grupo, chatName: "Grupo Produção", isGroup: true, sender: thiago, senderName: "Thiago", text: "Bom dia pessoal!", sentAt: "2026-12-02T10:03:00.000Z"),
            wireMessage("G2", chat: grupo, chatName: "Grupo Produção", isGroup: true, sender: "5511900000009@s.whatsapp.net", senderName: "Bruno", text: "não escutado", sentAt: "2026-12-02T10:04:00.000Z"),
            wireMessage("G3", chat: grupo, chatName: "Grupo Produção", isGroup: true, sender: me, senderName: "Você", text: "minha resposta", sentAt: "2026-12-02T10:05:00.000Z"),
        ])
        bridge.setHistory(ana, [wireMessage("A1", chat: ana, text: "orçamento?", sentAt: "2026-12-02T09:12:00.000Z")])
        bridge.setHistory(familia, [wireMessage("F1", chat: familia, isGroup: true, sender: ana, text: "bloqueada")])

        let filters: [Filter] = [.chat(ana), .chat(grupo), .groupSenders(group: grupo, senders: [thiago]), .chat(familia), .never(familia)]
        let history = try await source.history(filters: filters, since: noon.addingTimeInterval(-12 * 3600))
        #expect(history.map(\.id) == ["A1", "G1"])
        // A conversa bloqueada nem é pedida ao bridge.
        #expect(bridge.requests.filter { $0 == "history" }.count == 2)
        await source.stop()
    }

    @Test("desconectar apaga a sessão no bridge e encerra o processo")
    func disconnectWipes() async throws {
        let (source, bridge, events, folder) = try await makeSource(listeners: [])
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try await source.disconnect()
        #expect(bridge.params(of: "disconnect")?["wipeSession"] as? Bool == true)
        #expect(!FileManager.default.fileExists(atPath: folder.path))
        #expect(await source.status.state == .disconnected)
        #expect(await eventually { await events.values.last == .status(WhatsAppStatus(state: .disconnected)) })
        await #expect(throws: SidecarError.notRunning) { _ = try await source.listChats(query: nil) }
        await source.stop()
    }
}
