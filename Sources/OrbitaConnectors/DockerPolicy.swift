import Darwin
import Foundation

/// Por que a portaria não deixou passar um pedido. O texto chega ao agente como resposta do Docker.
struct DockerRefusal: Error, Equatable {
    let text: String
    init(_ text: String) { self.text = text }
}

/// O que os comandos de um agente podem pedir ao Docker do Mac. O socket do Docker vale por acesso
/// a tudo (um container monta qualquer pasta do Mac e roda como root na máquina do Docker), por
/// isso o agente nunca o recebe: fala com a portaria (`DockerGate`), que confere cada pedido aqui.
///
/// É lista do que pode, não do que não pode: caminho, campo ou opção que não está aqui é recusado.
/// - Pasta do Mac, só de dentro das pastas de trabalho do turno, e o `.git` delas só para ler.
/// - Nada de modo privilegiado, dispositivo, capacidade a mais nem espaço de nomes do host.
/// - Container, rede e volume, só os que o próprio turno criou (pela etiqueta): os do usuário não são
///   lidos por dentro, parados, apagados nem montados.
struct DockerPolicy: Sendable {
    /// A etiqueta de tudo o que um turno cria; o valor é o turno.
    static let label = "dev.orbita.turno"

    let turn: String
    /// As pastas de trabalho do turno, já resolvidas (`realpath`).
    let folders: [String]

    /// O que fazer com um pedido.
    enum Rule: Equatable, Sendable {
        case pass
        /// Uma lista: entra o filtro da etiqueta do turno.
        case list
        case container(String)
        /// Começar um container: as pastas dele são conferidas de novo.
        case start(String)
        case createContainer
        case createExec(String)
        case exec(String)
        case createNetwork
        case network(String)
        case connect(String)
        case createVolume
        case volume(String)
        case refuse(String)
    }

    // MARK: O caminho

    /// Tira a versão da API do caminho: `/v1.51/containers/json` vira `/v1.51` e `/containers/json`.
    static func splitVersion(_ path: String) -> (version: String, path: String) {
        guard let match = path.prefixMatch(of: /\/v[0-9]+\.[0-9]+(?=\/)/) else { return ("", path) }
        return (String(match.output), String(path[match.range.upperBound...]))
    }

    /// O caminho como o Docker o lê, ou `nil` quando ele tem algo que poderia ser lido de outro jeito.
    static func canonicalPath(_ raw: String) -> String? {
        guard let path = raw.removingPercentEncoding, path.hasPrefix("/") else { return nil }
        let allowed = path.utf8.allSatisfy { byte in
            (0x30...0x39).contains(byte) || (0x41...0x5A).contains(byte) || (0x61...0x7A).contains(byte) || "/_.:@-".utf8.contains(byte)
        }
        let parts = path.dropFirst().split(separator: "/", omittingEmptySubsequences: false)
        guard allowed, !parts.contains(where: { $0.isEmpty || $0 == "." || $0 == ".." }) else { return nil }
        return path
    }

    static func rule(method: String, path: String, query: String?) -> Rule {
        let parts = path.dropFirst().split(separator: "/").map(String.init)
        let no = Rule.refuse("este pedido ao Docker não é liberado aos agentes (\(method) \(path))")
        guard let first = parts.first else { return no }
        let last = parts[parts.count - 1]
        switch (method, first, parts.count) {
        case ("GET", "_ping", 1), ("HEAD", "_ping", 1), ("GET", "version", 1), ("GET", "info", 1): return .pass
        case ("GET", "events", 1): return .list

        case ("GET", "images", 2) where last == "json": return .pass
        case ("GET", "images", 3...) where last == "json" || last == "history": return .pass
        case ("GET", "distribution", 3...) where last == "json": return .pass
        case ("POST", "images", 2) where last == "create":
            // Baixar uma imagem. Criar uma a partir de um arquivo (`fromSrc`) fica de fora.
            let names = items(query).map { $0.name.lowercased() }
            return names.contains("fromimage") && !names.contains("fromsrc") ? .pass : no
        case ("POST", "build", 1):
            return items(query).contains { $0.name.lowercased() == "networkmode" && !["", "default", "bridge", "none"].contains($0.value ?? "") } ? no : .pass
        // O canal do `docker build` novo (BuildKit): os arquivos vêm do próprio cliente.
        case ("POST", "session", 1), ("POST", "grpc", 1): return .pass

        case ("GET", "containers", 2) where last == "json": return .list
        case ("POST", "containers", 2) where last == "create": return .createContainer
        case ("DELETE", "containers", 2): return .container(parts[1])
        case ("GET", "containers", 3) where ["json", "logs", "top", "stats", "changes", "archive"].contains(last),
             ("HEAD", "containers", 3) where last == "archive", ("PUT", "containers", 3) where last == "archive",
             ("POST", "containers", 3) where ["stop", "kill", "wait", "resize", "attach", "pause", "unpause", "rename"].contains(last):
            return .container(parts[1])
        case ("POST", "containers", 3) where last == "start" || last == "restart": return .start(parts[1])
        case ("POST", "containers", 3) where last == "exec": return .createExec(parts[1])
        case ("GET", "exec", 3) where last == "json", ("POST", "exec", 3) where last == "start" || last == "resize": return .exec(parts[1])

        case ("GET", "networks", 1...2): return .pass
        case ("POST", "networks", 2) where last == "create": return .createNetwork
        case ("POST", "networks", 3) where last == "connect" || last == "disconnect": return .connect(parts[1])
        case ("DELETE", "networks", 2): return .network(parts[1])

        case ("GET", "volumes", 1...2): return .pass
        case ("POST", "volumes", 2) where last == "create": return .createVolume
        case ("DELETE", "volumes", 2): return .volume(parts[1])
        default: return no
        }
    }

    static func items(_ query: String?) -> [URLQueryItem] {
        var components = URLComponents()
        // O Docker lê `+` como espaço; aqui o nome é o que importa.
        components.percentEncodedQuery = query.flatMap { $0.isEmpty ? nil : $0 }
        return components.queryItems ?? []
    }

    /// A lista só com o que é do turno: soma a etiqueta ao filtro que o pedido já tem.
    func filtered(_ query: String?) throws -> String {
        let own = "\(Self.label)=\(turn)"
        var rest: [URLQueryItem] = []
        var filters: [String: Any] = [:]
        for item in Self.items(query) {
            guard item.name.lowercased() == "filters" else { rest.append(item); continue }
            guard filters.isEmpty, let value = item.value?.replacingOccurrences(of: "+", with: " "),
                  let read = try? JSONSerialization.jsonObject(with: Data(value.utf8)) as? [String: Any] else {
                throw DockerRefusal("o filtro da lista não foi entendido")
            }
            filters = read
        }
        // O formato antigo é `{"label":{"x":true}}`; o novo, `{"label":["x"]}`.
        for (name, value) in filters { if let old = value as? [String: Any] { filters[name] = Array(old.keys) } }
        filters["label"] = (filters["label"] as? [String] ?? []) + [own]
        let text = String(decoding: try JSONSerialization.data(withJSONObject: filters, options: .sortedKeys), as: UTF8.self)
        var components = URLComponents()
        components.queryItems = rest + [URLQueryItem(name: "filters", value: text)]
        return (components.percentEncodedQuery ?? "").replacingOccurrences(of: "+", with: "%2B")
    }

    // MARK: As pastas

    /// A pasta do Mac que um container quer montar, com os atalhos resolvidos: só de dentro de uma
    /// pasta de trabalho.
    func resolve(_ source: String) throws -> String {
        guard source.hasPrefix("/"), !source.split(separator: "/").contains(".."), !source.contains(":") else {
            throw DockerRefusal("“\(source)” não é um caminho que dê para montar")
        }
        var existing = source
        var missing: [String] = []
        while true {
            if let real = realpath(existing, nil) {
                defer { free(real) }
                let found = ([String(cString: real)] + missing.reversed()).joined(separator: "/")
                guard folders.contains(where: { found == $0 || found.hasPrefix($0 + "/") }) else { break }
                return found
            }
            // Um atalho que não leva a lugar nenhum agora pode levar para fora depois.
            var info = stat()
            guard lstat(existing, &info) != 0, existing != "/" else { break }
            missing.append((existing as NSString).lastPathComponent)
            existing = (existing as NSString).deletingLastPathComponent
        }
        throw DockerRefusal("“\(source)” fica fora da pasta de trabalho: um container só monta pastas de dentro dela")
    }

    /// Uma montagem conferida: a origem resolvida, se fica só de leitura e o `.git` que precisa de uma
    /// montagem própria, só de leitura, por cima (a configuração e os ganchos do git rodariam comando
    /// fora do sandbox na mão de quem usasse a pasta depois).
    private func mount(_ source: String, readOnly: Bool) throws -> (source: String, readOnly: Bool, git: String?) {
        let source = try resolve(source)
        guard let root = folders.first(where: { source == $0 || source.hasPrefix($0 + "/") }) else { throw DockerRefusal("pasta de fora") }
        let inside = source.dropFirst(root.count).split(separator: "/").first?.lowercased()
        if inside == ".git" { return (source, true, nil) }
        return (source, readOnly, inside == nil && !readOnly ? root + "/.git" : nil)
    }

    // MARK: Criar

    /// O pedido de container conferido e reescrito, e o que ele usa que o turno precisa ter criado.
    struct Container {
        var body: Data
        var volumes: [String] = []
        var networks: [String] = []
        var containers: [String] = []
    }

    /// Campos do `HostConfig` que só mexem no próprio container.
    private static let harmless: Set<String> = [
        "Memory", "MemoryReservation", "MemorySwap", "MemorySwappiness", "NanoCpus", "CpuShares", "CpuPeriod", "CpuQuota", "CpuCount",
        "CpuPercent", "CpuRealtimePeriod", "CpuRealtimeRuntime", "CpusetCpus", "CpusetMems", "PidsLimit", "Ulimits", "OomKillDisable",
        "OomScoreAdj", "BlkioWeight", "PortBindings", "PublishAllPorts", "AutoRemove", "Tmpfs", "ShmSize", "Init", "ReadonlyRootfs",
        "CapDrop", "Dns", "DnsOptions", "DnsSearch", "ExtraHosts", "GroupAdd", "ConsoleSize", "Annotations", "Isolation",
    ]

    func container(_ body: Data) throws -> Container {
        var config = try Self.object(body)
        // O Docker lê os nomes dos campos sem diferenciar maiúsculas: um `hostconfig` passaria sem conferência.
        try Self.requireExactNames(config, ["HostConfig", "NetworkingConfig", "Labels"])
        var result = Container(body: Data())
        var host: [String: Any] = [:]
        var binds: [String] = []
        for (name, value) in try Self.dictionary(config["HostConfig"], "HostConfig") {
            if Self.harmless.contains(name) { host[name] = value; continue }
            switch name {
            case "Binds":
                for bind in try Self.strings(value, name) { binds += try self.bind(bind, into: &result) }
            case "Mounts":
                var mounts: [[String: Any]] = []
                for item in value is NSNull ? [] : (value as? [[String: Any]] ?? [["Type": "?"]]) {
                    mounts.append(try mount(item, binds: &binds, into: &result))
                }
                host[name] = mounts
            case "NetworkMode":
                let mode = value as? String ?? ""
                try network(mode, into: &result)
                host[name] = mode
            // Nada volta sozinho depois do turno.
            case "RestartPolicy": continue
            case "LogConfig":
                let type = (value as? [String: Any])?["Type"] as? String ?? ""
                guard ["", "json-file", "local", "none"].contains(type) else { throw DockerRefusal("o registro “\(type)” não é liberado") }
                if !type.isEmpty { host[name] = ["Type": type] }
            case "IpcMode", "CgroupnsMode":
                guard value is NSNull || ["", "private", "shareable", "none"].contains(value as? String ?? "?") else {
                    throw DockerRefusal("\(name) “\(value)” não é liberado")
                }
                host[name] = value
            case "SecurityOpt":
                let options = try Self.strings(value, name)
                guard options.allSatisfy({ ["no-new-privileges", "no-new-privileges:true", "no-new-privileges=true"].contains($0) }) else {
                    throw DockerRefusal("SecurityOpt não é liberado")
                }
                host[name] = options
            case "Runtime":
                guard value is NSNull || ["", "runc"].contains(value as? String ?? "?") else { throw DockerRefusal("Runtime não é liberado") }
            case "Links":
                let links = try Self.strings(value, name)
                result.containers += links.map { String($0.split(separator: ":").first ?? "") }
                host[name] = links
            case "MaskedPaths", "ReadonlyPaths":
                // Uma lista vazia aqui tira a proteção do `/proc`.
                guard value is NSNull else { throw DockerRefusal("\(name) não é liberado") }
            default:
                guard Self.isEmpty(value) else { throw DockerRefusal("a opção \(name) não é liberada aos agentes") }
            }
        }
        if !binds.isEmpty { host["Binds"] = binds }
        config["HostConfig"] = host

        var networking = try Self.dictionary(config["NetworkingConfig"], "NetworkingConfig")
        if !networking.isEmpty {
            try Self.requireExactNames(networking, ["EndpointsConfig"])
            let endpoints = try Self.dictionary(networking["EndpointsConfig"], "EndpointsConfig")
            for name in endpoints.keys { try network(name, into: &result) }
            networking["EndpointsConfig"] = endpoints
            config["NetworkingConfig"] = networking
        }
        config["Labels"] = try labels(config["Labels"])
        guard result.volumes.allSatisfy(Self.isName), result.networks.allSatisfy(Self.isName), result.containers.allSatisfy(Self.isName) else {
            throw DockerRefusal("o pedido tem um nome que não foi entendido")
        }
        result.body = try JSONSerialization.data(withJSONObject: config)
        return result
    }

    /// `/pasta:/destino:ro`, `volume:/destino` ou só `/destino` (um volume sem nome).
    private func bind(_ text: String, into result: inout Container) throws -> [String] {
        let parts = text.split(separator: ":", omittingEmptySubsequences: false).map(String.init)
        guard (1...3).contains(parts.count), parts.allSatisfy({ !$0.isEmpty }) else { throw DockerRefusal("a montagem “\(text)” não foi entendida") }
        if parts.count == 1 { return [text] }
        let target = try Self.target(parts[1])
        let modes = parts.count == 3 ? parts[2].split(separator: ",").map(String.init) : []
        guard modes.allSatisfy({ ["ro", "rw", "z", "Z", "cached", "delegated", "consistent", "nocopy"].contains($0) }) else {
            throw DockerRefusal("a montagem “\(text)” tem uma opção que não é liberada")
        }
        guard parts[0].hasPrefix("/") else {
            result.volumes.append(parts[0])
            return [text]
        }
        let checked = try mount(parts[0], readOnly: modes.contains("ro"))
        return ["\(checked.source):\(target)" + (checked.readOnly ? ":ro" : "")] + Self.gitBind(checked.git, target)
    }

    private func mount(_ item: [String: Any], binds: inout [String], into result: inout Container) throws -> [String: Any] {
        let known: Set<String> = ["Type", "Source", "Target", "ReadOnly", "Consistency", "BindOptions", "VolumeOptions", "TmpfsOptions"]
        for (name, value) in item where !known.contains(name) && !Self.isEmpty(value) { throw DockerRefusal("a montagem tem \(name), que não é liberado") }
        let source = item["Source"] as? String ?? ""
        let target = try Self.target(item["Target"] as? String ?? "")
        let readOnly = item["ReadOnly"] as? Bool ?? false
        switch item["Type"] as? String {
        case "bind":
            let options = try Self.dictionary(item["BindOptions"], "BindOptions")
            for (name, value) in options where name != "CreateMountpoint" && !Self.isEmpty(value) {
                guard name == "Propagation", ["private", "rprivate"].contains(value as? String ?? "") else {
                    throw DockerRefusal("a montagem tem \(name), que não é liberado")
                }
            }
            let checked = try mount(source, readOnly: readOnly)
            binds += Self.gitBind(checked.git, target)
            return [
                "Type": "bind", "Source": checked.source, "Target": target, "ReadOnly": checked.readOnly,
                "BindOptions": ["CreateMountpoint": options["CreateMountpoint"] as? Bool ?? false],
            ]
        case "volume":
            let options = try Self.dictionary(item["VolumeOptions"], "VolumeOptions")
            // Um driver com opções monta pasta do Mac como se fosse volume.
            for (name, value) in options where !["NoCopy", "Labels", "Subpath"].contains(name) && !Self.isEmpty(value) {
                throw DockerRefusal("o volume tem \(name), que não é liberado")
            }
            if !source.isEmpty { result.volumes.append(source) }
            var kept: [String: Any] = ["NoCopy": options["NoCopy"] as? Bool ?? false]
            if let subpath = options["Subpath"] as? String, !subpath.isEmpty { kept["Subpath"] = subpath }
            return ["Type": "volume", "Source": source, "Target": target, "ReadOnly": readOnly, "VolumeOptions": kept]
        case "tmpfs":
            return ["Type": "tmpfs", "Target": target, "TmpfsOptions": try Self.dictionary(item["TmpfsOptions"], "TmpfsOptions")]
        default:
            throw DockerRefusal("esse tipo de montagem não é liberado")
        }
    }

    private static func gitBind(_ git: String?, _ target: String) -> [String] {
        guard let git, access(git, F_OK) == 0 else { return [] }
        return ["\(git):\(target)/.git:ro"]
    }

    private static func target(_ text: String) throws -> String {
        var path = text
        while path.count > 1, path.hasSuffix("/") { path.removeLast() }
        guard path.hasPrefix("/"), path != "/", !path.contains(":"), !path.split(separator: "/").contains("..") else {
            throw DockerRefusal("o destino “\(text)” da montagem não vale")
        }
        return path
    }

    private func network(_ mode: String, into result: inout Container) throws {
        if ["", "default", "bridge", "none"].contains(mode) { return }
        if mode == "host" { throw DockerRefusal("a rede do host não é liberada: publique a porta com -p") }
        if mode.hasPrefix("container:") {
            result.containers.append(String(mode.dropFirst("container:".count)))
        } else if !result.networks.contains(mode) {
            result.networks.append(mode)
        }
    }

    /// As pastas do Mac de um container que já existe, para conferir de novo na hora de começar: a
    /// pasta pode ter virado um atalho para fora desde que ele foi criado.
    func recheck(inspected: [String: Any]) throws {
        let host = inspected["HostConfig"] as? [String: Any] ?? [:]
        var sources = (host["Binds"] as? [String] ?? []).compactMap { $0.split(separator: ":").first.map(String.init) }
        sources += (host["Mounts"] as? [[String: Any]] ?? []).filter { $0["Type"] as? String == "bind" }.compactMap { $0["Source"] as? String }
        // O Docker Desktop guarda a pasta do Mac com o caminho que ela tem na máquina dele.
        let desktop = "/host_mnt"
        for source in sources.map({ $0.hasPrefix(desktop + "/") ? String($0.dropFirst(desktop.count)) : $0 }) where source.hasPrefix("/") {
            guard try resolve(source) == source else { throw DockerRefusal("a pasta “\(source)” mudou de lugar desde que o container foi criado") }
        }
    }

    func createdNetwork(_ body: Data) throws -> Data {
        var config = try Self.object(body)
        let free: Set<String> = [
            "Name", "CheckDuplicate", "Internal", "Attachable", "EnableIPv4", "EnableIPv6", "IPAM", "Options", "Labels", "Driver",
        ]
        for (name, value) in config where !free.contains(name) {
            guard Self.isEmpty(value) || (name == "Scope" && value as? String == "local") else { throw DockerRefusal("a opção \(name) da rede não é liberada") }
            config[name] = nil
        }
        guard ["", "bridge"].contains(config["Driver"] as? String ?? "") else { throw DockerRefusal("só a rede do tipo bridge é liberada") }
        config["Labels"] = try labels(config["Labels"])
        return try JSONSerialization.data(withJSONObject: config)
    }

    func createdVolume(_ body: Data) throws -> Data {
        let config = try Self.object(body)
        for (name, value) in config where !["Name", "Driver", "Labels"].contains(name) && !Self.isEmpty(value) {
            throw DockerRefusal("a opção \(name) do volume não é liberada")
        }
        guard ["", "local"].contains(config["Driver"] as? String ?? "") else { throw DockerRefusal("esse driver de volume não é liberado") }
        return try volume(named: config["Name"] as? String ?? "", labels: config["Labels"])
    }

    func volume(named name: String, labels: Any? = nil) throws -> Data {
        try JSONSerialization.data(withJSONObject: ["Name": name, "Labels": try self.labels(labels)] as [String: Any])
    }

    static func checkExec(_ body: Data) throws {
        for (name, value) in try object(body) where name.lowercased() == "privileged" && !isEmpty(value) {
            throw DockerRefusal("o modo privilegiado não é liberado")
        }
    }

    func isOwn(_ labels: Any?) -> Bool { (labels as? [String: Any])?[Self.label] as? String == turn }

    private func labels(_ value: Any?) throws -> [String: Any] {
        var labels = try Self.dictionary(value, "Labels")
        labels[Self.label] = turn
        return labels
    }

    // MARK: O JSON

    static func isName(_ text: String) -> Bool { text.wholeMatch(of: /[A-Za-z0-9][A-Za-z0-9_.\-]*/) != nil }

    /// O objeto do pedido. Nome de campo fora do ASCII não entra: o Docker poderia lê-lo como outro.
    static func object(_ body: Data) throws -> [String: Any] {
        guard let object = try? JSONSerialization.jsonObject(with: body) as? [String: Any], object.keys.allSatisfy({ $0.utf8.allSatisfy { $0 < 0x80 } }) else {
            throw DockerRefusal("o corpo do pedido não foi entendido")
        }
        return object
    }

    private static func requireExactNames(_ object: [String: Any], _ names: [String]) throws {
        for key in object.keys where !names.contains(key) && names.contains(where: { $0.lowercased() == key.lowercased() }) {
            throw DockerRefusal("o campo \(key) não foi entendido")
        }
    }

    private static func dictionary(_ value: Any?, _ name: String) throws -> [String: Any] {
        if value == nil || value is NSNull { return [:] }
        guard let found = value as? [String: Any], found.keys.allSatisfy({ $0.utf8.allSatisfy { $0 < 0x80 } }) || name == "Labels" else {
            throw DockerRefusal("\(name) não foi entendido")
        }
        return found
    }

    private static func strings(_ value: Any, _ name: String) throws -> [String] {
        if value is NSNull { return [] }
        guard let found = value as? [String] else { throw DockerRefusal("\(name) não foi entendido") }
        return found
    }

    static func isEmpty(_ value: Any) -> Bool {
        switch value {
        case is NSNull: true
        case let text as String: text.isEmpty
        case let number as NSNumber: number == 0
        case let list as [Any]: list.isEmpty
        case let object as [String: Any]: object.isEmpty
        default: false
        }
    }
}
