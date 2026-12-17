import Foundation
import OrbitaConnectors
import OrbitaCore
import OrbitaProviders

/// O trabalho de código (`docs/ARCHITECTURE.md`, "Código, passo a passo"). Quem tem a habilidade lê os
/// repositórios da ficha sem pedir; para alterar, o responsável da demanda manda um cartão só, com uma
/// parte por repositório e quem altera cada um, e o Aprovar do usuário cria a liberação de cada parte:
/// um clone local do repositório, numa branch nova `<tipo>/<descrição>`. Os PRs (um por repositório)
/// são abertos aqui, fora do sandbox, e o merge é do usuário: pelo painel Revisar PR, com o clique
/// dele, ou no GitHub.
extension Company {
    /// Prazo e teto de rodadas de um turno que trabalha numa pasta de trabalho.
    static let codeTimeout: TimeInterval = 1_800
    static let codeMaxTurns = 200
    /// O mesmo com o modelo do Kaggle: cada passo leva dezenas de segundos, e a janela dele é pequena.
    static let kaggleCodeTimeout: TimeInterval = 3_600
    static let kaggleMaxTurns = 20
    static let kaggleCodeMaxTurns = 60
    /// Quanto do `CLAUDE.md` do repositório entra no SYSTEM.
    static let repositoryInstructionsLimit = 16_000
    /// De quanto em quanto o estado de um PR aberto é lido de novo no GitHub.
    static let pullRequestCheckInterval: TimeInterval = 120

    // MARK: O que o turno pode

    /// O que este turno pode fazer com código. `nil` para quem não tem a habilidade, ou não tem
    /// repositório nem liberação.
    ///
    /// O turno trabalha nas liberações de uma demanda só (as do agente nela, uma por repositório):
    /// a demanda cuja conversa o trouxe (a primeira do quadro, se vieram várias; as pendências das
    /// outras ficam para o turno seguinte). Um turno que veio só da conversa direta (do usuário, ou
    /// de um pedido do Lume) trabalha na primeira demanda com liberação do agente.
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
        // As liberações da mesma demanda ficam juntas, na ordem em que nasceram.
        grants.sort { left, right in
            left.demand.id == right.demand.id ? left.grant.createdAt < right.grant.createdAt : Demand.boardOrder(left.demand, right.demand)
        }
        guard !repositories.isEmpty || !grants.isEmpty else { return nil }

        let brought = Set(pendings.map(\.conversationID))
        let matching = grants.filter { brought.contains($0.demand.conversationID) }
        var demand = matching.first?.demand.id
        if let demand {
            let later = Set(matching.filter { $0.demand.id != demand }.map(\.demand.conversationID))
            pendings.removeAll { later.contains($0.conversationID) }
        } else if pendings.contains(where: { if case .directMessage = $0.reason { true } else { $0.isLumeRequest } }) {
            demand = grants.first?.demand.id
        }
        var context = TurnAssembler.CodeContext(
            repositories: repositories,
            missing: agent.repositories.filter { repository in !repositories.contains(repository) }.map(\.name),
            grants: grants, working: grants.filter { $0.demand.id == demand }
        )
        // A base de cada pasta de trabalho, lida do GitHub agora: o agente vê se ela andou e se dá
        // conflito, e traz para a branch sem esperar o usuário.
        for index in context.working.indices {
            context.working[index].base = await workspaces.baseStatus(context.working[index].grant)
        }
        // O `CLAUDE.md` de cada pasta de trabalho, dividindo o espaço entre elas.
        let room = Self.repositoryInstructionsLimit / max(context.working.count, 1)
        for item in context.working {
            let file = (item.grant.folder as NSString).appendingPathComponent("CLAUDE.md")
            guard let text = try? String(contentsOfFile: file, encoding: .utf8) else { continue }
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty {
                context.instructions.append(.init(repository: item.grant.repository, text: String(trimmed.prefix(room))))
            }
        }
        return context
    }

    /// O que o `claude` pode nesse turno, em argumentos e no sandbox. Sem liberação, só lê os
    /// repositórios. Com liberação, cria, edita e roda comandos que escrevem só nas pastas de
    /// trabalho da demanda (os clones, com o `.git` de cada um); as pastas originais dos repositórios
    /// ficam de fora, e a configuração e os ganchos do git dos clones não são de ninguém.
    ///
    /// Instalar dependência, compilar e testar é do agente, sem depender do usuário: os comandos
    /// alcançam os registros de pacotes e as portas deste Mac, e guardam o que baixam em `packageCache`.
    ///
    /// Com a habilidade Web entram a pesquisa e, quando o turno não traz mensagem de fora, abrir
    /// página em qualquer site.
    static func toolAccess(
        for code: TurnAssembler.CodeContext?, web: TurnAssembler.Web = .none, home: String, packageCache: String? = nil
    ) -> ToolRunAccess {
        let denied = ToolRunSetup.protectedPaths(home: home)
        var access = ToolRunAccess(readFolders: code?.repositories.map(\.path) ?? [], deniedReads: denied)
        if let code, !code.working.isEmpty {
            let grants = code.working.map(\.grant)
            let originals = Set(grants.map { CodeWorkspace.realPath($0.repositoryPath) })
            var sites: [String] = []
            for site in grants.flatMap(\.sites) where !sites.contains(site) { sites.append(site) }
            access = ToolRunAccess(
                readFolders: code.repositories.map(\.path).filter { !originals.contains(CodeWorkspace.realPath($0)) },
                writeFolders: grants.map(\.folder), sites: sites, edits: true, commands: true, deniedReads: denied,
                protectedWrites: grants.flatMap(\.protectedPaths), commandSites: PackageRegistries.hosts, localNetwork: true,
                packageCache: packageCache
            )
        }
        access.web = web != .none
        access.fetchesAnySite = web == .open
        return access
    }

    /// A pasta dos pacotes, pronta; `nil` quando não deu para criar: cada gerenciador usa o que achar.
    private func packageCache() -> String? {
        guard let path = codeTools.packageCache else { return nil }
        do {
            return try ToolRunSetup.preparePackageCache(at: path)
        } catch {
            Self.log.error("a pasta dos pacotes não foi criada: \(error.localizedDescription, privacy: .public)")
            return nil
        }
    }

    /// O Docker num turno de código. Um container tem a internet inteira, então ele fica de fora do
    /// turno que traz texto de fora, como abrir página e as rotas de API.
    func dockerState(withOutside: Bool) -> TurnAssembler.CodeContext.Docker {
        if codeTools.docker == nil || codeTools.packageCache == nil { return .missing }
        return withOutside ? .offWithOutside : .available
    }

    /// Roda o turno com ferramentas (as de arquivo, a web ou as duas). A execução começa numa pasta
    /// vazia que sai no fim; as pastas de trabalho entram ao lado dela, com escrita. O Docker é o da
    /// portaria do turno, que apaga no fim o que ele subiu.
    func runToolTurn(
        of agent: Agent, on engine: ModelEngine = .claude, prompt: TurnAssembler.AgentPrompt, code: TurnAssembler.CodeContext?, web: TurnAssembler.Web = .none,
        reading folders: [String] = [], images: [PromptImage] = []
    ) async throws -> ToolRun<TurnOutput> {
        let root = ToolRunSetup.root()
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let folder = root.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { ToolRunSetup.remove(folder) }
        let writes = !(code?.working.isEmpty ?? true)
        var access = Self.toolAccess(for: code, web: web, home: NSHomeDirectory(), packageCache: writes ? packageCache() : nil)
        // As pastas das skills da ficha: só leitura, como os repositórios.
        access.readFolders += folders.filter { !access.readFolders.contains($0) }
        var gate: DockerGate?
        if writes, access.packageCache != nil, code?.docker == .available, let host = codeTools.docker {
            do {
                gate = try DockerGate(host: host, folder: root, folders: access.writeFolders)
                access.dockerSocket = gate?.path
            } catch {
                Self.log.error("a portaria do Docker não abriu")
            }
        }
        let request = ToolRunRequest(
            model: agent.model.model, effort: agent.model.effort, system: prompt.system,
            user: prompt.user, schema: prompt.schema, workingDirectory: folder,
            access: access,
            timeout: writes
                ? (engine.isKaggle ? Self.kaggleCodeTimeout : Self.codeTimeout)
                : Self.timeout(Self.turnTimeout, with: engine),
            maxTurns: writes
                ? (engine.isKaggle ? Self.kaggleCodeMaxTurns : Self.codeMaxTurns)
                : (engine.isKaggle ? Self.kaggleMaxTurns : ToolRunRequest.defaultMaxTurns),
            images: images
        )
        do {
            let run = try await metered(account: agent.id, purpose: .chat).runTools(request, returning: TurnOutput.self)
            await gate?.close()
            return run
        } catch {
            await gate?.close()
            throw error
        }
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

    /// A proposta de alteração de código, já conferida: um cartão só para a demanda, com uma parte
    /// por repositório. Só o responsável manda (ou quem pega a demanda sem responsável); cada parte
    /// diz quem altera o repositório, e esse agente precisa de Código e do repositório na ficha. O
    /// cartão vai para a conversa da demanda.
    func codeProposal(
        _ requests: [TurnOutput.CodePartRequest], for demand: Demand, in conversation: Conversation, by author: Agent
    ) async -> Proposal {
        var problem: String?
        var parts: [CodePart] = []
        for request in requests {
            let name = request.agent.trimmingCharacters(in: CharacterSet(charactersIn: "@ \n\t"))
            var worker = author
            if !name.isEmpty {
                if let found = agent(named: name) {
                    worker = found
                } else {
                    problem = problem ?? "Não existe agente chamado “\(name)”."
                }
            }
            parts.append(CodePart(
                agent: worker.id, repository: request.repository, summary: request.summary, plan: request.plan,
                testing: request.testing, sites: request.sites, type: request.type
            ))
        }
        let change = CodeChange(parts: parts).normalized
        problem = problem ?? change.problem
        if !author.skills.contains(.code) {
            problem = "Só quem tem a habilidade Código propõe alteração de código."
        } else if problem == nil {
            problem = await codeProblem(of: change, in: demand, by: author)
        }
        return Proposal(
            conversationID: conversation.id, demandID: demand.id, author: .agent(author.id), kind: .code(change),
            // O título é o da demanda, e é dele que sai o nome da branch; o detalhe diz onde, uma linha
            // por parte: "orbita-assistente → branch fix/corrige-o-login".
            title: demand.title,
            detail: change.parts.filter { !$0.repository.isEmpty }.map { part in
                "\(part.repository) → branch \(CodeGrant.branch(type: part.type, title: demand.title, fallback: demand.ref))"
            }.joined(separator: "\n"),
            state: problem == nil ? .pending : .failed, note: problem, createdAt: now(), resolvedAt: problem == nil ? nil : now()
        )
    }

    /// Por que as partes não podem valer nesta demanda, agora; `nil` quando podem. Serve à proposta e ao Aprovar.
    private func codeProblem(of change: CodeChange, in demand: Demand, by author: Agent) async -> String? {
        if !demand.state.isOpen { return "A demanda \(demand.ref) já foi fechada." }
        if let assignee = demand.assignee, assignee != author.id {
            return "A proposta de código da \(demand.ref) é de \(name(of: .agent(assignee))), que é o responsável: mande a sua parte "
                + "(repositório, o que muda, o plano e como testar) para ele na conversa da demanda, e ele junta no cartão."
        }
        let active = (try? await database.grants.active(of: demand.id)) ?? []
        for part in change.parts {
            guard let worker = agents.first(where: { $0.id == part.agent }) else { return "\(part.agent.rawValue) não está mais na equipe." }
            let whose = worker.id == author.id ? "seus repositórios" : "repositórios de \(worker.planet)"
            if !worker.skills.contains(.code) { return "\(worker.planet) não tem a habilidade Código." }
            if repository(named: part.repository, of: worker) == nil {
                let names = worker.repositories.map(\.name).joined(separator: ", ")
                return "“\(part.repository)” não está nos \(whose)" + (names.isEmpty ? "." : " (\(names)).")
            }
            if let grant = active.first(where: { $0.repository.lowercased() == part.repository.lowercased() }) {
                return grant.agentID == worker.id
                    ? "\(worker.id == author.id ? "Você já tem" : "\(worker.planet) já tem") a liberação de “\(grant.repository)” na \(demand.ref): "
                        + "o trabalho segue na pasta de trabalho, sem cartão novo."
                    : "“\(grant.repository)” já tem liberação na \(demand.ref), com \(name(of: .agent(grant.agentID))): quem tem segue nela."
            }
        }
        return nil
    }

    /// O Aprovar de uma proposta de código: confere de novo cada parte, atualiza cada repositório,
    /// cria as pastas de trabalho e guarda as liberações, todas ou nenhuma. A demanda passa a ser de
    /// quem propôs (se estava sem responsável), em andamento, e quem tem parte é chamado na conversa.
    func grantCode(_ proposal: Proposal, _ change: CodeChange) async throws -> (Proposal.State, String?) {
        guard case .agent(let author) = proposal.author, let lead = agents.first(where: { $0.id == author }) else {
            return (.expired, "Esse agente não existe mais.")
        }
        guard let demandID = proposal.demandID, let demand = try await database.demands.get(demandID), demand.state.isOpen else {
            return (.expired, "A demanda já foi fechada.")
        }
        if let assignee = demand.assignee, assignee != lead.id {
            return (.expired, "A demanda \(demand.ref) agora é de \(name(of: .agent(assignee))).")
        }
        let active = try await database.grants.active(of: demand.id)
        var work: [(agent: Agent, repository: AgentRepository, part: CodePart)] = []
        for part in change.parts {
            guard let worker = agents.first(where: { $0.id == part.agent }) else {
                return (.expired, "\(part.agent.rawValue) não está mais na equipe.")
            }
            guard worker.skills.contains(.code), let repository = repository(named: part.repository, of: worker) else {
                return (.failed, "\(worker.planet) não tem mais “\(part.repository)” na ficha.")
            }
            if active.contains(where: { $0.repository.lowercased() == repository.name.lowercased() }) {
                return (.expired, "“\(repository.name)” já tem liberação na \(demand.ref).")
            }
            work.append((worker, repository, part))
        }
        // Todas as pastas de trabalho ou nenhuma: a parte que falha desfaz as que já tinham saído.
        var grants: [CodeGrant] = []
        for item in work {
            do {
                // O nome sai do título que o cartão mostrou, o da demanda quando a proposta nasceu.
                let prepared = try await workspaces.prepare(
                    repository: item.repository.path, planet: item.agent.handle, demand: demand.ref,
                    branch: CodeGrant.branch(type: item.part.type, title: proposal.title, fallback: demand.ref)
                )
                grants.append(CodeGrant(
                    demandID: demand.id, agentID: item.agent.id, repository: item.repository.name,
                    repositoryPath: CodeWorkspace.realPath(item.repository.path), folder: prepared.folder, branch: prepared.branch,
                    baseBranch: prepared.baseBranch, sites: item.part.sites, createdAt: now()
                ))
            } catch {
                for grant in grants { await workspaces.undo(grant) }
                guard let failure = error as? CommandFailure else { throw error }
                return (.failed, work.count == 1 ? failure.text : "\(item.repository.name): \(failure.text)")
            }
        }
        for grant in grants { try await database.grants.insert(grant) }

        let lines = grants.map { grant in
            let network = "rede só para os registros de pacotes" + (grant.sites.isEmpty ? "" : " e \(grant.sites.joined(separator: ", "))")
            return "\(name(of: .agent(grant.agentID))): \(grant.repository), na branch \(grant.branch) (a partir de \(grant.baseBranch)), "
                + "pasta de trabalho \(grant.folder), \(network)."
        }
        let text = grants.count == 1
            ? "Liberação de código para \(lines[0]) O merge continua seu."
            : "Liberação de código da \(demand.ref), uma por repositório:\n" + lines.map { "- \($0)" }.joined(separator: "\n")
                + "\nUm PR por repositório; os merges continuam seus."
        // Quem tem parte e não propôs é chamado: acorda e trabalha na conversa da demanda. Quem propôs
        // já fica sabendo pela resposta à proposta.
        var called: [AgentID] = []
        for grant in grants where grant.agentID != lead.id && !called.contains(grant.agentID) { called.append(grant.agentID) }
        if let conversation = try await database.conversations.get(demand.conversationID) {
            try await post(text, by: .system, in: conversation, mentions: called)
        }
        // Aprovar a alteração é dar a demanda a quem propôs, se ela não tinha responsável.
        var start = DemandChange(state: .inProgress)
        if demand.assignee == nil { start.assignee = .agent(lead.id) }
        _ = try? await changeDemand(demand, start, by: proposal.isAutomatic ? .system : .user)
        return (.approved, nil)
    }

    // MARK: O PR

    /// A liberação ativa do agente na demanda que o pedido de PR aponta: pelo repositório, ou a
    /// única dele, quando o pedido não diz.
    private func grant(for request: TurnOutput.PullRequest, in demand: Demand, of agent: Agent) async -> Result<CodeGrant, DemandProblem> {
        let mine = ((try? await database.grants.active(of: demand.id)) ?? []).filter { $0.agentID == agent.id }
        guard !mine.isEmpty else {
            return .failure(DemandProblem(text: "PR da \(demand.ref): você não tem liberação de código ativa nessa demanda. A proposta de código vem antes."))
        }
        let wanted = request.repository.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if wanted.isEmpty {
            guard mine.count == 1 else {
                let names = mine.map(\.repository).joined(separator: ", ")
                return .failure(DemandProblem(text: "PR da \(demand.ref): você tem liberação em mais de um repositório (\(names)); diga qual em \"repository\"."))
            }
            return .success(mine[0])
        }
        guard let grant = mine.first(where: { $0.repository.lowercased() == wanted }) else {
            return .failure(DemandProblem(text: "PR da \(demand.ref): você não tem liberação em “\(request.repository)”."))
        }
        return .success(grant)
    }

    /// Um pedido de PR da saída do turno: só vale com liberação ativa do agente nesse repositório da
    /// demanda. O Helper confere a branch, sobe e abre o PR, com o link na conversa; a demanda passa a
    /// "pede você" quando cada liberação dela tem o seu PR.
    /// Devolve a liberação que o pedido apontou, mesmo quando subir falhou.
    @discardableResult
    func openPullRequest(
        _ request: TurnOutput.PullRequest, for demand: Demand, of agent: Agent, turn: UUID, into applied: inout Applied
    ) async -> CodeGrant? {
        let grant: CodeGrant
        switch await self.grant(for: request, in: demand, of: agent) {
        case .success(let found): grant = found
        case .failure(let problem):
            applied.refuse(problem.text)
            return nil
        }
        do {
            let opened = try await pullRequests.open(grant, title: request.title, body: request.body, now: now())
            var current = (try? await database.demands.get(demand.id)) ?? demand
            current.store(opened.ref)
            current.updatedAt = now()
            try await database.demands.update(current)
            let commits = opened.commits == 1 ? "1 commit" : "\(opened.commits) commits"
            await notice(
                opened.created
                    ? "\(opened.ref.title) aberto por \(agent.planet) em \(grant.repository): \(opened.ref.url)\n\(grant.branch) → \(grant.baseBranch), \(commits). O merge é seu: revise aqui, em Revisar PR, ou no GitHub."
                    : "\(opened.ref.title) atualizado por \(agent.planet) (\(commits) na branch): \(opened.ref.url)",
                in: demand.conversationID, turn: turn
            )
            await progress(in: demand.conversationID)
            // Pede você quando não falta PR: cada liberação ativa da demanda já abriu o dela.
            let active = (try? await database.grants.active(of: demand.id)) ?? []
            let complete = active.allSatisfy { current.pullRequest(of: $0) != nil }
            // Com quem revise, o trabalho passa antes pela revisão (`handOver`).
            if complete, current.state != .needsYou, let owner = current.assignee {
                await handOver(current, by: owner, turn: turn)
            }
            applied.touched.insert(demand.conversationID)
        } catch {
            applied.refuse("PR da \(demand.ref) (\(grant.repository)): \(Self.text(of: error))")
        }
        return grant
    }

    /// Depois de um turno nas pastas de trabalho de uma demanda: os commits novos de cada uma que já
    /// tem PR aberto sobem sem o agente pedir de novo.
    func pushReview(of grant: CodeGrant, by agent: Agent, turn: UUID, into applied: inout Applied) async {
        guard let demand = try? await database.demands.get(grant.demandID), let request = demand.pullRequest(of: grant),
              request.state == .open,
              ((try? await database.grants.active(of: demand.id)) ?? []).contains(where: { $0.id == grant.id }) else { return }
        do {
            let pushed = try await pullRequests.push(grant)
            guard pushed > 0 else { return }
            await notice(
                "\(agent.planet) subiu \(pushed == 1 ? "1 commit novo" : "\(pushed) commits novos") para o \(request.title): \(request.url)",
                in: demand.conversationID, turn: turn
            )
            applied.touched.insert(demand.conversationID)
            // As mudanças que a revisão pediu subiram: o trabalho volta para ela, ou vai ao usuário.
            if let fresh = try? await database.demands.get(demand.id), fresh.review?.state == .changes, fresh.state != .needsYou,
               let owner = fresh.assignee {
                let active = (try? await database.grants.active(of: fresh.id)) ?? []
                if active.allSatisfy({ fresh.pullRequest(of: $0) != nil }) { await handOver(fresh, by: owner, turn: turn) }
            }
        } catch {
            applied.refuse("Os commits novos da \(demand.ref) (\(grant.repository)) não subiram: \(Self.text(of: error))")
        }
    }

    /// Lê no GitHub como estão os PRs abertos da demanda e grava o que mudou. Cada PR aceito ou
    /// fechado vira um aviso na conversa; quando não sobra nenhum aberto, com `telling`, o
    /// responsável acorda para concluir. Sem resposta do GitHub, o PR fica como estava.
    @discardableResult
    func refreshPullRequest(of demand: Demand, force: Bool = false, telling: Bool = true) async -> Demand {
        let due = demand.openPullRequests.filter { force || now().timeIntervalSince($0.checkedAt) >= Self.pullRequestCheckInterval }
        guard !due.isEmpty else { return demand }
        return (try? await readPullRequests(due, of: demand, telling: telling)) ?? demand
    }

    private func readPullRequests(_ requests: [PullRequestRef], of demand: Demand, telling: Bool) async throws -> Demand {
        var read: [PullRequestRef] = []
        var failure: (any Error)?
        for request in requests {
            do {
                var updated = request
                updated.state = try await pullRequests.state(of: request)
                updated.checkedAt = now()
                read.append(updated)
            } catch {
                failure = failure ?? error
            }
        }
        guard !read.isEmpty else { throw failure ?? CancellationError() }
        return try await record(read, of: demand, telling: telling)
    }

    /// Grava os PRs lidos no GitHub. Cada um aceito ou fechado vira um aviso na conversa (`saying`
    /// troca o texto do aviso); quando não sobra nenhum aberto, com `telling`, o responsável acorda.
    private func record(
        _ read: [PullRequestRef], of demand: Demand, telling: Bool, saying: ((PullRequestRef) -> String)? = nil
    ) async throws -> Demand {
        var current = try await database.demands.get(demand.id) ?? demand
        for request in read { current.store(request) }
        try await database.demands.update(current)
        let closed = read.filter { $0.state != .open }
        guard !closed.isEmpty else { return current }
        for request in closed {
            let place = request.repository.isEmpty ? "" : " (\(request.repository))"
            await notice(
                saying?(request) ?? (request.state == .merged
                    ? "O \(request.title)\(place) foi aceito no GitHub: o merge está feito."
                    : "O \(request.title)\(place) foi fechado no GitHub sem merge."),
                in: current.conversationID
            )
        }
        if telling, current.openPullRequests.isEmpty, let assignee = current.assignee {
            try? await tell(assignee, .demandChanged(demand: current.id, conversation: current.conversationID), unless: .user)
        }
        await broadcastConversation(current.conversationID)
        await broadcastSnapshot()
        return current
    }

    /// O pedido da tela ("Conferir" nos PRs da demanda).
    func refreshPullRequest(_ id: UUID) async throws -> CompanyResponse {
        guard let demand = try await database.demands.get(id) else { return .failure(message: "Essa demanda não existe mais.") }
        guard !demand.pullRequests.isEmpty else { return .failure(message: "Essa demanda não tem PR.") }
        if !demand.openPullRequests.isEmpty {
            do {
                _ = try await readPullRequests(demand.openPullRequests, of: demand, telling: true)
            } catch {
                return .failure(message: Self.text(of: error))
            }
        }
        guard let detail = try await detail(of: demand.conversationID) else { return .failure(message: Self.unknownConversation) }
        return .conversation(detail)
    }

    // MARK: Revisar e fazer merge

    /// O PR da demanda que a tela aponta pelo endereço.
    private func pullRequest(_ url: String, of id: UUID) async throws -> Result<(Demand, PullRequestRef), DemandProblem> {
        guard let demand = try await database.demands.get(id) else { return .failure(DemandProblem(text: "Essa demanda não existe mais.")) }
        guard let request = demand.pullRequests.first(where: { $0.url == url }) else {
            return .failure(DemandProblem(text: "Esse PR não é desta demanda."))
        }
        return .success((demand, request))
    }

    /// O pedido do painel Revisar PR: lê no GitHub o PR, o diff e os jeitos de merge. Só lê; se o
    /// PR foi aceito ou fechado lá desde a última conferência, grava como o "Conferir".
    func reviewPullRequest(demand id: UUID, url: String) async throws -> CompanyResponse {
        let (demand, request): (Demand, PullRequestRef)
        switch try await pullRequest(url, of: id) {
        case .success(let found): (demand, request) = found
        case .failure(let problem): return .failure(message: problem.text)
        }
        let read: PullRequestService.Read
        do {
            read = try await pullRequests.review(of: request)
        } catch {
            return .failure(message: Self.text(of: error))
        }
        var current = request
        current.state = read.state
        current.checkedAt = now()
        if request.state == .open, read.state != .open {
            await beginChange()
            defer { endChange() }
            _ = try? await record([current], of: demand, telling: true)
        }
        let opener = try await database.grants.all(of: demand.id).first { request.belongs(to: $0) }?.agentID
        return .pullRequestReview(PullRequestReview(
            demandID: demand.id, request: current, title: read.title, agent: opener, baseBranch: read.baseBranch,
            headCommit: read.headCommit, commits: read.commits, additions: read.additions, deletions: read.deletions,
            changedFiles: read.changedFiles, isDraft: read.isDraft, mergeable: read.mergeable, isBlocked: read.isBlocked,
            checks: read.checks, methods: read.methods, preferredMethod: read.preferredMethod,
            deletesBranchOnMerge: read.deletesBranchOnMerge, files: read.files, isDiffCut: read.isDiffCut, readAt: now()
        ))
    }

    /// O merge pedido no painel Revisar PR: só pelo clique do usuário, nunca pela saída de um turno.
    /// O GitHub confere o commit que o painel mostrou, os conflitos e a proteção da branch base.
    /// Feito, o PR fica aceito, a conversa ganha o aviso e, sem PR aberto, o responsável acorda
    /// para concluir, como depois de um merge no GitHub.
    func mergePullRequest(demand id: UUID, _ order: PullRequestMerge) async throws -> CompanyResponse {
        let (demand, request): (Demand, PullRequestRef)
        switch try await pullRequest(order.url, of: id) {
        case .success(let found): (demand, request) = found
        case .failure(let problem): return .failure(message: problem.text)
        }
        guard request.state == .open else {
            return .failure(message: request.state == .merged ? "O merge deste PR já foi feito." : "Este PR foi fechado sem merge.")
        }
        // Só o PR que saiu de uma liberação desta demanda: o nome da branch não diz mais de quem ela é.
        guard try await database.grants.all(of: demand.id).contains(where: { request.belongs(to: $0) }) else {
            return .failure(message: "O Órbita só faz o merge dos PRs que ele abriu.")
        }
        var merged = request
        var commit: String?
        do {
            (merged.state, commit) = try await pullRequests.merge(request, method: order.method, headCommit: order.headCommit)
        } catch {
            return .failure(message: Self.text(of: error))
        }
        merged.checkedAt = now()
        let place = request.repository.isEmpty ? "" : " (\(request.repository))"
        if merged.state == .merged {
            // O deploy sai do commit do merge: o Helper lê o que roda nele até terminar.
            if let commit { merged.deploy = PullRequestRef.Deploy(commit: commit, startedAt: now()) }
            var branch = ""
            if order.deletesBranch {
                do {
                    try await pullRequests.deleteBranch(of: request)
                    branch = " A branch \(request.branch) saiu do GitHub."
                } catch {
                    branch = " A branch \(request.branch) ficou no GitHub: \(Self.text(of: error))"
                }
            }
            let how = order.method.label.lowercased()
            _ = try await record([merged], of: demand, telling: true) { _ in
                "O \(request.title)\(place) foi aceito: merge feito pelo Órbita, com \(how).\(branch)"
            }
            if merged.deploy != nil { watchDeploy(demand: demand.id, url: request.url) }
        } else {
            // O repositório tem fila de merge: o GitHub faz quando a vez chegar, e o "Conferir" vê.
            _ = try await record([merged], of: demand, telling: false)
            await notice("O \(request.title)\(place) entrou na fila de merge do GitHub.", in: demand.conversationID)
            await broadcastConversation(demand.conversationID)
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
        for demand in (try? await database.demands.open()) ?? [] where !demand.openPullRequests.isEmpty {
            guard !Task.isCancelled else { return }
            await refreshPullRequest(of: demand)
        }
    }

    // MARK: O fim da liberação

    /// Encerra as liberações da demanda (todas, ou só as de `agent`) e manda as pastas de trabalho
    /// para o Lixo. As branches ficam no repositório.
    func endGrants(of demand: Demand, only agent: AgentID? = nil, because reason: String) async {
        let grants = ((try? await database.grants.active(of: demand.id)) ?? []).filter { agent == nil || $0.agentID == agent }
        var lines: [String] = []
        for grant in grants {
            guard (try? await database.grants.end(grant.id, at: now())) != nil else { continue }
            let left = await workspaces.remove(grant)
            lines.append(
                left.map { "a pasta \(grant.folder) ficou (\($0)): apague quando quiser" }
                    ?? "a pasta de trabalho de \(grant.repository) foi para o Lixo; a branch \(grant.branch) fica no repositório"
            )
        }
        guard !lines.isEmpty else { return }
        let what = lines.count == 1 ? "Liberação de código encerrada" : "Liberações de código encerradas"
        await notice("\(what): \(reason). " + lines.map { $0.prefix(1).uppercased() + $0.dropFirst() + "." }.joined(separator: " "), in: demand.conversationID)
    }

    /// O agente saiu da equipe: as liberações dele terminam; as dos colegas na mesma demanda seguem.
    func endGrants(of agent: Agent) async {
        var demands: [UUID] = []
        for grant in (try? await database.grants.active()) ?? [] where grant.agentID == agent.id && !demands.contains(grant.demandID) {
            demands.append(grant.demandID)
        }
        for id in demands {
            guard let demand = try? await database.demands.get(id) else { continue }
            await endGrants(of: demand, only: agent.id, because: "\(agent.planet) saiu da equipe")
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
