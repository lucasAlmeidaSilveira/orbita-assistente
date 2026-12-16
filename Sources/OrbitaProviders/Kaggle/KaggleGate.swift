import Foundation
import Network
import os

/// A portaria de uma execução pelo Kaggle: um servidor HTTP mínimo que só este Mac alcança, aberto
/// enquanto o `claude` roda. Ele recebe o endereço dela e um bilhete sorteado, que só vale aqui; o
/// endereço e o token do notebook não saem do Helper. A conversa é traduzida pelo `KaggleDialogue`.
///
/// A resposta sai inteira, de uma vez. Uma falha é respondida com 400, que o `claude` não repete, e fica
/// em `failure`: é ela que o provedor conta, e não o texto do `claude`.
final class KaggleGate: @unchecked Sendable {
    enum Failure: Error, Sendable, Equatable {
        /// O notebook não atendeu, ou o pedido não cabe nele: o turno pode sair pelo Claude.
        case unavailable(String)
        /// A resposta do modelo não serve: é falha do turno.
        case truncated
        case invalid(String)
    }

    static let maxRequest = 16 * 1024 * 1024
    private static let maxHead = 64 * 1024
    private static let queue = DispatchQueue(label: "dev.orbita.assistente.kaggle")

    let port: UInt16
    let ticket: String
    private let listener: NWListener
    private let connection: KaggleConnection
    private let lock = NSLock()
    private var dialogue: KaggleDialogue
    private var stored: Failure?
    private var tasks: [UUID: Task<Void, Never>] = [:]
    private var isClosed = false

    var address: String { "http://127.0.0.1:\(port)" }
    var failure: Failure? { lock.withLock { stored } }

    private init(listener: NWListener, port: UInt16, dialogue: KaggleDialogue, connection: KaggleConnection) {
        self.listener = listener
        self.port = port
        self.dialogue = dialogue
        self.connection = connection
        ticket = (0..<32).map { _ in String(format: "%02x", UInt8.random(in: .min ... .max)) }.joined()
    }

    static func open(_ dialogue: KaggleDialogue, connection: KaggleConnection) async throws -> KaggleGate {
        let parameters = NWParameters.tcp
        // Nada de fora deste Mac chega aqui.
        parameters.requiredInterfaceType = .loopback
        guard let listener = try? NWListener(using: parameters, on: .any) else { throw Failure.unavailable("a portaria deste Mac não abriu") }
        let handler = OSAllocatedUnfairLock<(@Sendable (NWConnection) -> Void)?>(initialState: nil)
        listener.newConnectionHandler = { connection in
            if let handle = handler.withLock({ $0 }) { handle(connection) } else { connection.cancel() }
        }
        let port: UInt16 = try await withCheckedThrowingContinuation { continuation in
            let resumed = OSAllocatedUnfairLock(initialState: false)
            @Sendable func resume(_ result: Result<UInt16, any Error>) {
                let isFirst = resumed.withLock { done in
                    defer { done = true }
                    return !done
                }
                if isFirst { continuation.resume(with: result) }
            }
            listener.stateUpdateHandler = { [weak listener] state in
                switch state {
                case .ready: if let port = listener?.port?.rawValue { resume(.success(port)) }
                case .failed, .cancelled: resume(.failure(Failure.unavailable("a portaria deste Mac não abriu")))
                default: break
                }
            }
            listener.start(queue: queue)
        }
        let gate = KaggleGate(listener: listener, port: port, dialogue: dialogue, connection: connection)
        handler.withLock { $0 = { [weak gate] connection in gate?.serve(connection) } }
        return gate
    }

    /// Fecha a porta e larga o que ainda espera o notebook.
    func close() {
        listener.cancel()
        let running = lock.withLock { () -> [Task<Void, Never>] in
            isClosed = true
            defer { tasks = [:] }
            return Array(tasks.values)
        }
        running.forEach { $0.cancel() }
    }

    // MARK: HTTP

    struct Head: Sendable, Equatable {
        var method: String
        var path: String
        var headers: [String: String]
        var length: Int

        /// O começo de um pedido HTTP/1.1, até a linha em branco.
        init?(_ data: Data) {
            let lines = String(decoding: data, as: UTF8.self).components(separatedBy: "\r\n")
            let parts = (lines.first ?? "").split(separator: " ")
            guard parts.count == 3 else { return nil }
            method = String(parts[0])
            path = String(parts[1].prefix { $0 != "?" })
            headers = [:]
            for line in lines.dropFirst() {
                guard let colon = line.firstIndex(of: ":") else { continue }
                headers[line[..<colon].lowercased()] = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
            }
            guard headers["transfer-encoding"] == nil, let length = Int(headers["content-length"] ?? "0"), length >= 0 else { return nil }
            self.length = length
        }

        func carries(_ ticket: String) -> Bool {
            headers["authorization"] == "Bearer \(ticket)" || headers["x-api-key"] == ticket
        }
    }

    private func serve(_ connection: NWConnection) {
        connection.start(queue: Self.queue)
        read(connection, received: Data(), head: nil, start: 0)
    }

    private func read(_ connection: NWConnection, received: Data, head: Head?, start: Int) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 256 * 1024) { [weak self] data, _, isComplete, error in
            guard let self else { return connection.cancel() }
            var received = received
            received.append(data ?? Data())
            var (head, start) = (head, start)
            if head == nil, let end = received.range(of: Data("\r\n\r\n".utf8)) {
                guard let parsed = Head(received[..<end.lowerBound]) else {
                    return self.send(Self.error("pedido que a portaria não lê"), status: "400 Bad Request", on: connection)
                }
                (head, start) = (parsed, end.upperBound)
                // O bilhete é conferido antes do corpo: quem não é da execução não manda nada.
                guard parsed.carries(self.ticket) else {
                    return self.send(Self.error("bilhete recusado", type: "authentication_error"), status: "401 Unauthorized", on: connection)
                }
                guard parsed.length <= Self.maxRequest else {
                    return self.send(Self.error("pedido grande demais"), status: "413 Payload Too Large", on: connection)
                }
            }
            if let head, received.count - start >= head.length {
                return self.start(head, body: received.subdata(in: start..<start + head.length), on: connection)
            }
            guard error == nil, !isComplete, head != nil || received.count <= Self.maxHead else { return connection.cancel() }
            self.read(connection, received: received, head: head, start: start)
        }
    }

    private func start(_ head: Head, body: Data, on connection: NWConnection) {
        let id = UUID()
        lock.withLock {
            guard !isClosed else { return connection.cancel() }
            tasks[id] = Task { [weak self] in
                await self?.answer(head, body: body, on: connection)
                self?.lock.withLock { self?.tasks[id] = nil }
            }
        }
    }

    private func answer(_ head: Head, body: Data, on connection: NWConnection) async {
        switch (head.method, head.path) {
        case ("POST", "/v1/messages"):
            do {
                let (data, type) = try await reply(to: body)
                send(data, status: "200 OK", type: type, on: connection)
            } catch is CancellationError {
                connection.cancel()
            } catch {
                let failure = error as? Failure ?? .unavailable("a portaria deste Mac falhou")
                lock.withLock { if stored == nil { stored = failure } }
                send(Self.error(Self.text(of: failure)), status: "400 Bad Request", on: connection)
            }
        case ("POST", "/v1/messages/count_tokens"):
            send(Data("{\"input_tokens\":\(body.count * 10 / 28)}".utf8), status: "200 OK", on: connection)
        default:
            send(Self.error("rota que a portaria não tem", type: "not_found_error"), status: "404 Not Found", on: connection)
        }
    }

    private func reply(to body: Data) async throws -> (Data, String) {
        // Depois de uma falha, nada mais sai: o turno já acabou.
        if let failure { throw failure }
        do {
            let (request, limits) = try lock.withLock { (try dialogue.request(from: body), dialogue.limits) }
            let answer = try await connection.chat(request.body, window: limits)
            let reply = try lock.withLock { try dialogue.reply(answer, to: request) }
            let streams = (try? OrderedJSON(body))?["stream"]?.isTrue == true
            return streams ? (reply.events, "text/event-stream") : (reply.json, "application/json")
        } catch let problem as OllamaProblem {
            throw Failure.unavailable(problem.text)
        } catch let failure as KaggleDialogue.Failure {
            switch failure {
            case .tooLarge: throw Failure.unavailable("o pedido não cabe na janela de 32 mil tokens do modelo")
            case .truncated: throw Failure.truncated
            case .invalid(let detail): throw Failure.invalid(detail)
            case .unreadableRequest: throw Failure.unavailable("esta versão do Claude Code manda o pedido de um jeito que o Órbita não traduz")
            }
        }
    }

    static func text(of failure: Failure) -> String {
        switch failure {
        case .unavailable(let reason): reason
        case .truncated: "a resposta do modelo foi cortada"
        case .invalid(let detail): detail
        }
    }

    private static func error(_ message: String, type: String = "invalid_request_error") -> Data {
        Data(OrderedJSON.object([
            "type": .string("error"), "error": .object(["type": .string(type), "message": .string("Kaggle: " + message)]),
        ]).encoded.utf8)
    }

    private func send(_ body: Data, status: String, type: String = "application/json", on connection: NWConnection) {
        let head = "HTTP/1.1 \(status)\r\nContent-Type: \(type)\r\nContent-Length: \(body.count)\r\nCache-Control: no-store\r\nConnection: close\r\n\r\n"
        connection.send(content: Data(head.utf8) + body, completion: .contentProcessed { _ in connection.cancel() })
    }
}
