import Foundation
import OrbitaCore

/// As chamadas pelo modelo do notebook do Kaggle. O processo é o mesmo `claude -p`, com as mesmas
/// ferramentas, permissões e sandbox; só o endereço muda: ele fala com a portaria da execução
/// (`KaggleGate`), que traduz para o Ollama. O plano, a reserva e o login do Claude Code ficam de fora.
extension ClaudeCodeProvider {
    func kaggleComplete<Output: Decodable & Sendable>(
        _ request: CompletionRequest, model: String, returning: Output.Type
    ) async throws -> Completion<Output> {
        let limit = request.timeout ?? ClaudeCodeTimeouts.call * KaggleTimeouts.factor
        var request = request
        request.model = model
        request.effort = nil
        request.images = []
        return try await throughGate(system: request.fullSystem, model: model, steps: ClaudeCodeInvocation.maxTurns, timeout: limit) { call in
            try await slots.acquire()
            defer { slots.release() }
            let invocation = try ClaudeCodeInvocation.completion(
                request, executable: call.executable, systemPromptFile: call.systemFile, workingDirectory: workspace.folder, user: user(),
                kaggle: call.route
            )
            let started = ContinuousClock.now
            let exit = try await run(invocation, timeout: limit)
            return try call.checked {
                try Self.result(of: exit).completion(
                    model: model, latencyMs: Int((ContinuousClock.now - started) / .milliseconds(1)), returning: Output.self
                ).answered(by: model)
            }
        }
    }

    func kaggleTools<Output: Decodable & Sendable>(
        _ request: ToolRunRequest, model: String, returning: Output.Type
    ) async throws -> ToolRun<Output> {
        var request = request
        request.model = model
        request.effort = nil
        request.images = []
        // A busca na web roda nos servidores da Anthropic: fora do Claude, não há.
        request.access.web = false
        let prepared = request
        return try await throughGate(system: request.system, model: model, steps: request.maxTurns, timeout: request.timeout) { call in
            try await kaggleToolSlots.acquire()
            defer { kaggleToolSlots.release() }
            let invocation = try ClaudeCodeInvocation.toolRun(
                prepared, executable: call.executable, systemPromptFile: call.systemFile, user: user(), kaggle: call.route
            )
            let started = ContinuousClock.now
            let exit = try await run(invocation, timeout: prepared.timeout, outputLimit: Self.toolOutputLimit)
            return try call.checked {
                let stream = try Self.toolStream(of: exit)
                if stream.result.subtype == "error_max_turns" {
                    throw ProviderError.invalidOutput("o modelo do Kaggle usou os \(prepared.maxTurns) passos sem terminar")
                }
                let completion = try stream.result.completion(
                    model: model, latencyMs: Int((ContinuousClock.now - started) / .milliseconds(1)), returning: Output.self
                )
                return ToolRun(completion: completion.answered(by: model), uses: stream.uses, turns: stream.turns)
            }
        }
    }

    /// O que uma execução pelo Kaggle tem pronto.
    private struct GatedCall: Sendable {
        let executable: URL
        let systemFile: URL
        let route: KaggleRoute
        let gate: KaggleGate

        /// O resultado do `claude`, se a portaria não falhou: o motivo dela é o que vale, porque o
        /// `claude` só sabe que a chamada foi recusada. Um erro que ele deu por conta própria fala da
        /// portaria, e nunca do plano nem do login.
        func checked<Value>(_ body: () throws -> Value) throws -> Value {
            switch gate.failure {
            case .unavailable(let reason): throw ProviderError.kaggleUnavailable(reason)
            case .truncated: throw ProviderError.truncated
            case .invalid(let detail): throw ProviderError.invalidOutput("no Kaggle, \(detail)")
            case nil: break
            }
            do {
                return try body()
            } catch ProviderError.planExhausted, ProviderError.claudeCodeLoginExpired, ProviderError.claudeCodeSignedOut,
                    ProviderError.modelNotInPlan, ProviderError.http, ProviderError.network {
                throw ProviderError.kaggleUnavailable("o Claude Code não usou a portaria do Kaggle neste Mac")
            }
        }
    }

    private func throughGate<Value: Sendable>(
        system: String, model: String, steps: Int, timeout: TimeInterval, _ body: (GatedCall) async throws -> Value
    ) async throws -> Value {
        guard let kaggle else { throw ProviderError.kaggleUnavailable("esta cópia do Órbita não tem o Kaggle") }
        let executable = try await installed()
        guard FileManager.default.isExecutableFile(atPath: executable.path) else { throw ProviderError.claudeCodeMissing }
        let systemFile: URL
        do {
            systemFile = try workspace.writeSystemPrompt(system)
        } catch {
            throw ProviderError.claudeCodeFailed("a pasta do Claude Code não aceitou o arquivo do pedido")
        }
        defer { workspace.remove(systemFile) }
        let gate: KaggleGate
        do {
            gate = try await KaggleGate.open(KaggleDialogue(model: model, system: system, maxSteps: steps), connection: kaggle)
        } catch {
            throw ProviderError.kaggleUnavailable("a portaria deste Mac não abriu")
        }
        defer { gate.close() }
        do {
            return try await body(GatedCall(
                executable: executable, systemFile: systemFile,
                route: KaggleRoute(address: gate.address, ticket: gate.ticket, timeout: timeout), gate: gate
            ))
        } catch ProviderError.claudeCodeTimeout(let seconds) {
            throw ProviderError.kaggleUnavailable("o modelo não terminou em \(max(1, seconds / 60)) min")
        }
    }
}

private extension Completion {
    /// O modelo como o consumo e o registro do turno o guardam.
    func answered(by model: String) -> Completion {
        Completion(
            output: output, model: KaggleStatus.modelID(model), inputTokens: inputTokens, outputTokens: outputTokens, latencyMs: latencyMs,
            cacheReadTokens: cacheReadTokens, cacheWriteTokens: cacheWriteTokens
        )
    }
}
