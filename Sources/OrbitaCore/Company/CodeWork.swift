import Foundation

/// Os registros de pacotes que os comandos de uma liberação alcançam sem o cartão pedir: é de onde o
/// `pnpm install`, o `pip install`, o `cargo build` e os parecidos baixam. Lista fechada, sem curinga:
/// os de outra linguagem entram no cartão, em `sites`.
///
/// Nada do GitHub que aceite push, PR ou merge (`github.com`, `api.github.com`): o login do usuário
/// pode estar ao alcance do `git`, e quem sobe é o Helper. O `codeload` só entrega arquivo. Também
/// nada em que qualquer um guarde arquivo (um bucket): seria por onde mandar dado para fora.
public enum PackageRegistries {
    public static let hosts = [
        // JavaScript, com os cabeçalhos do Node (para compilar módulo nativo) e os motores do Prisma.
        "registry.npmjs.org", "registry.yarnpkg.com", "repo.yarnpkg.com", "npm.jsr.io", "nodejs.org", "codeload.github.com", "binaries.prisma.sh",
        // Python
        "pypi.org", "files.pythonhosted.org",
        // Rust
        "index.crates.io", "static.crates.io", "crates.io", "static.rust-lang.org",
    ]
}

/// O tipo de uma alteração, que abre o nome da branch (`fix/corrige-o-login`): os do Conventional
/// Commits que servem a uma branch. É lista fechada: o modelo escolhe um, não escreve o nome.
public enum ChangeType: String, Codable, Sendable, Hashable, CaseIterable {
    case feat, fix, refactor, perf, docs, test, chore
}

/// Uma parte da alteração de código de uma demanda: um repositório e quem o altera. O agente da
/// parte precisa da habilidade Código e do repositório na ficha dele.
public struct CodePart: Codable, Sendable, Hashable {
    /// Quem altera o repositório: quem propôs ou um colega.
    public var agent: AgentID
    /// O nome do repositório, como está na ficha de `agent`.
    public var repository: String
    /// O que muda.
    public var summary: String
    /// Como ele vai fazer, passo a passo.
    public var plan: String
    /// Como ele vai testar.
    public var testing: String
    /// Os sites que os comandos alcançam além dos registros de pacotes (normalmente nenhum).
    public var sites: [String]
    /// O tipo da alteração: abre o nome da branch.
    public var type: ChangeType

    public init(
        agent: AgentID, repository: String, summary: String, plan: String = "", testing: String = "", sites: [String] = [],
        type: ChangeType = .feat
    ) {
        self.agent = agent
        self.repository = repository
        self.summary = summary
        self.plan = plan
        self.testing = testing
        self.sites = sites
        self.type = type
    }

    /// A parte gravada antes de a branch ter tipo abre como `feat`.
    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        agent = try container.decode(AgentID.self, forKey: .agent)
        repository = try container.decode(String.self, forKey: .repository)
        summary = try container.decode(String.self, forKey: .summary)
        plan = try container.decode(String.self, forKey: .plan)
        testing = try container.decode(String.self, forKey: .testing)
        sites = try container.decode([String].self, forKey: .sites)
        type = try container.decodeIfPresent(ChangeType.self, forKey: .type) ?? .feat
    }

    public static let maxSummary = 600
    public static let maxPlan = 4_000
    public static let maxTesting = 1_000
    public static let maxSites = 8

    /// A parte com os textos aparados e os sites reduzidos ao domínio, sem repetição.
    public var normalized: CodePart {
        func trim(_ text: String) -> String { text.trimmingCharacters(in: .whitespacesAndNewlines) }
        var sites: [String] = []
        for site in self.sites.map(CodeChange.domain) where !site.isEmpty && !sites.contains(site) { sites.append(site) }
        return CodePart(
            agent: agent, repository: trim(repository), summary: trim(summary), plan: trim(plan), testing: trim(testing),
            sites: sites, type: type
        )
    }

    /// Por que a parte (já normalizada) não pode entrar no cartão; `nil` quando pode. Quem faz e se
    /// o repositório está na ficha dele o Helper confere, contra a equipe de agora.
    public var problem: String? {
        if repository.isEmpty { return "A proposta de código não diz o repositório." }
        if summary.isEmpty { return "A proposta de código não diz o que muda." }
        if summary.count > Self.maxSummary { return "O resumo passa de \(Self.maxSummary) caracteres." }
        if plan.isEmpty { return "A proposta de código veio sem o plano." }
        if plan.count > Self.maxPlan { return "O plano passa de \(Self.maxPlan) caracteres." }
        if testing.isEmpty { return "A proposta de código não diz como vai testar." }
        if testing.count > Self.maxTesting { return "O texto de como testar passa de \(Self.maxTesting) caracteres." }
        if sites.count > Self.maxSites { return "Só \(Self.maxSites) sites por parte." }
        if let bad = sites.first(where: { !CodeChange.isDomain($0) }) { return "“\(bad)” não é um domínio." }
        return nil
    }
}

/// A alteração de código de uma demanda: um cartão só, com uma parte por repositório (o banco, o
/// backend e a tela, cada um com quem o altera), porque uma parte depende da outra. O Aprovar
/// libera todas de uma vez; o Recusar recusa todas.
public struct CodeChange: Codable, Sendable, Hashable {
    public var parts: [CodePart]

    public init(parts: [CodePart]) {
        self.parts = parts
    }

    /// Quantos repositórios cabem num cartão.
    public static let maxParts = 6

    /// As partes aparadas.
    public var normalized: CodeChange { CodeChange(parts: parts.map(\.normalized)) }

    /// Por que o cartão (já normalizado) não pode valer; `nil` quando pode. A parte que tem
    /// problema é dita pelo repositório.
    public var problem: String? {
        if parts.isEmpty { return "A proposta de código veio sem nenhuma parte." }
        if parts.count > Self.maxParts { return "Só \(Self.maxParts) repositórios por proposta de código." }
        var seen: Set<String> = []
        for part in parts {
            if let problem = part.problem {
                return parts.count == 1 || part.repository.isEmpty ? problem : "\(part.repository): \(problem)"
            }
            guard seen.insert(part.repository.lowercased()).inserted else {
                return "“\(part.repository)” aparece em duas partes: um repositório é uma parte só, com quem o altera."
            }
        }
        return nil
    }

    /// Os repositórios, na ordem das partes.
    public var repositories: [String] { parts.map(\.repository) }

    private enum CodingKeys: String, CodingKey { case parts, repository, summary, plan, testing, sites }

    /// A proposta gravada antes das partes tinha um repositório só, sem `parts`: ela abre como uma
    /// parte de quem propôs, com o agente vazio, que a `Proposal` preenche com o autor.
    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        if let parts = try container.decodeIfPresent([CodePart].self, forKey: .parts) {
            self.parts = parts
            return
        }
        parts = [CodePart(
            agent: Self.legacyAgent, repository: try container.decode(String.self, forKey: .repository),
            summary: try container.decode(String.self, forKey: .summary),
            plan: try container.decodeIfPresent(String.self, forKey: .plan) ?? "",
            testing: try container.decodeIfPresent(String.self, forKey: .testing) ?? "",
            sites: try container.decodeIfPresent([String].self, forKey: .sites) ?? []
        )]
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(parts, forKey: .parts)
    }

    /// O agente da parte de uma proposta de antes das partes, até a `Proposal` trocar pelo autor.
    static let legacyAgent = AgentID("")

    /// A mesma alteração com o agente das partes antigas trocado por quem propôs.
    func filling(author: AgentID) -> CodeChange {
        CodeChange(parts: parts.map { part in
            var part = part
            if part.agent == Self.legacyAgent { part.agent = author }
            return part
        })
    }

    /// `https://Registry.npmjs.org/pacote` vira `registry.npmjs.org`.
    public static func domain(_ text: String) -> String {
        var site = text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if let range = site.range(of: "://") { site = String(site[range.upperBound...]) }
        if let end = site.firstIndex(where: { "/?#:".contains($0) }) { site = String(site[..<end]) }
        return site
    }

    /// Um domínio com pelo menos um ponto, só com letras, números e hífen em cada parte.
    public static func isDomain(_ site: String) -> Bool {
        let parts = site.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count >= 2, site.count <= 253 else { return false }
        return parts.allSatisfy { part in
            !part.isEmpty && part.count <= 63 && part.first != "-" && part.last != "-"
                && part.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-") }
        }
    }
}

/// A liberação de código: o que o Aprovar de uma parte da proposta de alteração dá a um agente,
/// num repositório de uma demanda. Uma demanda tem uma por repositório. Com ela ativa, os turnos
/// dessa demanda rodam na pasta de trabalho (um clone local do repositório) e podem editar e fazer
/// commit lá. Vale até a demanda ser concluída ou descartada, ou o agente sair da equipe.
public struct CodeGrant: Codable, Sendable, Hashable, Identifiable {
    public let id: UUID
    public let demandID: UUID
    public let agentID: AgentID
    /// O nome do repositório na ficha do agente, e a pasta dele quando a liberação nasceu.
    public let repository: String
    public let repositoryPath: String
    /// A pasta irmã onde o agente trabalha (`<repo>-<planeta>-<demanda>`): um clone só dele.
    public let folder: String
    /// `<tipo>/<descrição>` (`fix/corrige-o-login`), criada pelo Helper para esta liberação. As de
    /// antes são `orbita/<planeta>/<demanda>`.
    public let branch: String
    /// A branch padrão do `origin`, de onde a branch saiu e para onde o PR aponta.
    public let baseBranch: String
    public let sites: [String]
    public let createdAt: Date
    public var endedAt: Date?

    public init(
        id: UUID = UUID(), demandID: UUID, agentID: AgentID, repository: String, repositoryPath: String,
        folder: String, branch: String, baseBranch: String, sites: [String] = [], createdAt: Date = Date(),
        endedAt: Date? = nil
    ) {
        self.id = id
        self.demandID = demandID
        self.agentID = agentID
        self.repository = repository
        self.repositoryPath = repositoryPath
        self.folder = folder
        self.branch = branch
        self.baseBranch = baseBranch
        self.sites = sites
        self.createdAt = createdAt
        self.endedAt = endedAt
    }

    public var isActive: Bool { endedAt == nil }

    /// Como o nome de uma branch do Órbita é dito nos avisos.
    public static let branchShape = "<tipo>/<descrição>"
    /// Até onde vai a descrição no nome da branch.
    public static let maxBranchDescription = 48

    /// `fix/corrige-o-login`: o tipo da parte e o título da demanda em minúsculas, sem acento e com
    /// hífen. O título que não deixa nada (só símbolos) dá lugar a `fallback`, a referência da demanda.
    public static func branch(type: ChangeType, title: String, fallback: String) -> String {
        let description = slug(of: title)
        return "\(type.rawValue)/\(description.isEmpty ? fallback : description)"
    }

    /// "Corrige o login (Google)" vira `corrige-o-login-google`: só letras minúsculas sem acento,
    /// números e hífen, cortado numa palavra inteira. O que vem de fora (o título pode ter saído de
    /// uma mensagem) não chega ao git com outro caractere.
    public static func slug(of text: String) -> String {
        let plain = text.folding(options: [.diacriticInsensitive, .caseInsensitive, .widthInsensitive], locale: nil).lowercased()
        var words: [String] = []
        var word = ""
        for character in plain {
            if character.isASCII, character.isLetter || character.isNumber {
                word.append(character)
            } else if !word.isEmpty {
                words.append(word)
                word = ""
            }
        }
        if !word.isEmpty { words.append(word) }
        var slug = ""
        for word in words {
            let longer = slug.isEmpty ? word : "\(slug)-\(word)"
            guard longer.count <= maxBranchDescription else { break }
            slug = longer
        }
        // A primeira palavra sozinha já passa do tamanho: entra cortada.
        if slug.isEmpty, let first = words.first { slug = String(first.prefix(maxBranchDescription)) }
        return slug
    }

    /// Só letras minúsculas, números e hífen, sem começar pelo hífen: o que entra em nome de branch e de pasta.
    public static func isSlug(_ text: String) -> Bool {
        !text.isEmpty && text.first != "-" && text.allSatisfy { $0.isASCII && ($0.isLowercase || $0.isNumber || $0 == "-") }
    }

    /// Se o nome tem o formato das branches que o Órbita cria: `<tipo>/<descrição>`, com o tipo da
    /// lista fechada, ou `orbita/<planeta>/<demanda>`, das liberações de antes. É a conferência do
    /// formato; de quem a branch é diz a liberação gravada, que só o Aprovar cria.
    public static func isWorkBranch(_ name: String) -> Bool {
        let parts = name.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        guard parts.allSatisfy(isSlug) else { return false }
        if parts.count == 2 { return ChangeType(rawValue: parts[0]) != nil }
        return parts.count == 3 && parts[0] == "orbita"
    }

    /// O que nem o agente escreve na pasta de trabalho: a configuração e os ganchos do git dela,
    /// que rodariam comando fora do sandbox na mão de quem usasse a pasta depois.
    public var protectedPaths: [String] {
        let git = (folder as NSString).appendingPathComponent(".git")
        return ["config", "hooks"].map { (git as NSString).appendingPathComponent($0) }
    }
}

/// Um PR de uma demanda (um por repositório), como o GitHub o mostrava na última conferência. O
/// merge é do usuário, no GitHub: o Órbita só abre, atualiza e lê.
public struct PullRequestRef: Codable, Sendable, Hashable {
    public enum State: String, Codable, Sendable {
        case open, merged, closed

        public var label: String {
            switch self {
            case .open: "aberto"
            case .merged: "aceito"
            case .closed: "fechado"
            }
        }
    }

    public var url: String
    public var number: Int?
    public var state: State
    public var branch: String
    /// O repositório da liberação que abriu o PR (o nome na ficha). Vazio no PR gravado antes de a
    /// demanda ter um por repositório: ele é o da única liberação que ela tinha.
    public var repository: String
    /// Quando o estado foi lido pela última vez.
    public var checkedAt: Date
    /// O deploy depois do merge feito pelo Órbita; `nil` no PR aberto, no fechado e no que teve
    /// merge no GitHub.
    public var deploy: Deploy?

    public init(
        url: String, number: Int? = nil, state: State = .open, branch: String, repository: String = "", checkedAt: Date = Date(),
        deploy: Deploy? = nil
    ) {
        self.url = url
        self.number = number
        self.state = state
        self.branch = branch
        self.repository = repository
        self.checkedAt = checkedAt
        self.deploy = deploy
    }

    private enum CodingKeys: String, CodingKey { case url, number, state, branch, repository, checkedAt, deploy }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        url = try container.decode(String.self, forKey: .url)
        number = try container.decodeIfPresent(Int.self, forKey: .number)
        state = try container.decode(State.self, forKey: .state)
        branch = try container.decode(String.self, forKey: .branch)
        repository = try container.decodeIfPresent(String.self, forKey: .repository) ?? ""
        checkedAt = try container.decode(Date.self, forKey: .checkedAt)
        deploy = try container.decodeIfPresent(Deploy.self, forKey: .deploy)
    }

    /// Se o PR é o da liberação: a mesma branch no mesmo repositório (o PR antigo, sem
    /// repositório, casa pela branch).
    public func belongs(to grant: CodeGrant) -> Bool {
        branch == grant.branch && (repository.isEmpty || repository.lowercased() == grant.repository.lowercased())
    }

    /// "PR #12" (ou só "PR", sem o número).
    public var title: String { number.map { "PR #\($0)" } ?? "PR" }

    /// O que rodou no GitHub no commit do merge feito pelo Órbita (os workflows do Actions e os
    /// status do commit, como o da Vercel), lido pelo Helper até tudo terminar. Só lê: o Órbita
    /// não dispara, não refaz e não cancela deploy.
    public struct Deploy: Codable, Sendable, Hashable {
        public enum State: String, Codable, Sendable {
            /// O merge saiu e nada apareceu no commit ainda.
            case waiting
            case running
            case passed
            case failed
            /// Terminou sem falha, mas algum foi cancelado (outro merge passou na frente, por exemplo).
            case cancelled
            /// Nada rodou no commit do merge: o repositório não tem deploy.
            case nothing
            /// O Órbita parou de ler sem ver o fim: passou do prazo ou o GitHub não respondeu.
            case stopped

            public var isWatching: Bool { self == .waiting || self == .running }
        }

        /// Um workflow do Actions, os checks de outro app ou um status do commit.
        public struct Run: Codable, Sendable, Hashable {
            public enum Kind: String, Codable, Sendable { case workflow, check, status }
            public enum State: String, Codable, Sendable {
                case queued, running, passed, failed, cancelled, skipped

                public var isDone: Bool { self != .queued && self != .running }
            }

            /// O nome do workflow, do app ou o contexto do status ("Deploy", "Vercel").
            public var name: String
            public var kind: Kind
            public var state: State
            /// Onde ver no GitHub ou no serviço; `nil` quando não veio.
            public var url: String?

            public init(name: String, kind: Kind, state: State, url: String? = nil) {
                self.name = name
                self.kind = kind
                self.state = state
                self.url = url
            }

            /// "Deploy (Actions)", "Vercel".
            public var label: String { kind == .workflow ? "\(name) (Actions)" : name }
        }

        /// O commit do merge na branch base.
        public var commit: String
        /// A hora do merge.
        public var startedAt: Date
        public var state: State
        public var runs: [Run]
        /// Quando terminou (ou o Órbita parou).
        public var finishedAt: Date?
        /// Por que o Órbita parou, em `stopped`.
        public var problem: String?

        public init(
            commit: String, startedAt: Date, state: State = .waiting, runs: [Run] = [], finishedAt: Date? = nil, problem: String? = nil
        ) {
            self.commit = commit
            self.startedAt = startedAt
            self.state = state
            self.runs = runs
            self.finishedAt = finishedAt
            self.problem = problem
        }

        /// "Deploy (Actions) falhou; Vercel passou": um grupo por estado, o que falhou primeiro.
        public var summary: String {
            let order: [(Run.State, String, String)] = [
                (.failed, "falhou", "falharam"), (.cancelled, "foi cancelado", "foram cancelados"), (.running, "ainda roda", "ainda rodam"),
                (.queued, "está na fila", "estão na fila"), (.passed, "passou", "passaram"), (.skipped, "foi pulado", "foram pulados"),
            ]
            return order.compactMap { state, one, many -> String? in
                let names = runs.filter { $0.state == state }.map(\.label)
                guard let last = names.last else { return nil }
                let listed = names.count == 1 ? last : names.dropLast().joined(separator: ", ") + " e " + last
                return "\(listed) \(names.count == 1 ? one : many)"
            }.joined(separator: "; ")
        }

        /// O que manda abrir: o primeiro que falhou, senão o primeiro que roda, senão o primeiro.
        public var link: String? {
            let order: [Run.State] = [.failed, .cancelled, .running, .queued]
            for state in order { if let url = runs.first(where: { $0.state == state && $0.url != nil })?.url { return url } }
            return runs.first { $0.url != nil }?.url
        }
    }

    /// O número no fim do endereço: `https://github.com/dono/repo/pull/12`.
    public static func number(in url: String) -> Int? {
        let parts = url.split(separator: "/")
        guard parts.count >= 2, parts[parts.count - 2] == "pull" else { return nil }
        return Int(parts[parts.count - 1])
    }
}
