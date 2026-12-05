import Foundation

public struct IncomingMessage: Codable, Sendable, Hashable {
    /// Id da mensagem no WhatsApp.
    public let id: String
    public let chat: ContactID
    public let chatName: String
    public let isGroup: Bool
    public let sender: ContactID
    public let senderName: String
    /// Texto ou transcrição do áudio.
    public let text: String
    public let mentionsMe: Bool
    public let quoted: QuotedMessage?
    public let attachments: [AttachmentInfo]
    public let sentAt: Date

    public init(
        id: String, chat: ContactID, chatName: String, isGroup: Bool,
        sender: ContactID, senderName: String, text: String, mentionsMe: Bool = false,
        quoted: QuotedMessage? = nil, attachments: [AttachmentInfo] = [], sentAt: Date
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
        self.sentAt = sentAt
    }
}

public struct QuotedMessage: Codable, Sendable, Hashable {
    public let id: String
    public let senderName: String
    public let text: String

    public init(id: String, senderName: String, text: String) {
        self.id = id
        self.senderName = senderName
        self.text = text
    }
}

public struct AttachmentInfo: Codable, Sendable, Hashable {
    public let type: String
    public let mimeType: String?
    public let fileName: String?
    public let size: Int?

    public init(type: String, mimeType: String? = nil, fileName: String? = nil, size: Int? = nil) {
        self.type = type
        self.mimeType = mimeType
        self.fileName = fileName
        self.size = size
    }
}

public struct PrivacySettings: Codable, Sendable, Hashable {
    /// Por quantos dias as mensagens lidas ficam no Mac.
    public var retentionDays: Int
    /// Áudios das conversas escutadas viram texto no próprio Mac antes da análise. Só fica `true`
    /// com o reconhecimento local em pt-BR disponível e a permissão de fala dada.
    public var transcribeAudio: Bool

    public init(retentionDays: Int = 7, transcribeAudio: Bool = false) {
        self.retentionDays = retentionDays
        self.transcribeAudio = transcribeAudio
    }

    public static let retentionChoices = [1, 3, 7, 14, 30]
}

/// Se a transcrição local de áudio pode ser usada neste Mac, e por que não.
public struct TranscriptionStatus: Codable, Sendable, Hashable {
    public enum State: String, Codable, Sendable {
        /// Reconhecimento local em pt-BR disponível e permissão dada.
        case ready
        /// A permissão ainda não foi perguntada: ela é pedida ao ligar "Transcrever áudios".
        case needsPermission
        /// A permissão foi negada, ou o Mac não deixa pedi-la.
        case denied
        /// Este Mac não tem reconhecimento local em português, ou esta cópia não transcreve.
        case unavailable
    }

    public let state: State
    /// O motivo, em uma frase, quando não está pronta.
    public let reason: String?

    public init(state: State, reason: String? = nil) {
        self.state = state
        self.reason = reason
    }

    public static let ready = TranscriptionStatus(state: .ready)

    /// O texto sem motor nenhum por trás: cópia sem o conector, modo demonstração.
    public static let missing = TranscriptionStatus(state: .unavailable, reason: "Esta cópia do Órbita não tem a transcrição de áudio.")
}

public struct ChatSummary: Codable, Sendable, Hashable {
    public let id: ContactID
    public let name: String
    public let isGroup: Bool
    public let participantCount: Int?
    public let lastMessageAt: Date?

    public init(id: ContactID, name: String, isGroup: Bool, participantCount: Int? = nil, lastMessageAt: Date? = nil) {
        self.id = id
        self.name = name
        self.isGroup = isGroup
        self.participantCount = participantCount
        self.lastMessageAt = lastMessageAt
    }
}

public struct WhatsAppStatus: Codable, Sendable, Hashable {
    public let state: State
    public let qrCode: String?
    public let me: String?
    public let lastSyncAt: Date?

    public init(state: State, qrCode: String? = nil, me: String? = nil, lastSyncAt: Date? = nil) {
        self.state = state
        self.qrCode = qrCode
        self.me = me
        self.lastSyncAt = lastSyncAt
    }

    public enum State: String, Codable, Sendable { case disconnected, waitingForQR, connecting, connected }
}
