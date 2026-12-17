import Foundation
import OrbitaCore

extension ClaudeCodeInvocation {
    /// Com comandos, o `PATH` também tem as pastas do Homebrew e as do usuário, onde ficam `node`,
    /// `git` novo e afins. Sem comandos, só as do sistema, como numa chamada comum.
    static let commandPath = "/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin"

    static func commandPath(home: String) -> String { "\(commandPath):\(home)/.local/bin:\(home)/.cargo/bin" }

    /// Nomes que o Claude Code não deixa os comandos escreverem em nenhum nível da pasta onde a
    /// execução começa. Um pacote do npm com `.vscode/` derruba o `pnpm install` inteiro, por isso a
    /// execução começa numa pasta vazia, com a de trabalho ao lado (testado na versão 2.1.348). Na raiz
    /// da pasta de trabalho a trava volta, por aqui: são arquivos que o editor, o shell ou o Claude
    /// Code executariam na mão de quem abrisse a pasta depois.
    static let guardedNames = [
        ".vscode", ".idea", ".mcp.json", ".gitmodules", ".gitconfig", ".bashrc", ".bash_profile", ".zshrc", ".zprofile", ".profile",
        ".ripgreprc", ".claude/commands", ".claude/agents", ".claude/settings.json", ".claude/settings.local.json",
    ]

    /// Onde cada gerenciador de pacotes guarda o que baixa, dentro de `packageCache`: as pastas
    /// pessoais deles ficam fora do alcance da escrita. A do `pnpm` vai no arquivo de configuração
    /// dele (`ToolRunSetup.preparePackageCache`), que o `XDG_CONFIG_HOME` aponta: sem ela, o `pnpm`
    /// criaria uma loja inteira em cada pasta de trabalho, e pela variável o `npm` reclamaria dela.
    static let cacheVariables = [
        "XDG_CONFIG_HOME": ToolRunAccess.configFolder, "DOCKER_CONFIG": ToolRunAccess.dockerConfigFolder,
        "npm_config_cache": "npm", "npm_package_config_node_gyp_devdir": "node-gyp", "YARN_CACHE_FOLDER": "yarn", "COREPACK_HOME": "corepack",
        "BUN_INSTALL_CACHE_DIR": "bun", "PIP_CACHE_DIR": "pip", "UV_CACHE_DIR": "uv", "CARGO_HOME": "cargo",
    ]

    /// O que entra no ambiente para os comandos: pastas e um socket, nunca uma chave.
    static func commandEnvironment(_ access: ToolRunAccess, home: String) -> [String: String] {
        guard access.runsCommands else { return [:] }
        var environment = ["PATH": commandPath(home: home)]
        if let cache = access.packageCache {
            for (name, folder) in cacheVariables { environment[name] = "\(cache)/\(folder)" }
            environment["COREPACK_ENABLE_DOWNLOAD_PROMPT"] = "0"
        }
        // O `pip` novo confere o certificado por um serviço do macOS que o sandbox não alcança; assim ele
        // usa a lista que traz.
        environment["PIP_USE_DEPRECATED"] = "legacy-certs"
        if let socket = access.dockerSocket {
            environment["DOCKER_HOST"] = "unix://\(socket)"
            // O faxineiro do Testcontainers monta o socket do Docker; quem limpa é a portaria.
            environment["TESTCONTAINERS_RYUK_DISABLED"] = "true"
        }
        return environment
    }

    /// Quanto o Read devolve de um arquivo por vez, em tokens (`CLAUDE_CODE_FILE_READ_MAX_OUTPUT_TOKENS`;
    /// o padrão do Claude Code é 25.000). O que uma ferramenta devolve fica na execução e é relido a
    /// cada rodada seguinte, então um arquivo grande lido inteiro pesa em todas elas. Acima do teto o
    /// Read não falha: devolve a primeira página e um aviso com o total de linhas, como pedir a
    /// página seguinte (`offset` e `limit`) e como pedir o arquivo inteiro quando ele é mesmo
    /// necessário (testado na versão 2.1.341).
    static let readPageTokens = 6000
    /// O mesmo pelo Kaggle, e quantos caracteres a saída de um comando tem: a janela do modelo é de 32 mil tokens.
    static let kaggleReadPageTokens = 2500
    static let kaggleCommandOutput = 9000

    /// Uma execução de planeta com ferramentas. O que pode ser feito é decidido aqui, em argumentos
    /// fixos, e aplicado pelo próprio Claude Code (testado na versão 2.1.337):
    /// - `--tools` lista só as ferramentas liberadas; `--restricted` prende ler e editar arquivos à
    ///   pasta da execução e às de `--add-dir`, e ignora as configurações do usuário;
    /// - `--permission-mode dontAsk` nega o que não está em `--allowedTools`: criar e editar só nas
    ///   pastas com escrita, abrir página só nos sites liberados;
    /// - o Bash roda no sandbox do macOS (`--settings`): escreve só nas pastas com escrita, não lê as
    ///   pastas protegidas, só alcança os sites liberados e os registros de pacotes, não sai do sandbox
    ///   e, sem ele, a execução nem começa;
    /// - o Read devolve arquivo grande em páginas (`readPageTokens`).
    ///
    /// `reserveProfile`: com o plano esgotado, o perfil do `ant` por onde a execução sai (a reserva).
    /// `kaggle`: a portaria da execução, quando quem responde é o modelo do notebook. As permissões e o
    /// sandbox são os mesmos; as páginas de arquivo e as saídas de comando vêm menores.
    static func toolRun(
        _ request: ToolRunRequest, executable: URL, systemPromptFile: URL, user: ClaudeCodeUser = .current,
        reserveProfile: String? = nil, kaggle: KaggleRoute? = nil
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
            // Pelo Kaggle elas saem: são para o Claude, e quem ensina as ferramentas é a portaria.
            kaggle == nil ? "--append-system-prompt-file" : "--system-prompt-file", systemPromptFile.path,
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
        var environment = environment(maxOutputTokens: nil, user: user, reserveProfile: reserveProfile, kaggle: kaggle)
        environment.merge(commandEnvironment(access, home: user.home)) { $1 }
        environment["CLAUDE_CODE_FILE_READ_MAX_OUTPUT_TOKENS"] = String(kaggle == nil ? readPageTokens : kaggleReadPageTokens)
        if kaggle != nil { environment["BASH_MAX_OUTPUT_LENGTH"] = String(kaggleCommandOutput) }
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
    /// sites. O Bash roda inteiro porque está sempre no sandbox: sem a regra, o Claude Code nega parte
    /// dos comandos mesmo nele (o `rm -rf` da própria pasta, por exemplo).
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
        if access.runsCommands { allowed.append("Bash") }
        return allowed
    }

    /// As configurações da execução, em JSON: o sandbox dos comandos. Pastas só de leitura entram em
    /// `denyWrite`, porque o `--add-dir` também deixaria os comandos escreverem nelas. Os caminhos
    /// protegidos ficam negados nos comandos e em criar e editar. Commit e PR saem sem a assinatura
    /// do Claude Code.
    static func settings(_ access: ToolRunAccess) throws -> String {
        var network: [String: Any] = ["allowedDomains": access.sites + access.commandSites.filter { !access.sites.contains($0) }]
        if access.localNetwork { network["allowLocalBinding"] = true }
        if let socket = access.dockerSocket { network["allowUnixSockets"] = [socket] }
        let guarded = access.runsCommands ? access.writeFolders.flatMap { folder in guardedNames.map { "\(folder)/\($0)" } } : []
        var settings: [String: Any] = [
            "attribution": ["commit": "", "pr": ""],
            "includeCoAuthoredBy": false,
            "sandbox": [
                "enabled": true,
                "failIfUnavailable": true,
                "autoAllowBashIfSandboxed": true,
                "allowUnsandboxedCommands": false,
                "filesystem": [
                    "allowWrite": access.writeFolders + (access.runsCommands ? [access.packageCache].compactMap { $0 } : []),
                    "denyWrite": access.readFolders + access.protectedWrites + guarded,
                    "denyRead": access.deniedReads,
                ] as [String: Any],
                "network": network,
            ] as [String: Any],
        ]
        // `//` marca o caminho absoluto numa regra de permissão.
        var denied = access.protectedWrites.flatMap { ["Write(/\($0))", "Edit(/\($0))", "Write(/\($0)/**)", "Edit(/\($0)/**)"] }
        // O login do git é do usuário: pedir a senha guardada segue negado, com a regra do Bash.
        if access.runsCommands { denied.append("Bash(git credential:*)") }
        if !denied.isEmpty { settings["permissions"] = ["deny": denied] }
        // Sem as configurações não há sandbox: melhor não rodar.
        guard let data = try? JSONSerialization.data(withJSONObject: settings, options: [.sortedKeys, .withoutEscapingSlashes]),
              let text = String(data: data, encoding: .utf8) else {
            throw ProviderError.claudeCodeFailed("as configurações do sandbox não foram montadas")
        }
        return text
    }
}
