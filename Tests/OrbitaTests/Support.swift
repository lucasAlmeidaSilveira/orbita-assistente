import Foundation
import OrbitaRuntime
import OrbitaStore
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

/// Um Helper de verdade num listener anônimo, com uma órbita: a empresa dada pelo banco.
@MainActor
struct HelperFixture {
    let hub: OrbitHub
    let server: RuntimeXPCServer
    private let folder: URL

    init(database: OrbitaDatabase, provider: any LLMProvider = ScriptedProvider("{}")) async throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("orbita-app-\(UUID().uuidString)")
        hub = OrbitHub(
            origin: database, folder: folder, secrets: InMemorySecretStore(), trash: { try FileManager.default.removeItem(at: $0) }
        ) { seat in
            Company(database: seat.database, provider: provider, secrets: seat.secrets, share: seat.share)
        }
        try await hub.start()
        server = RuntimeXPCServer(port: hub, listener: .anonymous())
        server.resume()
    }

    var client: XPCHelperClient { XPCHelperClient(target: .endpoint(server.endpoint)) }

    func stop() async {
        server.invalidate()
        await hub.stop()
        try? FileManager.default.removeItem(at: folder)
    }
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
