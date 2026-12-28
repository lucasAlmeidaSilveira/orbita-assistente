import Foundation
import OrbitaCore

/// O token do bot do Telegram. Faz parte do endereço de toda chamada, então só existe na memória do
/// Helper e no Keychain: não é `Codable`, para não ir parar no banco nem no XPC, e não se escreve
/// em texto (um log ou uma interpolação mostram `[token]`).
public struct TelegramToken: Sendable, Hashable, CustomStringConvertible, CustomDebugStringConvertible {
    let value: String

    /// `nil` quando o texto não tem a forma de um token do @BotFather (`123456:AA…`). Conferir a
    /// forma também garante que ele entra no endereço sem mudar o caminho.
    public init?(_ text: String) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let parts = trimmed.split(separator: ":", omittingEmptySubsequences: false)
        guard parts.count == 2, (5...15).contains(parts[0].count), (30...60).contains(parts[1].count),
              parts[0].allSatisfy({ $0.isASCII && $0.isNumber }),
              parts[1].allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "_" || $0 == "-") }) else { return nil }
        value = trimmed
    }

    /// Para o Keychain, e só para ele.
    public var keychainValue: String { value }

    public var description: String { "[token]" }
    public var debugDescription: String { "[token]" }
}

/// Um botão embaixo de uma mensagem: o texto e o que volta no toque.
public struct TelegramButton: Sendable, Hashable {
    public var text: String
    public var data: String

    public init(_ text: String, data: String) {
        self.text = text
        self.data = data
    }
}

/// O que chegou ao bot: uma mensagem de texto ou um toque num botão.
public struct TelegramUpdate: Sendable, Hashable {
    public enum Kind: Sendable, Hashable {
        /// `text` é `nil` quando a mensagem não é de texto (foto, áudio, figurinha).
        case message(id: Int, text: String?, replyTo: Int?)
        /// `message` é a mensagem dos botões.
        case tap(callback: String, message: Int?, data: String)
    }

    public var id: Int
    /// A conversa, e quem escreveu ou tocou. Numa conversa particular os dois são o mesmo número.
    public var chat: Int64
    public var sender: Int64
    public var isPrivate: Bool
    public var kind: Kind

    public init(id: Int, chat: Int64, sender: Int64, isPrivate: Bool = true, kind: Kind) {
        self.id = id
        self.chat = chat
        self.sender = sender
        self.isPrivate = isPrivate
        self.kind = kind
    }
}

/// Por que o Telegram não atendeu. O texto nunca traz o token nem o endereço da chamada.
public enum TelegramProblem: Error, LocalizedError, Sendable, Hashable {
    /// O token não vale (apagado ou trocado no @BotFather).
    case unauthorized
    /// Outro programa está lendo as novidades deste bot, ou ele tem um webhook.
    case conflict
    /// Mensagens demais: o Telegram pede para esperar.
    case slowDown(seconds: Int)
    /// O Telegram recusou o pedido.
    case refused(code: Int, text: String)
    case offline(String)

    public var errorDescription: String? {
        switch self {
        case .unauthorized: "O Telegram recusou o token do bot. Crie outro no @BotFather e cole de novo."
        case .conflict: "Outro programa está usando este bot. Um bot serve a um Órbita só."
        case .slowDown(let seconds): "O Telegram pediu para esperar \(seconds) s."
        case .refused(_, let text): "O Telegram recusou: \(text)"
        case .offline(let text): text
        }
    }
}

/// Quem fala com o Telegram. Nos testes, um bot de mentira.
public protocol TelegramCalling: Sendable {
    /// O nome de usuário do bot, sem o `@`. É a conferência do token.
    func botName(_ token: TelegramToken) async throws -> String
    /// As novidades a partir de `offset`. Espera até `seconds` por uma.
    func updates(_ token: TelegramToken, from offset: Int, waiting seconds: Int) async throws -> [TelegramUpdate]
    /// Manda uma mensagem de texto puro e devolve o número dela.
    func send(_ token: TelegramToken, to chat: Int64, text: String, buttons: [[TelegramButton]], replyTo: Int?) async throws -> Int
    /// Troca o texto e os botões de uma mensagem mandada. `text` `nil` troca só os botões.
    func edit(_ token: TelegramToken, chat: Int64, message: Int, text: String?, buttons: [[TelegramButton]]) async throws
    /// Responde a um toque, para o botão parar de girar. `text` aparece num aviso curto.
    func answer(_ token: TelegramToken, callback: String, text: String?) async throws
}

/// O cliente HTTP do Helper para o Telegram: só o endereço da API de bots, numa sessão efêmera,
/// sem cookie, cache nem redirecionamento. As mensagens saem como texto puro, sem `parse_mode`: o
/// que um agente escreveu não vira formatação nem link escondido.
public struct TelegramHTTPClient: TelegramCalling {
    /// Devolve o código HTTP e o corpo.
    public typealias Send = @Sendable (URLRequest) async throws -> (status: Int, body: Data)

    private let send: Send

    public init(send: @escaping Send = TelegramHTTPClient.ephemeralSend()) {
        self.send = send
    }

    static let host = "api.telegram.org"

    public func botName(_ token: TelegramToken) async throws -> String {
        let me: Me = try await call("getMe", token, body: Empty())
        return me.username ?? me.firstName ?? "bot"
    }

    public func updates(_ token: TelegramToken, from offset: Int, waiting seconds: Int) async throws -> [TelegramUpdate] {
        let raw: [RawUpdate] = try await call(
            "getUpdates", token, body: Poll(offset: offset, timeout: seconds, allowedUpdates: ["message", "callback_query"]),
            timeout: TimeInterval(seconds) + PhoneLimits.timeout
        )
        return raw.compactMap(\.update)
    }

    public func send(_ token: TelegramToken, to chat: Int64, text: String, buttons: [[TelegramButton]], replyTo: Int?) async throws -> Int {
        let sent: Sent = try await call("sendMessage", token, body: Outgoing(
            chatID: chat, text: text, replyMarkup: Keyboard(buttons, keepsEmpty: false),
            replyParameters: replyTo.map { ReplyTarget(messageID: $0, allowSendingWithoutReply: true) },
            linkPreviewOptions: LinkPreview(isDisabled: true)
        ))
        return sent.messageID
    }

    public func edit(_ token: TelegramToken, chat: Int64, message: Int, text: String?, buttons: [[TelegramButton]]) async throws {
        do {
            if let text {
                let _: Ignored = try await call("editMessageText", token, body: Edit(
                    chatID: chat, messageID: message, text: text, replyMarkup: Keyboard(buttons, keepsEmpty: true),
                    linkPreviewOptions: LinkPreview(isDisabled: true)
                ))
            } else {
                let _: Ignored = try await call("editMessageReplyMarkup", token, body: Edit(
                    chatID: chat, messageID: message, text: nil, replyMarkup: Keyboard(buttons, keepsEmpty: true), linkPreviewOptions: nil
                ))
            }
        } catch TelegramProblem.refused(code: 400, text: let text) where text.contains("not modified") {
            // Já estava assim.
        }
    }

    public func answer(_ token: TelegramToken, callback: String, text: String?) async throws {
        let _: Ignored = try await call("answerCallbackQuery", token, body: CallbackAnswer(callbackQueryID: callback, text: text))
    }

    // MARK: A chamada

    private func call<Body: Encodable, Result: Decodable>(
        _ method: String, _ token: TelegramToken, body: Body, timeout: TimeInterval = PhoneLimits.timeout
    ) async throws -> Result {
        var components = URLComponents()
        components.scheme = "https"
        components.host = Self.host
        components.path = "/bot\(token.value)/\(method)"
        guard let url = components.url else { throw TelegramProblem.offline("O endereço do Telegram não pôde ser montado.") }
        var request = URLRequest(url: url, timeoutInterval: timeout)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("Orbita", forHTTPHeaderField: "User-Agent")
        let encoder = JSONEncoder()
        encoder.keyEncodingStrategy = .convertToSnakeCase
        request.httpBody = try? encoder.encode(body)

        let reply: (status: Int, body: Data)
        do {
            reply = try await send(request)
        } catch is CancellationError {
            throw CancellationError()
        } catch let error as URLError {
            if error.code == .cancelled { throw CancellationError() }
            // O erro do sistema traz o endereço, com o token: daqui só sai o motivo.
            throw TelegramProblem.offline(Self.text(of: error))
        } catch {
            throw TelegramProblem.offline("O Telegram não respondeu.")
        }
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        guard let envelope = try? decoder.decode(Envelope<Result>.self, from: reply.body) else {
            throw TelegramProblem.offline("O Telegram respondeu fora do formato (\(reply.status)).")
        }
        if envelope.ok, let result = envelope.result { return result }
        let code = envelope.errorCode ?? reply.status
        switch code {
        case 401, 404: throw TelegramProblem.unauthorized
        case 409: throw TelegramProblem.conflict
        case 429: throw TelegramProblem.slowDown(seconds: envelope.parameters?.retryAfter ?? 5)
        default:
            let text = (envelope.description ?? "erro \(code)").replacingOccurrences(of: token.value, with: "[token]")
            throw TelegramProblem.refused(code: code, text: String(text.prefix(200)))
        }
    }

    static func text(of error: URLError) -> String {
        switch error.code {
        case .timedOut: "O Telegram não respondeu a tempo."
        case .cannotFindHost, .dnsLookupFailed, .cannotConnectToHost: "O Telegram não foi alcançado."
        case .notConnectedToInternet, .networkConnectionLost, .dataNotAllowed, .internationalRoamingOff: "Sem internet."
        case .serverCertificateUntrusted, .serverCertificateHasBadDate, .serverCertificateNotYetValid, .serverCertificateHasUnknownRoot,
             .secureConnectionFailed:
            "O certificado do Telegram não é confiável."
        default: "O Telegram não respondeu (\(error.code.rawValue))."
        }
    }

    /// A sessão do Helper para o Telegram: efêmera, sem seguir redirecionamento, lendo no máximo 1 MB.
    public static func ephemeralSend() -> Send {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpCookieStorage = nil
        configuration.httpShouldSetCookies = false
        configuration.urlCache = nil
        configuration.urlCredentialStorage = nil
        configuration.timeoutIntervalForResource = TimeInterval(PhoneLimits.pollSeconds) + PhoneLimits.timeout * 2
        configuration.waitsForConnectivity = false
        let session = URLSession(configuration: configuration, delegate: StaysOnAddress(), delegateQueue: nil)
        return { request in
            let (data, response) = try await session.data(for: request)
            guard let http = response as? HTTPURLResponse else { throw URLError(.badServerResponse) }
            guard data.count <= 1_048_576 else { throw URLError(.dataLengthExceedsMaximum) }
            return (http.statusCode, data)
        }
    }

    // MARK: O formato do Telegram

    private struct Empty: Encodable {}
    /// `true`, ou a mensagem editada: o Órbita não lê.
    private struct Ignored: Decodable {
        init(from decoder: any Decoder) throws {}
    }

    private struct Envelope<Result: Decodable>: Decodable {
        let ok: Bool
        let result: Result?
        let errorCode: Int?
        let description: String?
        let parameters: Parameters?

        struct Parameters: Decodable {
            let retryAfter: Int?
        }
    }

    private struct Me: Decodable {
        let username: String?
        let firstName: String?
    }

    private struct Poll: Encodable {
        let offset: Int
        let timeout: Int
        let allowedUpdates: [String]
    }

    private struct Keyboard: Encodable {
        struct Key: Encodable {
            let text: String
            let callbackData: String
        }
        let inlineKeyboard: [[Key]]

        /// `keepsEmpty`: ao editar, o teclado vazio é o que tira os botões.
        init?(_ buttons: [[TelegramButton]], keepsEmpty: Bool) {
            guard keepsEmpty || !buttons.isEmpty else { return nil }
            inlineKeyboard = buttons.map { row in row.map { Key(text: $0.text, callbackData: $0.data) } }
        }
    }

    private struct ReplyTarget: Encodable {
        let messageID: Int
        let allowSendingWithoutReply: Bool

        enum CodingKeys: String, CodingKey {
            case messageID = "message_id"
            case allowSendingWithoutReply = "allow_sending_without_reply"
        }
    }

    private struct LinkPreview: Encodable {
        let isDisabled: Bool
    }

    private struct Outgoing: Encodable {
        let chatID: Int64
        let text: String
        let replyMarkup: Keyboard?
        let replyParameters: ReplyTarget?
        let linkPreviewOptions: LinkPreview?

        enum CodingKeys: String, CodingKey {
            case chatID = "chat_id"
            case text
            case replyMarkup = "reply_markup"
            case replyParameters = "reply_parameters"
            case linkPreviewOptions = "link_preview_options"
        }
    }

    private struct Edit: Encodable {
        let chatID: Int64
        let messageID: Int
        let text: String?
        let replyMarkup: Keyboard?
        let linkPreviewOptions: LinkPreview?

        enum CodingKeys: String, CodingKey {
            case chatID = "chat_id"
            case messageID = "message_id"
            case text
            case replyMarkup = "reply_markup"
            case linkPreviewOptions = "link_preview_options"
        }
    }

    private struct CallbackAnswer: Encodable {
        let callbackQueryID: String
        let text: String?

        enum CodingKeys: String, CodingKey {
            case callbackQueryID = "callback_query_id"
            case text
        }
    }

    private struct Sent: Decodable {
        let messageID: Int

        enum CodingKeys: String, CodingKey {
            case messageID = "messageId"
        }
    }

    private struct RawUpdate: Decodable {
        struct Chat: Decodable {
            let id: Int64
            let type: String
        }
        struct User: Decodable {
            let id: Int64
        }
        struct Reference: Decodable {
            let messageId: Int
        }
        struct Message: Decodable {
            let messageId: Int
            let chat: Chat
            let from: User?
            let text: String?
            let replyToMessage: Reference?
        }
        struct Callback: Decodable {
            struct Carrier: Decodable {
                let messageId: Int
                let chat: Chat
            }
            let id: String
            let from: User
            let message: Carrier?
            let data: String?
        }

        let updateId: Int
        let message: Message?
        let callbackQuery: Callback?

        /// `nil` para o que o Órbita não trata (mensagem sem remetente, toque sem conversa).
        var update: TelegramUpdate? {
            if let message, let sender = message.from {
                return TelegramUpdate(
                    id: updateId, chat: message.chat.id, sender: sender.id, isPrivate: message.chat.type == "private",
                    kind: .message(id: message.messageId, text: message.text, replyTo: message.replyToMessage?.messageId)
                )
            }
            if let tap = callbackQuery, let carrier = tap.message {
                return TelegramUpdate(
                    id: updateId, chat: carrier.chat.id, sender: tap.from.id, isPrivate: carrier.chat.type == "private",
                    kind: .tap(callback: tap.id, message: carrier.messageId, data: tap.data ?? "")
                )
            }
            return nil
        }
    }
}
