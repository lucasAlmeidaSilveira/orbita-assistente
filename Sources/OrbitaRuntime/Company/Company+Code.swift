import Foundation
import OrbitaCore
import OrbitaProviders

/// O trabalho de código (`docs/ARCHITECTURE.md`, "Código, passo a passo"). Quem tem a habilidade lê os
/// repositórios da ficha sem pedir; para alterar, propõe, e o Aprovar do usuário cria a liberação:
/// um clone local do repositório, numa branch `orbita/<planeta>/<demanda>`. O PR é aberto aqui, fora do sandbox, e o
/// merge é do usuário, no GitHub.
extension Company {
    /// Prazo e teto de rodadas de um turno que trabalha numa pasta de trabalho.
    static let codeTimeout: TimeInterval = 1_800
    static let codeMaxTurns = 200
    /// Quanto do `CLAUDE.md` do repositório entra no SYSTEM.
    static let repositoryInstructionsLimit = 16_000
    /// De quanto em quanto o estado de um PR aberto é lido de novo no GitHub.
    static let pullRequestCheckInterval: TimeInterval = 120

    // MARK: O que o turno pode

    /// O que este turno pode fazer com código. `nil` para quem não tem a habilidade, ou não tem
    /// repositório nem liberação.
    ///
    /// O turno trabalha numa liberação só: a da demanda cuja conversa o trouxe (a primeira do
    /// quadro, se vieram várias; as pendências das outras ficam para o turno seguinte). Um turno
    /// que veio só da conversa direta (do usuário, ou de um pedido do Lume) trabalha na primeira liberação do agente.
    func codeContext(for agent: Agent, pendings: inout [Pending]) async -> TurnAssembler.CodeContext? {
        guard agent.skills.contains(.code) else { return nil }
        var isFolder: ObjCBool = false
        let repositories = agent.repositories.filter {
            FileManager.default.fileExists(atPath: $0.path, isDirectory: &isFolder) && isFolder.boolValue
        }
        var grants: [TurnAssembler.CodeContext.Grant] = []
        for grant in (try? await database.grants.active()) ?? [] where grant.agentID == agent.id {
            guard let demand = try? await database.demands.get(grant.demandID), demand.state.isOpen,
                  FileManager.default.fileExists(atPath: grant.folder) else { continue }
            grants.append(.init(grant: grant, demand: demand))
        }
        grants.sort { Demand.boardOrder($0.demand, $1.demand) }
        guard !repositories.isEmpty || !grants.isEmpty else { return nil }

        let brought = Set(pendings.map(\.conversationID))
        let matching = grants.filter { brought.contains($0.demand.conversationID) }
        var working = matching.first
        if matching.count > 1 {
            let later = Set(matching.dropFirst().map(\.demand.conversationID))
            pendings.removeAll { later.contains($0.conversationID) }
        } else if working == nil, pendings.contains(where: { if case .directMessage = $0.reason { true } else { $0.isLumeRequest } }) {
            working = grants.first
        }
        var context = TurnAssembler.CodeContext(
            repositories: repositories,
            missing: agent.repositories.filter { repository in !repositories.contains(repository) }.map(\.name),
            grants: grants, working: working
        )
        if let working {
            let file = (working.grant.folder as NSString).appendingPathComponent("CLAUDE.md")
            if let text = try? String(contentsOfFile: file, encoding: .utf8) {
                let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
                context.instructions = trimmed.isEmpty ? nil : String(trimmed.prefix(Self.repositoryInstructionsLimit))
            }
        }
        return context
    }

    /// O que o `claude` pode nesse turno, em argumentos e no sandbox. Sem liberação, só lê os
    /// repositórios. Com liberação, cria, edita e roda comandos que escrevem só na pasta de trabalho
    /// (o clone, com o `.git` dele); a pasta original do repositório fica de fora, e a configuração e
    /// os ganchos do git do clone não são de ninguém.
    ///
    /// Com a habilidade Web entram a pesquisa e, quando o turno não traz mensagem de fora, abrir
    /// página em qualquer site.
    static func toolAccess(for code: TurnAssembler.CodeContext?, web: TurnAssembler.Web = .none, home: String) -> ToolRunAccess {
        let denied = ToolRunSetup.protectedPaths(home: home)
        var access = ToolRunAccess(readFolders: code?.repositories.map(\.path) ?? [], deniedReads: denied)
        if let code, let grant = code.working?.grant {
            let original = CodeWorkspace.realPath(grant.repositoryPath)
            access = ToolRunAccess(
                readFolders: code.repositories.map(\.path).filter { CodeWorkspace.realPath($0) != original },
                writeFolders: [grant.folder], sites: grant.sites, edits: true, commands: true, deniedReads: denied,
                protectedWrites: grant.protectedPaths
            )
        }
        access.web = web != .none
        access.fetchesAnySite = web == .open
        return access
    }

    /// Roda o turno com ferramentas (as de arquivo, a web ou as duas). A pasta da execução é a pasta
    /// de trabalho, no trabalho de código; sem liberação, uma pasta vazia que sai no fim.
    func runToolTurn(
        of agent: Agent, prompt: TurnAssembler.AgentPrompt, code: TurnAssembler.CodeContext?, web: TurnAssembler.Web = .none,
        reading folders: [String] = [], images: [PromptImage] = []
    ) async throws -> ToolRun<TurnOutput> {
        var folder: URL
        var scratch: URL?
        if let grant = code?.working?.grant {
            folder = URL(fileURLWithPath: grant.folder, isDirectory: true)
        } else {
            let root = ToolRunSetup.root()
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            folder = root.appendingPathComponent(UUID().uuidString, isDirectory: true)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
            scratch = folder
        }
        defer { if let scratch { ToolRunSetup.remove(scratch) } }
        let writes = code?.working != nil
        var access = Self.toolAccess(for: code, web: web, home: NSHomeDirectory())
        // As pastas das skills da ficha: só leitura, como os repositórios.
        access.readFolders += folders.filter { !access.readFolders.contains($0) }
        let request = ToolRunRequest(
            model: agent.model.model, effort: agent.model.effort, system: prompt.system + "\n\n" + prompt.suffix,
            user: prompt.user, schema: TurnOutput.jsonSchema, workingDirectory: folder,
            access: access,
            timeout: writes ? Self.codeTimeout : Self.turnTimeout,
            maxTurns: writes ? Self.codeMaxTurns : ToolRunRequest.defaultMaxTurns,
            images: images
        )
        return try await metered(account: agent.id, purpose: .chat).runTools(request, returning: TurnOutput.self)
    }

    /// "3 arquivos criados ou editados, 5 comandos (1 negado)"
    static func workSummary(_ uses: [ToolUse]) -> String? {
        let edits = uses.filter { ["Write", "Edit"].contains($0.tool) && $0.outcome == .ok }.count
        let commands = uses.filter { $0.tool == "Bash" }
        let denied = uses.filter { $0.outcome == .denied }.count
        guard edits > 0 || !commands.isEmpty || denied > 0 else { return nil }
        var parts: [String] = []
        if edits > 0 { parts.append(edits == 1 ? "1 arquivo criado ou editado" : "\(edits) criações e edições de arquivo") }
        if !commands.isEmpty { parts.append(commands.count == 1 ? "1 comando" : "\(commands.count) comandos") }
        if denied > 0 { parts.append(denied == 1 ? "1 uso de ferramenta negado" : "\(denied) usos de ferramenta negados") }
        return parts.joined(separator: ", ")
    }

    // MARK: A proposta

    private func repository(named name: String, of agent: Agent) -> AgentRepository? {
        let wanted = name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return agent.repositories.first { $0.name.lowercased() == wanted }
    }

    /// A proposta de alteração de código, já conferida. O cartão vai para a conversa da demanda.
    func codeProposal(_ request: CodeChange, for demand: Demand, in conversation: Conversation, by author: Agent) async -> Proposal {
        let change = request.normalized
        var problem = change.problem
        if !author.skills.contains(.code) {
            problem = "Só quem tem a habilidade Código propõe alteração de código."
        } else if problem == nil {
            if repository(named: change.repository, of: author) == nil {
                let names = author.repositories.map(\.name).joined(separator: ", ")
                problem = "“\(change.repository)” não está nos seus repositórios" + (names.isEmpty ? "." : " (\(names)).")
            } else if !demand.state.isOpen {
                problem = "A demanda \(demand.ref) já foi fechada."
            } else if let assignee = demand.assignee, assignee != author.id {
                problem = "A demanda \(demand.ref) é de \(name(of: .agent(assignee)))."
            } else if let grant = try? await database.grants.active(of: demand.id) {
                problem = grant.agentID == author.id && grant.repository.lowercased() == change.repository.lowercased()
                    ? "Você já tem a liberação de código da \(demand.ref): trabalhe na pasta de trabalho."
                    : "A demanda \(demand.ref) já tem uma liberação de código (\(grant.repository)). Outro repositório pede outra demanda."
            }
        }
        return Proposal(
            conversationID: conversation.id, demandID: demand.id, author: .agent(author.id), kind: .code(change),
            // O título é o da demanda; o detalhe diz onde: "orbita-assistente → branch orbita/io/d4".
            title: demand.title,
            detail: change.repository.isEmpty
                ? "" : "\(change.repository) → branch \(CodeGrant.branch(planet: author.handle, demand: demand.ref))",
            state: problem == nil ? .pending : .failed, note: problem, createdAt: now(), resolvedAt: problem == nil ? nil : now()
        )
    }

    /// O Aprovar de uma proposta de código: confere de novo, atualiza o repositório, cria a pasta de trabalho
    /// e guarda a liberação. A demanda passa a ser de quem propôs, em andamento.
    func grantCode(_ proposal: Proposal, _ change: CodeChange) async throws -> (Proposal.State, String?) {
        guard case .agent(let author) = proposal.author, let agent = agents.first(where: { $0.id == author }) else {
            return (.expired, "Esse agente não existe mais.")
        }
        guard agent.skills.contains(.code), let repository = repository(named: change.repository, of: agent) else {
            return (.failed, "\(agent.planet) não tem mais “\(change.repository)” na ficha.")
        }
        guard let demandID = proposal.demandID, let demand = try await database.demands.get(demandID), demand.state.isOpen else {
            return (.expired, "A demanda já foi fechada.")
        }
        if let assignee = demand.assignee, assignee != agent.id {
            return (.expired, "A demanda \(demand.ref) agora é de \(name(of: .agent(assignee))).")
        }
        if try await database.grants.active(of: demand.id) != nil {
            return (.expired, "A demanda \(demand.ref) já tem uma liberação de código.")
        }
        let prepared: CodeWorkspace.Prepared
        do {
            prepared = try await workspaces.prepare(repository: repository.path, planet: agent.handle, demand: demand.ref)
        } catch let failure as CommandFailure {
            return (.failed, failure.text)
        }
        let grant = CodeGrant(
            demandID: demand.id, agentID: agent.id, repository: repository.name,
            repositoryPath: CodeWorkspace.realPath(repository.path), folder: prepared.folder, branch: prepared.branch,
            baseBranch: prepared.baseBranch, sites: change.sites, createdAt: now()
        )
        try await database.grants.insert(grant)
        let network = grant.sites.isEmpty ? "Sem rede." : "Rede só para \(grant.sites.joined(separator: ", "))."
        await notice(
            "Liberação de código para \(agent.planet): \(grant.repository), na branch \(grant.branch) (a partir de "
                + "\(grant.baseBranch)), pasta de trabalho \(grant.folder). \(network) O merge continua seu, no GitHub.",
            in: demand.conversationID
        )
        // Aprovar a alteração é dar a demanda a quem propôs.
        var start = DemandChange(state: .inProgress)
        if demand.assignee == nil { start.assignee = .agent(agent.id) }
        _ = try? await changeDemand(demand, start, by: .user)
        return (.approved, nil)
    }

    // MARK: O PR

    /// O pedido de PR da saída do turno: só vale com liberação ativa do agente nessa demanda. O
    /// Helper confere a branch, sobe e abre o PR; a demanda passa a "pede você", com o link na conversa.
    func openPullRequest(
        _ request: TurnOutput.PullRequest, for demand: Demand, of agent: Agent, turn: UUID, into applied: inout Applied
    ) async {
        guard let grant = try? await database.grants.active(of: demand.id), grant.agentID == agent.id else {
            applied.refuse("PR da \(demand.ref): você não tem liberação de código ativa nessa demanda. Mande a proposta de código primeiro.")
            return
        }
        do {
            let opened = try await pullRequests.open(grant, title: request.title, body: request.body, now: now())
            var current = (try? await database.demands.get(demand.id)) ?? demand
            current.pullRequest = opened.ref
            current.updatedAt = now()
            try await database.demands.update(current)
            let commits = opened.commits == 1 ? "1 commit" : "\(opened.commits) commits"
            await notice(
                opened.created
                    ? "\(opened.ref.title) aberto por \(agent.planet): \(opened.ref.url)\n\(grant.branch) → \(grant.baseBranch), \(commits). O merge é seu, no GitHub."
                    : "\(opened.ref.title) atualizado por \(agent.planet) (\(commits) na branch): \(opened.ref.url)",
                in: demand.conversationID, turn: turn
            )
            await progress(in: demand.conversationID)
            if current.state != .needsYou {
                _ = try? await changeDemand(current, DemandChange(state: .needsYou), by: .agent(agent.id), turn: turn)
            }
            applied.touched.insert(demand.conversationID)
        } catch {
            applied.refuse("PR da \(demand.ref): \(Self.text(of: error))")
        }
    }

    /// Depois de um turno na pasta de trabalho de uma demanda que já tem PR aberto: os commits novos sobem
    /// sem o agente pedir de novo.
    func pushReview(of grant: CodeGrant, by agent: Agent, turn: UUID, into applied: inout Applied) async {
        guard let demand = try? await database.demands.get(grant.demandID), let request = demand.pullRequest,
              request.state == .open, (try? await database.grants.active(of: demand.id))?.id == grant.id else { return }
        do {
            let pushed = try await pullRequests.push(grant)
            guard pushed > 0 else { return }
            await notice(
                "\(agent.planet) subiu \(pushed == 1 ? "1 commit novo" : "\(pushed) commits novos") para o \(request.title): \(request.url)",
                in: demand.conversationID, turn: turn
            )
            applied.touched.insert(demand.conversationID)
        } catch {
            applied.refuse("Os commits novos da \(demand.ref) não subiram: \(Self.text(of: error))")
        }
    }

    /// Lê no GitHub como está o PR aberto da demanda e grava o que mudou. Quando ele foi aceito ou
    /// fechado, a conversa fica sabendo e, com `telling`, o responsável acorda para concluir.
    /// Sem resposta do GitHub, fica como estava.
    @discardableResult
    func refreshPullRequest(of demand: Demand, force: Bool = false, telling: Bool = true) async -> Demand {
        guard let request = demand.pullRequest, request.state == .open,
              force || now().timeIntervalSince(request.checkedAt) >= Self.pullRequestCheckInterval else { return demand }
        return (try? await readPullRequest(of: demand, telling: telling)) ?? demand
    }

    private func readPullRequest(of demand: Demand, telling: Bool) async throws -> Demand {
        guard var request = demand.pullRequest else { return demand }
        let state = try await pullRequests.state(of: request)
        var current = try await database.demands.get(demand.id) ?? demand
        request.state = state
        request.checkedAt = now()
        current.pullRequest = request
        try await database.demands.update(current)
        guard state != .open else { return current }
        await notice(
            state == .merged
                ? "O \(request.title) foi aceito no GitHub: o merge está feito."
                : "O \(request.title) foi fechado no GitHub sem merge.",
            in: current.conversationID
        )
        if telling, let assignee = current.assignee {
            try? await tell(assignee, .demandChanged(demand: current.id, conversation: current.conversationID), unless: .user)
        }
        await broadcastConversation(current.conversationID)
        await broadcastSnapshot()
        return current
    }

    /// O pedido da tela ("Conferir" no PR da demanda).
    func refreshPullRequest(_ id: UUID) async throws -> CompanyResponse {
        guard let demand = try await database.demands.get(id) else { return .failure(message: "Essa demanda não existe mais.") }
        guard let request = demand.pullRequest else { return .failure(message: "Essa demanda não tem PR.") }
        if request.state == .open {
            do {
                _ = try await readPullRequest(of: demand, telling: true)
            } catch {
                return .failure(message: Self.text(of: error))
            }
        }
        guard let detail = try await detail(of: demand.conversationID) else { return .failure(message: Self.unknownConversation) }
        return .conversation(detail)
    }

    /// Confere os PRs abertos, um por vez, sem segurar quem pediu a lista.
    func refreshOpenPullRequests() {
        guard pullRequestCheck == nil else { return }
        pullRequestCheck = Task { [weak self] in
            await self?.checkOpenPullRequests()
        }
    }

    private func checkOpenPullRequests() async {
        await beginChange()
        defer {
            pullRequestCheck = nil
            endChange()
        }
        for demand in (try? await database.demands.open()) ?? [] where demand.pullRequest?.state == .open {
            guard !Task.isCancelled else { return }
            await refreshPullRequest(of: demand)
        }
    }

    // MARK: O fim da liberação

    /// Encerra a liberação da demanda e manda a pasta de trabalho para o Lixo. A branch fica no repositório.
    func endGrant(of demand: Demand, because reason: String) async {
        guard let grant = try? await database.grants.active(of: demand.id) else { return }
        guard (try? await database.grants.end(grant.id, at: now())) != nil else { return }
        let left = await workspaces.remove(grant)
        let folder = left.map { "A pasta \(grant.folder) ficou (\($0)): apague quando quiser." }
            ?? "A pasta de trabalho foi para o Lixo; a branch \(grant.branch) fica no repositório."
        await notice("Liberação de código encerrada: \(reason). \(folder)", in: demand.conversationID)
    }

    /// O agente saiu da equipe: as liberações dele terminam.
    func endGrants(of agent: Agent) async {
        for grant in (try? await database.grants.active()) ?? [] where grant.agentID == agent.id {
            guard let demand = try? await database.demands.get(grant.demandID) else { continue }
            await endGrant(of: demand, because: "\(agent.planet) saiu da equipe")
        }
    }

    // MARK: A ficha

    /// Por que um repositório novo da ficha não serve; `nil` quando todos servem. Só os que
    /// mudaram são conferidos.
    func repositoryProblem(in edited: Agent, from current: Agent) async -> AgentIssue? {
        for repository in edited.repositories where !current.repositories.contains(repository) {
            guard await workspaces.isRepository(repository.path) else {
                return AgentIssue(field: "repositories", message: "“\(repository.path)” não é a raiz de um repositório git.")
            }
        }
        return nil
    }
}
