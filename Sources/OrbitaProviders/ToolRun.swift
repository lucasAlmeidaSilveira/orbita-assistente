import Foundation
import OrbitaCore

/// Uma execução de um planeta com ferramentas: o modelo usa as ferramentas liberadas, numa pasta
/// de trabalho, até devolver a saída estruturada. Só o Claude Code faz isso; os outros provedores
/// respondem `unavailable`.
public struct ToolRunRequest: Sendable, Hashable {
    /// Id do modelo no provedor (`ModelRef.model`).
    public var model: String
    public var effort: Effort?
    /// As instruções do Órbita. O Claude Code as soma às dele (que ensinam a usar as ferramentas).
    public var system: String
    public var user: String
    /// JSON Schema da saída (`AgentOutput.toolsJSONSchema`).
    public var schema: String
    /// A pasta onde a execução começa: vazia, e apagada pelo runtime no fim. Nunca é uma pasta de
    /// trabalho (ver `ClaudeCodeInvocation.guardedNames`).
    public var workingDirectory: URL
    public var access: ToolRunAccess
    /// Prazo da execução inteira, em segundos.
    public var timeout: TimeInterval
    /// Teto de rodadas do modelo (cada resposta com ferramentas é uma).
    public var maxTurns: Int
    /// As imagens que vão depois de `user`, como em `CompletionRequest.images`.
    public var images: [PromptImage]

    public init(
        model: String, effort: Effort? = nil, system: String, user: String, schema: String,
        workingDirectory: URL, access: ToolRunAccess, timeout: TimeInterval, maxTurns: Int = ToolRunRequest.defaultMaxTurns,
        images: [PromptImage] = []
    ) {
        self.model = model
        self.effort = effort
        self.system = system
        self.user = user
        self.schema = schema
        self.workingDirectory = workingDirectory
        self.access = access
        self.timeout = timeout
        self.maxTurns = maxTurns
        self.images = images
    }

    public static let defaultMaxTurns = 40
}

/// O que a execução pode fazer. É montado pelo Helper a partir das habilidades do agente, e o
/// Claude Code o aplica em código: ferramentas, pastas, regras de permissão e o sandbox do macOS.
public struct ToolRunAccess: Sendable, Hashable {
    /// Pastas que ele só lê: entram em `--add-dir` e no `denyWrite` do sandbox.
    public var readFolders: [String]
    /// Pastas onde ele cria e edita arquivos e onde os comandos escrevem.
    public var writeFolders: [String]
    /// Domínios que o WebFetch abre e que os comandos alcançam.
    public var sites: [String]
    /// Domínios que só os comandos alcançam: os registros de pacotes.
    public var commandSites: [String]
    /// Busca na web (e o WebFetch, se houver sites).
    public var web: Bool
    /// O WebFetch abre página de qualquer site, e não só dos de `sites`. Os comandos seguem
    /// alcançando só os de `sites`.
    public var fetchesAnySite: Bool
    /// Criar e editar arquivos nas pastas com escrita, durante a execução.
    public var edits: Bool
    /// Rodar comandos, sempre no sandbox.
    public var commands: Bool
    /// Pastas que nenhum comando lê (dados do Órbita, chaves, logins).
    public var deniedReads: [String]
    /// Caminhos dentro das pastas com escrita em que nada escreve: nem os comandos, nem criar e editar.
    public var protectedWrites: [String]
    /// Os comandos abrem porta e se ligam a portas deste Mac (o teste que sobe um servidor).
    public var localNetwork: Bool
    /// A pasta, só dos agentes, onde o `npm`, o `pnpm` e os outros guardam o que baixam. Os comandos
    /// escrevem nela; criar e editar, não.
    public var packageCache: String?
    /// O socket por onde os comandos falam com o Docker: o da portaria do turno (`DockerGate`), nunca
    /// o do Docker.
    public var dockerSocket: String?

    public init(
        readFolders: [String] = [], writeFolders: [String] = [], sites: [String] = [],
        web: Bool = false, edits: Bool = false, commands: Bool = false, deniedReads: [String] = [],
        protectedWrites: [String] = [], fetchesAnySite: Bool = false, commandSites: [String] = [], localNetwork: Bool = false,
        packageCache: String? = nil, dockerSocket: String? = nil
    ) {
        self.readFolders = readFolders
        self.writeFolders = writeFolders
        self.sites = sites
        self.web = web
        self.edits = edits
        self.commands = commands
        self.deniedReads = deniedReads
        self.protectedWrites = protectedWrites
        self.fetchesAnySite = fetchesAnySite
        self.commandSites = commandSites
        self.localNetwork = localNetwork
        self.packageCache = packageCache
        self.dockerSocket = dockerSocket
    }

    /// A pasta de configuração do Docker dos agentes, dentro de `packageCache`: a do usuário guarda
    /// os logins dele.
    public static let dockerConfigFolder = "docker"
    /// A pasta de configuração dos outros comandos, dentro de `packageCache` (`XDG_CONFIG_HOME`).
    public static let configFolder = "config"

    /// Se há comandos para rodar: eles só existem com alguma pasta com escrita.
    public var runsCommands: Bool { commands && !writeFolders.isEmpty }

    /// As ferramentas que existem na execução, com os nomes do Claude Code: ler e procurar sempre;
    /// a web, criar e editar e os comandos só quando liberados. O WebFetch só com algum site.
    public var toolNames: [String] {
        var tools = ["Read", "Glob", "Grep"]
        if web { tools.append("WebSearch") }
        if !sites.isEmpty || fetchesAnySite { tools.append("WebFetch") }
        if edits, !writeFolders.isEmpty { tools += ["Write", "Edit"] }
        if runsCommands { tools.append("Bash") }
        return tools
    }
}

/// Uma chamada de ferramenta feita na execução, para o log.
public struct ToolUse: Sendable, Hashable {
    public enum Outcome: String, Sendable, Hashable { case ok, failed, denied }

    /// O nome da ferramenta no Claude Code: `Read`, `Bash`, `WebFetch`…
    public let tool: String
    /// O alvo: o arquivo, o padrão, a busca, o endereço ou o comando (até 200 caracteres).
    public let target: String
    public let outcome: Outcome

    public init(tool: String, target: String, outcome: Outcome) {
        self.tool = tool
        self.target = target
        self.outcome = outcome
    }
}

public struct ToolRun<Output: Sendable>: Sendable {
    public let completion: Completion<Output>
    /// As chamadas de ferramenta, na ordem em que o modelo as fez (sem a da saída estruturada).
    public let uses: [ToolUse]
    /// Quantas rodadas o modelo usou.
    public let turns: Int

    public init(completion: Completion<Output>, uses: [ToolUse], turns: Int) {
        self.completion = completion
        self.uses = uses
        self.turns = turns
    }
}
