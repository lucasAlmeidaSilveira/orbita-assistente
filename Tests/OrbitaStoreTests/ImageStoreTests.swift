import Foundation
import Testing
import OrbitaCore
@testable import OrbitaStore

/// As imagens das mensagens em arquivos, e a faxina que apaga as que nenhuma mensagem cita.
@Suite("Imagens: arquivos")
struct ImageStoreTests {
    private static let date = Date(timeIntervalSince1970: 1_796_212_800)
    private static let image = NormalizedImage(data: Data([0xFF, 0xD8, 0xFF, 0xD9]), width: 1, height: 1)

    private static func mode(_ url: URL) throws -> Int {
        try #require(try FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions] as? Int)
    }

    @Test("Gravar cria o arquivo 0600 numa pasta 0700 ao lado do banco, e a imagem volta pelo id")
    func saves() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("orbita-banco-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let database = try OrbitaDatabase(url: folder.appendingPathComponent("orbita.sqlite"))
        #expect(database.images.directory == folder.appendingPathComponent("images", isDirectory: true))
        let id = try database.images.save(Self.image)
        #expect(database.images.data(id) == Self.image.data)
        #expect(try Self.mode(database.images.url(of: id)) == 0o600)
        #expect(try Self.mode(database.images.directory) == 0o700)
        #expect(database.images.data(UUID()) == nil)
    }

    @Test("A faxina apaga o que nenhuma mensagem cita; a imagem em trânsito, a citada numa conversa e a citada no WhatsApp ficam")
    func sweeps() async throws {
        let database = try OrbitaDatabase.inMemory()
        let store = database.images
        let moving = try store.save(Self.image)
        let inConversation = try store.save(Self.image)
        let inChat = try store.save(Self.image)
        let orphan = try store.save(Self.image)
        let discarded = try store.save(Self.image)
        store.settle([inConversation, inChat, orphan])
        store.discard([discarded])
        #expect(store.data(discarded) == nil)
        // Lixo na pasta: o que não é imagem do Órbita sai também.
        try Data("x".utf8).write(to: store.directory.appendingPathComponent("lixo.txt"))

        let lume = try await database.conversations.open(.lume, now: Self.date)
        try await database.conversations.append(ConversationMessage(
            conversationID: lume.id, author: .user, text: "", createdAt: Self.date, images: [inConversation]
        ))
        let photo = IncomingMessage(
            id: "F1", chat: "5511@s.whatsapp.net", chatName: "Ana", isGroup: false, sender: "5511@s.whatsapp.net",
            senderName: "Ana", text: "", attachments: [AttachmentInfo(type: "image")], sentAt: Self.date, images: [inChat]
        )
        #expect(try await database.chatMessages.insert(photo, isMine: false, arrivedAt: Self.date))

        #expect(try await store.citedIDs() == [inConversation, inChat])
        #expect(try await store.sweep() == 2)
        #expect(store.data(moving) != nil)
        #expect(store.data(inConversation) != nil)
        #expect(store.data(inChat) != nil)
        #expect(store.data(orphan) == nil)
        let left = try FileManager.default.contentsOfDirectory(atPath: store.directory.path)
        #expect(Set(left) == Set([moving, inConversation, inChat].map { "\($0.uuidString).jpg" }))

        // A mensagem que segurava a imagem saiu: na próxima faxina, ela sai também. A em trânsito, só depois de assentar.
        try await database.conversations.clear(lume.id)
        store.settle([moving])
        #expect(try await store.sweep() == 2)
        #expect(store.data(inConversation) == nil && store.data(moving) == nil)
        #expect(store.data(inChat) != nil)
    }

    @Test("Sem pasta, a faxina não faz nada")
    func emptySweep() async throws {
        let database = try OrbitaDatabase.inMemory()
        #expect(try await database.images.sweep() == 0)
    }
}
