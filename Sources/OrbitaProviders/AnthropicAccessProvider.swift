import Foundation
import OrbitaCore

/// O provedor `.anthropic` do Helper (fase 8): cada chamada sai pela chave de API ou pelo Claude Code
/// do Mac, conforme a escolha de agora (`setAccess`). Nenhum outro código sabe qual respondeu, e os
/// manifestos não mudam. A escolha vale por chamada: a que já começou termina no acesso em que
/// começou.
public final class AnthropicAccessProvider: LLMProvider, @unchecked Sendable {
    public let id = ProviderID.anthropic
    /// O estado do Claude Code, que o runtime lê, mostra e grava.
    public let connection: any ClaudeCodeAccessing
    private let apiKey: any LLMProvider
    private let claudeCode: any LLMProvider
    private let lock = NSLock()
    private var choice: AnthropicAccess

    public init(
        apiKey: any LLMProvider, claudeCode: any LLMProvider, connection: any ClaudeCodeAccessing,
        access: AnthropicAccess = .standard
    ) {
        self.apiKey = apiKey
        self.claudeCode = claudeCode
        self.connection = connection
        choice = access
    }

    /// Por onde as chamadas saem agora.
    public var access: AnthropicAccess {
        lock.withLock { choice }
    }

    /// Vale na próxima chamada.
    public func setAccess(_ access: AnthropicAccess) {
        lock.withLock { choice = access }
    }

    private var active: any LLMProvider {
        access == .apiKey ? apiKey : claudeCode
    }

    public func complete<Output: Decodable & Sendable>(
        _ request: CompletionRequest,
        returning: Output.Type
    ) async throws -> Completion<Output> {
        try await active.complete(request, returning: returning)
    }

    public func stream(_ request: CompletionRequest) -> AsyncThrowingStream<String, any Error> {
        active.stream(request)
    }

    /// Pela chave, a busca da API; pelo Claude Code não há, e a busca de nomes cai na lista de partida.
    public func searchWeb(_ request: WebSearchRequest) async throws -> WebSearchResult {
        try await active.searchWeb(request)
    }

    /// A parada do acesso de agora: o plano esgotado do Claude Code não segura as chamadas pela chave.
    public var pause: ProviderPause? {
        active.pause
    }

    public func shutdown() async {
        await claudeCode.shutdown()
        await apiKey.shutdown()
    }

    /// O planeta com ferramentas roda sempre pelo Claude Code, qualquer que seja o acesso escolhido:
    /// o resto do app pode seguir na chave.
    public var toolRunner: any LLMProvider { claudeCode }

    public func runTools<Output: Decodable & Sendable>(
        _ request: ToolRunRequest, returning: Output.Type
    ) async throws -> ToolRun<Output> {
        try await claudeCode.runTools(request, returning: returning)
    }
}
