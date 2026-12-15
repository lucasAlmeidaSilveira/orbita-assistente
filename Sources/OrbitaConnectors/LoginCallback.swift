import Foundation
import Network
import os

/// A volta do login: um servidor HTTP mínimo que só este Mac alcança, numa porta livre, aberto
/// enquanto o login espera o navegador. Só aceita a volta com o `state` deste login.
final class LoginCallback: Sendable {
    private enum Phase {
        case idle
        case waiting(state: String, CheckedContinuation<[String: String], any Error>)
        case done
    }

    private static let queue = DispatchQueue(label: "dev.orbita.assistente.login")
    static let path = "/callback"
    static let maxRequest = 16_384

    private let listener: NWListener
    /// O endereço que o navegador abre na volta.
    let redirect: String
    private let phase = OSAllocatedUnfairLock<Phase>(uncheckedState: .idle)

    private init(listener: NWListener, port: UInt16) {
        self.listener = listener
        redirect = "http://localhost:\(port)\(Self.path)"
    }

    static func start() async throws -> LoginCallback {
        let parameters = NWParameters.tcp
        // Nada de fora deste Mac chega aqui.
        parameters.requiredInterfaceType = .loopback
        guard let listener = try? NWListener(using: parameters, on: .any) else { throw LoginProblem("O Órbita não conseguiu esperar a volta do navegador.") }
        let connections = OSAllocatedUnfairLock<(@Sendable (NWConnection) -> Void)?>(initialState: nil)
        listener.newConnectionHandler = { connection in
            if let handle = connections.withLock({ $0 }) { handle(connection) } else { connection.cancel() }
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
                case .ready:
                    if let port = listener?.port?.rawValue { resume(.success(port)) }
                case .failed, .cancelled:
                    resume(.failure(LoginProblem("O Órbita não conseguiu esperar a volta do navegador.")))
                default:
                    break
                }
            }
            listener.start(queue: queue)
        }
        let callback = LoginCallback(listener: listener, port: port)
        connections.withLock { $0 = { [weak callback] connection in callback?.serve(connection) } }
        return callback
    }

    /// O que veio na volta (`code`, `iss` ou `error`). Fecha a porta no fim, dê certo ou não.
    func answer(state: String, timeout: TimeInterval) async throws -> [String: String] {
        defer { stop() }
        let limit = Task { [weak self] in
            try await Task.sleep(for: .seconds(timeout))
            self?.settle(.failure(LoginProblem("O login não voltou do navegador a tempo. Tente de novo.")))
        }
        defer { limit.cancel() }
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                let isOpen = phase.withLockUnchecked { phase -> Bool in
                    guard case .idle = phase, !Task.isCancelled else { return false }
                    phase = .waiting(state: state, continuation)
                    return true
                }
                if !isOpen { continuation.resume(throwing: CancellationError()) }
            }
        } onCancel: {
            settle(.failure(CancellationError()))
        }
    }

    func stop() {
        settle(.failure(CancellationError()))
        listener.cancel()
    }

    private func settle(_ result: Result<[String: String], any Error>) {
        let waiting = phase.withLockUnchecked { phase -> CheckedContinuation<[String: String], any Error>? in
            defer { phase = .done }
            if case .waiting(_, let continuation) = phase { return continuation }
            return nil
        }
        waiting?.resume(with: result)
    }

    // MARK: HTTP

    private func serve(_ connection: NWConnection) {
        connection.start(queue: Self.queue)
        read(connection, received: Data())
    }

    private func read(_ connection: NWConnection, received: Data) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 4_096) { [weak self] data, _, isComplete, error in
            guard let self else { return connection.cancel() }
            let request = received + (data ?? Data())
            if request.range(of: Data("\r\n\r\n".utf8)) != nil {
                self.reply(to: request, on: connection)
            } else if error != nil || isComplete || request.count > Self.maxRequest {
                connection.cancel()
            } else {
                self.read(connection, received: request)
            }
        }
    }

    private func reply(to request: Data, on connection: NWConnection) {
        let line = String(decoding: request.prefix(while: { $0 != UInt8(ascii: "\r") }), as: UTF8.self)
        let answer = Self.answer(inRequest: line)
        let expected = phase.withLockUnchecked { phase -> String? in
            if case .waiting(let state, _) = phase { state } else { nil }
        }
        guard let answer, let expected, answer["state"] == expected else {
            // Outra página, ou uma volta que não é deste login: a espera continua.
            return finish(connection, status: "404 Not Found", text: "Nada aqui.")
        }
        finish(connection, status: "200 OK", text: "Pode fechar esta aba e voltar ao Órbita.")
        settle(.success(answer))
    }

    /// Os campos de `GET /callback?code=…&state=… HTTP/1.1`.
    static func answer(inRequest line: String) -> [String: String]? {
        let parts = line.split(separator: " ")
        guard parts.count == 3, parts[0] == "GET", let target = URLComponents(string: String(parts[1])), target.path == path else { return nil }
        // Num formulário, o `+` é um espaço.
        var fixed = target
        fixed.percentEncodedQuery = target.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%20")
        return Dictionary((fixed.queryItems ?? []).map { ($0.name, $0.value ?? "") }, uniquingKeysWith: { first, _ in first })
    }

    private func finish(_ connection: NWConnection, status: String, text: String) {
        let page = "<!doctype html><html lang=\"pt-BR\"><meta charset=\"utf-8\"><title>Órbita</title>"
            + "<body style=\"font:16px -apple-system,sans-serif;background:#0b0d12;color:#e8eaf0;display:grid;place-items:center;height:100vh;margin:0\">"
            + "<p>\(text)</p></body></html>"
        let head = "HTTP/1.1 \(status)\r\nContent-Type: text/html; charset=utf-8\r\nContent-Length: \(page.utf8.count)\r\n"
            + "Cache-Control: no-store\r\nReferrer-Policy: no-referrer\r\n"
            + "Content-Security-Policy: default-src 'none'; style-src 'unsafe-inline'\r\nConnection: close\r\n\r\n"
        connection.send(content: Data((head + page).utf8), completion: .contentProcessed { _ in connection.cancel() })
    }
}
