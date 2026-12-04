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

private let resetsAt = Date(timeIntervalSince1970: ClaudeCodeFixtures.resetsAt)

private func text(_ data: Data) -> String {
    String(decoding: data, as: UTF8.self)
}

/// O plano esgotado no adaptador (fase 8, etapa 4), com o relógio na mão do teste.
@Suite("Acesso pelo Claude Code · plano esgotado")
struct ClaudeCodePlanTests {
    @Test("Critério de aceite: com o plano esgotado, nenhuma chamada sai antes da hora de volta, e a primeira depois dela sai")
    func blocksUntilReturn() async throws {
        let clock = TestClock(resetsAt.addingTimeInterval(-2 * 3600))
        let limit = try ClaudeCodeFixtures.failure(
            apiError: "usage_limit_reached", text: "You've hit your limit · resets 3pm", resetsAt: ClaudeCodeFixtures.resetsAt
        )
        let fake = try await FakeClaude(response: text(limit), exitCode: 1)
        let provider = fake.provider(now: { clock.now })
        #expect(provider.pause == nil)

        await #expect(throws: ProviderError.planExhausted(resetsAt: resetsAt)) {
            try await provider.complete(request(), returning: Reply.self)
        }
        #expect(provider.pause == ProviderPause(error: .planExhausted(resetsAt: resetsAt), until: resetsAt))

        // O plano voltaria, mas a hora ainda não chegou: nada sai.
        try fake.set("response", ClaudeCodeFixtures.success)
        try fake.set("exit-code", nil)
        clock.advance(2 * 3600 - 1)
        await #expect(throws: ProviderError.planExhausted(resetsAt: resetsAt)) {
            try await provider.complete(request(), returning: Reply.self)
        }
        #expect(fake.spawnedPIDs.count == 1)

        // Na hora, a primeira chamada sai.
        clock.advance(1)
        #expect(provider.pause == nil)
        #expect(try await provider.complete(request(), returning: Reply.self).output.resposta == "ok")
        #expect(fake.spawnedPIDs.count == 2)
    }

    @Test("Sem a hora de volta (um 429 sem o tipo do limite), o bloqueio dura 15 minutos")
    func unknownReturnBlocksFifteenMinutes() async throws {
        let start = resetsAt
        let clock = TestClock(start)
        let limit = try ClaudeCodeFixtures.failure(apiError: nil, status: 429, type: "rate_limit_error", text: "API Error: 429")
        let fake = try await FakeClaude(response: text(limit), exitCode: 1)
        let provider = fake.provider(now: { clock.now })

        await #expect(throws: ProviderError.planExhausted(resetsAt: nil)) {
            try await provider.complete(request(), returning: Reply.self)
        }
        #expect(provider.pause == ProviderPause(error: .planExhausted(resetsAt: nil), until: start.addingTimeInterval(15 * 60)))
        try fake.set("response", ClaudeCodeFixtures.success)
        try fake.set("exit-code", nil)
        clock.advance(15 * 60 - 1)
        await #expect(throws: ProviderError.planExhausted(resetsAt: nil)) {
            try await provider.complete(request(), returning: Reply.self)
        }
        clock.advance(1)
        #expect(try await provider.complete(request(), returning: Reply.self).output.resposta == "ok")
        #expect(fake.spawnedPIDs.count == 2)
    }

    @Test("Uma hora de volta que já passou vale como sem hora: 15 minutos, e o texto sem a hora")
    func staleReturnTime() async throws {
        let clock = TestClock(resetsAt.addingTimeInterval(60))
        let stale = try ClaudeCodeFixtures.failure(
            apiError: "usage_limit_reached", text: "You've hit your limit", resetsAt: ClaudeCodeFixtures.resetsAt
        )
        let fake = try await FakeClaude(response: text(stale), exitCode: 1)
        let provider = fake.provider(now: { clock.now })
        await #expect(throws: ProviderError.planExhausted(resetsAt: nil)) {
            try await provider.complete(request(), returning: Reply.self)
        }
        #expect(provider.pause == ProviderPause(error: .planExhausted(resetsAt: nil), until: clock.now.addingTimeInterval(15 * 60)))
    }

    @Test("Quem esperava na fila quando o plano acabou não sobe processo")
    func waitingCallsAreBlocked() async throws {
        let clock = TestClock(resetsAt.addingTimeInterval(-3600))
        let fake = try await FakeClaude()
        try fake.hold()
        let provider = fake.provider(now: { clock.now })
        let first = Task { try await provider.complete(request(), returning: Reply.self) }
        let second = Task { try await provider.complete(request(), returning: Reply.self) }
        try await fake.waitUntilReady(2)
        let third = Task { try await provider.complete(request(), returning: Reply.self) }
        try await fake.waitUntil("a terceira na fila") { provider.slots.waitingCount == 1 }

        let limit = try ClaudeCodeFixtures.failure(
            apiError: "usage_limit_reached", text: "You've hit your limit", resetsAt: ClaudeCodeFixtures.resetsAt
        )
        try fake.set("response", text(limit))
        try fake.set("exit-code", "1")
        try fake.release()
        for task in [first, second, third] {
            await #expect(throws: ProviderError.planExhausted(resetsAt: resetsAt)) { try await task.value }
        }
        #expect(fake.spawnedPIDs.count == 2)
    }
}
