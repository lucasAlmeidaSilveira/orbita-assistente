import Foundation
import OrbitaCore

/// A porta da interface para a empresa no Helper (`docs/ARCHITECTURE.md`). Views e modelos de tela
/// nunca falam com banco, provedor ou sidecar: pedem por aqui.
protocol CompanyClient: Sendable {
    func send(_ request: CompanyRequest) async throws -> CompanyResponse
    /// Passa a receber os avisos do Helper. A sequência termina quando a conexão cai.
    func subscribe() async throws -> AsyncStream<CompanyUpdate>
}

/// Cliente XPC da empresa: os tipos dela por cima do `XPCTransport`.
final class XPCCompanyClient: CompanyClient, @unchecked Sendable {
    private let transport: XPCTransport

    init(target: XPCTransport.Target = .machService(OrbitaXPC.machServiceName), timeout: Duration = .seconds(10)) {
        transport = XPCTransport(target: target, timeout: timeout)
    }

    func send(_ request: CompanyRequest) async throws -> CompanyResponse {
        let reply = try await transport.send(try OrbitaJSON.encode(request), patience: Self.patience(for: request))
        do {
            return try OrbitaJSON.decode(CompanyResponse.self, from: reply)
        } catch {
            throw HelperClientError.badReply
        }
    }

    /// Os poucos pedidos que esperam a rede ou o `claude` dentro do próprio pedido. As respostas
    /// dos agentes e do Lume não esperam aqui: chegam por aviso.
    static func patience(for request: CompanyRequest) -> Duration? {
        switch request {
        case .planUsageRefresh: .seconds(PlanUsageTimeouts.read + 10)
        case .refreshClaudeCode, .claudeCodeLogin, .setClaudeCodeReserve: .seconds(ClaudeCodeTimeouts.read + 10)
        // O CLI do skills.sh roda dentro do pedido: baixa o pacote e fala com a rede.
        case .searchSkills, .removeSkill: .seconds(SkillsTimeouts.search + 10)
        case .installSkill, .updateSkill: .seconds(SkillsTimeouts.install + 10)
        // O gh fala com o GitHub dentro do pedido: a revisão lê três coisas ao mesmo tempo; o merge
        // faz, lê o estado e apaga a branch, um depois do outro.
        case .pullRequestReview: .seconds(PullRequestTimeouts.command + 10)
        case .mergePullRequest: .seconds(PullRequestTimeouts.command * 3 + 10)
        // Entrar num conector e ler as ferramentas fala com o servidor dele; renovar o login, que não
        // se interrompe, pode passar um pouco do prazo.
        case .saveConnector, .connectConnector, .refreshConnector: .seconds(ConnectorLimits.setupTimeout + 30)
        default: nil
        }
    }

    func subscribe() async throws -> AsyncStream<CompanyUpdate> {
        XPCTransport.decoded(try await transport.subscribe())
    }

    func disconnect() {
        transport.disconnect()
    }
}
