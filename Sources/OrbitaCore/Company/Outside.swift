import Foundation

/// Uma conversa do WhatsApp na ficha de um agente (a escuta) ou em "Nunca ler". O nome é o que a
/// tela mostrava quando ela foi escolhida: o filtro vale pelo id.
public struct ListenedChat: Codable, Sendable, Hashable, Identifiable {
    public let id: ContactID
    public var name: String
    public var isGroup: Bool

    public init(id: ContactID, name: String, isGroup: Bool) {
        self.id = id
        self.name = name
        self.isGroup = isGroup
    }

    public init(_ chat: ChatSummary) {
        self.init(id: chat.id, name: chat.name, isGroup: chat.isGroup)
    }

    /// Quantas conversas um agente escuta, e quantas cabem em "Nunca ler".
    public static let maxListened = 30
    public static let maxNeverRead = 200
}

/// A mensagem do WhatsApp de onde uma demanda nasceu, como estava quando o agente a leu. Fica com
/// a demanda mesmo depois de a mensagem sair do banco pela retenção.
public struct DemandQuote: Codable, Sendable, Hashable {
    public var messageID: String
    public var chat: ContactID
    public var chatName: String
    public var isGroup: Bool
    public var senderName: String
    public var text: String
    public var sentAt: Date
    /// A mensagem é do próprio usuário, escrita no WhatsApp dele. A tela mostra `senderName`
    /// ("Você"); o prompt diz "o usuário".
    public var fromUser: Bool

    public init(
        messageID: String, chat: ContactID, chatName: String, isGroup: Bool, senderName: String, text: String, sentAt: Date,
        fromUser: Bool = false
    ) {
        self.messageID = messageID
        self.chat = chat
        self.chatName = chatName
        self.isGroup = isGroup
        self.senderName = senderName
        self.text = text
        self.sentAt = sentAt
        self.fromUser = fromUser
    }

    private enum CodingKeys: String, CodingKey {
        case messageID, chat, chatName, isGroup, senderName, text, sentAt, fromUser
    }

    /// A citação gravada antes de `fromUser` existir é sempre de outra pessoa.
    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        messageID = try container.decode(String.self, forKey: .messageID)
        chat = try container.decode(ContactID.self, forKey: .chat)
        chatName = try container.decode(String.self, forKey: .chatName)
        isGroup = try container.decode(Bool.self, forKey: .isGroup)
        senderName = try container.decode(String.self, forKey: .senderName)
        text = try container.decode(String.self, forKey: .text)
        sentAt = try container.decode(Date.self, forKey: .sentAt)
        fromUser = try container.decodeIfPresent(Bool.self, forKey: .fromUser) ?? false
    }

    /// Quanto do texto da mensagem a citação guarda.
    public static let maxText = 1_000

    public init(_ message: IncomingMessage, fromUser: Bool = false) {
        var text = message.text.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.count > Self.maxText { text = String(text.prefix(Self.maxText)) + "…" }
        self.init(
            messageID: message.id, chat: message.chat, chatName: message.chatName, isGroup: message.isGroup,
            senderName: message.senderName, text: text, sentAt: message.sentAt, fromUser: fromUser
        )
    }

    /// "Grupo da obra" num grupo; numa conversa de um só, o nome de quem escreveu.
    public var place: String {
        let name = chatName.trimmingCharacters(in: .whitespacesAndNewlines)
        return name.isEmpty ? senderName : name
    }
}

extension IncomingMessage {
    /// A mesma mensagem com outro texto (a transcrição de um áudio, ou o texto cortado).
    public func replacingText(_ text: String) -> IncomingMessage {
        IncomingMessage(
            id: id, chat: chat, chatName: chatName, isGroup: isGroup, sender: sender, senderName: senderName,
            text: text, mentionsMe: mentionsMe, quoted: quoted, attachments: attachments, sentAt: sentAt, images: images
        )
    }

    /// A mesma mensagem com as imagens que o Órbita guardou dela.
    public func withImages(_ images: [UUID]) -> IncomingMessage {
        IncomingMessage(
            id: id, chat: chat, chatName: chatName, isGroup: isGroup, sender: sender, senderName: senderName,
            text: text, mentionsMe: mentionsMe, quoted: quoted, attachments: attachments, sentAt: sentAt, images: images
        )
    }
}

/// A rotina de um agente como a tela a edita: os dias e a hora. No banco ela é um horário de cron,
/// e um cron que não cabe aqui (posto pelo Lume) aparece como está.
public struct Routine: Sendable, Hashable {
    public enum Days: String, Sendable, CaseIterable {
        case everyDay, weekdays, monday, tuesday, wednesday, thursday, friday, saturday, sunday

        public var label: String {
            switch self {
            case .everyDay: "Todo dia"
            case .weekdays: "Dias úteis"
            case .monday: "Segundas"
            case .tuesday: "Terças"
            case .wednesday: "Quartas"
            case .thursday: "Quintas"
            case .friday: "Sextas"
            case .saturday: "Sábados"
            case .sunday: "Domingos"
            }
        }

        /// O campo do dia da semana no cron.
        var field: String {
            switch self {
            case .everyDay: "*"
            case .weekdays: "1-5"
            case .monday: "1"
            case .tuesday: "2"
            case .wednesday: "3"
            case .thursday: "4"
            case .friday: "5"
            case .saturday: "6"
            case .sunday: "0"
            }
        }
    }

    public var days: Days
    public var hour: Int
    public var minute: Int

    public init(days: Days = .weekdays, hour: Int = 9, minute: Int = 0) {
        self.days = days
        self.hour = hour
        self.minute = minute
    }

    /// Só os horários que a tela sabe mostrar: um minuto, uma hora, todo dia do mês e um destes dias.
    public init?(cron: String) {
        let fields = cron.split(whereSeparator: \.isWhitespace).map(String.init)
        guard fields.count == 5, let minute = Int(fields[0]), (0...59).contains(minute),
              let hour = Int(fields[1]), (0...23).contains(hour), fields[2] == "*", fields[3] == "*",
              let days = Days.allCases.first(where: { $0.field == (fields[4] == "7" ? "0" : fields[4]) }) else { return nil }
        self.init(days: days, hour: hour, minute: minute)
    }

    public var cron: String { "\(minute) \(hour) * * \(days.field)" }

    /// "Dias úteis às 09:00"
    public var label: String {
        "\(days.label) às \(hour < 10 ? "0" : "")\(hour):\(minute < 10 ? "0" : "")\(minute)"
    }

    /// O horário em palavras; o que não cabe na tela sai como "no horário 0 9,18 * * *".
    public static func describe(_ cron: String) -> String {
        Routine(cron: cron)?.label ?? "no horário \(cron)"
    }
}
