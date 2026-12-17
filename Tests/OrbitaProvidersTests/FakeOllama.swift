import Foundation
import Network
import os
@testable import OrbitaProviders

/// O notebook de mentira: um servidor HTTP neste Mac que responde como o proxy do Kaggle (token no
/// cabeçalho) e o Ollama atrás dele (`/api/tags` e `/api/chat`, em linhas).
final class FakeOllama: @unchecked Sendable {
    struct Call: Sendable {
        let method: String
        let path: String
        let headers: [String: String]
        let body: OrderedJSON?

        /// O pedido que só carrega o modelo.
        var isWarmUp: Bool { body?["messages"]?.items?.isEmpty == true }
        var messages: [(role: String, text: String)] {
            (body?["messages"]?.items ?? []).map { ($0["role"]?.text ?? "", $0["content"]?.text ?? "") }
        }
        /// As ferramentas que o passo aceita.
        var tools: [String] {
            (body?["format"]?["properties"]?["acao"]?["anyOf"]?.items ?? []).compactMap { $0["properties"]?["ferramenta"]?["const"]?.text }
        }
    }

    struct Reply: Sendable {
        var status = 200
        var headers: [String: String] = [:]
        var body = Data()
        /// Quanto esperar antes de mandar qualquer coisa.
        var delay: TimeInterval = 0
        /// Em quanto tempo o corpo sai, aos poucos, como um modelo que escreve devagar.
        var spread: TimeInterval = 0

        static func status(_ status: Int, _ body: String = "", headers: [String: String] = [:]) -> Reply {
            Reply(status: status, headers: headers, body: Data(body.utf8))
        }

        /// Uma resposta do Ollama em linhas, com o texto em pedaços de 7 caracteres.
        static func chat(_ text: String, reason: String = "stop", ends: Bool = true, delay: TimeInterval = 0) -> Reply {
            var lines: [String] = []
            var rest = Substring(text)
            while !rest.isEmpty {
                let piece = OrderedJSON.object(["role": .string("assistant"), "content": .string(String(rest.prefix(7)))])
                lines.append(OrderedJSON.object(["model": .string("m"), "message": piece, "done": .bool(false)]).encoded)
                rest = rest.dropFirst(7)
            }
            if ends {
                lines.append(#"{"model":"m","message":{"role":"assistant","content":""},"done":true,"done_reason":"\#(reason)","prompt_eval_count":1200,"eval_count":34}"#)
            }
            return Reply(headers: ["Content-Type": "application/x-ndjson"], body: Data(lines.joined(separator: "\n").utf8) + Data("\n".utf8), delay: delay)
        }

        /// Um passo: a ferramenta e a entrada.
        static func step(_ tool: String, _ input: OrderedJSON, delay: TimeInterval = 0) -> Reply {
            chat(OrderedJSON.object([
                "pensamento": .string("próximo passo"), "acao": .object(["ferramenta": .string(tool), "entrada": input]),
            ]).encoded, delay: delay)
        }
    }

    static let token = "token-de-mentira-do-notebook"
    static let tags = #"{"models":[{"name":"qwen2.5-coder:14b","size":1},{"name":"llama3:latest","size":1}]}"#

    let address: String
    private let listener: NWListener
    private let lock = NSLock()
    private var recorded: [Call] = []
    private let answer: @Sendable (Call) -> Reply

    /// `chat` responde aos pedidos de conversa; o de carregar o modelo, os modelos e o token são dele mesmo.
    static func start(tags: String = FakeOllama.tags, chat: @escaping @Sendable (Call) -> Reply = { _ in .chat("{}") }) async throws -> FakeOllama {
        try await serving { call in
            guard call.headers["authorization"] == "Bearer \(token)" else { return .status(401, #"{"detail":"unauthorized"}"#) }
            if call.path == "/api/tags" { return .status(200, tags) }
            guard call.path == "/api/chat" else { return .status(404, "404 page not found") }
            return call.isWarmUp ? .chat("") : chat(call)
        }
    }

    /// O servidor cru: `answer` responde a tudo, até ao pedido de carregar o modelo.
    static func serving(_ answer: @escaping @Sendable (Call) -> Reply) async throws -> FakeOllama {
        let parameters = NWParameters.tcp
        parameters.requiredInterfaceType = .loopback
        let listener = try NWListener(using: parameters, on: .any)
        let handler = OSAllocatedUnfairLock<(@Sendable (NWConnection) -> Void)?>(initialState: nil)
        listener.newConnectionHandler = { connection in handler.withLock { $0 }?(connection) }
        let port: UInt16 = await withCheckedContinuation { continuation in
            let done = OSAllocatedUnfairLock(initialState: false)
            listener.stateUpdateHandler = { [weak listener] state in
                guard case .ready = state, let port = listener?.port?.rawValue, !done.withLock({ was in defer { was = true }; return was }) else { return }
                continuation.resume(returning: port)
            }
            listener.start(queue: .global())
        }
        let server = FakeOllama(listener: listener, port: port, answer: answer)
        handler.withLock { $0 = { [weak server] connection in server?.serve(connection) } }
        return server
    }

    private init(listener: NWListener, port: UInt16, answer: @escaping @Sendable (Call) -> Reply) {
        self.listener = listener
        self.answer = answer
        address = "http://127.0.0.1:\(port)"
    }

    deinit { listener.cancel() }
    func stop() { listener.cancel() }

    var calls: [Call] { lock.withLock { recorded } }
    /// Os pedidos de conversa, sem o de carregar o modelo.
    var chats: [Call] { calls.filter { $0.path == "/api/chat" && !$0.isWarmUp } }

    /// A conexão com este notebook, com o token guardado e o Kaggle escolhido.
    func connection(token: String? = FakeOllama.token, model: String = "qwen2.5-coder:14b", selected: Bool = true) -> KaggleConnection {
        let secrets = InMemorySecretStore(token.map { [KaggleConnection.tokenAccount: $0] } ?? [:])
        let connection = KaggleConnection(secrets: secrets, server: OllamaClient(), pause: { _ in })
        connection.configure(address: address, model: model, isSelected: selected)
        return connection
    }

    private func serve(_ connection: NWConnection) {
        connection.start(queue: .global())
        read(connection, received: Data())
    }

    /// O corpo em 40 pedaços, um depois do outro.
    private static func trickle(_ whole: Data, piece index: Int, every pause: TimeInterval, on connection: NWConnection) {
        let piece = whole.subdata(in: whole.count * index / 40..<whole.count * (index + 1) / 40)
        connection.send(content: piece, completion: .contentProcessed { _ in
            guard index < 39 else { return connection.cancel() }
            DispatchQueue.global().asyncAfter(deadline: .now() + pause) { trickle(whole, piece: index + 1, every: pause, on: connection) }
        })
    }

    private func read(_ connection: NWConnection, received: Data) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 1 << 20) { [weak self] data, _, isComplete, error in
            guard let self else { return connection.cancel() }
            let received = received + (data ?? Data())
            if let end = received.range(of: Data("\r\n\r\n".utf8)), let head = KaggleGate.Head(received[..<end.lowerBound]),
               received.count - end.upperBound >= head.length {
                let call = Call(method: head.method, path: head.path, headers: head.headers, body: try? OrderedJSON(received.subdata(in: end.upperBound..<received.count)))
                self.lock.withLock { self.recorded.append(call) }
                let reply = self.answer(call)
                DispatchQueue.global().asyncAfter(deadline: .now() + reply.delay) {
                    var text = "HTTP/1.1 \(reply.status) X\r\nConnection: close\r\n"
                    for (name, value) in reply.headers { text += "\(name): \(value)\r\n" }
                    let whole = Data((text + "\r\n").utf8) + reply.body
                    guard reply.spread > 0 else {
                        return connection.send(content: whole, contentContext: .finalMessage, isComplete: true, completion: .contentProcessed { _ in })
                    }
                    Self.trickle(whole, piece: 0, every: reply.spread / 39, on: connection)
                }
            } else if error == nil, !isComplete {
                self.read(connection, received: received)
            } else {
                connection.cancel()
            }
        }
    }
}
