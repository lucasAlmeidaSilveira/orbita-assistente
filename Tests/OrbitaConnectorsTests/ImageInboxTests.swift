import Foundation
import Testing
import OrbitaCore
import OrbitaTestSupport
@testable import OrbitaConnectors

private let me: ContactID = "5511999990000@s.whatsapp.net"
private let proxima = AgentID("proxima")

/// A fonte ligada a um bridge de mentira e à caixa de fotos.
private struct PhotoHarness {
    let source: WhatsAppSource
    let bridge = FakeBridge()
    let events = Collector<WhatsAppSource.Event>()
    let root: URL
    let folder: URL

    init(photos: Bool = true) {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("orbita-fotos-\(UUID().uuidString)")
        folder = root.appendingPathComponent("whatsapp-images", isDirectory: true)
        source = WhatsAppSource(
            supervisor: SidecarSupervisor(launcher: bridge.launcher, sleep: { _ in }),
            sessionDirectory: root.appendingPathComponent("sessao", isDirectory: true),
            photos: photos ? ImageInbox(directory: folder) : nil
        )
    }

    /// Conecta escutando a Ana e o grupo.
    func start() async throws {
        await source.configure(listeners: [.init(agent: proxima, chats: [ana, grupo])], blocked: [])
        Task { [events, source] in for await event in source.events { await events.add(event) } }
        await source.start()
        try await source.connect()
        bridge.notify("status", ["state": "connected", "me": me, "lastSyncAt": NSNull()])
        #expect(await eventually { await source.status.state == .connected })
    }

    func stop() async {
        await source.stop()
        try? FileManager.default.removeItem(at: root)
    }

    func all() async -> [WhatsAppSource.Delivery] {
        await events.values.compactMap { if case .message(let delivery) = $0 { delivery } else { nil } }
    }

    func deliveries(_ count: Int) async -> [WhatsAppSource.Delivery] {
        _ = await eventually { await all().count >= count }
        return await all()
    }

    var imageRequests: Int { bridge.requests.filter { $0 == "image" }.count }

    var leftovers: [String] {
        (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
    }
}

@Suite("Fotos do WhatsApp")
struct ImageInboxTests {
    @Test("a foto de conversa escutada é baixada, reduzida e entregue com a mensagem; o arquivo baixado some")
    func deliversListenedPhoto() async throws {
        let harness = PhotoHarness()
        try await harness.start()
        harness.bridge.setImage("F1", samplePNG(width: 3_000, height: 2_000))
        harness.bridge.emit(wireImage("F1", caption: "o orçamento"))

        let delivery = try #require(await harness.deliveries(1).first)
        #expect(delivery.message.text == "o orçamento")
        #expect(delivery.message.hasImage)
        let photo = try #require(delivery.images.first)
        #expect(delivery.images.count == 1)
        #expect(max(photo.width, photo.height) <= OrbitaImage.maxSide)
        #expect(photo.data.starts(with: [0xFF, 0xD8]))
        let params = harness.bridge.params(of: "image")
        #expect(params?["chat"] as? String == ana)
        #expect(params?["id"] as? String == "F1")
        #expect(params?["dir"] as? String == harness.folder.path)
        #expect(harness.leftovers.isEmpty)
        await harness.stop()
    }

    @Test("foto de conversa não escutada não é baixada; a do próprio usuário numa conversa escutada é, como as outras")
    func downloadsMineButNotUnlistened() async throws {
        let harness = PhotoHarness()
        try await harness.start()
        for id in ["X1", "X2", "M1"] { harness.bridge.setImage(id, samplePNG()) }
        harness.bridge.emit(wireImage("X1", chat: familia, chatName: "Família", isGroup: true, sender: ana))
        harness.bridge.emit(wireImage("X2", chat: "5511900000077@s.whatsapp.net", chatName: "Carlos", senderName: "Carlos"))
        // A minha foto na conversa da Ana chega a quem escuta, com a imagem.
        harness.bridge.emit(wireImage("M1", sender: me, senderName: "Eu"))
        harness.bridge.emit(wireMessage("T1", text: "para saber que as outras já passaram"))

        let deliveries = await harness.deliveries(2)
        #expect(deliveries.map(\.message.id) == ["M1", "T1"])
        #expect(deliveries.first?.isMine == true)
        #expect(deliveries.first?.images.count == 1)
        #expect(deliveries.last?.images.isEmpty == true)
        #expect(await harness.source.discarded == 2)
        #expect(harness.imageRequests == 1)
        #expect(harness.bridge.params(of: "image")?["id"] as? String == "M1")
        #expect(harness.leftovers.isEmpty)
        await harness.stop()
    }

    @Test("sem a foto no bridge, ou com um arquivo que não é imagem, a mensagem segue sem imagem e nada fica em disco")
    func failuresDeliverWithoutImage() async throws {
        let harness = PhotoHarness()
        try await harness.start()
        harness.bridge.emit(wireImage("F1", caption: "sumiu"))
        harness.bridge.setImage("F2", Data("não sou imagem".utf8))
        harness.bridge.emit(wireImage("F2", caption: "estragada"))

        let deliveries = await harness.deliveries(2)
        #expect(deliveries.map(\.message.text) == ["sumiu", "estragada"])
        #expect(deliveries.allSatisfy { $0.images.isEmpty })
        #expect(harness.imageRequests == 2)
        #expect(harness.leftovers.isEmpty)
        await harness.stop()
    }

    @Test("caminho fora da pasta combinada não é lido nem apagado")
    func pathOutsideFolder() async throws {
        let harness = PhotoHarness()
        try await harness.start()
        let outside = harness.root.appendingPathComponent("fora.png")
        try FileManager.default.createDirectory(at: harness.root, withIntermediateDirectories: true)
        try samplePNG().write(to: outside)
        harness.bridge.imagePathOverride = outside.path
        harness.bridge.setImage("F1", samplePNG())
        harness.bridge.emit(wireImage("F1"))

        let delivery = try #require(await harness.deliveries(1).first)
        #expect(delivery.images.isEmpty)
        #expect(FileManager.default.fileExists(atPath: outside.path))
        await harness.stop()
    }

    @Test("sem a caixa de fotos (outra cópia), a foto nem é pedida")
    func withoutInbox() async throws {
        let harness = PhotoHarness(photos: false)
        try await harness.start()
        harness.bridge.setImage("F1", samplePNG())
        harness.bridge.emit(wireImage("F1"))
        let delivery = try #require(await harness.deliveries(1).first)
        #expect(delivery.images.isEmpty)
        #expect(harness.imageRequests == 0)
        await harness.stop()
    }

    @Test("sobra de um download interrompido sai quando a fonte sobe")
    func sweepsLeftovers() async throws {
        let harness = PhotoHarness()
        try FileManager.default.createDirectory(at: harness.folder, withIntermediateDirectories: true)
        try Data("sobra".utf8).write(to: harness.folder.appendingPathComponent("velha.jpg"))
        try await harness.start()
        #expect(await eventually { harness.leftovers.isEmpty })
        await harness.stop()
    }
}
