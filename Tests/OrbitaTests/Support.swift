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

/// O runtime de demonstração com dois desvios para os testes: segurar a resposta da prévia e
/// recusar o manifesto. Também anota a ordem do que o Salvar grava.
@MainActor
final class StagedClient: RuntimeClient {
    let base: DemoRuntimeClient
    var holdsPreview = false
    var refusesManifest = false
    var refusesTrajectories = false
    /// Segura a resposta do `setEnabled`, para o agente ficar ocupado de propósito.
    var holdsEnabled = false
    private var heldEnabled: [CheckedContinuation<Void, Never>] = []
    private(set) var writes: [String] = []
    /// Cada lista mandada com `setTrajectories` (as ligações do Sistema, o ⌘K), na ordem.
    private(set) var sentTrajectories: [[Trajectory]] = []
    private(set) var activityLoads = 0
    /// Cada manifesto mandado com `upsertManifest`, na ordem.
    private(set) var sentManifests: [AgentManifest] = []
    /// Cada `resolveApproval` mandado, na ordem: o pedido e se foi para aprovar.
    private(set) var resolved: [(id: ApprovalRequest.ID, approve: Bool)] = []
    /// Cada `setEnabled` mandado, na ordem.
    private(set) var enabled: [(agent: AgentID, isEnabled: Bool)] = []
    /// Cada `deleteAgent` mandado, na ordem.
    private(set) var deleted: [AgentID] = []
    /// Quantos pedidos chegaram ao todo, para ver que uma ação não pediu nada.
    private(set) var requests = 0
    /// Os pedidos da fonte Claude Code, na ordem: "status", "refresh 30", "connect"…
    private(set) var planRequests: [String] = []
    /// Os pedidos do acesso da Anthropic (fase 8), na ordem: "access claudeCode", "refresh", "confirm", "login".
    private(set) var accessRequests: [String] = []
    /// Segura a resposta da troca de acesso e da leitura do Claude Code, que no Helper rodam o `claude`.
    var holdsAccess = false
    private var heldAccess: [CheckedContinuation<Void, Never>] = []
    private var held: [CheckedContinuation<Void, Never>] = []
    /// A stack que o Helper detectaria na pasta: o projeto sem stack é gravado com ela.
    var detectedStack: String?

    init(_ base: DemoRuntimeClient) {
        self.base = base
    }

    var heldPreviews: Int { held.count }
    /// O `refresh` de cada pedido de prévia, na ordem: `true` é o que chama o modelo.
    private(set) var previewRefreshes: [Bool] = []

    func releaseEnabled() {
        holdsEnabled = false
        let waiting = heldEnabled
        heldEnabled = []
        waiting.forEach { $0.resume() }
    }

    func releaseAccess() {
        holdsAccess = false
        let waiting = heldAccess
        heldAccess = []
        waiting.forEach { $0.resume() }
    }

    func releasePreviews() {
        let waiting = held
        held = []
        waiting.forEach { $0.resume() }
    }

    func send(_ request: RuntimeRequest) async throws -> RuntimeResponse {
        requests += 1
        if case .previewRules(_, let refresh) = request { previewRefreshes.append(refresh) }
        if case .deleteAgent(let id) = request { deleted.append(id) }
        switch request {
        case .previewRules where holdsPreview:
            await withCheckedContinuation { held.append($0) }
        case .upsertManifest(let manifest):
            writes.append("manifesto")
            sentManifests.append(manifest)
            if refusesManifest { return .failure(message: "Manifesto recusado no teste.") }
        case .setTrajectories(let list):
            sentTrajectories.append(list)
            if refusesTrajectories { return .failure(message: "Trajetórias recusadas no teste.") }
        case .flowActivity:
            activityLoads += 1
        case .resolveApproval(let id, let approve):
            resolved.append((id, approve))
        case .setEnabled(let agent, let isEnabled):
            enabled.append((agent, isEnabled))
            if holdsEnabled { await withCheckedContinuation { heldEnabled.append($0) } }
        case .planUsageStatus:
            planRequests.append("status")
        case .planUsageRefresh(let maxAge):
            planRequests.append("refresh \(Int(maxAge))")
        case .planUsageConnect:
            planRequests.append("connect")
        case .planUsageDisconnect:
            planRequests.append("disconnect")
        case .setPlanUsagePreferences:
            planRequests.append("preferences")
        case .setAnthropicAccess(let access):
            accessRequests.append("access \(access.rawValue)")
            if holdsAccess { await withCheckedContinuation { heldAccess.append($0) } }
        case .refreshClaudeCode:
            accessRequests.append("refresh")
            if holdsAccess { await withCheckedContinuation { heldAccess.append($0) } }
        case .confirmClaudeCodeAuth:
            accessRequests.append("confirm")
        case .claudeCodeLogin:
            accessRequests.append("login")
        case .deleteProject:
            writes.append("apagar projeto")
        case .upsertProject(var project):
            writes.append("projeto")
            if let detectedStack, project.stack == nil {
                project.stack = detectedStack
                return await base.send(.upsertProject(project))
            }
        default:
            break
        }
        return await base.send(request)
    }

    func subscribe() async throws -> AsyncStream<RuntimeUpdate> {
        await base.subscribe()
    }
}

/// Helper registrado que não responde até o registro ser consertado.
@MainActor
final class RepairableClient: RuntimeClient {
    let base = DemoRuntimeClient()
    var isHealthy = false
    private(set) var repairs = 0

    func repair() {
        repairs += 1
        isHealthy = true
    }

    /// Conta o conserto sem curar: o Helper continua fora do ar.
    func repairInVain() {
        repairs += 1
    }

    func send(_ request: RuntimeRequest) async throws -> RuntimeResponse {
        guard isHealthy else { throw RuntimeClientError.unavailable }
        return await base.send(request)
    }

    func subscribe() async throws -> AsyncStream<RuntimeUpdate> {
        guard isHealthy else { throw RuntimeClientError.unavailable }
        return await base.subscribe()
    }
}
