import Foundation

/// O que um agente com a habilidade Código pede para mudar num repositório. Vira o cartão
/// "alteração de código": sem o Aprovar do usuário, o agente só lê.
public struct CodeChange: Codable, Sendable, Hashable {
    /// O nome do repositório, como está na ficha do agente.
    public var repository: String
    /// O que muda.
    public var summary: String
    /// Como ele vai fazer, passo a passo.
    public var plan: String
    /// Como ele vai testar.
    public var testing: String
    /// Os sites que os comandos alcançam (normalmente nenhum).
    public var sites: [String]

    public init(repository: String, summary: String, plan: String = "", testing: String = "", sites: [String] = []) {
        self.repository = repository
        self.summary = summary
        self.plan = plan
        self.testing = testing
        self.sites = sites
    }

    public static let maxSummary = 600
    public static let maxPlan = 4_000
    public static let maxTesting = 1_000
    public static let maxSites = 8

    /// O pedido com os textos aparados e os sites reduzidos ao domínio, sem repetição.
    public var normalized: CodeChange {
        func trim(_ text: String) -> String { text.trimmingCharacters(in: .whitespacesAndNewlines) }
        var sites: [String] = []
        for site in self.sites.map(Self.domain) where !site.isEmpty && !sites.contains(site) { sites.append(site) }
        return CodeChange(
            repository: trim(repository), summary: trim(summary), plan: trim(plan), testing: trim(testing), sites: sites
        )
    }

    /// Por que o pedido (já normalizado) não pode virar cartão; `nil` quando pode.
    public var problem: String? {
        if repository.isEmpty { return "A proposta de código não diz o repositório." }
        if summary.isEmpty { return "A proposta de código não diz o que muda." }
        if summary.count > Self.maxSummary { return "O resumo passa de \(Self.maxSummary) caracteres." }
        if plan.isEmpty { return "A proposta de código veio sem o plano." }
        if plan.count > Self.maxPlan { return "O plano passa de \(Self.maxPlan) caracteres." }
        if testing.isEmpty { return "A proposta de código não diz como vai testar." }
        if testing.count > Self.maxTesting { return "O texto de como testar passa de \(Self.maxTesting) caracteres." }
        if sites.count > Self.maxSites { return "Só \(Self.maxSites) sites por proposta." }
        if let bad = sites.first(where: { !Self.isDomain($0) }) { return "“\(bad)” não é um domínio." }
        return nil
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

/// A liberação de código: o que o Aprovar de uma proposta de alteração dá a um agente, numa
/// demanda. Com ela ativa, os turnos dessa demanda rodam na pasta de trabalho (um clone local do
/// repositório) e podem editar e fazer commit lá. Vale até a demanda ser concluída, descartada ou
/// trocar de responsável.
public struct CodeGrant: Codable, Sendable, Hashable, Identifiable {
    public let id: UUID
    public let demandID: UUID
    public let agentID: AgentID
    /// O nome do repositório na ficha do agente, e a pasta dele quando a liberação nasceu.
    public let repository: String
    public let repositoryPath: String
    /// A pasta irmã onde o agente trabalha (`<repo>-<planeta>-<demanda>`): um clone só dele.
    public let folder: String
    /// `orbita/<planeta>/<demanda>`.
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

    /// O começo de toda branch que o Órbita cria. Nada sobe fora dele.
    public static let branchPrefix = "orbita/"

    /// `orbita/io/d12`
    public static func branch(planet handle: String, demand ref: String) -> String {
        "\(branchPrefix)\(handle)/\(ref)"
    }

    /// O que nem o agente escreve na pasta de trabalho: a configuração e os ganchos do git dela,
    /// que rodariam comando fora do sandbox na mão de quem usasse a pasta depois.
    public var protectedPaths: [String] {
        let git = (folder as NSString).appendingPathComponent(".git")
        return ["config", "hooks"].map { (git as NSString).appendingPathComponent($0) }
    }
}

/// O PR de uma demanda, como o GitHub o mostrava na última conferência. O merge é do usuário, no
/// GitHub: o Órbita só abre, atualiza e lê.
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
    /// Quando o estado foi lido pela última vez.
    public var checkedAt: Date

    public init(url: String, number: Int? = nil, state: State = .open, branch: String, checkedAt: Date = Date()) {
        self.url = url
        self.number = number
        self.state = state
        self.branch = branch
        self.checkedAt = checkedAt
    }

    /// "PR #12" (ou só "PR", sem o número).
    public var title: String { number.map { "PR #\($0)" } ?? "PR" }

    /// O número no fim do endereço: `https://github.com/dono/repo/pull/12`.
    public static func number(in url: String) -> Int? {
        let parts = url.split(separator: "/")
        guard parts.count >= 2, parts[parts.count - 2] == "pull" else { return nil }
        return Int(parts[parts.count - 1])
    }
}
