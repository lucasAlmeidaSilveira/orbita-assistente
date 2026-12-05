import Foundation
import Testing
import OrbitaCore
import OrbitaProviders
@testable import Orbita

/// Espera uma condição ficar verdadeira, com limite de tempo.
@MainActor
func eventually(timeout: Duration = .seconds(5), _ condition: () -> Bool) async {
    let deadline = ContinuousClock.now + timeout
    while !condition(), ContinuousClock.now < deadline {
        try? await Task.sleep(for: .milliseconds(5))
    }
    if !condition() { Issue.record("a condição não ficou verdadeira em \(timeout)") }
}

/// Um provedor que devolve sempre a mesma saída, para o caminho inteiro pelo XPC.
struct ScriptedProvider: LLMProvider {
    let id = ProviderID.anthropic
    let reply: String

    init(_ reply: String) { self.reply = reply }

    func complete<Output: Decodable & Sendable>(_ request: CompletionRequest, returning: Output.Type) async throws -> Completion<Output> {
        Completion(output: try OrbitaJSON.decode(Output.self, from: reply), model: request.model, inputTokens: 10, outputTokens: 5, latencyMs: 1)
    }
}
