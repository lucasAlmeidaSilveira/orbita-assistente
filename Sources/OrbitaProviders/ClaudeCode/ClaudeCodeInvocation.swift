import Foundation
import OrbitaCore

/// Tudo o que um processo `claude` recebe: o executável, os argumentos, o ambiente, a pasta
/// de trabalho e a entrada padrão. Montado num lugar só, e é aqui que os testes conferem o que nunca
/// pode faltar nem aparecer (`ARCHITECTURE.md`, "Como um turno roda").
struct ClaudeCodeInvocation: Sendable, Equatable {
    var executable: URL
    var arguments: [String]
    var environment: [String: String]
    var workingDirectory: URL
    /// O pedido. Vai só pela entrada padrão, nunca nos argumentos: eles aparecem no `ps` para
    /// qualquer processo do usuário e têm limite de tamanho. Com imagens, é uma linha de
    /// `stream-json` (`streamInput`); sem, o texto puro.
    var input: Data
    /// A saída vem em `stream-json` (uma linha por evento, o resultado na última), e não num JSON só.
    var streamsOutput: Bool = false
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
    ///
    /// `reserveProfile`: com o plano esgotado, o perfil do `ant` por onde a chamada sai (a reserva).
    /// `kaggle`: a portaria da execução, quando quem responde é o modelo do notebook.
    static func completion(
        _ request: CompletionRequest, executable: URL, systemPromptFile: URL, workingDirectory: URL,
        user: ClaudeCodeUser = .current, reserveProfile: String? = nil, kaggle: KaggleRoute? = nil
    ) throws -> ClaudeCodeInvocation {
        guard let schema = request.schema,
              (try? JSONSerialization.jsonObject(with: Data(schema.utf8))) is [String: Any]
        else {
            throw ProviderError.invalidOutput("o pedido não tem um JSON Schema válido")
        }
        // Com imagem, o pedido entra em `stream-json`, que é o jeito de o `claude -p` receber uma
        // imagem sem ferramenta nenhuma; e esse formato de entrada pede o mesmo na saída.
        let streams = !request.images.isEmpty
        var arguments = ["-p"]
        arguments += streams
            ? ["--input-format", "stream-json", "--output-format", "stream-json", "--verbose"]
            : ["--output-format", "json"]
        arguments += [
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
            // Sem o CLAUDE.md, os hooks, as skills e os plugins do usuário.
            "--safe-mode",
            "--no-session-persistence",
            "--permission-mode", "dontAsk",
            "--max-turns", String(maxTurns),
        ]
        return ClaudeCodeInvocation(
            executable: executable,
            arguments: arguments,
            environment: environment(maxOutputTokens: request.maxTokens, user: user, reserveProfile: reserveProfile, kaggle: kaggle),
            workingDirectory: workingDirectory,
            input: streams ? try streamInput(text: request.user, images: request.images) : Data(request.user.utf8),
            streamsOutput: streams
        )
    }

    /// O pedido com imagens, em `stream-json`: uma mensagem do usuário, numa linha, com o texto e,
    /// depois dele, cada imagem precedida da legenda. As imagens vão em base64, só pela entrada padrão.
    static func streamInput(text: String, images: [PromptImage]) throws -> Data {
        var content: [[String: Any]] = [["type": "text", "text": text]]
        for image in images {
            content.append(["type": "text", "text": image.caption])
            content.append([
                "type": "image",
                "source": ["type": "base64", "media_type": image.mediaType, "data": image.data.base64EncodedString()],
            ])
        }
        let message: [String: Any] = ["type": "user", "message": ["role": "user", "content": content]]
        guard var data = try? JSONSerialization.data(withJSONObject: message, options: [.withoutEscapingSlashes, .sortedKeys]) else {
            throw ProviderError.claudeCodeFailed("o pedido com imagens não foi montado")
        }
        data.append(UInt8(ascii: "\n"))
        return data
    }

    /// O ambiente, montado do zero: do Helper só vêm a pasta pessoal, o nome e a pasta temporária do
    /// usuário (`ClaudeCodeUser`). Uma chave de API, um token ou um endereço no ambiente faria o
    /// `claude -p` cobrar neles em vez do plano. `maxOutputTokens` só nas chamadas de modelo.
    ///
    /// A única exceção é a reserva, que o usuário liga nos Ajustes: com o plano esgotado,
    /// `reserveProfile` põe o nome do perfil do `ant` em `ANTHROPIC_PROFILE`, e o `claude` usa o login
    /// desse perfil, que o `ant` guarda e o Órbita nunca lê. Vai só o nome, nunca uma credencial, e o
    /// caminho da pasta onde o `ant` o guarda (`ANTHROPIC_CONFIG_DIR`): sem ele, o `claude` a procura no
    /// `XDG_CONFIG_HOME`, que no turno que roda comandos é a pasta dos pacotes (`cacheVariables`), não
    /// acha o perfil e cai calado no plano esgotado (medido na 2.1.351). Pela reserva, o `claude` repete
    /// um erro só duas vezes: um login recusado ou o limite da organização voltam em segundos, e não nos
    /// três minutos das dez tentativas de sempre (medido na 2.1.341).
    ///
    /// Pelo Kaggle (`kaggle`), o endereço é o da portaria da execução, neste Mac, e a credencial é o
    /// bilhete dela: sorteado, só serve ali e morre com ela. O endereço e o token do notebook ficam no
    /// Helper. Com o bilhete no ambiente, o `claude` não usa o login do plano.
    static func environment(
        maxOutputTokens: Int?, user: ClaudeCodeUser, reserveProfile: String? = nil, kaggle: KaggleRoute? = nil
    ) -> [String: String] {
        var environment = [
            "HOME": user.home,
            // Sem ele o `claude` não acha o próprio login.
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
        if let kaggle {
            environment["ANTHROPIC_BASE_URL"] = kaggle.address
            environment["ANTHROPIC_AUTH_TOKEN"] = kaggle.ticket
            // Quem repete é a portaria, e só o que vale a pena.
            environment["CLAUDE_CODE_MAX_RETRIES"] = "0"
            // A portaria só responde quando o notebook termina. Sem o segundo prazo, o `claude` desiste
            // depois de 5 min calado (medido na 2.1.348); 30 min é o máximo que ele aceita.
            environment["API_TIMEOUT_MS"] = String(Int(kaggle.timeout * 1_000))
            environment["CLAUDE_STREAM_IDLE_TIMEOUT_MS"] = String(Int(min(kaggle.timeout, 1_800) * 1_000))
        } else if let reserveProfile, ClaudeCodeReserve.isValidProfile(reserveProfile) {
            environment["ANTHROPIC_PROFILE"] = reserveProfile
            environment["ANTHROPIC_CONFIG_DIR"] = "\(user.home)/\(antConfigFolder)"
            environment["CLAUDE_CODE_MAX_RETRIES"] = String(reserveRetries)
        }
        return environment
    }

    /// Onde o `ant` guarda os perfis e o login deles, na pasta pessoal.
    static let antConfigFolder = ".config/anthropic"

    /// Quantas vezes o `claude` repete um erro numa chamada pela reserva.
    static let reserveRetries = 2
}

/// A portaria de uma execução pelo Kaggle, como o `claude` a vê.
struct KaggleRoute: Sendable, Equatable {
    /// `http://127.0.0.1:<porta>`
    var address: String
    /// O bilhete da execução. Nunca é o token do notebook.
    var ticket: String
    /// Quanto o `claude` espera por uma resposta: o prazo da execução.
    var timeout: TimeInterval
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
