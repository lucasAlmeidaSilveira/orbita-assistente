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

/// Uma hora antes da volta do plano das fixtures (`ClaudeCodeFixtures.resetsAt`).
private let beforeReturn = Date(timeIntervalSince1970: ClaudeCodeFixtures.resetsAt - 3600)
private let planReturn = Date(timeIntervalSince1970: ClaudeCodeFixtures.resetsAt)

/// Relógio que o teste adianta à mão.
private final class Hands: @unchecked Sendable {
    private let lock = NSLock()
    private var current: Date

    init(_ start: Date) { current = start }

    var now: Date { lock.withLock { current } }
    func set(_ date: Date) { lock.withLock { current = date } }
}

/// As chamadas de verdade ao `claude` falso (fora a leitura do estado).
private func calls(_ fake: FakeClaude) -> [FakeClaude.Run] {
    fake.runs.filter { !["--version", "auth"].contains($0.arguments.first ?? "") }
}

/// O `auth status --json` do `claude` com o perfil do `ant`: outro método, sem plano.
private let profileAuth = #"{"apiProvider":"firstParty","authMethod":"oauth_token","loggedIn":true,"subscriptionType":null}"#

private let loginRefused = "o login do perfil do ant venceu ou foi recusado (rode ant auth login)"
private let noCredit = "a organização do Console está sem crédito"

@Suite("Acesso pelo Claude Code · a reserva pelo login do ant")
struct ClaudeCodeReserveTests {
    private static let user = ClaudeCodeUser(home: "/Users/teste", name: "teste", temporaryDirectory: "/var/folders/xy/T/")

    // MARK: Ambiente

    @Test("A reserva põe no ambiente só o nome do perfil, a pasta do ant e duas repetições; sem ela, ou com um nome inválido, nada muda")
    func environment() throws {
        let plain = ClaudeCodeInvocation.environment(maxOutputTokens: 4_000, user: Self.user)
        let reserved = ClaudeCodeInvocation.environment(maxOutputTokens: 4_000, user: Self.user, reserveProfile: "default")
        #expect(reserved == plain.merging([
            "ANTHROPIC_PROFILE": "default", "ANTHROPIC_CONFIG_DIR": "/Users/teste/.config/anthropic", "CLAUDE_CODE_MAX_RETRIES": "2",
        ]) { $1 })
        #expect(!reserved.keys.contains("ANTHROPIC_API_KEY") && !reserved.keys.contains("ANTHROPIC_AUTH_TOKEN"))
        for invalid in ["", "a b", "x;rm -rf", "perfil/../../", "ação", String(repeating: "a", count: 65)] {
            #expect(ClaudeCodeInvocation.environment(maxOutputTokens: 4_000, user: Self.user, reserveProfile: invalid) == plain, "\(invalid)")
        }

        let file = URL(fileURLWithPath: "/tmp/sistema.md")
        let call = try ClaudeCodeInvocation.completion(
            request(), executable: URL(fileURLWithPath: "/bin/claude"), systemPromptFile: file,
            workingDirectory: URL(fileURLWithPath: "/tmp"), user: Self.user, reserveProfile: "trabalho"
        )
        #expect(call.environment["ANTHROPIC_PROFILE"] == "trabalho")
        // O nome vai só no ambiente: os argumentos são os mesmos da chamada pelo plano.
        let planCall = try ClaudeCodeInvocation.completion(
            request(), executable: URL(fileURLWithPath: "/bin/claude"), systemPromptFile: file,
            workingDirectory: URL(fileURLWithPath: "/tmp"), user: Self.user
        )
        #expect(call.arguments == planCall.arguments)

        let folder = URL(fileURLWithPath: "/tmp/execucao")
        let tools = ToolRunRequest(model: "claude-haiku-5-5", system: "", user: "oi", schema: schema, workingDirectory: folder, access: ToolRunAccess(), timeout: 60)
        let run = try ClaudeCodeInvocation.toolRun(tools, executable: URL(fileURLWithPath: "/bin/claude"), systemPromptFile: file, user: Self.user, reserveProfile: "default")
        #expect(run.environment["ANTHROPIC_PROFILE"] == "default")
        #expect(run.environment["CLAUDE_CODE_MAX_RETRIES"] == "2")
    }

    @Test("O turno que roda comandos acha o login do ant: o XDG_CONFIG_HOME dos pacotes não muda a pasta onde o claude o procura")
    func commandsKeepReserveLogin() throws {
        var access = ToolRunAccess()
        access.commands = true
        access.writeFolders = ["/Users/teste/Dev/site"]
        access.packageCache = "/Users/teste/Library/Caches/pacotes"
        let tools = ToolRunRequest(
            model: "claude-haiku-5-5", system: "", user: "oi", schema: schema,
            workingDirectory: URL(fileURLWithPath: "/tmp/execucao"), access: access, timeout: 60
        )
        func environment(_ profile: String?) throws -> [String: String] {
            try ClaudeCodeInvocation.toolRun(
                tools, executable: URL(fileURLWithPath: "/bin/claude"), systemPromptFile: URL(fileURLWithPath: "/tmp/sistema.md"),
                user: Self.user, reserveProfile: profile
            ).environment
        }
        let reserved = try environment("default")
        #expect(reserved["XDG_CONFIG_HOME"] == "/Users/teste/Library/Caches/pacotes/config")
        #expect(reserved["ANTHROPIC_PROFILE"] == "default")
        #expect(reserved["ANTHROPIC_CONFIG_DIR"] == "/Users/teste/.config/anthropic")
        #expect(try environment(nil)["ANTHROPIC_CONFIG_DIR"] == nil)
    }

    @Test("O nome do perfil aceita letras sem acento, números, “_”, “.” e “-”, até 64")
    func profileNames() {
        for valid in ["default", "trabalho_2", "conta.pessoal", "a-b", String(repeating: "a", count: 64)] {
            #expect(ClaudeCodeReserve.isValidProfile(valid), "\(valid)")
        }
        for invalid in ["", " default", "a b", "ação", "x;y", "x/y", "$HOME", String(repeating: "a", count: 65)] {
            #expect(!ClaudeCodeReserve.isValidProfile(invalid), "\(invalid)")
        }
    }

    // MARK: Leitura do resultado

    @Test("Pela reserva, o login recusado, a falta de crédito e o plano esgotado dizem que ela não serve; o 429 é da organização, não do plano")
    func reserveFailures() throws {
        func result(_ data: Data) throws -> ClaudeCodeResult { try ClaudeCodeResult(stdout: data) }
        // Os textos e códigos que o `claude` 2.1.341 deu com a API respondendo cada caso.
        let invalid = try result(ClaudeCodeFixtures.failure(
            apiError: nil, status: 401, type: "authentication_error", text: "Invalid API key · Fix external API key"
        ))
        #expect(invalid.failure(model: "m", viaReserve: true) == .reserveRefused(loginRefused))
        #expect(invalid.failure(model: "m") == .claudeCodeLoginExpired)

        // O token do perfil venceu e o `ant` não deixou renovar (texto da 2.1.351): vem sem código.
        let expired = try result(ClaudeCodeFixtures.failure(
            apiError: nil, text: "Anthropic profile login expired · Re-authenticate your Anthropic profile · API Error: User OAuth refresh failed (HTTP 400)"
        ))
        #expect(expired.failure(model: "m", viaReserve: true) == .reserveRefused(loginRefused))

        let credit = try result(ClaudeCodeFixtures.failure(
            apiError: nil, status: 400, type: "invalid_request_error", text: "Credit balance is too low"
        ))
        #expect(credit.failure(model: "m", viaReserve: true) == .reserveRefused(noCredit))

        let forbidden = try result(ClaudeCodeFixtures.failure(
            apiError: nil, status: 403, type: "permission_error",
            text: "Failed to authenticate. API Error: 403 Your API key does not have permission to use the specified resource."
        ))
        guard case .reserveRefused(let reason)? = forbidden.failure(model: "m", viaReserve: true) else {
            Issue.record("o 403 pela reserva não parou a reserva")
            return
        }
        #expect(reason.hasPrefix("a organização do Console recusou o pedido"))

        let rate = try result(ClaudeCodeFixtures.failure(
            apiError: nil, status: 429, type: "rate_limit_error",
            text: "API Error: Request rejected (429) · This request would exceed the rate limit for your organization"
        ))
        #expect(rate.failure(model: "m", viaReserve: true)
            == .http(status: 429, type: "rate_limit_error", message: "API Error: Request rejected (429) · This request would exceed the rate limit for your organization"))
        #expect(rate.failure(model: "m") == .planExhausted(resetsAt: nil))

        // Sem achar o perfil, o `claude` cai no login do plano, que está esgotado.
        let fellBack = try result(ClaudeCodeFixtures.failure(
            apiError: "usage_limit_reached", status: 429, text: "You've hit your limit", resetsAt: ClaudeCodeFixtures.resetsAt
        ))
        guard case .reserveRefused(let fellBackReason)? = fellBack.failure(model: "m", viaReserve: true) else {
            Issue.record("o plano esgotado pela reserva não parou a reserva")
            return
        }
        #expect(fellBackReason.contains("caiu no plano esgotado"))

        let model = try result(Data(ClaudeCodeFixtures.modelNotFound.utf8))
        guard case .http(404, _, _)? = model.failure(model: "claude-modelo-inexistente-9", viaReserve: true) else {
            Issue.record("o modelo fora da organização não virou erro da chamada")
            return
        }
    }

    @Test("A leitura do perfil só vale com outro método: com claude.ai o claude caiu no login do plano")
    func reserveLogin() {
        #expect(ClaudeCodeProbe.reserveLoggedIn(from: Data(profileAuth.utf8)) == true)
        #expect(ClaudeCodeProbe.reserveLoggedIn(from: Data(#"{"loggedIn":true,"authMethod":"claude.ai","subscriptionType":"max"}"#.utf8)) == false)
        #expect(ClaudeCodeProbe.reserveLoggedIn(from: Data(#"{"loggedIn":false,"authMethod":"none"}"#.utf8)) == false)
        #expect(ClaudeCodeProbe.reserveLoggedIn(from: Data("não é json".utf8)) == nil)
    }

    // MARK: O caminho das chamadas

    /// O `claude` falso no plano esgotado, com a reserva respondendo `reserve`.
    private func setUp(reserve: String) async throws -> (FakeClaude, ClaudeCodeConnection, ClaudeCodeProvider, Hands) {
        let exhausted = try ClaudeCodeFixtures.failure(
            apiError: "usage_limit_reached", status: 429, text: "You've hit your limit", resetsAt: ClaudeCodeFixtures.resetsAt
        )
        let fake = try await FakeClaude(response: String(decoding: exhausted, as: UTF8.self))
        try fake.setAuth(loggedIn: true)
        try fake.set("reserve-auth-status", profileAuth)
        try fake.set("reserve-response", reserve)
        let hands = Hands(beforeReturn)
        let connection = fake.connection(now: { hands.now })
        connection.configureReserve(profile: "default")
        await connection.refresh()
        let provider = ClaudeCodeProvider(connection: connection, now: { hands.now })
        return (fake, connection, provider, hands)
    }

    @Test("Critério de aceite: o plano acaba numa chamada, ela sai de novo pelo perfil do ant, as seguintes vão direto por ele e, na volta do plano, tudo volta para ele")
    func planRunsOutAndReserveTakesOver() async throws {
        let (fake, connection, provider, hands) = try await setUp(reserve: ClaudeCodeFixtures.success)
        #expect(connection.status?.reserve?.isLoggedIn == true)

        let billed = BilledUsage()
        let reply = try await BilledUsage.$current.withValue(billed) {
            try await provider.complete(request(), returning: Reply.self)
        }
        #expect(reply.output.resposta == "ok")
        #expect(billed.isReserve)
        let first = calls(fake)
        #expect(first.count == 2)
        #expect(first.filter { $0.environment["ANTHROPIC_PROFILE"] == "default" }.count == 1)
        #expect(first.filter { $0.environment["ANTHROPIC_PROFILE"] == nil }.count == 1)

        // A reserva serve: nada fica parado, e os Ajustes mostram o plano esgotado e a reserva em uso.
        #expect(provider.pause == nil)
        let status = try #require(connection.status)
        #expect(status.lastError == ProviderError.planExhaustedText(resetsAt: planReturn))
        #expect(status.reserve?.inUseUntil == planReturn)
        #expect(status.reserve?.planReturnsAt == planReturn)
        #expect(status.reserve?.isInUse(now: beforeReturn) == true)

        // A próxima vai direto pelo perfil, sem passar pelo plano.
        _ = try await provider.complete(request(), returning: Reply.self)
        let second = calls(fake)
        #expect(second.count == 3)
        #expect(second.filter { $0.environment["ANTHROPIC_PROFILE"] == "default" }.count == 2)

        // O plano voltou: a reserva sai de uso, o erro do plano sai dos Ajustes, e a chamada vai pelo plano.
        hands.set(planReturn.addingTimeInterval(1))
        try fake.set("response", ClaudeCodeFixtures.success)
        _ = try await provider.complete(request(), returning: Reply.self)
        let third = calls(fake)
        #expect(third.count == 4)
        #expect(third.filter { $0.environment["ANTHROPIC_PROFILE"] == nil }.count == 2)
        #expect(connection.status?.reserve?.inUseUntil == nil)
        #expect(connection.status?.lastError == nil)
    }

    @Test("Critério de aceite: sem crédito no Console, a reserva para até o plano voltar, a chamada dá o erro do plano e as seguintes nem sobem processo; ler de novo tenta outra vez")
    func refusedReserveWaitsForPlan() async throws {
        let credit = try ClaudeCodeFixtures.failure(apiError: nil, status: 400, type: "invalid_request_error", text: "Credit balance is too low")
        let (fake, connection, provider, _) = try await setUp(reserve: String(decoding: credit, as: UTF8.self))

        await #expect(throws: ProviderError.planExhausted(resetsAt: planReturn)) {
            try await provider.complete(request(), returning: Reply.self)
        }
        #expect(calls(fake).count == 2)
        #expect(connection.status?.reserve?.refusal == noCredit)
        #expect(connection.status?.reserve?.isInUse(now: beforeReturn) == false)
        #expect(provider.pause == ProviderPause(error: .planExhausted(resetsAt: planReturn), until: planReturn))

        await #expect(throws: ProviderError.planExhausted(resetsAt: planReturn)) {
            try await provider.complete(request(), returning: Reply.self)
        }
        #expect(calls(fake).count == 2)

        // Verificar de novo (depois de pôr crédito) tira a recusa: a reserva volta a servir.
        try fake.set("reserve-response", ClaudeCodeFixtures.success)
        await connection.refresh()
        #expect(connection.status?.reserve?.refusal == nil)
        #expect(provider.pause == nil)
        _ = try await provider.complete(request(), returning: Reply.self)
        #expect(calls(fake).count == 3)
    }

    @Test("O login do perfil recusado pela reserva não mexe no login do Claude Code")
    func refusedProfileKeepsPlanLogin() async throws {
        let refused = try ClaudeCodeFixtures.failure(apiError: nil, status: 401, type: "authentication_error", text: "Invalid API key · Fix external API key")
        // O `claude` falso fica vivo até o fim: ao sair, ele apaga a pasta com o executável.
        let (fake, connection, provider, _) = try await setUp(reserve: String(decoding: refused, as: UTF8.self))
        defer { withExtendedLifetime(fake) {} }

        await #expect(throws: ProviderError.planExhausted(resetsAt: planReturn)) {
            try await provider.complete(request(), returning: Reply.self)
        }
        let status = try #require(connection.status)
        #expect(status.state == .connected)
        #expect(status.reserve?.refusal == loginRefused)
    }

    @Test("Sem reserva, o plano esgotado para tudo como antes, e desligar a reserva faz o mesmo")
    func withoutReserve() async throws {
        let (fake, connection, provider, _) = try await setUp(reserve: ClaudeCodeFixtures.success)
        connection.configureReserve(profile: nil)
        await #expect(throws: ProviderError.planExhausted(resetsAt: planReturn)) {
            try await provider.complete(request(), returning: Reply.self)
        }
        #expect(calls(fake).count == 1)
        #expect(calls(fake).allSatisfy { $0.environment["ANTHROPIC_PROFILE"] == nil })
        #expect(provider.pause != nil)
        #expect(connection.status?.reserve == nil)
    }

    @Test("Com a reserva ligada, a leitura do estado também lê o perfil, e um perfil sem login aparece como tal")
    func readsReserveLogin() async throws {
        let fake = try await FakeClaude()
        try fake.setAuth(loggedIn: true)
        let connection = fake.connection()
        connection.configureReserve(profile: "trabalho")
        // Sem o login do perfil, o `claude` cai no do plano: o `auth status` diz claude.ai.
        await connection.refresh()
        #expect(connection.status?.reserve == ClaudeCodeReserve(profile: "trabalho", isLoggedIn: false))
        let reads = fake.runs.filter { $0.arguments.first == "auth" }
        #expect(reads.contains { $0.environment["ANTHROPIC_PROFILE"] == "trabalho" })
        #expect(reads.contains { $0.environment["ANTHROPIC_PROFILE"] == nil })

        try fake.set("reserve-auth-status", profileAuth)
        await connection.refresh()
        #expect(connection.status?.reserve?.isLoggedIn == true)
    }
}
