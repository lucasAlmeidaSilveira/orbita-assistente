import Darwin
import Foundation
import os
import Testing
@testable import OrbitaConnectors

/// O Docker dos agentes: o que a portaria deixa passar, como refaz o pedido e o que apaga no fim.
@Suite("Docker · o que um agente pode pedir")
struct DockerPolicyTests {
    private static func folder() throws -> String {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("orbita-docker-\(UUID().uuidString)/projeto", isDirectory: true)
        try FileManager.default.createDirectory(at: folder.appendingPathComponent(".git/hooks"), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: folder.appendingPathComponent("infra"), withIntermediateDirectories: true)
        let real = try #require(realpath(folder.path, nil))
        defer { free(real) }
        return String(cString: real)
    }

    private static func container(_ policy: DockerPolicy, _ host: [String: Any], _ extra: [String: Any] = [:]) throws -> (DockerPolicy.Container, [String: Any]) {
        var body: [String: Any] = ["Image": "postgres:16-alpine", "HostConfig": host]
        body.merge(extra) { $1 }
        let made = try policy.container(try JSONSerialization.data(withJSONObject: body))
        let config = try #require(try JSONSerialization.jsonObject(with: made.body) as? [String: Any])
        return (made, config)
    }

    private static func isRefused(_ policy: DockerPolicy, _ host: [String: Any], _ extra: [String: Any] = [:]) -> Bool {
        do { _ = try container(policy, host, extra); return false } catch { return error is DockerRefusal }
    }

    @Test("Os caminhos: o uso normal passa, com a conferência de cada um; o que não está na lista é recusado")
    func rules() {
        func rule(_ method: String, _ path: String, _ query: String? = nil) -> DockerPolicy.Rule { DockerPolicy.rule(method: method, path: path, query: query) }
        #expect(rule("GET", "/_ping") == .pass && rule("HEAD", "/_ping") == .pass && rule("GET", "/info") == .pass)
        #expect(rule("GET", "/containers/json") == .list && rule("GET", "/events") == .list)
        #expect(rule("POST", "/containers/create") == .createContainer)
        #expect(rule("POST", "/containers/abc/start") == .start("abc"))
        #expect(rule("GET", "/containers/abc/logs") == .container("abc") && rule("DELETE", "/containers/abc") == .container("abc"))
        #expect(rule("POST", "/containers/abc/exec") == .createExec("abc") && rule("POST", "/exec/e1/start") == .exec("e1"))
        #expect(rule("POST", "/images/create", "fromImage=postgres&tag=16") == .pass)
        #expect(rule("GET", "/images/docker.io/library/postgres:16/json") == .pass)
        #expect(rule("POST", "/networks/create") == .createNetwork && rule("DELETE", "/volumes/v") == .volume("v"))
        for (method, path, query) in [
            ("POST", "/containers/prune", nil), ("POST", "/volumes/prune", nil), ("POST", "/images/prune", nil), ("DELETE", "/images/postgres:16", nil),
            ("POST", "/containers/abc/update", nil), ("POST", "/commit", nil), ("POST", "/images/load", nil), ("POST", "/auth", nil),
            ("POST", "/swarm/init", nil), ("POST", "/plugins/pull", nil), ("POST", "/services/create", nil), ("GET", "/secrets", nil),
            ("POST", "/images/create", "fromSrc=-"), ("POST", "/images/create", "fromImage=a&fromSrc=-"), ("POST", "/build", "networkmode=host"),
            ("GET", "/containers/abc/export", nil), ("POST", "/images/postgres:16/tag", "repo=x"), ("PATCH", "/containers/abc", nil),
        ] as [(String, String, String?)] {
            guard case .refuse = rule(method, path, query) else { Issue.record("passou: \(method) \(path)"); continue }
        }
    }

    @Test("O caminho é lido de um jeito só: o que poderia ser lido de outro não vale")
    func paths() {
        #expect(DockerPolicy.splitVersion("/v1.51/containers/json") == ("/v1.51", "/containers/json"))
        #expect(DockerPolicy.splitVersion("/containers/json") == ("", "/containers/json"))
        #expect(DockerPolicy.canonicalPath("/images/postgres%3A16-alpine/json") == "/images/postgres:16-alpine/json")
        for path in ["/containers/../images", "//containers/json", "/containers/a%2F..%2Fb/json", "/containers/a%00/json", "/containers/a b", "x", "/a/", "/%252e"] {
            #expect(DockerPolicy.canonicalPath(path) == nil, "\(path)")
        }
    }

    @Test("Só monta pasta de dentro da pasta de trabalho, e o .git dela só para ler")
    func binds() throws {
        let folder = try Self.folder()
        defer { try? FileManager.default.removeItem(atPath: (folder as NSString).deletingLastPathComponent) }
        let policy = DockerPolicy(turn: "t1", folders: [folder])

        // A pasta de trabalho inteira, com escrita: o .git ganha uma montagem própria, só de leitura.
        var (_, config) = try Self.container(policy, ["Binds": ["\(folder):/app", "\(folder)/infra:/infra:ro", "/anonimo"]])
        #expect((config["HostConfig"] as? [String: Any])?["Binds"] as? [String] == [
            "\(folder):/app", "\(folder)/.git:/app/.git:ro", "\(folder)/infra:/infra:ro", "/anonimo",
        ])
        // Pelo outro formato, igual; dentro do .git, sempre só de leitura.
        (_, config) = try Self.container(policy, ["Mounts": [
            ["Type": "bind", "Source": folder, "Target": "/app/"], ["Type": "bind", "Source": folder + "/.git/hooks", "Target": "/g"],
        ]])
        let host = try #require(config["HostConfig"] as? [String: Any])
        #expect(host["Binds"] as? [String] == ["\(folder)/.git:/app/.git:ro"])
        #expect((host["Mounts"] as? [[String: Any]])?.map { $0["ReadOnly"] as? Bool } == [false, true])

        for source in ["/", "/Users", NSHomeDirectory(), NSHomeDirectory() + "/.ssh", folder + "/..", folder + "-outra", (folder as NSString).deletingLastPathComponent, "/var/run/docker.sock"] {
            #expect(Self.isRefused(policy, ["Binds": ["\(source):/x"]]), "\(source)")
            #expect(Self.isRefused(policy, ["Mounts": [["Type": "bind", "Source": source, "Target": "/x"]]]), "\(source)")
        }
        // Um atalho que leva para fora, agora ou depois, também não.
        try FileManager.default.createSymbolicLink(atPath: folder + "/fora", withDestinationPath: NSHomeDirectory())
        try FileManager.default.createSymbolicLink(atPath: folder + "/nada", withDestinationPath: "/nao/existe")
        #expect(Self.isRefused(policy, ["Binds": ["\(folder)/fora:/x"]]) && Self.isRefused(policy, ["Binds": ["\(folder)/fora/.ssh:/x"]]))
        #expect(Self.isRefused(policy, ["Binds": ["\(folder)/nada:/x"]]))
        // A pasta que ainda não existe vale: o Docker a cria lá dentro.
        #expect(!Self.isRefused(policy, ["Binds": ["\(folder)/dados/pg:/x"]]))
        #expect(Self.isRefused(policy, ["Binds": ["\(folder):/x:rshared"]]) && Self.isRefused(policy, ["Binds": ["\(folder):/"]]))
    }

    @Test("A pasta é conferida de novo ao começar: se virou um atalho para fora, o container não começa")
    func recheck() throws {
        let folder = try Self.folder()
        defer { try? FileManager.default.removeItem(atPath: (folder as NSString).deletingLastPathComponent) }
        let policy = DockerPolicy(turn: "t1", folders: [folder])
        let inspected: [String: Any] = ["HostConfig": ["Binds": ["\(folder)/infra:/infra", "volume:/dados"]]]
        try policy.recheck(inspected: inspected)
        // Como o Docker Desktop devolve.
        try policy.recheck(inspected: ["HostConfig": ["Mounts": [["Type": "bind", "Source": "/host_mnt\(folder)/infra"]]]])
        #expect(throws: DockerRefusal.self) {
            try policy.recheck(inspected: ["HostConfig": ["Mounts": [["Type": "bind", "Source": "/host_mnt\(NSHomeDirectory())"]]]])
        }
        try FileManager.default.removeItem(atPath: folder + "/infra")
        try FileManager.default.createSymbolicLink(atPath: folder + "/infra", withDestinationPath: NSHomeDirectory())
        #expect(throws: DockerRefusal.self) { try policy.recheck(inspected: inspected) }
    }

    @Test("Nada que dê poder sobre o Mac ou a máquina do Docker, escrito de qualquer jeito")
    func powers() throws {
        let policy = DockerPolicy(turn: "t1", folders: [])
        for host in [
            ["Privileged": true], ["privileged": true], ["CapAdd": ["SYS_ADMIN"]], ["Devices": [["PathOnHost": "/dev/sda"]]], ["PidMode": "host"],
            ["IpcMode": "host"], ["UTSMode": "host"], ["UsernsMode": "host"], ["CgroupnsMode": "host"], ["NetworkMode": "host"],
            ["SecurityOpt": ["seccomp=unconfined"]], ["VolumesFrom": ["outro"]], ["VolumeDriver": "x"], ["Sysctls": ["a": "b"]], ["Runtime": "x"],
            ["CgroupParent": "/x"], ["DeviceCgroupRules": ["a"]], ["MaskedPaths": [String]()], ["ReadonlyPaths": [String]()], ["binds": ["/:/x"]],
            ["LogConfig": ["Type": "syslog"]], ["CampoNovo": "x"],
            ["Mounts": [["Type": "volume", "Source": "v", "Target": "/x", "VolumeOptions": ["DriverConfig": ["Options": ["device": "/"]]]]]],
            ["Mounts": [["Type": "npipe", "Source": "/", "Target": "/x"]]], ["Mounts": [["type": "bind", "source": "/", "Target": "/x"]]],
        ] as [[String: Any]] {
            #expect(Self.isRefused(policy, host), "\(host)")
        }
        // O Docker lê o nome do campo sem olhar maiúsculas, e com equivalências fora do ASCII.
        #expect(Self.isRefused(policy, [:], ["hostconfig": ["Privileged": true]]))
        #expect(Self.isRefused(policy, [:], ["Ho\u{17F}tConfig": ["Privileged": true]]))
        #expect(throws: DockerRefusal.self) { try DockerPolicy.checkExec(Data(#"{"Cmd":["sh"],"privileged":true}"#.utf8)) }
        try DockerPolicy.checkExec(Data(#"{"Cmd":["sh"],"Privileged":false}"#.utf8))
    }

    @Test("O pedido comum do Testcontainers e do compose passa, com a etiqueta do turno e sem voltar sozinho")
    func common() throws {
        let policy = DockerPolicy(turn: "t1", folders: [])
        let (made, config) = try Self.container(policy, [
            "PortBindings": ["5432/tcp": [["HostIp": "", "HostPort": "0"]]], "AutoRemove": false, "Privileged": false, "CapAdd": NSNull(), "Binds": ["dados:/var/lib"],
            "RestartPolicy": ["Name": "always"], "NetworkMode": "app_default", "MaskedPaths": NSNull(), "LogConfig": ["Type": "", "Config": [String: String]()],
        ], ["Labels": ["org.testcontainers": "true", DockerPolicy.label: "outro"], "NetworkingConfig": ["EndpointsConfig": ["app_default": ["Aliases": ["db"]]]]])
        #expect(made.volumes == ["dados"] && made.networks == ["app_default"] && made.containers.isEmpty)
        #expect(config["Labels"] as? [String: String] == ["org.testcontainers": "true", DockerPolicy.label: "t1"])
        let host = try #require(config["HostConfig"] as? [String: Any])
        #expect(host["RestartPolicy"] == nil && host["Privileged"] == nil && host["PortBindings"] != nil)

        let network = try #require(try JSONSerialization.jsonObject(with: policy.createdNetwork(Data(#"{"Name":"n","Driver":"bridge"}"#.utf8))) as? [String: Any])
        #expect(policy.isOwn(network["Labels"]))
        #expect(throws: DockerRefusal.self) { try policy.createdNetwork(Data(#"{"Name":"n","Driver":"macvlan"}"#.utf8)) }
        #expect(throws: DockerRefusal.self) { try policy.createdVolume(Data(#"{"Name":"v","DriverOpts":{"device":"/","o":"bind"}}"#.utf8)) }
        #expect(policy.isOwn([DockerPolicy.label: "t1"]) && !policy.isOwn([DockerPolicy.label: "t2"]) && !policy.isOwn(nil))
    }

    @Test("A lista ganha a etiqueta do turno, junto do filtro que o pedido já tinha")
    func lists() throws {
        let policy = DockerPolicy(turn: "t1", folders: [])
        func filters(_ query: String?) throws -> [String: [String]] {
            let items = DockerPolicy.items(try policy.filtered(query))
            let text = try #require(items.first { $0.name == "filters" }?.value)
            return try #require(try JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: [String]])
        }
        #expect(try filters(nil) == ["label": ["\(DockerPolicy.label)=t1"]])
        #expect(try filters("all=1&filters=%7B%22label%22%3A%5B%22a%3Db%22%5D%2C%22name%22%3A%7B%22x%22%3Atrue%7D%7D")
            == ["label": ["a=b", "\(DockerPolicy.label)=t1"], "name": ["x"]])
        #expect(try policy.filtered("all=1").hasPrefix("all=1&"))
        #expect(throws: DockerRefusal.self) { try policy.filtered("filters=nada") }
    }

    @Test("O pedido ambíguo não é lido: dois tamanhos, tamanho com chunked, formulário, linha solta")
    func framing() {
        func request(_ text: String) -> DockerRequest? { DockerRequest(head: Data((text + "\r\n\r\n").utf8)) }
        #expect(request("GET /v1.51/_ping HTTP/1.1\r\nHost: x")?.path == "/_ping")
        for text in [
            "POST /containers/create HTTP/1.1\r\nContent-Length: 1\r\nContent-Length: 2", "POST /x HTTP/1.1\r\nContent-Length: 1\r\nTransfer-Encoding: chunked",
            "POST /x HTTP/1.1\r\nTransfer-Encoding: gzip, chunked", "POST /x HTTP/1.1\r\nContent-Length: +1", "GET /x HTTP/1.1\r\nA: b\nContent-Length: 3",
            "POST /images/create HTTP/1.1\r\nContent-Type: application/x-www-form-urlencoded", "GET /x HTTP/2.0", "CONNECT x HTTP/1.1", "GET /x y HTTP/1.1",
            "GET /x HTTP/1.1\r\nUpgrade: websocket",
        ] {
            #expect(request(text) == nil, "\(text)")
        }
    }
}

@Suite("Docker · a portaria")
struct DockerGateTests {
    /// Um Docker de mentira: guarda os pedidos e responde com o que o teste escreveu por caminho.
    private final class FakeDocker: Sendable {
        let path: String
        let folder: URL
        private let listener: Int32
        private let state = OSAllocatedUnfairLock<(requests: [String], replies: [String: String])>(initialState: ([], [:]))

        init() throws {
            // O caminho de um socket tem teto de 103 caracteres.
            folder = URL(fileURLWithPath: "/tmp/orb-\(UUID().uuidString.prefix(8))", isDirectory: true)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            path = folder.path + "/docker.sock"
            listener = socket(AF_UNIX, SOCK_STREAM, 0)
            var address = sockaddr_un()
            address.sun_family = sa_family_t(AF_UNIX)
            let bytes = Array(path.utf8)
            withUnsafeMutableBytes(of: &address.sun_path) { $0.copyBytes(from: bytes) }
            let bound = withUnsafePointer(to: &address) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(listener, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
            }
            try #require(bound == 0 && listen(listener, 16) == 0)
            let waiting = listener
            Thread.detachNewThread { [weak self] in
                while true {
                    let client = accept(waiting, nil, nil)
                    guard client >= 0, let self else { return }
                    Thread.detachNewThread { self.serve(client) }
                }
            }
        }

        private func serve(_ client: Int32) {
            defer { close(client) }
            let reader = SocketReader(client)
            while let head = reader.head(limit: 65_536) {
                let headers = DockerRequest.headers(of: head) ?? []
                guard let framing = DockerRequest.framing(headers), let body = DockerRequest.readBody(framing, from: reader, limit: 1 << 20) else { return }
                let first = String(decoding: head, as: UTF8.self).components(separatedBy: " HTTP/1.1")[0]
                let reply = state.withLock { state -> String in
                    state.requests.append(first + (body.isEmpty ? "" : " " + String(decoding: body, as: UTF8.self)))
                    let key = first.components(separatedBy: "?")[0]
                    return state.replies[key] ?? Self.reply(404, #"{"message":"nada"}"#)
                }
                _ = reply.withCString { write(client, $0, strlen($0)) }
                if reply.hasPrefix("HTTP/1.1 101") {
                    // Depois da troca, devolve o que chega, como um `cat`.
                    while let data = reader.some(limit: 1024) { _ = data.withUnsafeBytes { write(client, $0.baseAddress, $0.count) } }
                    return
                }
                // De propósito, não fecha: um segundo pedido na mesma conexão seria atendido.
                if headers.contains(where: { $0.name == "connection" && $0.value == "close" }) { return }
            }
        }

        static func reply(_ status: Int, _ body: String) -> String {
            "HTTP/1.1 \(status) X\r\nContent-Type: application/json\r\nContent-Length: \(body.utf8.count)\r\n\r\n\(body)"
        }

        func answer(_ request: String, _ reply: String) { state.withLock { $0.replies[request] = reply } }
        var requests: [String] { state.withLock { $0.requests } }

        func stop() {
            close(listener)
            try? FileManager.default.removeItem(at: folder)
        }
    }

    private static func talk(_ path: String, _ text: String) -> String {
        let client = socket(AF_UNIX, SOCK_STREAM, 0)
        defer { close(client) }
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        withUnsafeMutableBytes(of: &address.sun_path) { $0.copyBytes(from: Array(path.utf8)) }
        let connected = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(client, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
        }
        guard connected == 0 else { return "não ligou" }
        _ = text.withCString { write(client, $0, strlen($0)) }
        // Quem fecha é a portaria; no modo direto, o fim da escrita do cliente encerra a conversa.
        if text.contains("Upgrade") { usleep(200_000); shutdown(client, SHUT_WR) }
        return String(decoding: SocketReader(client).rest(limit: 1 << 20), as: UTF8.self)
    }

    private static func post(_ path: String, _ body: String) -> String {
        "POST \(path) HTTP/1.1\r\nHost: d\r\nContent-Type: application/json\r\nContent-Length: \(body.utf8.count)\r\n\r\n\(body)"
    }

    private static func own(_ gate: DockerGate, _ docker: FakeDocker) throws -> String {
        // A etiqueta do turno sai do filtro que a portaria põe na lista.
        _ = talk(gate.path, "GET /containers/json HTTP/1.1\r\n\r\n")
        let listed = try #require(docker.requests.last { $0.hasPrefix("GET /containers/json?filters=") && !$0.contains("all=1") })
        let text = try #require(listed.removingPercentEncoding)
        return try #require(text.firstMatch(of: /dev\.orbita\.turno=([0-9a-f-]+)/)).1.description
    }

    @Test("O pedido conferido segue refeito; o recusado nem chega ao Docker, e o motivo volta")
    func forwards() async throws {
        let docker = try FakeDocker()
        defer { docker.stop() }
        docker.answer("GET /v1.51/version", FakeDocker.reply(200, #"{"Version":"29"}"#))
        docker.answer("POST /containers/create", FakeDocker.reply(201, #"{"Id":"abc"}"#))
        let gate = try DockerGate(host: DockerHost(sockets: [docker.path]), folder: docker.folder, folders: [])
        #expect(Self.talk(gate.path, "GET /v1.51/version HTTP/1.1\r\nHost: d\r\n\r\n").hasSuffix(#"{"Version":"29"}"#))

        let turn = try Self.own(gate, docker)
        #expect(Self.talk(gate.path, Self.post("/containers/create", #"{"Image":"a","HostConfig":{"Privileged":false}}"#)).hasSuffix(#"{"Id":"abc"}"#))
        let created = try #require(docker.requests.last { $0.hasPrefix("POST /containers/create") })
        #expect(created.contains(turn) && !created.contains("Privileged"))

        let before = docker.requests.count
        let refused = Self.talk(gate.path, Self.post("/containers/create", #"{"Image":"a","HostConfig":{"Binds":["/:/mac"]}}"#))
        #expect(refused.hasPrefix("HTTP/1.1 403") && refused.contains("Órbita: "))
        #expect(Self.talk(gate.path, "POST /containers/prune HTTP/1.1\r\n\r\n").hasPrefix("HTTP/1.1 403"))
        #expect(Self.talk(gate.path, "isto não é http\r\n\r\n").hasPrefix("HTTP/1.1 400"))
        #expect(docker.requests.count == before)
        await gate.close()
    }

    @Test("Um segundo pedido na mesma conexão não passa: nem junto do primeiro, nem depois de uma troca de protocolo recusada")
    func noSmuggling() async throws {
        let docker = try FakeDocker()
        defer { docker.stop() }
        docker.answer("GET /version", FakeDocker.reply(200, "{}"))
        docker.answer("POST /grpc", FakeDocker.reply(404, "{}"))
        let gate = try DockerGate(host: DockerHost(sockets: [docker.path]), folder: docker.folder, folders: [])
        let evil = "DELETE /containers/do-usuario?force=1 HTTP/1.1\r\nHost: d\r\n\r\n"
        _ = Self.talk(gate.path, "GET /version HTTP/1.1\r\nHost: d\r\n\r\n" + evil)
        _ = Self.talk(gate.path, "POST /grpc HTTP/1.1\r\nConnection: Upgrade\r\nUpgrade: h2c\r\n\r\n" + evil)
        #expect(docker.requests.contains("GET /version") && docker.requests.contains("POST /grpc"))
        #expect(!docker.requests.contains { $0.hasPrefix("DELETE") })
        // Aceita a troca, a conversa segue direto nos dois sentidos.
        docker.answer("POST /session", "HTTP/1.1 101 UPGRADED\r\nConnection: Upgrade\r\nUpgrade: h2c\r\n\r\n")
        #expect(Self.talk(gate.path, "POST /session HTTP/1.1\r\nConnection: Upgrade\r\nUpgrade: h2c\r\n\r\nECO").hasSuffix("\r\n\r\nECO"))
        await gate.close()
    }

    @Test("Só mexe no container do turno: o do usuário não é lido, parado nem apagado, e o volume dele não é montado")
    func ownership() async throws {
        let docker = try FakeDocker()
        defer { docker.stop() }
        let gate = try DockerGate(host: DockerHost(sockets: [docker.path]), folder: docker.folder, folders: [])
        let turn = try Self.own(gate, docker)
        docker.answer("GET /containers/meu/json", FakeDocker.reply(200, #"{"Config":{"Labels":{"dev.orbita.turno":"\#(turn)"}},"HostConfig":{}}"#))
        docker.answer("GET /containers/banco/json", FakeDocker.reply(200, #"{"Config":{"Labels":{"dev.orbita.turno":"outro"},"Env":["SENHA=1"]}}"#))
        docker.answer("GET /exec/e1/json", FakeDocker.reply(200, #"{"ContainerID":"banco"}"#))
        docker.answer("GET /volumes/dados", FakeDocker.reply(200, #"{"Name":"dados","Labels":null}"#))
        docker.answer("POST /containers/meu/start", "HTTP/1.1 204 No Content\r\n\r\n")
        #expect(Self.talk(gate.path, "POST /containers/meu/start HTTP/1.1\r\n\r\n").hasPrefix("HTTP/1.1 204"))
        for request in [
            "GET /containers/banco/json HTTP/1.1\r\n\r\n", "GET /containers/banco/logs?stdout=1 HTTP/1.1\r\n\r\n", "POST /containers/banco/stop HTTP/1.1\r\n\r\n",
            "DELETE /containers/banco?force=1 HTTP/1.1\r\n\r\n", Self.post("/containers/banco/exec", #"{"Cmd":["sh"]}"#), Self.post("/exec/e1/start", "{}"),
            Self.post("/containers/create", #"{"Image":"a","HostConfig":{"Binds":["dados:/x"]}}"#),
            Self.post("/containers/create", #"{"Image":"a","HostConfig":{"NetworkMode":"container:banco"}}"#), "DELETE /volumes/dados HTTP/1.1\r\n\r\n",
        ] {
            let reply = Self.talk(gate.path, request)
            #expect(reply.hasPrefix("HTTP/1.1 403") && !reply.contains("SENHA"), "\(request)")
        }
        #expect(!docker.requests.contains { $0.hasPrefix("DELETE") || $0.hasPrefix("POST /containers/banco") || $0.hasPrefix("POST /containers/create") })
        await gate.close()
    }

    @Test("Ao fechar, apaga o que o turno criou e só isso; sem uso, nem procura o Docker")
    func cleanup() async throws {
        let docker = try FakeDocker()
        defer { docker.stop() }
        let idle = try DockerGate(host: DockerHost(sockets: [docker.path]), folder: docker.folder, folders: [])
        await idle.close()
        #expect(docker.requests.isEmpty)
        #expect(!FileManager.default.fileExists(atPath: idle.path))

        let other = try DockerGate(host: DockerHost(sockets: [docker.path]), folder: docker.folder, folders: [])
        let running = try Self.own(other, docker)
        // Uma sobra de um turno que caiu no meio sai no primeiro uso; o que é de um turno em andamento fica.
        docker.answer("GET /containers/json", FakeDocker.reply(200, """
            [{"Id":"sobra","Labels":{"dev.orbita.turno":"antigo"}},{"Id":"andamento","Labels":{"dev.orbita.turno":"\(running)"}},{"Id":"usuario","Labels":{}}]
            """))
        let gate = try DockerGate(host: DockerHost(sockets: [docker.path]), folder: docker.folder, folders: [])
        let turn = try Self.own(gate, docker)
        #expect(docker.requests.filter { $0.hasPrefix("DELETE") } == ["DELETE /containers/sobra?force=1&v=1"])

        docker.answer("GET /containers/json", FakeDocker.reply(200, """
            [{"Id":"meu","Labels":{"dev.orbita.turno":"\(turn)"}},{"Id":"andamento","Labels":{"dev.orbita.turno":"\(running)"}},{"Id":"usuario","Labels":{}}]
            """))
        docker.answer("GET /networks", FakeDocker.reply(200, #"[{"Id":"rede","Labels":{"dev.orbita.turno":"\#(turn)"}},{"Id":"bridge","Labels":{}}]"#))
        docker.answer("GET /volumes", FakeDocker.reply(200, #"{"Volumes":[{"Name":"vol","Labels":{"dev.orbita.turno":"\#(turn)"}},{"Name":"dados","Labels":null}]}"#))
        await gate.close()
        #expect(docker.requests.filter { $0.hasPrefix("DELETE") } == [
            "DELETE /containers/sobra?force=1&v=1", "DELETE /containers/meu?force=1&v=1", "DELETE /networks/rede", "DELETE /volumes/vol",
        ])
        await other.close()
    }

    @Test("Com o Docker fechado, abre uma vez e espera; se ele não vem, o motivo volta")
    func opens() async throws {
        let docker = try FakeDocker()
        defer { docker.stop() }
        docker.answer("GET /_ping", FakeDocker.reply(200, "OK"))
        let opened = OSAllocatedUnfairLock(initialState: 0)
        let late = docker.folder.path + "/tarde.sock"
        let target = docker.path
        let gate = try DockerGate(host: DockerHost(sockets: [late], open: {
            opened.withLock { $0 += 1 }
            try? FileManager.default.createSymbolicLink(atPath: late, withDestinationPath: target)
        }, patience: 20), folder: docker.folder, folders: [])
        #expect(Self.talk(gate.path, "GET /_ping HTTP/1.1\r\n\r\n").hasSuffix("OK"))
        #expect(opened.withLock { $0 } == 1)
        await gate.close()

        let closed = try DockerGate(host: DockerHost(sockets: ["/tmp/nao-existe.sock"], open: {}, patience: 0.1), folder: docker.folder, folders: [])
        #expect(Self.talk(closed.path, "GET /_ping HTTP/1.1\r\n\r\n").hasPrefix("HTTP/1.1 503"))
        await closed.close()
    }
}
