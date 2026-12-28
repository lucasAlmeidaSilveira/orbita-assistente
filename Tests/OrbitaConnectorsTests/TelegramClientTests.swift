import Foundation
import Testing
import OrbitaCore
@testable import OrbitaConnectors

@Suite("Telegram: o cliente do bot do celular")
struct TelegramClientTests {
    static let secret = "123456789:" + String(repeating: "Ab3_", count: 9)
    static let token = TelegramToken(secret)!

    /// Guarda os pedidos e devolve as respostas na ordem.
    final class Wire: @unchecked Sendable {
        private let lock = NSLock()
        private var replies: [Result<(Int, String), URLError>]
        private var seen: [URLRequest] = []

        init(_ replies: [Result<(Int, String), URLError>]) { self.replies = replies }

        var requests: [URLRequest] { lock.withLock { seen } }

        var send: TelegramHTTPClient.Send {
            { request in
                let reply = self.lock.withLock {
                    self.seen.append(request)
                    return self.replies.isEmpty ? .success((200, #"{"ok":true,"result":true}"#)) : self.replies.removeFirst()
                }
                let (status, body) = try reply.get()
                return (status, Data(body.utf8))
            }
        }

        func body(_ index: Int) throws -> [String: Any] {
            let data = try #require(requests[index].httpBody)
            return try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        }
    }

    @Test("O token só vale com a forma do @BotFather e nunca aparece escrito", arguments: [
        "", "abc", "123456789", "123456789:curto", "12:" + String(repeating: "a", count: 35),
        "123456789:" + String(repeating: "a", count: 34) + "/", "123456789:" + String(repeating: "a", count: 30) + "/getMe?x=",
    ])
    func refusesBadTokens(_ text: String) {
        #expect(TelegramToken(text) == nil)
    }

    @Test("O token escrito num texto vira [token]")
    func hidesToken() {
        #expect("\(Self.token)" == "[token]")
        #expect(String(reflecting: Self.token) == "[token]")
        #expect(TelegramToken("  \(Self.secret)\n")?.keychainValue == Self.secret)
    }

    @Test("Mandar: vai por POST ao endereço do Telegram, em texto puro, com os botões e a resposta")
    func sends() async throws {
        let wire = Wire([.success((200, #"{"ok":true,"result":{"message_id":77,"chat":{"id":42,"type":"private"}}}"#))])
        let client = TelegramHTTPClient(send: wire.send)
        let id = try await client.send(
            Self.token, to: 42, text: "<b>oi</b> [x](http://a)", buttons: [[TelegramButton("Aprovar", data: "a")]], replyTo: 9
        )
        #expect(id == 77)
        let request = try #require(wire.requests.first)
        #expect(request.httpMethod == "POST")
        #expect(request.url?.absoluteString == "https://api.telegram.org/bot\(Self.secret)/sendMessage")
        let body = try wire.body(0)
        #expect(body["chat_id"] as? Int == 42)
        #expect(body["text"] as? String == "<b>oi</b> [x](http://a)")
        // Sem formatação: o que um agente escreveu não vira link nem negrito.
        #expect(body["parse_mode"] == nil)
        let keyboard = try #require((body["reply_markup"] as? [String: Any])?["inline_keyboard"] as? [[[String: String]]])
        #expect(keyboard == [[["text": "Aprovar", "callback_data": "a"]]])
        #expect((body["reply_parameters"] as? [String: Any])?["message_id"] as? Int == 9)
    }

    @Test("Novidades: a mensagem, a resposta a outra e o toque num botão; o que não tem remetente fica de fora")
    func readsUpdates() async throws {
        let wire = Wire([.success((200, #"""
            {"ok":true,"result":[
              {"update_id":5,"message":{"message_id":10,"date":1,"chat":{"id":42,"type":"private"},"from":{"id":42},"text":"oi",
                "reply_to_message":{"message_id":7}}},
              {"update_id":6,"message":{"message_id":11,"date":1,"chat":{"id":-9,"type":"group"},"from":{"id":42},"photo":[]}},
              {"update_id":7,"callback_query":{"id":"cb1","from":{"id":42},"data":"a",
                "message":{"message_id":7,"chat":{"id":42,"type":"private"}}}},
              {"update_id":8,"channel_post":{"message_id":1}}
            ]}
            """#))])
        let updates = try await TelegramHTTPClient(send: wire.send).updates(Self.token, from: 5, waiting: 50)
        #expect(updates == [
            TelegramUpdate(id: 5, chat: 42, sender: 42, kind: .message(id: 10, text: "oi", replyTo: 7)),
            TelegramUpdate(id: 6, chat: -9, sender: 42, isPrivate: false, kind: .message(id: 11, text: nil, replyTo: nil)),
            TelegramUpdate(id: 7, chat: 42, sender: 42, kind: .tap(callback: "cb1", message: 7, data: "a")),
        ])
        let body = try wire.body(0)
        #expect(body["offset"] as? Int == 5)
        #expect(body["timeout"] as? Int == 50)
        #expect(body["allowed_updates"] as? [String] == ["message", "callback_query"])
        #expect(try #require(wire.requests.first).timeoutInterval > 50)
    }

    @Test("O que o Telegram recusa vira um motivo em frase, sem o token e sem o endereço")
    func problems() async throws {
        let wire = Wire([
            .success((401, #"{"ok":false,"error_code":401,"description":"Unauthorized"}"#)),
            .success((409, #"{"ok":false,"error_code":409,"description":"Conflict: terminated by other getUpdates request"}"#)),
            .success((429, #"{"ok":false,"error_code":429,"description":"Too Many Requests","parameters":{"retry_after":7}}"#)),
            .success((400, #"{"ok":false,"error_code":400,"description":"Bad Request: \#(Self.secret) is wrong"}"#)),
            .failure(URLError(.timedOut, userInfo: [NSURLErrorFailingURLStringErrorKey: "https://api.telegram.org/bot\(Self.secret)/getMe"])),
            .success((502, "<html>bad gateway</html>")),
        ])
        let client = TelegramHTTPClient(send: wire.send)
        var problems: [TelegramProblem] = []
        for _ in 0..<6 {
            do {
                _ = try await client.botName(Self.token)
            } catch let problem as TelegramProblem {
                problems.append(problem)
            }
        }
        #expect(problems.prefix(3) == [.unauthorized, .conflict, .slowDown(seconds: 7)])
        #expect(problems.count == 6)
        for problem in problems {
            let text = try #require(problem.errorDescription)
            #expect(!text.contains(Self.secret))
            #expect(!text.contains("api.telegram.org"))
            #expect(!String(describing: problem).contains(Self.secret))
        }
    }

    @Test("Editar para o mesmo texto não é erro, e tirar os botões manda o teclado vazio")
    func edits() async throws {
        let wire = Wire([
            .success((400, #"{"ok":false,"error_code":400,"description":"Bad Request: message is not modified"}"#)),
            .success((200, #"{"ok":true,"result":{"message_id":7}}"#)),
        ])
        let client = TelegramHTTPClient(send: wire.send)
        try await client.edit(Self.token, chat: 42, message: 7, text: "igual", buttons: [])
        try await client.edit(Self.token, chat: 42, message: 7, text: nil, buttons: [])
        #expect(wire.requests.map { $0.url?.lastPathComponent } == ["editMessageText", "editMessageReplyMarkup"])
        let body = try wire.body(1)
        #expect(body["text"] == nil)
        #expect(((body["reply_markup"] as? [String: Any])?["inline_keyboard"] as? [Any])?.isEmpty == true)
    }
}
