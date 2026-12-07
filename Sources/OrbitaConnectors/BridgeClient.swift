import Foundation
import OrbitaCore

/// Estado do WhatsApp segundo o bridge. O QR não vem aqui: chega por notificação.
public struct BridgeStatus: Codable, Sendable, Hashable {
    public let state: WhatsAppStatus.State
    public let me: ContactID?
    public let lastSyncAt: Date?

    public init(state: WhatsAppStatus.State, me: ContactID? = nil, lastSyncAt: Date? = nil) {
        self.state = state
        self.me = me
        self.lastSyncAt = lastSyncAt
    }

    public static let disconnected = BridgeStatus(state: .disconnected)
}

/// `Message` do contrato do bridge. Vira `IncomingMessage` no Swift.
public struct BridgeMessage: Codable, Sendable, Hashable {
    public let id: String
    public let chat: ContactID
    public let chatName: String
    public let isGroup: Bool
    public let sender: ContactID
    public let senderName: String
    public let text: String
    public let mentionsMe: Bool
    public let quoted: QuotedMessage?
    public let attachments: [AttachmentInfo]
    /// Sempre `nil`: o bridge não baixa áudio sozinho. O Helper pede pelo método `audio`.
    public let audioPath: String?
    public let sentAt: Date

    public init(
        id: String, chat: ContactID, chatName: String, isGroup: Bool, sender: ContactID, senderName: String,
        text: String, mentionsMe: Bool = false, quoted: QuotedMessage? = nil, attachments: [AttachmentInfo] = [],
        audioPath: String? = nil, sentAt: Date
    ) {
        self.id = id
        self.chat = chat
        self.chatName = chatName
        self.isGroup = isGroup
        self.sender = sender
        self.senderName = senderName
        self.text = text
        self.mentionsMe = mentionsMe
        self.quoted = quoted
        self.attachments = attachments
        self.audioPath = audioPath
        self.sentAt = sentAt
    }

    public var incoming: IncomingMessage {
        IncomingMessage(
            id: id, chat: chat, chatName: chatName, isGroup: isGroup, sender: sender, senderName: senderName,
            text: text, mentionsMe: mentionsMe, quoted: quoted, attachments: attachments, sentAt: sentAt
        )
    }
}

/// O que o bridge avisa sem ninguém pedir. É a lista completa do contrato.
public enum BridgeNotification: Sendable, Hashable {
    case qr(code: String)
    case status(BridgeStatus)
    case message(BridgeMessage)
}

/// Os sete métodos do `whatsapp-bridge`, tipados. Não existe método de envio: o bridge é somente leitura.
public struct BridgeClient: Sendable {
    private let rpc: JSONRPCClient

    public init(rpc: JSONRPCClient) {
        self.rpc = rpc
    }

    public init(channel: SidecarChannel) {
        self.rpc = JSONRPCClient(channel: channel)
    }

    public func status() async throws -> BridgeStatus {
        try decode(BridgeStatus.self, from: await rpc.call("status"))
    }

    /// O QR chega depois, por notificação.
    public func connect(sessionDir: String) async throws {
        _ = try await rpc.call("connect", params: ["sessionDir": sessionDir], timeout: .seconds(60))
    }

    public func disconnect(wipeSession: Bool) async throws {
        _ = try await rpc.call("disconnect", params: ["wipeSession": wipeSession], timeout: .seconds(30))
    }

    public func listChats(query: String?, limit: Int = 50) async throws -> [ChatSummary] {
        struct Params: Encodable, Sendable { let query: String?; let limit: Int }
        return try decode([ChatSummary].self, from: await rpc.call("listChats", params: Params(query: query, limit: limit)))
    }

    public func history(chat: ContactID, since: Date, limit: Int = 200) async throws -> [BridgeMessage] {
        struct Params: Encodable, Sendable { let chat: String; let since: Date; let limit: Int }
        return try decode([BridgeMessage].self, from: await rpc.call("history", params: Params(chat: chat, since: since, limit: limit)))
    }

    /// Baixa o áudio de uma mensagem recente para um arquivo novo em `directory` e devolve o caminho.
    /// É leitura: nada vai ao WhatsApp. Quem chama apaga o arquivo.
    public func audio(chat: ContactID, id: String, directory: String) async throws -> String {
        struct Params: Encodable, Sendable { let chat: String; let id: String; let dir: String }
        struct Saved: Decodable { let path: String }
        let reply = try await rpc.call("audio", params: Params(chat: chat, id: id, dir: directory), timeout: .seconds(60))
        return try decode(Saved.self, from: reply).path
    }

    /// Baixa a imagem de uma mensagem recente para um arquivo novo em `directory` e devolve o caminho.
    /// É leitura, como o áudio. Quem chama apaga o arquivo.
    public func image(chat: ContactID, id: String, directory: String) async throws -> String {
        struct Params: Encodable, Sendable { let chat: String; let id: String; let dir: String }
        struct Saved: Decodable { let path: String }
        let reply = try await rpc.call("image", params: Params(chat: chat, id: id, dir: directory), timeout: .seconds(60))
        return try decode(Saved.self, from: reply).path
    }

    /// Notificações do bridge. O que não é do contrato é ignorado.
    public var notifications: AsyncStream<BridgeNotification> {
        let raw = rpc.notifications
        return AsyncStream { continuation in
            let task = Task {
                for await notification in raw {
                    if let known = Self.parse(notification) { continuation.yield(known) }
                }
                continuation.finish()
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    public func close() async {
        await rpc.close()
    }

    static func parse(_ notification: JSONRPCNotification) -> BridgeNotification? {
        struct QR: Decodable { let code: String }
        switch notification.method {
        case "qr":
            return (try? OrbitaJSON.decode(QR.self, from: notification.params)).map { .qr(code: $0.code) }
        case "status":
            return (try? OrbitaJSON.decode(BridgeStatus.self, from: notification.params)).map { .status($0) }
        case "message":
            return (try? OrbitaJSON.decode(BridgeMessage.self, from: notification.params)).map { .message($0) }
        default:
            return nil
        }
    }

    private func decode<Value: Decodable>(_ type: Value.Type, from data: Data) throws -> Value {
        do {
            return try OrbitaJSON.decode(type, from: data)
        } catch {
            throw SidecarError.badReply
        }
    }
}
