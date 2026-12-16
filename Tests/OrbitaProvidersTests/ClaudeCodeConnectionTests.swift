import Darwin
import Foundation
import Testing
import OrbitaCore
@testable import OrbitaProviders

private struct Reply: Decodable, Sendable {
    let resposta: String
}

private let schema = #"{"type":"object","required":["resposta"],"properties":{"resposta":{"type":"string"}}}"#

private func request() -> CompletionRequest {
    CompletionRequest(model: "claude-haiku-5-5", system: "Você decide.", user: "uma mensagem", schema: schema, maxTokens: 4_000)
}

/// O dia dos testes: o login das fixtures vale até 21/12.
private let today = Date(timeIntervalSince1970: 1_796_385_600)   // 2026-12-04 12:00 UTC

/// O ambiente das chamadas, sem o teto de saída que só elas levam.
private var readingEnvironment: [String: String] {
    ClaudeCodeInvocation.environment(maxOutputTokens: nil, user: .current)
}

/// Achar o `claude` e ler o estado dele, com o `claude` falso.
@Suite("Acesso pelo Claude Code · o estado")
struct ClaudeCodeConnectionTests {
    @Test("Critério de aceite: não instalado, sem login, login vencido e entrando com chave de API viram, cada um, um estado com texto")
    func statesWithText() async throws {
        let fake = try await FakeClaude()

        // Nada gravado, nada nas pastas e nenhum shell que saiba dele.
        let missing = fake.connection(saved: false, now: { today })
        let none = await missing.refresh()
        #expect(none.status == ClaudeCodeStatus(state: .notInstalled))
        #expect(none.status.text == "Não instalado")
        #expect(none.path == nil)
        await #expect(throws: ProviderError.claudeCodeMissing) { try await missing.readyExecutable() }

        let connection = fake.connection(now: { today })
        try fake.setAuth(loggedIn: false)
        var reading = await connection.refresh()
        #expect(reading.status == ClaudeCodeStatus(state: .signedOut, version: "2.1.336"))
        #expect(reading.status.text == "Sem login")
        #expect(reading.path == fake.executable.path)
        await #expect(throws: ProviderError.claudeCodeSignedOut) { try await connection.readyExecutable() }

        try fake.setAuth(loggedIn: true, expiresAt: "2026-12-03T18:18:32.825Z")
        reading = await connection.refresh()
        #expect(reading.status.state == .loginExpired)
        #expect(reading.status.text == "Login vencido")
        await #expect(throws: ProviderError.claudeCodeLoginExpired) { try await connection.readyExecutable() }

        try fake.setAuth(loggedIn: true, method: "api_key", plan: nil, expiresAt: nil)
        reading = await connection.refresh()
        #expect(reading.status.state == .otherCredential)
        #expect(reading.status.text == "Entrando com chave de API")
        #expect(reading.status.authMethod == "api_key")
        #expect(!reading.status.isReady)
        await #expect(throws: ProviderError.claudeCodeOtherCredential) { try await connection.readyExecutable() }

        try fake.setAuth(loggedIn: true)
        reading = await connection.refresh()
        #expect(reading.status == ClaudeCodeStatus(
            state: .connected, version: "2.1.336", authMethod: "claude.ai", plan: "max",
            loginExpiresAt: Date(timeIntervalSince1970: 1_797_877_112.825)
        ))
        #expect(reading.status.text == "Conectado, plano Max")
        #expect(try await connection.readyExecutable() == fake.executable)

        // Cada estado que barra a chamada tem o texto do erro, para o agente e para Modelos.
        for state in [ClaudeCodeStatus.State.notInstalled, .signedOut, .loginExpired, .otherCredential] {
            let text = ClaudeCodeConnection.error(for: ClaudeCodeStatus(state: state)).errorDescription
            #expect(text?.isEmpty == false)
        }
    }

    @Test("A procura vai pelo caminho gravado, pelas quatro pastas nessa ordem e, por último, pelo shell de login")
    func searchOrder() async throws {
        #expect(ClaudeCodeLocator.folders(home: "/Users/ana").map(\.path) == [
            "/Users/ana/.local/bin/claude", "/opt/homebrew/bin/claude", "/usr/local/bin/claude", "/Users/ana/.claude/local/claude",
        ])
        let fake = try await FakeClaude()
        let places = (1...4).map { fake.folder.appendingPathComponent("pasta\($0)/claude") }
        // A primeira tem um arquivo que não roda; a segunda e a quarta, executáveis.
        for (index, mode) in [(0, 0o644), (1, 0o755), (3, 0o755)] {
            try FileManager.default.createDirectory(at: places[index].deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data("#!/bin/sh\n".utf8).write(to: places[index])
            try FileManager.default.setAttributes([.posixPermissions: mode], ofItemAtPath: places[index].path)
        }
        let processes = ClaudeCodeProcesses()
        let user = ClaudeCodeUser.current
        func locate(_ locator: ClaudeCodeLocator, saved: String?) async throws -> URL? {
            try await locator.locate(saved: saved, processes: processes, workingDirectory: fake.folder, user: user)
        }
        let locator = ClaudeCodeLocator(folders: places, shell: nil)
        #expect(try await locate(locator, saved: places[3].path) == places[3])
        #expect(try await locate(locator, saved: nil) == places[1])
        #expect(try await locate(locator, saved: fake.folder.appendingPathComponent("sumiu/claude").path) == places[1])
        #expect(try await locate(locator, saved: fake.folder.path) == places[1])

        // Nada nas pastas: pergunta ao shell de login, com o ambiente das chamadas.
        let shell = try await fake.makeShell()
        try fake.set("shell-output", "Bem-vindo de volta!\n\(fake.executable.path)\n")
        let viaShell = ClaudeCodeLocator(folders: [places[2]], shell: shell)
        #expect(try await locate(viaShell, saved: nil) == fake.executable)
        #expect(fake.shellArguments == ["-lc", "command -v claude"])
        #expect(fake.shellEnvironment == readingEnvironment)

        // A conexão grava o caminho achado pelo shell.
        let connection = fake.connection(saved: false, shell: shell, now: { today })
        try fake.setAuth(loggedIn: true)
        let reading = await connection.refresh()
        #expect(reading.path == fake.executable.path)
        #expect(reading.status.state == .connected)
    }

    @Test("O que o shell de login devolve é conferido, e ele tem 5 s")
    func shellAnswerIsChecked() async throws {
        let fake = try await FakeClaude()
        let shell = try await fake.makeShell()
        let spawned = PIDList()
        let processes = ClaudeCodeProcesses(terminateGrace: 0.2, didSpawn: { spawned.add($0) })
        let user = ClaudeCodeUser.current
        let locator = ClaudeCodeLocator(folders: [], shell: shell)
        #expect(locator.shellTimeout == 5)
        for output in [
            "claude: aliased to npx claude\n", "claude\n", "alias claude='npx claude'\n",
            "\(fake.folder.path)/nao-existe\n", "\(fake.folder.path)\n", "",
        ] {
            try fake.set("shell-output", output)
            let found = try await locator.locate(saved: nil, processes: processes, workingDirectory: fake.folder, user: user)
            #expect(found == nil, "\(output)")
        }

        // O shell que não responde é encerrado no prazo.
        try fake.set("shell-hold", "")
        let slow = ClaudeCodeLocator(folders: [], shell: shell, shellTimeout: 0.3)
        let start = ContinuousClock.now
        let found = try await slow.locate(saved: nil, processes: processes, workingDirectory: fake.folder, user: user)
        #expect(found == nil)
        #expect(ContinuousClock.now - start < .seconds(3))
        #expect(spawned.all.allSatisfy(processIsGone))
    }

    @Test("A leitura usa o mesmo ambiente e a mesma pasta das chamadas, e não manda nada pela entrada")
    func readingLikeCalls() async throws {
        let fake = try await FakeClaude()
        try fake.setAuth(loggedIn: true)
        let connection = fake.connection(now: { today })
        #expect(await connection.refresh().status.state == .connected)
        let probes = fake.runs
        #expect(Set(probes.map { $0.arguments.joined(separator: " ") }) == ["--version", "auth status --json"])
        for run in probes {
            #expect(run.environment == readingEnvironment)
            #expect(run.workingDirectory == realPath(fake.workspace.path))
            #expect(run.stdin.isEmpty)
        }

        // A chamada de modelo sai pelo caminho lido, com o mesmo ambiente e o teto de saída a mais.
        let provider = ClaudeCodeProvider(connection: connection)
        #expect(try await provider.complete(request(), returning: Reply.self).output.resposta == "ok")
        let call = try #require(fake.runs.first { $0.arguments.first == "-p" })
        var expected = readingEnvironment
        expected["CLAUDE_CODE_MAX_OUTPUT_TOKENS"] = "4000"
        #expect(call.environment == expected)
        #expect(call.workingDirectory == realPath(fake.workspace.path))
    }

    @Test("Outro método só fica pronto depois de confirmado, e um método novo pede de novo")
    func otherMethodNeedsConfirmation() async throws {
        let fake = try await FakeClaude()
        try fake.setAuth(loggedIn: true, method: "api_key", plan: nil, expiresAt: nil)
        let connection = fake.connection(now: { today })
        var status = await connection.refresh().status
        #expect(status.state == .otherCredential && !status.isReady && !status.isOtherCredentialAccepted)

        // Antes de confirmar, nenhuma chamada sobe processo.
        let provider = ClaudeCodeProvider(connection: connection)
        await #expect(throws: ProviderError.claudeCodeOtherCredential) {
            try await provider.complete(request(), returning: Reply.self)
        }
        #expect(!fake.runs.contains { $0.arguments.first == "-p" })

        #expect(connection.acceptCurrentMethod() == "api_key")
        status = try #require(connection.status)
        #expect(status.isReady && status.isOtherCredentialAccepted)
        #expect(try await connection.readyExecutable() == fake.executable)
        #expect(await connection.refresh().status.isReady)

        // Um método novo pede de novo.
        try fake.setAuth(loggedIn: true, method: "oauth_token", plan: nil, expiresAt: nil)
        status = await connection.refresh().status
        #expect(status.state == .otherCredential && !status.isReady)
        #expect(status.text == "Entrando com um token de acesso")
        await #expect(throws: ProviderError.claudeCodeOtherCredential) { try await connection.readyExecutable() }

        // O método aceito gravado em `settings` vale ao subir.
        let restarted = fake.connection(accepted: "oauth_token", now: { today })
        #expect(await restarted.refresh().status.isReady)

        // Pelo plano não há o que confirmar.
        try fake.setAuth(loggedIn: true)
        _ = await connection.refresh()
        #expect(connection.acceptCurrentMethod() == nil)
        #expect(connection.status?.isReady == true)
    }

    @Test("Uma chamada recusada pelo login deixa o estado em login vencido até o login mudar")
    func refusedLoginSticks() async throws {
        let fake = try await FakeClaude()
        try fake.setAuth(loggedIn: true)
        let connection = fake.connection(now: { today })
        #expect(await connection.refresh().status.state == .connected)

        connection.loginRefused()
        #expect(connection.status?.state == .loginExpired)
        // O `auth status` ainda mostra o mesmo login, com a data no futuro: continua vencido.
        #expect(await connection.refresh().status.state == .loginExpired)
        await #expect(throws: ProviderError.claudeCodeLoginExpired) { try await connection.readyExecutable() }
        // Um `auth status` que não se lê não tira a marca.
        try fake.set("auth-status", "isto não é JSON")
        #expect(await connection.refresh().status.state == .signedOut)
        try fake.setAuth(loggedIn: true)
        #expect(await connection.refresh().status.state == .loginExpired)

        // Entrou de novo: outra validade.
        try fake.setAuth(loggedIn: true, expiresAt: "2027-01-03T10:00:00.000Z")
        #expect(await connection.refresh().status.state == .connected)
    }

    @Test("A versão e a validade são lidas como o claude escreve; sem versão é não instalado, e um auth status ilegível, sem login")
    func parsing() async throws {
        #expect(ClaudeCodeProbe.version(from: Data("2.1.336 (Claude Code)\n".utf8)) == "2.1.336")
        #expect(ClaudeCodeProbe.version(from: Data("10.0.1\n".utf8)) == "10.0.1")
        #expect(ClaudeCodeProbe.version(from: Data("Claude Code 2.1\n".utf8)) == nil)
        #expect(ClaudeCodeProbe.version(from: Data()) == nil)
        #expect(ClaudeCodeProbe.date(from: "2026-12-21T18:18:32.825Z") == Date(timeIntervalSince1970: 1_797_877_112.825))
        #expect(ClaudeCodeProbe.date(from: "2026-12-21T18:18:32Z") == Date(timeIntervalSince1970: 1_797_877_112))
        #expect(ClaudeCodeProbe.date(from: "21/12/2026") == nil)
        let odd = Data(#"{"loggedIn":true,"authMethod":"claude.ai","loginExpiresAt":1797877112825,"subscriptionType":"pro"}"#.utf8)
        #expect(ClaudeCodeProbe.authStatus(from: odd) == ClaudeCodeProbe.AuthStatus(
            loggedIn: true, authMethod: "claude.ai", subscriptionType: "pro", loginExpiresAt: nil
        ))
        #expect(ClaudeCodeStatus.planName("max") == "Max")
        #expect(ClaudeCodeStatus(state: .connected, plan: nil).text == "Conectado")

        let fake = try await FakeClaude()
        try fake.setAuth(loggedIn: true)
        let connection = fake.connection(now: { today })
        try fake.set("version", "algo que não é versão")
        var reading = await connection.refresh()
        #expect(reading.status == ClaudeCodeStatus(state: .notInstalled))
        #expect(reading.path == fake.executable.path)
        try fake.set("version", nil)
        try fake.set("version-exit-code", "1")
        #expect(await connection.refresh().status.state == .notInstalled)

        try fake.set("version-exit-code", nil)
        try fake.set("auth-status", "isto não é JSON")
        reading = await connection.refresh()
        #expect(reading.status == ClaudeCodeStatus(state: .signedOut, version: "2.1.336"))
    }

    @Test("O e-mail e a organização do auth status não entram no estado, e o erro da última chamada sobrevive à leitura")
    func keepsOnlyWhatItNeeds() async throws {
        let fake = try await FakeClaude()
        try fake.setAuth(loggedIn: true)
        let connection = fake.connection(now: { today })
        let reading = await connection.refresh()
        let encoded = String(decoding: try JSONEncoder().encode(reading.status), as: UTF8.self)
        for personal in ["ana@exemplo.com", "Exemplo", "00000000-0000", "/Users/ana"] {
            #expect(!encoded.contains(personal), "\(personal)")
        }

        connection.setLastError("Limite do plano do Claude Code até 15:00")
        #expect(await connection.refresh().status.lastError == "Limite do plano do Claude Code até 15:00")
        connection.setLastError(nil)
        #expect(connection.status?.lastError == nil)
    }

    @Test("Parar o Helper no meio da leitura encerra o processo e não muda o estado")
    func shutdownDuringRead() async throws {
        let fake = try await FakeClaude()
        try fake.setAuth(loggedIn: true)
        let connection = fake.connection(now: { today })
        #expect(await connection.refresh().status.state == .connected)
        try fake.hold()
        let provider = ClaudeCodeProvider(connection: connection)
        let reading = Task { await connection.refresh() }
        try await fake.waitUntilReady(3)
        await provider.shutdown()
        #expect(await reading.value.status.state == .connected)
        #expect(connection.status?.state == .connected)
        #expect(fake.spawnedPIDs.allSatisfy(processIsGone))
    }

    @Test("Critério de aceite: nenhum caminho de código lê a credencial do Claude Code para chamar modelo")
    func neverReadsTheCredential() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        // O adaptador e a leitura do estado, e no runtime o que a empresa grava e pede do Claude Code.
        let files = try ["Sources/OrbitaProviders", "Sources/OrbitaRuntime"].flatMap { module in
            try FileManager.default.subpathsOfDirectory(atPath: root.appendingPathComponent(module).path)
                .filter { $0.hasSuffix(".swift") && ($0.hasPrefix("ClaudeCode/") || $0.contains("ClaudeCode")) }
                .map { "\(module)/\($0)" }
        }
        #expect(files.count >= 13)
        #expect(files.contains("Sources/OrbitaRuntime/Company/Company+ClaudeCode.swift"))
        let folder = root
        let forbidden = [
            // O item do Keychain, o arquivo de reserva e o comando que os lê.
            "Claude Code-credentials", ".credentials.json", "/usr/bin/security", "\"security\"", "find-generic-password",
            "SecItemCopyMatching", "kSecClass", "ClaudeCodeCredentials", "OrbitaConnectors",
            // Um cabeçalho de chave, ou a chave e o token passados ao `claude`.
            "x-api-key", "Authorization", "Bearer", "CLAUDE_CODE_OAUTH_TOKEN", "ANTHROPIC_API_KEY",
            "ANTHROPIC_AUTH_TOKEN", "setup-token",
        ]
        // A única exceção: pelo Kaggle, o `claude` recebe o bilhete sorteado da portaria deste Mac
        // (`KaggleGate.ticket`), que não é credencial de ninguém e só serve àquela execução.
        let ticket = #"environment["ANTHROPIC_AUTH_TOKEN"] = kaggle.ticket"#
        var tickets: [String] = []
        for file in files {
            var text = try String(contentsOf: folder.appendingPathComponent(file), encoding: .utf8)
            tickets += Array(repeating: file, count: text.components(separatedBy: ticket).count - 1)
            text = text.replacingOccurrences(of: ticket, with: "")
            for word in forbidden {
                #expect(!text.contains(word), "\(file) contém \(word)")
            }
        }
        #expect(tickets == ["Sources/OrbitaProviders/ClaudeCode/ClaudeCodeInvocation.swift"])
    }

    @Test("Uma chamada recusada pelo login marca o login, lê o estado de novo e avisa; a seguinte nem sobe processo")
    func callRefusedByLogin() async throws {
        let refused = try ClaudeCodeFixtures.failure(apiError: "token_revoked", status: 401, text: "OAuth token revoked · Please run /login")
        let fake = try await FakeClaude(response: String(decoding: refused, as: UTF8.self))
        try fake.setAuth(loggedIn: true)
        let connection = fake.connection(now: { today })
        let changes = ChangeCount()
        connection.setOnChange { changes.add() }
        // O estado já lido, como depois de abrir Modelos: a primeira chamada não lê por conta própria.
        await connection.refresh()
        let provider = ClaudeCodeProvider(connection: connection, now: { today })

        await #expect(throws: ProviderError.claudeCodeLoginExpired) {
            try await provider.complete(request(), returning: Reply.self)
        }
        #expect(connection.status?.state == .loginExpired)
        // Avisa a marca e, depois de ler de novo (outro `auth status`), a leitura; continua vencido.
        try await fake.waitUntil("os dois avisos") { changes.count >= 2 }
        #expect(fake.runs.filter { $0.arguments.first == "auth" }.count == 2)
        #expect(connection.status?.state == .loginExpired)

        let before = calls(fake)
        await #expect(throws: ProviderError.claudeCodeLoginExpired) {
            try await provider.complete(request(), returning: Reply.self)
        }
        #expect(calls(fake) == before)
    }

    @Test("O modelo fora do plano e o plano esgotado ficam como o último erro e avisam; a próxima chamada certa tira o erro e avisa")
    func lastErrorFollowsCalls() async throws {
        let fake = try await FakeClaude(response: ClaudeCodeFixtures.modelNotFound)
        try fake.setAuth(loggedIn: true)
        let clock = TestClock(today)
        let connection = fake.connection(now: { clock.now })
        let changes = ChangeCount()
        connection.setOnChange { changes.add() }
        // O estado já lido, como depois de abrir Modelos: a primeira chamada não lê por conta própria.
        await connection.refresh()
        let provider = ClaudeCodeProvider(connection: connection, now: { clock.now })

        let notInPlan = await #expect(throws: ProviderError.self) { try await provider.complete(request(), returning: Reply.self) }
        let notInPlanText = try #require(notInPlan?.errorDescription)
        #expect(connection.status?.lastError == notInPlanText)
        try await fake.waitUntil("o aviso do erro") { changes.count == 1 }
        // O mesmo erro de novo não avisa outra vez; o estado lido de novo guarda o erro.
        _ = try? await provider.complete(request(), returning: Reply.self)
        #expect(await connection.refresh().status.lastError == notInPlanText)
        #expect(changes.count == 1)

        try fake.set("response", String(decoding: try ClaudeCodeFixtures.failure(
            apiError: "usage_limit_reached", status: 429, type: "rate_limit_error",
            text: "You've hit your limit · resets 3pm", resetsAt: ClaudeCodeFixtures.resetsAt
        ), as: UTF8.self))
        let reset = Date(timeIntervalSince1970: ClaudeCodeFixtures.resetsAt)
        await #expect(throws: ProviderError.planExhausted(resetsAt: reset)) {
            try await provider.complete(request(), returning: Reply.self)
        }
        #expect(connection.status?.lastError == ProviderError.planExhausted(resetsAt: reset).errorDescription)
        try await fake.waitUntil("o aviso do plano") { changes.count == 2 }

        // Passada a hora de volta, a chamada certa tira o erro.
        clock.advance(7 * 3600)
        try fake.set("response", ClaudeCodeFixtures.success)
        #expect(try await provider.complete(request(), returning: Reply.self).output.resposta == "ok")
        #expect(connection.status?.lastError == nil)
        try await fake.waitUntil("o aviso da volta") { changes.count == 3 }
        // Certa de novo, sem erro guardado: nada a avisar.
        _ = try await provider.complete(request(), returning: Reply.self)
        #expect(changes.count == 3)
    }

    @Test("Um 429 sem a hora de volta: a leitura dos limites feita depois dele acaba com o bloqueio e tira o erro; uma de antes, não")
    func readingLiftsGuessedBlock() async throws {
        let limit = try ClaudeCodeFixtures.failure(apiError: nil, status: 429, type: "rate_limit_error", text: "API Error: 429")
        let fake = try await FakeClaude(response: String(decoding: limit, as: UTF8.self))
        try fake.setAuth(loggedIn: true)
        let clock = TestClock(today)
        let connection = fake.connection(now: { clock.now })
        let changes = ChangeCount()
        connection.setOnChange { changes.add() }
        await connection.refresh()
        let provider = ClaudeCodeProvider(connection: connection, now: { clock.now })

        await #expect(throws: ProviderError.planExhausted(resetsAt: nil)) {
            try await provider.complete(request(), returning: Reply.self)
        }
        #expect(connection.status?.lastError == "Limite do plano do Claude Code atingido")
        try await fake.waitUntil("o aviso do plano") { changes.count == 1 }

        // A leitura de antes do erro não desmente nada.
        #expect(!provider.liftGuessedPause(readAt: clock.now.addingTimeInterval(-60)))
        #expect(provider.pause != nil)

        // A de depois, sem limite esgotado, acaba com o palpite e tira o erro dos Ajustes.
        clock.advance(120)
        #expect(provider.liftGuessedPause(readAt: clock.now))
        #expect(provider.pause == nil)
        #expect(connection.status?.lastError == nil)
        try await fake.waitUntil("o aviso da volta") { changes.count == 2 }
        #expect(!provider.liftGuessedPause(readAt: clock.now))

        try fake.set("response", ClaudeCodeFixtures.success)
        #expect(try await provider.complete(request(), returning: Reply.self).output.resposta == "ok")
        #expect(changes.count == 2)
    }

    @Test("Com a hora de volta dita pelo Claude Code, a leitura não acaba com o bloqueio; passada a hora, o erro sai sem precisar de chamada")
    func knownReturnStaysUntilTime() async throws {
        let fake = try await FakeClaude(response: String(decoding: try ClaudeCodeFixtures.failure(
            apiError: "usage_limit_reached", status: 429, type: "rate_limit_error",
            text: "You've hit your limit · resets 3pm", resetsAt: ClaudeCodeFixtures.resetsAt
        ), as: UTF8.self))
        try fake.setAuth(loggedIn: true)
        let clock = TestClock(today)
        let connection = fake.connection(now: { clock.now })
        let changes = ChangeCount()
        connection.setOnChange { changes.add() }
        await connection.refresh()
        let provider = ClaudeCodeProvider(connection: connection, now: { clock.now })
        let reset = Date(timeIntervalSince1970: ClaudeCodeFixtures.resetsAt)

        await #expect(throws: ProviderError.planExhausted(resetsAt: reset)) {
            try await provider.complete(request(), returning: Reply.self)
        }
        try await fake.waitUntil("o aviso do plano") { changes.count == 1 }
        clock.advance(120)
        #expect(!provider.liftGuessedPause(readAt: clock.now))
        #expect(provider.pause == ProviderPause(error: .planExhausted(resetsAt: reset), until: reset))
        #expect(connection.status?.lastError == ProviderError.planExhausted(resetsAt: reset).errorDescription)

        // Na hora de volta, quem confere a parada encerra o bloqueio, e o erro sai dos Ajustes.
        clock.advance(reset.timeIntervalSince(clock.now))
        #expect(provider.pause == nil)
        #expect(connection.status?.lastError == nil)
        try await fake.waitUntil("o aviso da volta") { changes.count == 2 }
        #expect(calls(fake) == 1)
    }

    @Test("Entrar no Claude Code: um .command de texto fixo na pasta de passagem, que se apaga e só roda o auth login")
    func loginScript() async throws {
        let fake = try await FakeClaude()
        try fake.setAuth(loggedIn: false)
        let connection = fake.connection(now: { today })
        let script = try await connection.writeLoginScript()
        #expect(script.deletingLastPathComponent().resolvingSymlinksInPath().path == fake.workspace.resolvingSymlinksInPath().path)
        #expect(script.pathExtension == "command")
        #expect(try String(contentsOf: script, encoding: .utf8) == """
            #!/bin/sh
            # Gerado pelo Órbita: entra no Claude Code. Depois, toque em Verificar de novo, em Ajustes.
            rm -f -- "$0"
            exec '\(fake.executable.path)' auth login

            """)
        let attributes = try FileManager.default.attributesOfItem(atPath: script.path)
        #expect((attributes[.posixPermissions] as? NSNumber)?.intValue == 0o700)

        // Rodado como o Terminal roda: chama o `claude` com `auth login` e some.
        _ = try await ClaudeCodeProcesses().run(ClaudeCodeInvocation(
            executable: script, arguments: [], environment: ["PATH": ClaudeCodeInvocation.path],
            workingDirectory: fake.folder, input: Data()
        ), timeout: 30)
        #expect(fake.runs.contains { $0.arguments == ["auth", "login"] })
        #expect(!FileManager.default.fileExists(atPath: script.path))

        // Um caminho com aspa continua um argumento só.
        #expect(ClaudeCodeConnection.loginScript(executable: "/Users/o'neil/bin/claude")
            .contains(#"exec '/Users/o'\''neil/bin/claude' auth login"#))
    }

    @Test("Sem o claude, o login não grava script e diz que ele não está instalado")
    func loginWithoutClaude() async throws {
        let fake = try await FakeClaude()
        let connection = fake.connection(saved: false, now: { today })
        await #expect(throws: ProviderError.claudeCodeMissing) { try await connection.writeLoginScript() }
        let leftovers = (try? FileManager.default.contentsOfDirectory(atPath: fake.workspace.path)) ?? []
        #expect(!leftovers.contains { $0.hasSuffix(".command") })
    }

    @Test("Sem caminho que rode, o login procura o claude, guarda o que achou e avisa, para o runtime gravar")
    func loginFindsTheExecutable() async throws {
        let fake = try await FakeClaude()
        try fake.setAuth(loggedIn: false)
        let connection = fake.connection(saved: false, folders: [fake.executable], now: { today })
        let changes = ChangeCount()
        connection.setOnChange { changes.add() }
        #expect(connection.path == nil)

        let script = try await connection.writeLoginScript()
        #expect(try String(contentsOf: script, encoding: .utf8).contains("exec '\(fake.executable.path)' auth login"))
        #expect(connection.path == fake.executable.path)
        #expect(connection.status?.state == .signedOut)
        try await fake.waitUntil("o aviso") { changes.count == 1 }

        // Com o caminho guardado rodando, o login não lê de novo.
        let before = fake.runs.count
        _ = try await connection.writeLoginScript()
        #expect(fake.runs.count == before)
    }

    @Test("Antes da primeira leitura, as chamadas que chegam juntas esperam uma leitura só, e quem leu avisa")
    func firstReadingIsShared() async throws {
        let fake = try await FakeClaude()
        try fake.setAuth(loggedIn: true)
        let connection = fake.connection(now: { today })
        let changes = ChangeCount()
        connection.setOnChange { changes.add() }

        try fake.hold()
        let calls = (0..<3).map { _ in Task { try await connection.readyExecutable() } }
        // A primeira leitura fica presa no `--version`; as outras chamadas chegam enquanto isso.
        try await fake.waitUntilReady(1)
        try await Task.sleep(for: .milliseconds(150))
        try fake.release()
        for call in calls { #expect(try await call.value.path == fake.executable.path) }

        #expect(fake.runs.filter { $0.arguments.first == "--version" }.count == 1)
        #expect(fake.runs.filter { $0.arguments.first == "auth" }.count == 1)
        try await fake.waitUntil("o aviso") { changes.count >= 1 }
        try await Task.sleep(for: .milliseconds(100))
        #expect(changes.count == 1)

        // Uma leitura pedida ("Verificar de novo") lê sempre, e não avisa: quem pediu já tem o resultado.
        await connection.refresh()
        #expect(fake.runs.filter { $0.arguments.first == "--version" }.count == 2)
        try await Task.sleep(for: .milliseconds(100))
        #expect(changes.count == 1)
    }
}

/// As chamadas de verdade ao `claude` falso (fora a leitura do estado).
private func calls(_ fake: FakeClaude) -> Int {
    fake.runs.filter { !["--version", "auth"].contains($0.arguments.first ?? "") }.count
}

/// Conta os avisos de mudança da conexão.
private final class ChangeCount: @unchecked Sendable {
    private let lock = NSLock()
    private var value = 0

    var count: Int { lock.withLock { value } }
    func add() { lock.withLock { value += 1 } }
}
