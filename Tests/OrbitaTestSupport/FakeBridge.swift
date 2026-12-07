import Foundation
import OrbitaCore
import OrbitaConnectors

public let ana: ContactID = "5511900000001@s.whatsapp.net"
public let thiago: ContactID = "5511900000002@s.whatsapp.net"
public let grupo: ContactID = "120363000000000001@g.us"
public let familia: ContactID = "120363000000000009@g.us"
public let noon = Date(timeIntervalSince1970: 1_796_212_800) // 2026-12-02T12:00:00Z

/// Bridge de mentira em memória: fala o mesmo JSON-RPC do bridge de verdade, sem processo nem WhatsApp.
/// Guarda os pedidos recebidos e responde o que o teste preparou.
public final class FakeBridge: @unchecked Sendable {
    public init() {}

    private let lock = NSLock()
    private var out: AsyncStream<Data>.Continuation?
    private var received: [(method: String, params: [String: Any])] = []
    private var status: [String: Any] = ["state": "disconnected", "me": NSNull(), "lastSyncAt": NSNull()]
    private var chats: [[String: Any]] = []
    private var searchable: [[String: Any]] = []
    private var history: [String: [[String: Any]]] = [:]
    /// O que o método `audio` "baixa", por id de mensagem.
    private var audios: [String: Data] = [:]
    /// Caminho que o método `audio` devolve no lugar do arquivo gravado (para testar resposta errada).
    public var audioPathOverride: String?
    /// O que o método `image` "baixa", por id de mensagem.
    private var images: [String: Data] = [:]
    /// Caminho que o método `image` devolve no lugar do arquivo gravado (para testar resposta errada).
    public var imagePathOverride: String?
    /// Métodos que não respondem (para testar tempo limite).
    public var silent: Set<String> = []
    /// Erro devolvido por método.
    public var errors: [String: (code: Int, message: String)] = [:]

    public var requests: [String] { lock.withLock { received.map(\.method) } }

    public func params(of method: String) -> [String: Any]? {
        lock.withLock { received.last { $0.method == method }?.params }
    }

    /// Os parâmetros de cada chamada ao método, na ordem.
    public func calls(of method: String) -> [[String: Any]] {
        lock.withLock { received.filter { $0.method == method }.map(\.params) }
    }

    public func setStatus(state: String, me: String? = nil) {
        lock.withLock { status = ["state": state, "me": me ?? NSNull() as Any, "lastSyncAt": NSNull()] }
    }

    public func setChats(_ list: [[String: Any]]) {
        lock.withLock { chats = list }
    }

    /// Conversas que só a busca acha (fora das recentes): `listChats` com `query` devolve as que têm
    /// o texto no nome, sem diferenciar maiúscula, depois das de `setChats`.
    public func setSearchable(_ list: [[String: Any]]) {
        lock.withLock { searchable = list }
    }

    public func setHistory(_ chat: String, _ messages: [[String: Any]]) {
        lock.withLock { history[chat] = messages }
    }

    /// O áudio de uma mensagem. Sem isto, `audio` responde erro, como o bridge que não tem mais o áudio.
    public func setAudio(_ id: String, _ bytes: Data) {
        lock.withLock { audios[id] = bytes }
    }

    /// A foto de uma mensagem. Sem isto, `image` responde erro, como o bridge que não tem mais a imagem.
    public func setImage(_ id: String, _ bytes: Data) {
        lock.withLock { images[id] = bytes }
    }

    /// Como o bridge de verdade: grava um arquivo novo `0600` em `dir` (`0700`) e devolve o caminho.
    private func saveAudio(_ params: [String: Any]) -> String? {
        guard let id = params["id"] as? String, let dir = params["dir"] as? String else { return nil }
        let stored: (bytes: Data?, override: String?) = lock.withLock { (audios[id], audioPathOverride) }
        return Self.save(stored.bytes, in: dir, extension: "ogg", override: stored.override)
    }

    private func saveImage(_ params: [String: Any]) -> String? {
        guard let id = params["id"] as? String, let dir = params["dir"] as? String else { return nil }
        let stored: (bytes: Data?, override: String?) = lock.withLock { (images[id], imagePathOverride) }
        return Self.save(stored.bytes, in: dir, extension: "jpg", override: stored.override)
    }

    private static func save(_ bytes: Data?, in dir: String, extension ext: String, override: String?) -> String? {
        guard let bytes else { return nil }
        let folder = URL(fileURLWithPath: dir, isDirectory: true)
        let folderMode: [FileAttributeKey: Any] = [.posixPermissions: 0o700]
        let fileMode: [FileAttributeKey: Any] = [.posixPermissions: 0o600]
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: folderMode)
        let file = folder.appendingPathComponent(UUID().uuidString + "." + ext)
        FileManager.default.createFile(atPath: file.path, contents: bytes, attributes: fileMode)
        return override ?? file.path
    }

    /// Abre um canal novo, como se o processo tivesse acabado de subir.
    public func open() -> SidecarChannel {
        let (lines, sink) = AsyncStream.makeStream(of: Data.self, bufferingPolicy: .unbounded)
        lock.withLock {
            out?.finish()
            out = sink
        }
        return SidecarChannel(
            lines: lines,
            send: { [weak self] line in self?.handle(line, sink: sink) },
            close: { sink.finish() }
        )
    }

    public var launcher: SidecarLauncher { { [self] in open() } }

    /// Derruba o "processo": o canal atual fecha.
    public func crash() {
        lock.withLock {
            out?.finish()
            out = nil
        }
    }

    public func notify(_ method: String, _ params: [String: Any]) {
        let sink = lock.withLock { out }
        sink?.yield(Self.line(["jsonrpc": "2.0", "method": method, "params": params]))
    }

    public func emit(_ message: [String: Any]) {
        notify("message", message)
    }

    /// Escreve uma linha qualquer no "stdout" do bridge.
    public func write(raw: String) {
        let sink = lock.withLock { out }
        sink?.yield(Data(raw.utf8))
    }

    private func handle(_ line: Data, sink: AsyncStream<Data>.Continuation) {
        guard let request = try? JSONSerialization.jsonObject(with: line) as? [String: Any],
              let method = request["method"] as? String, let id = request["id"] else { return }
        let params = request["params"] as? [String: Any] ?? [:]
        let (isSilent, planned, generic): (Bool, (code: Int, message: String)?, Any) = lock.withLock {
            received.append((method, params))
            let result: Any = switch method {
            case "status": status
            case "listChats":
                if let query = params["query"] as? String {
                    chats + searchable.filter { ($0["name"] as? String)?.localizedCaseInsensitiveContains(query) == true }
                } else {
                    chats
                }
            case "history": history[params["chat"] as? String ?? ""] ?? []
            default: ["ok": true]
            }
            return (silent.contains(method), errors[method], result)
        }
        guard !isSilent else { return }
        var error = planned
        var result = generic
        if method == "audio", planned == nil {
            if let path = saveAudio(params) {
                let saved: [String: Any] = ["path": path]
                result = saved
            } else {
                let missing: (code: Int, message: String) = (-32000, "Áudio não encontrado.")
                error = missing
            }
        }
        if method == "image", planned == nil {
            if let path = saveImage(params) {
                let saved: [String: Any] = ["path": path]
                result = saved
            } else {
                let missing: (code: Int, message: String) = (-32000, "Imagem não encontrada.")
                error = missing
            }
        }
        if let error {
            sink.yield(Self.line(["jsonrpc": "2.0", "id": id, "error": ["code": error.code, "message": error.message]]))
        } else {
            sink.yield(Self.line(["jsonrpc": "2.0", "id": id, "result": result]))
        }
    }

    private static func line(_ object: [String: Any]) -> Data {
        (try? JSONSerialization.data(withJSONObject: object)) ?? Data()
    }
}

/// `Message` do contrato, como o bridge manda.
public func wireMessage(
    _ id: String, chat: ContactID = ana, chatName: String = "Ana", isGroup: Bool = false,
    sender: ContactID? = nil, senderName: String = "Ana", text: String, mentionsMe: Bool = false,
    attachments: [[String: Any]] = [], sentAt: String = "2026-12-02T12:00:00.000Z"
) -> [String: Any] {
    [
        "id": id, "chat": chat, "chatName": chatName, "isGroup": isGroup, "sender": sender ?? chat,
        "senderName": senderName, "text": text, "mentionsMe": mentionsMe, "quoted": NSNull(),
        "attachments": attachments, "audioPath": NSNull(), "sentAt": sentAt,
    ]
}

/// Uma foto como o bridge manda: a legenda no texto, com o anexo de imagem.
public func wireImage(
    _ id: String, chat: ContactID = ana, chatName: String = "Ana", isGroup: Bool = false,
    sender: ContactID? = nil, senderName: String = "Ana", caption: String = "", sentAt: String = "2026-12-02T12:00:00.000Z"
) -> [String: Any] {
    let photo: [String: Any] = ["type": "image", "mimeType": "image/jpeg", "fileName": NSNull(), "size": 20_480]
    return wireMessage(
        id, chat: chat, chatName: chatName, isGroup: isGroup, sender: sender, senderName: senderName, text: caption,
        attachments: [photo], sentAt: sentAt
    )
}

/// Uma nota de voz como o bridge manda: sem texto, com o anexo de áudio.
public func wireAudio(
    _ id: String, chat: ContactID = ana, chatName: String = "Ana", isGroup: Bool = false,
    sender: ContactID? = nil, senderName: String = "Ana", sentAt: String = "2026-12-02T12:00:00.000Z"
) -> [String: Any] {
    let voice: [String: Any] = ["type": "audio", "mimeType": "audio/ogg; codecs=opus", "fileName": NSNull(), "size": 4096]
    return wireMessage(
        id, chat: chat, chatName: chatName, isGroup: isGroup, sender: sender, senderName: senderName, text: "",
        attachments: [voice], sentAt: sentAt
    )
}

/// Transcritor de mentira: o "áudio" é um arquivo de texto e a transcrição é o que está escrito nele.
/// Assim o teste confere que o arquivo existia na hora de transcrever, sem microfone nem Speech.
public final class FakeTranscriber: AudioTranscribing, @unchecked Sendable {
    private let lock = NSLock()
    private var current: TranscriptionStatus
    private var afterAsking: TranscriptionStatus?
    private var asked = 0
    private var seen: [URL] = []
    private var running = 0
    private var peak = 0
    private var gate: AsyncStream<Void>?
    private var release: AsyncStream<Void>.Continuation?

    /// - Parameter afterAsking: o estado depois de `requestAccess` (a pessoa respondeu ao pedido).
    public init(_ status: TranscriptionStatus = .ready, afterAsking: TranscriptionStatus? = nil) {
        current = status
        self.afterAsking = afterAsking
    }

    /// Quantas vezes a permissão foi pedida.
    public var requests: Int { lock.withLock { asked } }
    /// Os arquivos que chegaram para transcrever, em ordem.
    public var files: [URL] { lock.withLock { seen } }
    /// O máximo de transcrições que rodaram ao mesmo tempo.
    public var maxConcurrent: Int { lock.withLock { peak } }

    public func set(_ status: TranscriptionStatus) { lock.withLock { current = status } }

    /// As próximas transcrições param antes de responder, até `open()`.
    public func hold() {
        let (stream, continuation) = AsyncStream.makeStream(of: Void.self)
        lock.withLock {
            gate = stream
            release = continuation
        }
    }

    public func open() {
        lock.withLock {
            release?.finish()
            release = nil
            gate = nil
        }
    }

    private func enter(_ file: URL) -> AsyncStream<Void>? {
        lock.lock()
        defer { lock.unlock() }
        seen.append(file)
        running += 1
        peak = max(peak, running)
        return gate
    }

    private func leave() {
        lock.lock()
        running -= 1
        lock.unlock()
    }

    public func status() async -> TranscriptionStatus { lock.withLock { current } }

    /// Como o de verdade: só pergunta enquanto a permissão não foi respondida.
    public func requestAccess() async -> TranscriptionStatus {
        lock.withLock {
            guard current.state == .needsPermission else { return current }
            asked += 1
            if let afterAsking { current = afterAsking }
            return current
        }
    }

    public func transcribe(_ file: URL) async throws -> String {
        let pause: AsyncStream<Void>? = enter(file)
        defer { leave() }
        if let pause {
            for await _ in pause {}
        }
        try Task.checkCancellation()
        guard let text = try? String(contentsOf: file, encoding: .utf8), !text.isEmpty else {
            throw TranscriptionError.failed
        }
        return text
    }
}

/// Espera uma condição ficar verdadeira, sem dormir mais que o necessário.
public func eventually(seconds: Double = 5, _ condition: @Sendable () async -> Bool) async -> Bool {
    let deadline = ContinuousClock.now + .seconds(seconds)
    while ContinuousClock.now < deadline {
        if await condition() { return true }
        try? await Task.sleep(for: .milliseconds(10))
    }
    return await condition()
}

/// Guarda valores vindos de outras tarefas.
public actor Collector<Value: Sendable> {
    public private(set) var values: [Value] = []
    public init() {}
    public func add(_ value: Value) { values.append(value) }
    public var count: Int { values.count }
}
