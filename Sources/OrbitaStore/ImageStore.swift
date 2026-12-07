import Foundation
import GRDB
import OrbitaCore

/// As imagens das mensagens, em arquivos: `<id>.jpg`, `0600`, numa pasta `0700` ao lado do banco
/// (`~/Library/Application Support/Orbita/images`).
/// Já chegam no formato do Órbita (`ImageNormalizer`). Quem diz que uma imagem existe é a mensagem
/// que a cita (`ConversationMessage.images` e `IncomingMessage.images`, no JSON das duas tabelas):
/// a imagem que nenhuma mensagem cita mais sai na faxina (`sweep`), que roda depois de cada limpeza
/// de mensagens (retenção, teto, "Nunca ler", Desconectar, "Nova conversa", agente apagado).
///
/// Entre gravar o arquivo e gravar a mensagem, a imagem está "em trânsito" (`save` até `settle` ou
/// `discard`): a faxina não a apaga nesse meio-tempo.
public final class ImageStore: @unchecked Sendable {
    public let directory: URL
    let queue: DatabaseQueue
    private let lock = NSLock()
    private var inFlight: Set<UUID> = []

    init(queue: DatabaseQueue, directory: URL) {
        self.queue = queue
        self.directory = directory
    }

    public func url(of id: UUID) -> URL {
        directory.appendingPathComponent("\(id.uuidString).jpg")
    }

    /// Grava a imagem e devolve o id dela, que fica em trânsito até a mensagem que a cita ser gravada.
    public func save(_ image: NormalizedImage) throws -> UUID {
        let manager = FileManager.default
        try manager.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try? manager.setAttributes([.posixPermissions: 0o700], ofItemAtPath: directory.path)
        let id = UUID()
        lock.withLock { _ = inFlight.insert(id) }
        guard manager.createFile(atPath: url(of: id).path, contents: image.data, attributes: [.posixPermissions: 0o600]) else {
            lock.withLock { _ = inFlight.remove(id) }
            throw CocoaError(.fileWriteUnknown)
        }
        return id
    }

    /// A mensagem que cita estas imagens já está no banco: daqui em diante é ela que as segura.
    public func settle(_ ids: [UUID]) {
        lock.withLock { inFlight.subtract(ids) }
    }

    /// A mensagem não foi gravada (repetida, conversa que deixou de ser escutada, erro): as imagens saem já.
    public func discard(_ ids: [UUID]) {
        for id in ids { try? FileManager.default.removeItem(at: url(of: id)) }
        settle(ids)
    }

    /// Os bytes (JPEG) de uma imagem, ou `nil` se ela não existe mais.
    public func data(_ id: UUID) -> Data? {
        try? Data(contentsOf: url(of: id))
    }

    /// Apaga os arquivos que nenhuma mensagem cita e que não estão em trânsito, e o que não é imagem
    /// do Órbita. Devolve quantos saíram.
    @discardableResult
    public func sweep() async throws -> Int {
        // A ordem importa: a lista da pasta antes, o trânsito depois e o banco por último. Uma imagem
        // que sai do trânsito entre um e outro já tem a mensagem gravada quando o banco é lido.
        let files = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? []
        guard !files.isEmpty else { return 0 }
        let moving = lock.withLock { inFlight }
        let cited = try await citedIDs()
        var removed = 0
        for file in files {
            let id = UUID(uuidString: file.deletingPathExtension().lastPathComponent)
            if let id, file.pathExtension == "jpg", moving.contains(id) || cited.contains(id) { continue }
            if (try? FileManager.default.removeItem(at: file)) != nil { removed += 1 }
        }
        return removed
    }

    /// Os ids que as mensagens citam, nas conversas e no WhatsApp.
    func citedIDs() async throws -> Set<UUID> {
        try await queue.read { db in
            let texts = try String.fetchAll(db, sql: """
                SELECT j.value FROM conversation_messages, json_each(conversation_messages.json, '$.images') AS j
                UNION
                SELECT j.value FROM chat_messages, json_each(chat_messages.json, '$.images') AS j
                """)
            return Set(texts.compactMap(UUID.init(uuidString:)))
        }
    }
}
