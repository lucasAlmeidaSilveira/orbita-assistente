import Foundation
import Testing
import OrbitaCore
@testable import Orbita

let proxima = AgentID("proxima")
let kepler = AgentID("kepler")

/// Espera uma condição ficar verdadeira, com limite de tempo.
@MainActor
func eventually(timeout: Duration = .seconds(5), _ condition: () -> Bool) async {
    let deadline = ContinuousClock.now + timeout
    while !condition(), ContinuousClock.now < deadline {
        try? await Task.sleep(for: .milliseconds(5))
    }
    if !condition() { Issue.record("a condição não ficou verdadeira em \(timeout)") }
}

/// Cliente que sempre falha, para ver o que as telas mostram sem Helper.
struct DeadRuntimeClient: RuntimeClient {
    func send(_ request: RuntimeRequest) async throws -> RuntimeResponse { throw RuntimeClientError.unavailable }
    func subscribe() async throws -> AsyncStream<RuntimeUpdate> { throw RuntimeClientError.unavailable }
}
