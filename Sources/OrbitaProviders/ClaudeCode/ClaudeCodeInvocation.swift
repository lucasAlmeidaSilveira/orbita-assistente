import Foundation
import OrbitaCore

/// Tudo o que um processo `claude` recebe (fase 8): o executável, os argumentos, o ambiente, a pasta
/// de trabalho e a entrada padrão. Montado num lugar só, e é aqui que os testes conferem o que nunca
/// pode faltar nem aparecer (`CONTRACTS.md`, seção 7, "Acesso pelo Claude Code").
struct ClaudeCodeInvocation: Sendable, Equatable {
    var executable: URL
    var arguments: [String]
    var environment: [String: String]
    var workingDirectory: URL
    /// O pedido. Vai só pela entrada padrão, nunca nos argumentos: eles aparecem no `ps` para
    /// qualquer processo do usuário e têm limite de tamanho.
    var input: Data
}

extension ClaudeCodeInvocation {
    /// A resposta e até duas correções. O Claude Code não prende a geração ao schema, como a API
    /// faz: ele confere a chamada da ferramenta `StructuredOutput` depois e, se ela não bate,
    /// devolve o erro ao modelo, que responde de novo numa rodada nova. Com uma rodada só, um campo
    /// errado no schema grande da conversa do Lume já virava `error_max_turns`.
    static let maxTurns = 3
    /// Só as pastas do sistema: o `claude` roda pelo caminho absoluto, e o que ele chama (o
    /// `security`, para ler o próprio login) está nelas.
    static let path = "/usr/bin:/bin:/usr/sbin:/sbin"
    static let language = "pt_BR.UTF-8"

    /// Uma chamada de modelo com saída estruturada. O SYSTEM inteiro (`fullSystem`) vai no arquivo
    /// `systemPromptFile`, que quem roda o processo grava e apaga. `cachesSystem` não entra: o
    /// Claude Code grava no cache sozinho.
    static func completion(
        _ request: CompletionRequest, executable: URL, systemPromptFile: URL, workingDirectory: URL,
        user: ClaudeCodeUser = .current
    ) throws -> ClaudeCodeInvocation {
        guard let schema = request.schema,
              (try? JSONSerialization.jsonObject(with: Data(schema.utf8))) is [String: Any]
        else {
            throw ProviderError.invalidOutput("o pedido não tem um JSON Schema válido")
        }
        var arguments = [
            "-p",
            "--output-format", "json",
            "--json-schema", schema,
            "--model", request.model,
        ]
        if let effort = request.effort {
            arguments += ["--effort", effort.rawValue]
        }
        arguments += [
            "--system-prompt-file", systemPromptFile.path,
            // Nenhuma ferramenta: o texto das mensagens não é confiável, e uma mensagem que tente
            // mandar o modelo agir não tem com o que agir.
            "--tools", "",
            "--strict-mcp-config",
            "--disallowedTools", "mcp__*",
            "--disable-slash-commands",
            // Sem o CLAUDE.md, os hooks, as skills e os plugins do usuário (etapa 0).
            "--safe-mode",
            "--no-session-persistence",
            "--permission-mode", "dontAsk",
            "--max-turns", String(maxTurns),
        ]
        return ClaudeCodeInvocation(
            executable: executable,
            arguments: arguments,
            environment: environment(maxOutputTokens: request.maxTokens, user: user),
            workingDirectory: workingDirectory,
            input: Data(request.user.utf8)
        )
    }

    /// O ambiente, montado do zero: do Helper só vêm a pasta pessoal, o nome e a pasta temporária do
    /// usuário (`ClaudeCodeUser`). Uma chave de API, um token ou um endereço no ambiente faria o
    /// `claude -p` cobrar neles em vez do plano. `maxOutputTokens` só nas chamadas de modelo.
    static func environment(maxOutputTokens: Int?, user: ClaudeCodeUser) -> [String: String] {
        var environment = [
            "HOME": user.home,
            // Sem ele o `claude` não acha o próprio login (etapa 0).
            "USER": user.name,
            "PATH": path,
            "LANG": language,
            "TMPDIR": user.temporaryDirectory,
            // Sem telemetria, sincronização de plugins e atualização nas chamadas do Órbita.
            "CLAUDE_CODE_DISABLE_NONESSENTIAL_TRAFFIC": "1",
            "DISABLE_AUTOUPDATER": "1",
        ]
        if let maxOutputTokens {
            environment["CLAUDE_CODE_MAX_OUTPUT_TOKENS"] = String(maxOutputTokens)
        }
        return environment
    }
}

/// O usuário do Mac que roda o `claude`: a pasta pessoal, o nome e a pasta temporária dele. É tudo o
/// que sai do ambiente do Helper.
struct ClaudeCodeUser: Sendable, Equatable {
    var home: String
    var name: String
    var temporaryDirectory: String

    init(home: String, name: String, temporaryDirectory: String) {
        self.home = home
        self.name = name
        self.temporaryDirectory = temporaryDirectory
    }

    /// Lê do ambiente do Helper só `HOME`, `USER` e `TMPDIR`, pelo nome; o que faltar vem das funções
    /// do sistema. Nenhuma outra variável dele é olhada.
    init(helperEnvironment: [String: String]) {
        func value(_ name: String) -> String? {
            helperEnvironment[name].flatMap { $0.isEmpty ? nil : $0 }
        }
        self.init(
            home: value("HOME") ?? FileManager.default.homeDirectoryForCurrentUser.path,
            name: value("USER") ?? NSUserName(),
            temporaryDirectory: value("TMPDIR") ?? NSTemporaryDirectory()
        )
    }

    static var current: ClaudeCodeUser {
        ClaudeCodeUser(helperEnvironment: ProcessInfo.processInfo.environment)
    }
}
