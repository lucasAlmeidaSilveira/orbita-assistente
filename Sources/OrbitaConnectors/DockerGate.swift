import Darwin
import Foundation
import os

/// O Docker deste Mac: onde o socket dele pode estar e, com o Docker Desktop fechado, como abri-lo.
public struct DockerHost: Sendable {
    public var sockets: [String]
    /// Abre o Docker sem trazer a janela para a frente; `nil` quando não há o que abrir.
    public var open: (@Sendable () -> Void)?
    /// Quanto esperar o Docker responder depois de aberto.
    public var patience: TimeInterval

    public init(sockets: [String], open: (@Sendable () -> Void)? = nil, patience: TimeInterval = 120) {
        self.sockets = sockets
        self.open = open
        self.patience = patience
    }

    static let app = "/Applications/Docker.app"
    /// Onde o Docker Desktop guarda o `docker compose` e o `docker build`.
    public static let plugins = app + "/Contents/Resources/cli-plugins"

    /// O Docker instalado; `nil` quando não há nenhum.
    public static func installed(home: String = NSHomeDirectory()) -> DockerHost? {
        let manager = FileManager.default
        let sockets = [
            home + "/.docker/run/docker.sock", home + "/.orbstack/run/docker.sock", home + "/.colima/default/docker.sock", "/var/run/docker.sock",
        ]
        let hasApp = manager.fileExists(atPath: app)
        guard hasApp || sockets.contains(where: { manager.fileExists(atPath: $0) }) else { return nil }
        var open: (@Sendable () -> Void)?
        if hasApp { open = { openApp() } }
        return DockerHost(sockets: sockets, open: open)
    }

    private static func openApp() {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/open")
        process.arguments = ["-g", "-j", "-a", app]
        try? process.run()
    }
}

/// A portaria do Docker de um turno: um socket só dele, por onde os comandos do agente falam com o
/// Docker do Mac. Cada pedido é lido, conferido (`DockerPolicy`) e refeito antes de seguir, um por
/// conexão; o que não é liberado volta com o motivo. Só é aberta quando o turno tem pasta de trabalho.
///
/// O Docker só é procurado no primeiro pedido, e o Docker Desktop fechado é aberto nessa hora. Ao
/// fechar, tudo o que o turno criou (containers, redes e volumes) é apagado; as imagens ficam.
public final class DockerGate: Sendable {
    private struct State {
        var isClosed = false
        var wasUsed = false
        var hasOpened = false
        var sockets: Set<Int32> = []
    }

    /// Os turnos com portaria aberta neste processo: o que tem a etiqueta de outro é sobra.
    private static let live = OSAllocatedUnfairLock<Set<String>>(initialState: [])
    private static let log = Logger(subsystem: "dev.orbita.assistente", category: "docker")
    private static let queue = DispatchQueue(label: "dev.orbita.assistente.docker")
    static let maxHead = 65_536
    static let maxBody = 4 << 20

    public let path: String
    private let host: DockerHost
    private let policy: DockerPolicy
    private let listener: Int32
    private let source: any DispatchSourceRead
    private let state = OSAllocatedUnfairLock(initialState: State())

    /// - Parameters:
    ///   - folder: onde o socket nasce (só do usuário). O caminho inteiro cabe em 103 caracteres.
    ///   - folders: as pastas de trabalho do turno, as únicas que um container monta.
    public init(host: DockerHost, folder: URL, folders: [String]) throws {
        let turn = UUID().uuidString.lowercased()
        let real = realpath(folder.path, nil)
        defer { free(real) }
        path = (real.map { String(cString: $0) } ?? folder.path) + "/d-\(turn.prefix(8)).sock"
        self.host = host
        policy = DockerPolicy(turn: turn, folders: folders.map { folder in
            guard let real = realpath(folder, nil) else { return folder }
            defer { free(real) }
            return String(cString: real)
        })
        guard let address = Self.address(path) else { throw DockerRefusal("o caminho do socket é longo demais") }
        let listener = socket(AF_UNIX, SOCK_STREAM, 0)
        guard listener >= 0 else { throw DockerRefusal("o socket não abriu") }
        unlink(path)
        guard Self.with(address, { bind(listener, $0, $1) }) == 0, chmod(path, 0o600) == 0, listen(listener, 64) == 0,
              fcntl(listener, F_SETFL, O_NONBLOCK) == 0 else {
            Darwin.close(listener)
            throw DockerRefusal("o socket não abriu")
        }
        self.listener = listener
        source = DispatchSource.makeReadSource(fileDescriptor: listener, queue: Self.queue)
        Self.live.withLock { _ = $0.insert(turn) }
        source.setCancelHandler { Darwin.close(listener) }
        source.setEventHandler { [weak self] in
            while true {
                let client = accept(listener, nil, nil)
                guard client >= 0 else { return }
                guard let self, self.keep(client) else { Darwin.close(client); continue }
                Thread.detachNewThread {
                    self.serve(client)
                    self.drop(client)
                }
            }
        }
        source.resume()
    }

    /// Fecha o socket, corta as conexões e apaga o que o turno criou no Docker.
    public func close() async {
        let wasUsed = state.withLock { state -> Bool? in
            guard !state.isClosed else { return nil }
            state.isClosed = true
            for socket in state.sockets { shutdown(socket, SHUT_RDWR) }
            return state.wasUsed
        }
        guard let wasUsed else { return }
        source.cancel()
        unlink(path)
        if wasUsed {
            await withCheckedContinuation { done in
                Thread.detachNewThread {
                    self.sweep { $0 == self.policy.turn }
                    done.resume()
                }
            }
        }
        Self.live.withLock { _ = $0.remove(policy.turn) }
    }

    // MARK: As conexões

    private func keep(_ socket: Int32) -> Bool {
        var on: Int32 = 1
        setsockopt(socket, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))
        // O socket aceito herda o modo sem espera do que escuta.
        _ = fcntl(socket, F_SETFL, 0)
        return state.withLock { state in
            guard !state.isClosed else { return false }
            state.sockets.insert(socket)
            return true
        }
    }

    private func drop(_ socket: Int32) {
        state.withLock { _ = $0.sockets.remove(socket) }
        Darwin.close(socket)
    }

    private static func address(_ path: String) -> sockaddr_un? {
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        let bytes = Array(path.utf8)
        guard bytes.count < MemoryLayout.size(ofValue: address.sun_path) else { return nil }
        withUnsafeMutableBytes(of: &address.sun_path) { $0.copyBytes(from: bytes) }
        return address
    }

    private static func with(_ address: sockaddr_un, _ body: (UnsafePointer<sockaddr>, socklen_t) -> Int32) -> Int32 {
        var address = address
        return withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { body($0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
        }
    }

    /// Liga no primeiro socket do Docker que atender.
    private func dial(evenClosed: Bool = false) -> Int32? {
        for path in host.sockets {
            guard let address = Self.address(path) else { continue }
            let upstream = socket(AF_UNIX, SOCK_STREAM, 0)
            guard upstream >= 0 else { return nil }
            if Self.with(address, { Darwin.connect(upstream, $0, $1) }) == 0 {
                if evenClosed {
                    var on: Int32 = 1
                    setsockopt(upstream, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))
                    return upstream
                }
                if keep(upstream) { return upstream }
            }
            Darwin.close(upstream)
        }
        return nil
    }

    private var isClosed: Bool { state.withLock(\.isClosed) }

    /// Liga no Docker; se ele está fechado, abre e espera. Na primeira vez, apaga as sobras de turnos
    /// que não terminaram (o Helper caiu no meio).
    private func connect() -> Int32? {
        var upstream = dial()
        if upstream == nil, let open = host.open {
            let first = state.withLock { state in
                defer { state.hasOpened = true }
                return !state.hasOpened
            }
            if first {
                Self.log.info("abrindo o Docker para um agente")
                open()
            }
            let deadline = Date().addingTimeInterval(host.patience)
            while upstream == nil, Date() < deadline, !isClosed {
                Thread.sleep(forTimeInterval: 0.5)
                if call("GET", "/_ping")?.status == 200 { upstream = dial() }
            }
        }
        guard let upstream else { return nil }
        let first = state.withLock { state in
            defer { state.wasUsed = true }
            return !state.wasUsed
        }
        if first {
            let live = Self.live.withLock { $0 }
            sweep { !live.contains($0) }
        }
        return upstream
    }

    private func serve(_ client: Int32) {
        let reader = SocketReader(client)
        guard let head = reader.head(limit: Self.maxHead), let request = DockerRequest(head: head) else {
            return Self.answer(client, 400, "o pedido não foi entendido")
        }
        guard let upstream = connect() else {
            return Self.answer(client, 503, "o Docker deste Mac não respondeu: peça ao usuário para abri-lo")
        }
        defer { drop(upstream) }
        do {
            let target = try prepare(request, reader)
            guard writeAll(upstream, request.head(target: target.path, length: target.body?.count)) else { throw DockerRefusal("o Docker não respondeu") }
            if let body = target.body {
                guard writeAll(upstream, body) else { throw DockerRefusal("o Docker não respondeu") }
            } else {
                if request.expectsContinue { _ = writeAll(client, Data("HTTP/1.1 100 Continue\r\n\r\n".utf8)) }
                guard request.relayBody(from: reader, to: upstream) else { return }
            }
            relay(client, reader, upstream, upgrades: request.upgrade != nil)
        } catch {
            let text = (error as? DockerRefusal)?.text ?? "o pedido não foi entendido"
            Self.log.info("pedido recusado: \(request.method, privacy: .public) \(request.path, privacy: .public)")
            Self.answer(client, 403, text)
        }
    }

    /// Confere o pedido e devolve para onde ele segue, com o corpo quando foi lido e refeito.
    private func prepare(_ request: DockerRequest, _ reader: SocketReader) throws -> (path: String, body: Data?) {
        func json() throws -> Data {
            if request.expectsContinue { _ = writeAll(reader.socket, Data("HTTP/1.1 100 Continue\r\n\r\n".utf8)) }
            guard let body = request.readBody(from: reader, limit: Self.maxBody) else { throw DockerRefusal("o corpo do pedido não foi entendido") }
            return body
        }
        let query = request.query.map { "?" + $0 } ?? ""
        let same = request.version + request.path + query
        switch DockerPolicy.rule(method: request.method, path: request.path, query: request.query) {
        case .refuse(let reason): throw DockerRefusal(reason)
        case .pass: return (same, nil)
        case .list: return (request.version + request.path + "?" + (try policy.filtered(request.query)), nil)
        case .container(let id):
            _ = try ownContainer(id)
            return (same, nil)
        case .start(let id):
            try policy.recheck(inspected: try ownContainer(id))
            return (same, Data())
        case .createExec(let id):
            _ = try ownContainer(id)
            let body = try json()
            try DockerPolicy.checkExec(body)
            return (same, body)
        case .exec(let id):
            guard DockerPolicy.isName(id), let exec = inspect("/exec/\(id)/json"), let container = exec["ContainerID"] as? String else {
                throw DockerRefusal("esse comando não é de um container deste turno")
            }
            _ = try ownContainer(container)
            return (same, nil)
        case .createContainer:
            let container = try policy.container(try json())
            for id in container.containers { _ = try ownContainer(id) }
            for name in container.networks { try ownNetwork(name) }
            for name in container.volumes { try ownVolume(name, creating: true) }
            return (same, container.body)
        case .createNetwork: return (same, try policy.createdNetwork(try json()))
        case .network(let name):
            try ownNetwork(name)
            return (same, nil)
        case .connect(let name):
            try ownNetwork(name)
            let body = try json()
            let object = try DockerPolicy.object(body)
            guard object.keys.filter({ $0.lowercased() == "container" }) == ["Container"], let id = object["Container"] as? String else {
                throw DockerRefusal("o pedido não diz o container")
            }
            _ = try ownContainer(id)
            return (same, body)
        case .createVolume:
            let body = try json()
            let made = try policy.createdVolume(body)
            if let name = try DockerPolicy.object(body)["Name"] as? String, !name.isEmpty { try ownVolume(name, creating: false) }
            return (same, made)
        case .volume(let name):
            guard DockerPolicy.isName(name), policy.isOwn(inspect("/volumes/\(name)")?["Labels"]) else {
                throw DockerRefusal("o volume “\(name)” não é deste turno")
            }
            return (same, nil)
        }
    }

    // MARK: De quem é

    @discardableResult
    private func ownContainer(_ id: String) throws -> [String: Any] {
        guard DockerPolicy.isName(id), let found = inspect("/containers/\(id)/json") else { throw DockerRefusal("No such container: \(id)") }
        guard policy.isOwn((found["Config"] as? [String: Any])?["Labels"]) else {
            throw DockerRefusal("o container “\(id)” não é deste turno: um agente só mexe nos que ele mesmo subiu")
        }
        return found
    }

    private func ownNetwork(_ name: String) throws {
        guard DockerPolicy.isName(name), policy.isOwn(inspect("/networks/\(name)")?["Labels"]) else {
            throw DockerRefusal("a rede “\(name)” não é deste turno")
        }
    }

    /// Um volume que já existe e não é do turno pode ter o banco do usuário dentro.
    private func ownVolume(_ name: String, creating: Bool) throws {
        guard DockerPolicy.isName(name), let reply = call("GET", "/volumes/\(name)") else { throw DockerRefusal("o volume “\(name)” não vale") }
        if reply.status == 404 {
            guard creating else { return }
            guard call("POST", "/volumes/create", try policy.volume(named: name))?.status == 201 else { throw DockerRefusal("o volume “\(name)” não foi criado") }
            return
        }
        guard reply.status == 200, policy.isOwn((try? DockerPolicy.object(reply.body))?["Labels"]) else {
            throw DockerRefusal("o volume “\(name)” já existe e não é deste turno: use outro nome")
        }
    }

    private func inspect(_ path: String) -> [String: Any]? {
        guard let reply = call("GET", path), reply.status == 200 else { return nil }
        return try? JSONSerialization.jsonObject(with: reply.body) as? [String: Any]
    }

    // MARK: A faxina

    /// Apaga os containers, as redes e os volumes com a etiqueta dos turnos que `matching` escolhe.
    private func sweep(_ matching: (String) -> Bool) {
        let filter = "filters=%7B%22label%22%3A%5B%22\(DockerPolicy.label)%22%5D%7D"
        func turn(_ item: [String: Any]) -> Bool { ((item["Labels"] as? [String: Any])?[DockerPolicy.label] as? String).map(matching) ?? false }
        func list(_ path: String) -> Any? { call("GET", path, closed: true).flatMap { try? JSONSerialization.jsonObject(with: $0.body) } }
        var removed = 0
        for item in (list("/containers/json?all=1&" + filter) as? [[String: Any]] ?? []) where turn(item) {
            guard let id = item["Id"] as? String else { continue }
            _ = call("DELETE", "/containers/\(id)?force=1&v=1", closed: true)
            removed += 1
        }
        for item in (list("/networks?" + filter) as? [[String: Any]] ?? []) where turn(item) {
            if let id = item["Id"] as? String { _ = call("DELETE", "/networks/\(id)", closed: true) }
        }
        for item in ((list("/volumes?" + filter) as? [String: Any])?["Volumes"] as? [[String: Any]] ?? []) where turn(item) {
            if let name = item["Name"] as? String, DockerPolicy.isName(name) { _ = call("DELETE", "/volumes/\(name)", closed: true) }
        }
        if removed > 0 { Self.log.info("containers de agente apagados: \(removed)") }
    }

    // MARK: O HTTP

    /// Um pedido da própria portaria ao Docker, com a resposta inteira.
    private func call(_ method: String, _ path: String, _ body: Data? = nil, closed: Bool = false) -> (status: Int, body: Data)? {
        guard let upstream = dial(evenClosed: closed) else { return nil }
        defer { if closed { Darwin.close(upstream) } else { drop(upstream) } }
        var limit = timeval(tv_sec: 60, tv_usec: 0)
        setsockopt(upstream, SOL_SOCKET, SO_RCVTIMEO, &limit, socklen_t(MemoryLayout<timeval>.size))
        var head = "\(method) \(path) HTTP/1.1\r\nHost: docker\r\nConnection: close\r\n"
        if let body { head += "Content-Type: application/json\r\nContent-Length: \(body.count)\r\n" }
        guard writeAll(upstream, Data((head + "\r\n").utf8) + (body ?? Data())) else { return nil }
        let reader = SocketReader(upstream)
        guard let reply = reader.head(limit: Self.maxHead), let status = DockerRequest.status(of: reply) else { return nil }
        guard let framing = DockerRequest.framing(DockerRequest.headers(of: reply)) else { return nil }
        if framing == .none { return (status, status == 204 ? Data() : reader.rest(limit: Self.maxBody * 4)) }
        guard let body = DockerRequest.readBody(framing, from: reader, limit: Self.maxBody * 4) else { return nil }
        return (status, body)
    }

    private static func answer(_ client: Int32, _ status: Int, _ text: String) {
        let body = (try? JSONSerialization.data(withJSONObject: ["message": "Órbita: " + text])) ?? Data()
        let names = [400: "Bad Request", 403: "Forbidden", 503: "Service Unavailable"]
        let head = "HTTP/1.1 \(status) \(names[status] ?? "Error")\r\nContent-Type: application/json\r\nContent-Length: \(body.count)\r\nConnection: close\r\n\r\n"
        _ = writeAll(client, Data(head.utf8) + body)
        shutdown(client, SHUT_WR)
    }

    /// Leva a resposta do Docker ao agente. Só depois de o Docker trocar de protocolo (101) o que o
    /// agente manda segue direto: antes disso, um segundo pedido na mesma conexão passaria sem conferência.
    private func relay(_ client: Int32, _ reader: SocketReader, _ upstream: Int32, upgrades: Bool) {
        var isRaw = false
        if upgrades {
            let answer = SocketReader(upstream)
            guard let head = answer.head(limit: Self.maxHead), writeAll(client, head + answer.buffered()) else { return }
            isRaw = DockerRequest.status(of: head) == 101
            if isRaw, !writeAll(upstream, reader.buffered()) { return }
        }
        var clientIsOpen = true
        while true {
            var waiting = [pollfd(fd: upstream, events: Int16(POLLIN), revents: 0), pollfd(fd: clientIsOpen ? client : -1, events: Int16(POLLIN), revents: 0)]
            guard poll(&waiting, 2, -1) >= 0 || errno == EINTR else { return }
            if waiting[0].revents != 0 {
                guard let data = readSome(upstream), writeAll(client, data) else { return }
            }
            if waiting[1].revents != 0 {
                guard let data = readSome(client) else {
                    // Quem pediu foi embora; no modo direto, ele só terminou de mandar.
                    guard isRaw else { return }
                    clientIsOpen = false
                    shutdown(upstream, SHUT_WR)
                    continue
                }
                if isRaw, !writeAll(upstream, data) { return }
            }
        }
    }
}

// MARK: - O pedido

/// Um pedido HTTP lido do agente. Só o que foi entendido segue, escrito de novo.
struct DockerRequest {
    enum Framing: Equatable { case none, length(Int), chunked }

    let method: String
    let version: String
    let path: String
    let query: String?
    let upgrade: String?
    let expectsContinue: Bool
    private let headers: [(name: String, value: String)]
    private let framing: Framing

    /// Os cabeçalhos da conexão, que a portaria escreve ela mesma.
    private static let own: Set<String> = [
        "connection", "keep-alive", "proxy-connection", "proxy-authorization", "te", "trailer", "transfer-encoding", "upgrade",
        "content-length", "expect", "host",
    ]

    init?(head: Data) {
        guard let text = String(data: head, encoding: .utf8), !text.contains("\0") else { return nil }
        let first = text.prefix { $0 != "\r\n" && $0 != "\n" && $0 != "\r" }.split(separator: " ", omittingEmptySubsequences: false)
        guard first.count == 3, first[2] == "HTTP/1.1" || first[2] == "HTTP/1.0",
              ["GET", "HEAD", "POST", "PUT", "DELETE"].contains(String(first[0])) else { return nil }
        let headers = Self.headers(of: head)
        guard let headers, let framing = Self.framing(headers) else { return nil }
        // O Docker leria campos do corpo de um formulário como se fossem do endereço.
        if headers.contains(where: { $0.name == "content-type" && $0.value.lowercased().contains("form") }) { return nil }
        let target = first[1].split(separator: "?", maxSplits: 1, omittingEmptySubsequences: false).map(String.init)
        guard let whole = DockerPolicy.canonicalPath(target[0]) else { return nil }
        if target.count > 1, !target[1].utf8.allSatisfy({ $0 > 0x20 && $0 < 0x7F && $0 != 0x23 }) { return nil }
        method = String(first[0])
        (version, path) = DockerPolicy.splitVersion(whole)
        query = target.count > 1 ? target[1] : nil
        let upgrade = headers.first { $0.name == "upgrade" }?.value
        guard upgrade == nil || ["tcp", "h2c"].contains(upgrade!) else { return nil }
        self.upgrade = upgrade
        expectsContinue = headers.contains { $0.name == "expect" && $0.value.lowercased() == "100-continue" }
        self.headers = headers.filter { !Self.own.contains($0.name) }
        self.framing = framing
    }

    /// Os cabeçalhos, com o nome em minúsculas; `nil` quando algum não foi entendido.
    static func headers(of head: Data) -> [(name: String, value: String)]? {
        // Cada linha termina em CRLF; um CR ou LF solto no meio não é entendido.
        let lines = String(decoding: head, as: UTF8.self).components(separatedBy: "\r\n").dropFirst().filter { !$0.isEmpty }
        var headers: [(name: String, value: String)] = []
        for line in lines {
            guard !line.unicodeScalars.contains(where: { $0 == "\r" || $0 == "\n" }), let colon = line.firstIndex(of: ":") else { return nil }
            let name = line[..<colon].lowercased()
            guard !name.isEmpty, name.utf8.allSatisfy({ (0x61...0x7A).contains($0) || (0x30...0x39).contains($0) || $0 == 0x2D || $0 == 0x5F }) else { return nil }
            headers.append((name, line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)))
        }
        return headers
    }

    /// Como o corpo vem; `nil` quando é ambíguo (o Docker poderia ler de outro jeito).
    static func framing(_ headers: [(name: String, value: String)]?) -> Framing? {
        guard let headers else { return nil }
        let lengths = headers.filter { $0.name == "content-length" }.map(\.value)
        let codings = headers.filter { $0.name == "transfer-encoding" }.map { $0.value.lowercased() }
        if lengths.isEmpty, codings.isEmpty { return Framing.none }
        if codings == ["chunked"], lengths.isEmpty { return .chunked }
        guard codings.isEmpty, lengths.count == 1, lengths[0].utf8.allSatisfy({ (0x30...0x39).contains($0) }), let length = Int(lengths[0]) else { return nil }
        return .length(length)
    }

    static func status(of head: Data) -> Int? {
        let first = String(decoding: head.prefix(64), as: UTF8.self).split(separator: " ")
        return first.count > 1 && first[0].hasPrefix("HTTP/1.") ? Int(first[1].prefix(3)) : nil
    }

    /// O pedido como segue para o Docker. `length` quando o corpo foi refeito.
    func head(target: String, length: Int?) -> Data {
        var text = "\(method) \(target) HTTP/1.1\r\nHost: docker\r\n"
        for header in headers { text += "\(header.name): \(header.value)\r\n" }
        switch (length, framing) {
        case (let length?, _): text += "Content-Length: \(length)\r\n"
        case (nil, .length(let length)): text += "Content-Length: \(length)\r\n"
        case (nil, .chunked): text += "Transfer-Encoding: chunked\r\n"
        case (nil, .none): if method == "POST" || method == "PUT" { text += "Content-Length: 0\r\n" }
        }
        text += upgrade.map { "Connection: Upgrade\r\nUpgrade: \($0)\r\n\r\n" } ?? "Connection: close\r\n\r\n"
        return Data(text.utf8)
    }

    func readBody(from reader: SocketReader, limit: Int) -> Data? { Self.readBody(framing, from: reader, limit: limit) }

    static func readBody(_ framing: Framing, from reader: SocketReader, limit: Int) -> Data? {
        var body = Data()
        let isWhole = copy(framing, from: reader) { part in
            guard body.count + part.count <= limit else { return false }
            body += part
            return true
        }
        return isWhole ? body : nil
    }

    func relayBody(from reader: SocketReader, to upstream: Int32) -> Bool {
        let isChunked = framing == .chunked
        let isWhole = Self.copy(framing, from: reader) { part in
            writeAll(upstream, isChunked ? Data("\(String(part.count, radix: 16))\r\n".utf8) + part + Data("\r\n".utf8) : part)
        }
        return isWhole && (!isChunked || writeAll(upstream, Data("0\r\n\r\n".utf8)))
    }

    private static func copy(_ framing: Framing, from reader: SocketReader, _ use: (Data) -> Bool) -> Bool {
        func take(_ length: Int) -> Bool {
            var left = length
            while left > 0 {
                guard let part = reader.some(limit: left), use(part) else { return false }
                left -= part.count
            }
            return true
        }
        switch framing {
        case .none: return true
        case .length(let length): return take(length)
        case .chunked:
            while true {
                guard let line = reader.line(limit: 1024), let size = Int(line.prefix { $0 != ";" }, radix: 16), size >= 0 else { return false }
                if size == 0 {
                    // O fim, com os cabeçalhos que vierem depois dele, que não seguem.
                    while let line = reader.line(limit: 8192) { if line.isEmpty { return true } }
                    return false
                }
                guard take(size), reader.line(limit: 2) == "" else { return false }
            }
        }
    }
}

// MARK: - Os bytes

/// Lê de um socket guardando o que veio a mais.
final class SocketReader {
    let socket: Int32
    private var buffer = Data()

    init(_ socket: Int32) { self.socket = socket }

    /// Até a linha em branco, inclusive.
    func head(limit: Int) -> Data? { until(Data("\r\n\r\n".utf8), limit: limit) }

    func line(limit: Int) -> String? {
        until(Data("\r\n".utf8), limit: limit + 2).flatMap { String(data: $0.dropLast(2), encoding: .utf8) }
    }

    private func until(_ mark: Data, limit: Int) -> Data? {
        while true {
            if let range = buffer.range(of: mark) {
                guard range.upperBound - buffer.startIndex <= limit else { return nil }
                let found = Data(buffer[..<range.upperBound])
                buffer = Data(buffer[range.upperBound...])
                return found
            }
            guard buffer.count < limit, let more = readSome(socket) else { return nil }
            buffer += more
        }
    }

    func some(limit: Int) -> Data? {
        if buffer.isEmpty {
            guard let more = readSome(socket) else { return nil }
            buffer = more
        }
        let part = Data(buffer.prefix(limit))
        buffer = Data(buffer.dropFirst(limit))
        return part
    }

    func buffered() -> Data {
        defer { buffer = Data() }
        return buffer
    }

    /// Até o outro lado fechar.
    func rest(limit: Int) -> Data {
        while buffer.count < limit, let more = readSome(socket) { buffer += more }
        return buffered()
    }
}

private func readSome(_ socket: Int32) -> Data? {
    var bytes = [UInt8](repeating: 0, count: 65_536)
    while true {
        let count = read(socket, &bytes, bytes.count)
        if count > 0 { return Data(bytes.prefix(count)) }
        if count < 0, errno == EINTR { continue }
        return nil
    }
}

private func writeAll(_ socket: Int32, _ data: Data) -> Bool {
    data.withUnsafeBytes { bytes in
        var sent = 0
        while sent < bytes.count {
            let count = write(socket, bytes.baseAddress! + sent, bytes.count - sent)
            if count < 0 {
                if errno == EINTR { continue }
                return false
            }
            sent += count
        }
        return true
    }
}
