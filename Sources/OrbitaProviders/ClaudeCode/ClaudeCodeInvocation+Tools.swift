import Foundation
import OrbitaCore

extension ClaudeCodeInvocation {
    /// Com comandos, o `PATH` também tem as pastas do Homebrew e as do usuário, onde ficam `node`,
    /// `git` novo e afins. Sem comandos, só as do sistema, como numa chamada comum.
    static let commandPath = "/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin"

    /// Quanto o Read devolve de um arquivo por vez, em tokens (`CLAUDE_CODE_FILE_READ_MAX_OUTPUT_TOKENS`;
    /// o padrão do Claude Code é 25.000). O que uma ferramenta devolve fica na execução e é relido a
    /// cada rodada seguinte, então um arquivo grande lido inteiro pesa em todas elas. Acima do teto o
    /// Read não falha: devolve a primeira página e um aviso com o total de linhas, como pedir a
    /// página seguinte (`offset` e `limit`) e como pedir o arquivo inteiro quando ele é mesmo
    /// necessário (testado na versão 2.1.341).
    static let readPageTokens = 6000

    /// Uma execução de planeta com ferramentas. O que pode ser feito é decidido aqui, em argumentos
    /// fixos, e aplicado pelo próprio Claude Code (testado na versão 2.1.337):
    /// - `--tools` lista só as ferramentas liberadas; `--restricted` prende ler e editar arquivos à
    ///   pasta da execução e às de `--add-dir`, e ignora as configurações do usuário;
    /// - `--permission-mode dontAsk` nega o que não está em `--allowedTools`: criar e editar só nas
    ///   pastas com escrita, abrir página só nos sites liberados;
    /// - o Bash roda no sandbox do macOS (`--settings`): escreve só nas pastas com escrita, não lê as
    ///   pastas protegidas, só alcança os sites liberados, não sai do sandbox e, sem ele, a execução
    ///   nem começa;
    /// - o Read devolve arquivo grande em páginas (`readPageTokens`).
    ///
    /// `reserveProfile`: com o plano esgotado, o perfil do `ant` por onde a execução sai (a reserva).
    static func toolRun(
        _ request: ToolRunRequest, executable: URL, systemPromptFile: URL, user: ClaudeCodeUser = .current,
        reserveProfile: String? = nil
    ) throws -> ClaudeCodeInvocation {
        guard (try? JSONSerialization.jsonObject(with: Data(request.schema.utf8))) is [String: Any] else {
            throw ProviderError.invalidOutput("o pedido não tem um JSON Schema válido")
        }
        let access = request.access
        var arguments = ["-p"]
        // Com imagem, o pedido também entra em `stream-json` (ver `completion`).
        if !request.images.isEmpty { arguments += ["--input-format", "stream-json"] }
        arguments += [
            "--output-format", "stream-json",
            "--verbose",
            "--json-schema", request.schema,
            "--model", request.model,
        ]
        if let effort = request.effort {
            arguments += ["--effort", effort.rawValue]
        }
        arguments += [
            // Soma às instruções do Claude Code, que ensinam o modelo a usar as ferramentas e o sandbox.
            "--append-system-prompt-file", systemPromptFile.path,
            "--tools", tools(access).joined(separator: ","),
            "--allowedTools",
        ] + allowedTools(access)
        let folders = access.readFolders + access.writeFolders
        if !folders.isEmpty {
            arguments += ["--add-dir"] + folders
        }
        arguments += [
            "--restricted",
            "--strict-mcp-config",
            "--disallowedTools", "mcp__*",
            "--disable-slash-commands",
            "--safe-mode",
            "--no-session-persistence",
            "--permission-mode", "dontAsk",
            "--max-turns", String(request.maxTurns),
            "--settings", try settings(access),
        ]
        var environment = environment(maxOutputTokens: nil, user: user, reserveProfile: reserveProfile)
        if access.commands { environment["PATH"] = commandPath }
        environment["CLAUDE_CODE_FILE_READ_MAX_OUTPUT_TOKENS"] = String(readPageTokens)
        return ClaudeCodeInvocation(
            executable: executable,
            arguments: arguments,
            environment: environment,
            workingDirectory: request.workingDirectory,
            input: request.images.isEmpty ? Data(request.user.utf8) : try streamInput(text: request.user, images: request.images),
            streamsOutput: true
        )
    }

    /// As ferramentas que existem na execução (`ToolRunAccess.toolNames`).
    static func tools(_ access: ToolRunAccess) -> [String] {
        access.toolNames
    }

    /// O que roda sem perguntar. Criar e editar, só nas pastas com escrita; abrir página, só nos
    /// sites. O Bash não precisa de regra: roda sozinho porque está no sandbox.
    static func allowedTools(_ access: ToolRunAccess) -> [String] {
        var allowed = ["Read", "Glob", "Grep"]
        if access.web { allowed.append("WebSearch") }
        if access.fetchesAnySite {
            allowed.append("WebFetch")
        } else {
            allowed += access.sites.map { "WebFetch(domain:\($0))" }
        }
        if access.edits {
            for folder in access.writeFolders {
                // `//` marca o caminho absoluto numa regra de permissão.
                let rule = "/\(folder)/**"
                allowed += ["Write(\(rule))", "Edit(\(rule))"]
            }
        }
        return allowed
    }

    /// As configurações da execução, em JSON: o sandbox dos comandos. Pastas só de leitura entram em
    /// `denyWrite`, porque o `--add-dir` também deixaria os comandos escreverem nelas. Os caminhos
    /// protegidos ficam negados nos comandos e em criar e editar. Commit e PR saem sem a assinatura
    /// do Claude Code.
    static func settings(_ access: ToolRunAccess) throws -> String {
        var settings: [String: Any] = [
            "attribution": ["commit": "", "pr": ""],
            "includeCoAuthoredBy": false,
            "sandbox": [
                "enabled": true,
                "failIfUnavailable": true,
                "autoAllowBashIfSandboxed": true,
                "allowUnsandboxedCommands": false,
                "filesystem": [
                    "allowWrite": access.writeFolders,
                    "denyWrite": access.readFolders + access.protectedWrites,
                    "denyRead": access.deniedReads,
                ] as [String: Any],
                "network": ["allowedDomains": access.sites] as [String: Any],
            ] as [String: Any],
        ]
        if !access.protectedWrites.isEmpty {
            // `//` marca o caminho absoluto numa regra de permissão.
            let rules = access.protectedWrites.flatMap { ["Write(/\($0))", "Edit(/\($0))", "Write(/\($0)/**)", "Edit(/\($0)/**)"] }
            settings["permissions"] = ["deny": rules]
        }
        // Sem as configurações não há sandbox: melhor não rodar.
        guard let data = try? JSONSerialization.data(withJSONObject: settings, options: [.sortedKeys, .withoutEscapingSlashes]),
              let text = String(data: data, encoding: .utf8) else {
            throw ProviderError.claudeCodeFailed("as configurações do sandbox não foram montadas")
        }
        return text
    }
}
