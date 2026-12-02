import Foundation
import Testing
import OrbitaCore
import OrbitaTestSupport
@testable import OrbitaConnectors

@Suite("BridgeClient")
struct BridgeClientTests {
    @Test("status, listChats e history decodificam o formato do contrato")
    func typedCalls() async throws {
        let bridge = FakeBridge()
        bridge.setStatus(state: "connected", me: "5511999990000@s.whatsapp.net")
        bridge.setChats([
            ["id": grupo, "name": "Grupo Produção", "isGroup": true, "participantCount": 14, "lastMessageAt": "2026-12-02T13:00:00.000Z"],
            ["id": ana, "name": "Ana", "isGroup": false, "participantCount": NSNull(), "lastMessageAt": NSNull()],
        ])
        bridge.setHistory(ana, [wireMessage("M1", text: "Consegue me mandar o orçamento revisado até amanhã?")])
        let client = BridgeClient(channel: bridge.open())

        let status = try await client.status()
        #expect(status == BridgeStatus(state: .connected, me: "5511999990000@s.whatsapp.net"))

        let chats = try await client.listChats(query: "prod", limit: 10)
        #expect(chats.map(\.name) == ["Grupo Produção", "Ana"])
        #expect(chats[0].participantCount == 14)
        #expect(chats[1].lastMessageAt == nil)
        #expect(bridge.params(of: "listChats")?["query"] as? String == "prod")
        #expect(bridge.params(of: "listChats")?["limit"] as? Int == 10)

        let history = try await client.history(chat: ana, since: noon)
        #expect(history.map(\.id) == ["M1"])
        #expect(history[0].incoming.text == "Consegue me mandar o orçamento revisado até amanhã?")
        #expect(history[0].incoming.sentAt == noon)
        #expect(bridge.params(of: "history")?["since"] as? String == "2026-12-02T12:00:00.000Z")
    }

    @Test("connect e disconnect levam os parâmetros do contrato")
    func connectAndDisconnect() async throws {
        let bridge = FakeBridge()
        let client = BridgeClient(channel: bridge.open())
        try await client.connect(sessionDir: "/tmp/sessao")
        try await client.disconnect(wipeSession: true)
        #expect(bridge.requests == ["connect", "disconnect"])
        #expect(bridge.params(of: "connect")?["sessionDir"] as? String == "/tmp/sessao")
        #expect(bridge.params(of: "disconnect")?["wipeSession"] as? Bool == true)
    }

    @Test("notificações qr, status e message chegam tipadas; o resto é ignorado")
    func notifications() async throws {
        let bridge = FakeBridge()
        let client = BridgeClient(channel: bridge.open())
        let seen = Collector<BridgeNotification>()
        let listening = Task { for await notification in client.notifications { await seen.add(notification) } }

        bridge.notify("qr", ["code": "2@abc"])
        bridge.notify("typing", ["chat": ana])
        bridge.notify("status", ["state": "waitingForQR", "me": NSNull(), "lastSyncAt": NSNull()])
        bridge.emit(wireMessage("M2", chat: grupo, chatName: "Grupo Produção", isGroup: true, sender: thiago, senderName: "Thiago", text: "Bom dia pessoal!"))
        bridge.write(raw: "isto não é json")

        #expect(await eventually { await seen.count == 3 })
        let values = await seen.values
        #expect(values[0] == .qr(code: "2@abc"))
        #expect(values[1] == .status(BridgeStatus(state: .waitingForQR)))
        guard case .message(let message) = values[2] else {
            Issue.record("esperava uma mensagem")
            return
        }
        #expect(message.sender == thiago)
        #expect(message.incoming.isGroup)
        listening.cancel()
    }

    @Test("erro RPC, tempo limite e queda do processo viram erros tipados")
    func failures() async throws {
        let bridge = FakeBridge()
        bridge.errors["connect"] = (-32000, "Falta a chave da sessão (ORBITA_SESSION_KEY).")
        bridge.silent = ["history"]
        let rpc = JSONRPCClient(channel: bridge.open())
        let client = BridgeClient(rpc: rpc)

        await #expect(throws: SidecarError.rpc(code: -32000, message: "Falta a chave da sessão (ORBITA_SESSION_KEY).")) {
            try await client.connect(sessionDir: "/tmp/x")
        }
        await #expect(throws: SidecarError.timeout(method: "history")) {
            _ = try await rpc.call("history", params: ["chat": ana], timeout: .milliseconds(50))
        }

        bridge.silent = ["status"]
        let pending = Task { try await client.status() }
        #expect(await eventually { bridge.requests.contains("status") })
        bridge.crash()
        await #expect(throws: SidecarError.closed) { try await pending.value }
        #expect(await eventually { await rpc.closed })
        await #expect(throws: SidecarError.closed) { try await client.status() }
    }

    @Test("o cliente não tem como pedir envio: só os cinco métodos do contrato saem")
    func onlyContractMethods() async throws {
        let bridge = FakeBridge()
        let client = BridgeClient(channel: bridge.open())
        _ = try await client.status()
        try await client.connect(sessionDir: "/tmp/sessao")
        _ = try await client.listChats(query: nil)
        _ = try await client.history(chat: ana, since: noon)
        try await client.disconnect(wipeSession: false)
        #expect(Set(bridge.requests) == ["status", "connect", "disconnect", "listChats", "history"])
    }
}

@Suite("SidecarSupervisor")
struct SidecarSupervisorTests {
    @Test("reinicia o bridge quando ele cai e religa quem usa")
    func restartsAfterCrash() async throws {
        let bridge = FakeBridge()
        let started = Collector<Int>()
        let naps = Collector<Duration>()
        let supervisor = SidecarSupervisor(
            launcher: bridge.launcher,
            backoff: .init(base: .seconds(1), max: .seconds(8), stableAfter: .seconds(3600)),
            sleep: { await naps.add($0) },
            onStart: { client in
                try? await client.connect(sessionDir: "/tmp/sessao")
                await started.add(1)
            }
        )
        await supervisor.start()
        #expect(await eventually { await started.count == 1 })
        #expect(try await supervisor.client().status().state == .disconnected)

        for expected in 2...4 {
            bridge.crash()
            #expect(await eventually { await started.count == expected })
        }
        #expect(await supervisor.startCount == 4)
        // Espera crescente entre uma queda e outra: 1 s, 2 s, 4 s.
        #expect(await naps.values == [.seconds(1), .seconds(2), .seconds(4)])
        #expect(bridge.requests.filter { $0 == "connect" }.count == 4)

        await supervisor.stop()
        #expect(await supervisor.isRunning == false)
        await #expect(throws: SidecarError.notRunning) { _ = try await supervisor.client() }
    }

    @Test("as notificações atravessam os reinícios e a queda vira estado desconectado")
    func notificationsSurviveRestart() async throws {
        let bridge = FakeBridge()
        let supervisor = SidecarSupervisor(launcher: bridge.launcher, sleep: { _ in })
        let seen = Collector<BridgeNotification>()
        let listening = Task { for await notification in supervisor.notifications { await seen.add(notification) } }
        await supervisor.start()
        #expect(await eventually { await supervisor.isRunning })

        bridge.notify("qr", ["code": "primeiro"])
        #expect(await eventually { await seen.count == 1 })
        bridge.crash()
        #expect(await eventually { await supervisor.startCount == 2 })
        #expect(await eventually { await supervisor.isRunning })
        bridge.notify("qr", ["code": "segundo"])

        #expect(await eventually { await seen.count == 3 })
        #expect(await seen.values == [.qr(code: "primeiro"), .status(.disconnected), .qr(code: "segundo")])
        listening.cancel()
        await supervisor.stop()
    }

    @Test("lançador que falha não derruba o supervisor: ele tenta de novo")
    func retriesFailedLaunch() async throws {
        let bridge = FakeBridge()
        let attempts = Collector<Int>()
        let supervisor = SidecarSupervisor(
            launcher: {
                // Só o canal é síncrono: a contagem vai por tarefa.
                Task { await attempts.add(1) }
                throw SidecarError.launchFailed("node não encontrado")
            },
            backoff: .init(base: .milliseconds(1), max: .milliseconds(4)),
            sleep: { _ in try await Task.sleep(for: .milliseconds(5)) }
        )
        await supervisor.start()
        #expect(await eventually { await attempts.count >= 3 })
        #expect(await supervisor.isRunning == false)
        await supervisor.stop()
        _ = bridge
    }

    @Test("backoff dobra até o teto")
    func backoffDoubles() {
        let backoff = SidecarSupervisor.Backoff(base: .seconds(1), max: .seconds(60))
        #expect((1...8).map { backoff.delay(afterFailures: $0) } == [1, 2, 4, 8, 16, 32, 60, 60].map { Duration.seconds($0) })
    }
}

@Suite("SidecarProcess")
struct SidecarProcessTests {
    /// Um processo de verdade (shell) no lugar do Node: ecoa uma resposta por linha recebida.
    @Test("fala com um processo filho por stdin/stdout e percebe quando ele sai")
    func realProcess() async throws {
        let script = """
            while IFS= read -r line; do
              id=$(printf '%s' "$line" | sed -n 's/.*"id":\\([0-9]*\\).*/\\1/p')
              printf '{"jsonrpc":"2.0","id":%s,"result":{"state":"disconnected","me":null,"lastSyncAt":null,"key":"%s"}}\\n' "$id" "$ORBITA_SESSION_KEY"
            done
            """
        let launcher = SidecarProcess.launcher(
            executable: URL(fileURLWithPath: "/bin/sh"), arguments: ["-c", script],
            environment: { ["ORBITA_SESSION_KEY": "chave-de-teste"] }
        )
        let rpc = JSONRPCClient(channel: try launcher())
        let reply = try await rpc.call("status")
        let object = try #require(try JSONSerialization.jsonObject(with: reply) as? [String: Any])
        #expect(object["state"] as? String == "disconnected")
        // A chave chega ao sidecar pelo ambiente.
        #expect(object["key"] as? String == "chave-de-teste")

        await rpc.close()
        #expect(await eventually { await rpc.closed })
    }

    @Test("executável que não existe vira erro de lançamento")
    func missingExecutable() {
        let launcher = SidecarProcess.launcher(executable: URL(fileURLWithPath: "/nao/existe/node"), arguments: [])
        #expect(throws: SidecarError.self) { _ = try launcher() }
    }

    @Test("linhas partidas entre leituras são remontadas")
    func splitsLines() {
        let splitter = LineSplitter()
        #expect(splitter.feed(Data("{\"a\":1}\n{\"b\"".utf8)).map { String(decoding: $0, as: UTF8.self) } == ["{\"a\":1}"])
        #expect(splitter.feed(Data(":2}\n\n".utf8)).map { String(decoding: $0, as: UTF8.self) } == ["{\"b\":2}"])
    }
}
