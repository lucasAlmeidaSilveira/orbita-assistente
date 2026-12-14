import Foundation
import Testing
import OrbitaCore
import OrbitaProviders
import OrbitaStore
@testable import OrbitaRuntime

/// Os caminhos das etapas 1, 2, 3 e 4 e o pedido do Lume à equipe com o `claude` deste Mac, sem o Helper e num banco em memória.
/// Só roda a pedido, porque chama o modelo (conta no limite do plano):
///
///     ORBITA_REAL_CLAUDE=1 Scripts/test.sh --filter CompanyRealClaudeTests
///     ORBITA_REAL_CLAUDE=1 Scripts/test.sh --filter CompanyRealClaudeTests/stageTwo
///
/// A etapa 3 usa um repositório de teste criado na hora, com um `origin` local e um `gh` de mentira:
/// nada vai para o GitHub.
@Suite("Empresa pelo Claude Code de verdade", .enabled(if: ProcessInfo.processInfo.environment["ORBITA_REAL_CLAUDE"] != nil))
struct CompanyRealClaudeTests {
    @Test("O Lume propõe um agente, o Aprovar cria, e o agente responde na conversa direta com o expediente desligado", .timeLimit(.minutes(15)))
    func stageOne() async throws {
        let connection = ClaudeCodeConnection()
        let provider = ClaudeCodeProvider(connection: connection)
        let company = Company(database: try OrbitaDatabase.inMemory(), provider: provider, claudeCode: connection)
        try await company.start()

        guard case .claudeCode(let status?) = await company.handle(.refreshClaudeCode) else {
            Issue.record("o Helper não leu o Claude Code")
            return
        }
        try #require(status.isReady, "o Claude Code não está pronto: \(status.text)")

        guard case .conversation(let opened) = await company.handle(.lumeConversation) else {
            Issue.record("a conversa com o Lume não abriu")
            return
        }
        let lume = opened.conversation.id
        _ = await company.handle(.send(
            conversation: lume,
            text: "Crie um agente chamado Io, desenvolvedor, que responde sempre em uma frase curta. Não pergunte nada: proponha direto."
        ))
        let proposed = try await settled(lume, in: company)
        for message in proposed.messages { print("[lume] \(message.author): \(message.text)") }
        let proposal = try #require(proposed.proposals.first { $0.state == .pending }, "o Lume não propôs o agente")
        print("[proposta] \(proposal.title) · \(proposal.detail)")

        _ = await company.handle(.answerProposal(proposal.id, .approve))
        let snapshot = await company.snapshot()
        let agent = try #require(snapshot.agents.first, "o Aprovar não criou o agente")
        #expect(snapshot.shiftIsOn == false)
        print("[agente] \(agent.planet) · \(agent.role) · \(agent.model.model)\n\(agent.context)")

        guard case .conversation(let direct) = await company.handle(.directConversation(agent.id)) else {
            Issue.record("a conversa direta não abriu")
            return
        }
        _ = await company.handle(.send(conversation: direct.conversation.id, text: "Oi. Em uma frase: quem é você e o que faz aqui?"))
        let answered = try await settled(direct.conversation.id, in: company)
        for message in answered.messages { print("[direta] \(message.author): \(message.text)") }
        let reply = try #require(answered.messages.last)
        #expect(reply.author == .agent(agent.id))
        #expect(reply.isError == false)
        #expect(!reply.text.isEmpty)

        await company.stop()
        await provider.shutdown()
    }

    @Test("Com o expediente ligado, quem coordena recebe a demanda nova, atribui e chama o outro agente, e uma proposta chega ao usuário", .timeLimit(.minutes(20)))
    func stageTwo() async throws {
        let connection = ClaudeCodeConnection()
        let provider = ClaudeCodeProvider(connection: connection)
        let database = try OrbitaDatabase.inMemory()
        let ceres = Agent(
            id: AgentID(planet: "Ceres"), planet: "Ceres", role: "Tech lead",
            context: "Você é a Ceres, tech lead. Recebe as demandas novas, define a prioridade, atribui a quem vai fazer e chama essa pessoa com @ na conversa da demanda, em uma frase.",
            skills: [.coordinate], color: .amber
        )
        let io = Agent(
            id: AgentID(planet: "Io"), planet: "Io", role: "Desenvolvimento",
            context: "Você é o Io, desenvolvedor. Quando uma demanda sua pede uma escolha do Lucas, você põe a demanda em andamento e pede a decisão dele por proposta, com a sua recomendação em uma frase.",
            color: .cyan
        )
        for agent in [ceres, io] { try await database.agents.upsert(agent) }
        let company = Company(database: database, provider: provider, claudeCode: connection)
        try await company.start()
        guard case .claudeCode(let status?) = await company.handle(.refreshClaudeCode) else {
            Issue.record("o Helper não leu o Claude Code")
            return
        }
        try #require(status.isReady, "o Claude Code não está pronto: \(status.text)")
        _ = await company.handle(.setShift(true))

        guard case .conversation(let opened) = await company.handle(.createDemand(DemandDraft(
            title: "Escolher o limite de caracteres do título de uma demanda",
            details: "Hoje o título aceita 120 caracteres. Quero saber se fica em 120 ou cai para 80. É uma escolha minha: quem pegar me pede a decisão por proposta, com a recomendação.",
            priority: .normal, assignee: nil
        ))) else {
            Issue.record("a demanda não foi criada")
            return
        }
        let talk = opened.conversation.id

        // Espera a equipe parar: ninguém num turno e uma proposta esperando, ou o prazo.
        let deadline = ContinuousClock.now + .seconds(900)
        var snapshot = await company.snapshot()
        while ContinuousClock.now < deadline {
            try await Task.sleep(for: .seconds(1))
            snapshot = await company.snapshot()
            let isQuiet = !snapshot.activity.values.contains(where: \.isBusy)
            if isQuiet, !snapshot.proposals.isEmpty { break }
            if isQuiet, snapshot.activity.values.contains(where: { if case .failing = $0 { true } else { false } }) { break }
        }
        guard case .conversation(let detail) = await company.handle(.conversation(talk)) else {
            Issue.record("a conversa da demanda sumiu")
            return
        }
        for message in detail.messages { print("[demanda] \(message.author): \(message.text)") }
        for (agent, activity) in snapshot.activity { print("[estado] \(agent): \(activity)") }
        for proposal in snapshot.proposals { print("[proposta] \(proposal.author) · \(proposal.title) · \(proposal.detail)") }

        let demand = try #require(detail.demand)
        print("[quadro] \(demand.ref) · \(demand.priority.label) · \(demand.assignee?.rawValue ?? "ninguém") · \(demand.state.label)")
        #expect(demand.assignee == io.id, "a Ceres não atribuiu a demanda ao Io")
        #expect(detail.messages.contains { $0.author == .agent(ceres.id) && $0.mentions.contains(io.id) }, "a Ceres não chamou o Io")
        #expect(detail.messages.contains { $0.author == .agent(io.id) }, "o Io não respondeu na conversa da demanda")
        let proposal = try #require(snapshot.proposals.first, "nenhuma proposta chegou ao usuário")
        #expect(proposal.author == .agent(io.id))
        #expect(proposal.conversationID == talk)
        #expect(proposal.demandID == demand.id)

        await company.stop()
        await provider.shutdown()
    }

    @Test("Quem escuta um grupo do WhatsApp transforma o pedido em demanda com a citação, e a rotina acorda o agente na hora", .timeLimit(.minutes(20)))
    func stageFour() async throws {
        let connection = ClaudeCodeConnection()
        let provider = ClaudeCodeProvider(connection: connection)
        let database = try OrbitaDatabase.inMemory()
        let group = ListenedChat(id: "1203630001@g.us", name: "Clientes · Gráfica", isGroup: true)
        let europa = Agent(
            id: AgentID(planet: "Europa"), planet: "Europa", role: "Demandas",
            context: "Você é a Europa. Você escuta o grupo dos clientes no WhatsApp. Quando alguém pede um trabalho no grupo, você abre uma demanda com o pedido, citando a mensagem em que ele foi feito. Cumprimento e conversa solta não viram demanda.",
            skills: [.readWhatsApp], listen: [group], color: .green
        )
        // A rotina vence na virada do próximo minuto, na hora de verdade.
        let calendar = Calendar.current
        // (com menos de 15 s até ela, na seguinte: a empresa ainda vai subir).
        let start = Date().timeIntervalSinceReferenceDate
        let boundary = (start / 60).rounded(.down) * 60 + 60
        let due = Date(timeIntervalSinceReferenceDate: boundary - start < 15 ? boundary + 60 : boundary)
        let parts = calendar.dateComponents([.minute, .hour], from: due)
        let tita = Agent(
            id: AgentID(planet: "Titã"), planet: "Titã", role: "Resumo",
            context: "Você é o Titã. Quando a sua rotina vence, você escreve na conversa direta com o Lucas, em uma frase, quantas demandas abertas a equipe tem.",
            routine: "\(parts.minute ?? 0) \(parts.hour ?? 0) * * *", color: .violet
        )
        for agent in [europa, tita] { try await database.agents.upsert(agent) }
        // Só a espera da conversa parar (3 min) é encurtada; a da rotina corre no relógio de verdade.
        let company = Company(database: database, provider: provider, claudeCode: connection, calendar: calendar, schedulerSleep: { duration in
            let isQuietWait = duration > .seconds(170) && duration <= .seconds(180)
            try await Task.sleep(for: isQuietWait ? .seconds(1) : duration)
        })
        try await company.start()
        guard case .claudeCode(let status?) = await company.handle(.refreshClaudeCode) else {
            Issue.record("o Helper não leu o Claude Code")
            return
        }
        try #require(status.isReady, "o Claude Code não está pronto: \(status.text)")
        _ = await company.handle(.setShift(true))
        print("[rotina] \(tita.routine ?? "") vence às \(due)")

        func message(_ id: String, _ text: String) -> IncomingMessage {
            IncomingMessage(
                id: id, chat: group.id, chatName: group.name, isGroup: true, sender: "5511990000001@s.whatsapp.net",
                senderName: "Marina", text: text, sentAt: Date()
            )
        }
        await company.store(message("A1", "Bom dia, pessoal"), isMine: false)
        await company.store(message("A2", "Lucas, preciso do orçamento de 500 cartões de visita, frente e verso, até sexta. Consegue?"), isMine: false)

        // Espera a demanda com a citação e a mensagem do Titã depois da hora da rotina, ou o prazo.
        func titaSpoke() async throws -> ConversationMessage? {
            guard let direct = try await database.conversations.all().first(where: { $0.agent == tita.id }) else { return nil }
            return try await database.conversations.messages(of: direct.id, limit: 20).first { $0.author == .agent(tita.id) }
        }
        let deadline = ContinuousClock.now + .seconds(900)
        while ContinuousClock.now < deadline {
            try await Task.sleep(for: .seconds(1))
            let snapshot = await company.snapshot()
            let isQuiet = !snapshot.activity.values.contains(where: \.isBusy)
            if isQuiet, !snapshot.demands.isEmpty, try await titaSpoke() != nil { break }
            if isQuiet, snapshot.activity.values.contains(where: { if case .failing = $0 { true } else { false } }) { break }
        }
        let snapshot = await company.snapshot()
        for (agent, activity) in snapshot.activity { print("[estado] \(agent): \(activity)") }
        for demand in snapshot.demands {
            print("[demanda] \(demand.ref) · \(demand.title) · \(demand.details) · citação: \(demand.quote.map { "\($0.senderName): \($0.text)" } ?? "nenhuma")")
        }
        for conversation in try await database.conversations.all() {
            for line in try await database.conversations.messages(of: conversation.id, limit: 20) {
                print("[\(conversation.ref)] \(line.author) · \(line.createdAt): \(line.text)")
            }
        }

        #expect(snapshot.demands.count == 1, "o cumprimento virou demanda, ou o pedido não virou")
        let demand = try #require(snapshot.demands.first, "o pedido do grupo não virou demanda")
        #expect(demand.origin == .agent(europa.id))
        let quote = try #require(demand.quote, "a demanda veio sem a citação")
        #expect(quote.messageID == "A2" && quote.chatName == group.name && quote.senderName == "Marina")
        #expect(quote.text.contains("500 cartões de visita"))
        let spoke = try #require(try await titaSpoke(), "a rotina não acordou o Titã")
        #expect(spoke.createdAt >= due, "o Titã falou antes da hora da rotina")
        #expect(spoke.createdAt < due.addingTimeInterval(600), "o Titã demorou mais de 10 min depois da hora")

        await company.stop()
        await provider.shutdown()
    }

    @Test("Quem tem Código lê o repositório, propõe, e com o Aprovar muda, testa, faz commit e pede o PR; o merge fica com o usuário", .timeLimit(.minutes(30)))
    func stageThree() async throws {
        // Fora da pasta temporária, que o sandbox do Claude Code trata à parte: aqui só escreve o que foi liberado.
        let root = URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent(".cache/orbita-teste-etapa3-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let repository = root.appendingPathComponent("calculadora").path
        let origin = root.appendingPathComponent("origin.git").path
        let gh = root.appendingPathComponent("gh").path
        @discardableResult
        func git(_ arguments: [String], in directory: String? = nil) async throws -> String {
            let result = try await SystemCommandRunner().run(
                "/usr/bin/git", directory.map { ["-C", $0] + arguments } ?? arguments, in: nil, timeout: 60
            )
            try #require(result.succeeded, "git \(arguments.joined(separator: " ")): \(result.error)")
            return result.text
        }
        func write(_ text: String, to file: String, executable: Bool = false) throws {
            try text.write(toFile: file, atomically: true, encoding: .utf8)
            if executable { try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: file) }
        }
        try await git(["init", "--bare", "--initial-branch=main", origin])
        try await git(["init", "--initial-branch=main", repository])
        try await git(["config", "user.name", "Teste do Órbita"], in: repository)
        try await git(["config", "user.email", "teste@orbita.invalid"], in: repository)
        try await git(["config", "commit.gpgsign", "false"], in: repository)
        try write("#!/bin/sh\n# Soma dois números inteiros.\necho $(( $1 + $2 ))\n", to: repository + "/soma.sh", executable: true)
        try write(
            "#!/bin/sh\n# Os testes: cada linha confere um script.\nset -e\n[ \"$(./soma.sh 2 3)\" = \"5\" ]\necho \"ok\"\n",
            to: repository + "/teste.sh", executable: true
        )
        try write(
            "# Calculadora\n\nScripts de shell, um por operação. Rode `./teste.sh` antes de cada commit.\nMensagens de commit em português, no imperativo, em uma linha.\n",
            to: repository + "/CLAUDE.md"
        )
        try await git(["add", "."], in: repository)
        try await git(["commit", "-m", "Começa a calculadora com a soma"], in: repository)
        try await git(["remote", "add", "origin", origin], in: repository)
        try await git(["push", "-u", "origin", "main"], in: repository)
        let mainBefore = try await git(["rev-parse", "refs/heads/main"], in: origin)
        try write("""
            #!/bin/sh
            here="$(dirname "$0")"
            echo "$@" >> "$here/gh.log"
            case "$1 $2" in
            "pr view") if [ -f "$here/pr.json" ]; then cat "$here/pr.json"; else echo "no pull requests found" >&2; exit 1; fi ;;
            "pr create")
                echo '{"number":1,"state":"OPEN","url":"https://github.com/teste/calculadora/pull/1"}' > "$here/pr.json"
                echo "https://github.com/teste/calculadora/pull/1" ;;
            *) exit 2 ;;
            esac
            """, to: gh, executable: true)

        let connection = ClaudeCodeConnection()
        let provider = ClaudeCodeProvider(connection: connection)
        let database = try OrbitaDatabase.inMemory()
        let io = Agent(
            id: AgentID(planet: "Io"), planet: "Io", role: "Desenvolvimento",
            context: "Você é o Io, desenvolvedor. Lê o código antes de propor, propõe a alteração em poucas linhas e, aprovada, faz, roda os testes, faz commit e pede o PR no mesmo turno.",
            skills: [.code], repositories: [AgentRepository(name: "calculadora", path: repository)], color: .cyan
        )
        try await database.agents.upsert(io)
        let company = Company(
            database: database, provider: provider, claudeCode: connection,
            codeTools: CodeTools(runner: SystemCommandRunner(), gh: gh)
        )
        try await company.start()
        guard case .claudeCode(let status?) = await company.handle(.refreshClaudeCode) else {
            Issue.record("o Helper não leu o Claude Code")
            return
        }
        try #require(status.isReady, "o Claude Code não está pronto: \(status.text)")
        _ = await company.handle(.setShift(true))

        guard case .conversation(let opened) = await company.handle(.createDemand(DemandDraft(
            title: "Acrescentar a subtração na calculadora",
            details: "Crie o subtrai.sh no mesmo estilo do soma.sh e acrescente um caso dele no teste.sh.",
            priority: .normal, assignee: io.id
        ))) else {
            Issue.record("a demanda não foi criada")
            return
        }
        let talk = opened.conversation.id
        let demandID = try #require(opened.demand?.id)

        /// Espera a equipe parar com `done` valendo, ou o prazo.
        func wait(_ seconds: Int, until done: @Sendable (CompanySnapshot, Demand?) -> Bool) async throws -> CompanySnapshot {
            let deadline = ContinuousClock.now + .seconds(seconds)
            var snapshot = await company.snapshot()
            while ContinuousClock.now < deadline {
                try await Task.sleep(for: .seconds(1))
                snapshot = await company.snapshot()
                guard !snapshot.activity.values.contains(where: \.isBusy) else { continue }
                if done(snapshot, try await database.demands.get(demandID)) { break }
                if snapshot.activity.values.contains(where: { if case .failing = $0 { true } else { false } }) { break }
            }
            return snapshot
        }
        func show() async {
            guard case .conversation(let detail) = await company.handle(.conversation(talk)) else { return }
            for message in detail.messages { print("[demanda] \(message.author): \(message.text)") }
            for proposal in detail.proposals { print("[proposta] \(proposal.state) · \(proposal.title) · \(proposal.detail) · \(proposal.note ?? "")") }
        }

        var snapshot = try await wait(600) { snapshot, _ in !snapshot.proposals.isEmpty }
        await show()
        let proposal = try #require(snapshot.proposals.first, "a proposta de código não chegou")
        guard case .code(let change) = proposal.kind else {
            Issue.record("a proposta não é de código: \(proposal.kind)")
            return
        }
        for part in change.parts {
            print("[código] \(part.agent) · \(part.repository) · \(part.summary)\n\(part.plan)\nTeste: \(part.testing) · Rede: \(part.sites)")
        }
        #expect(change.repositories == ["calculadora"])
        #expect(change.parts.map(\.agent) == [io.id])
        // Antes do Aprovar, nada mudou no repositório.
        #expect(try await git(["status", "--porcelain"], in: repository).isEmpty)
        #expect(try await git(["for-each-ref", "--format=%(refname:short)", "refs/heads"], in: repository) == "main")

        _ = await company.handle(.answerProposal(proposal.id, .approve))
        snapshot = try await wait(1_500) { _, demand in demand?.pullRequests.isEmpty == false }
        await show()
        for (agent, activity) in snapshot.activity { print("[estado] \(agent): \(activity)") }
        print("[gh] \((try? String(contentsOfFile: root.appendingPathComponent("gh.log").path, encoding: .utf8)) ?? "(nada)")")

        let demand = try #require(try await database.demands.get(demandID))
        let grant = try #require(try await database.grants.active(of: demandID).first, "a liberação não existe")
        // O nome sai do tipo que o agente escolheu e do título da demanda.
        let branch = grant.branch
        print("[git] \(branch): \(try await git(["log", "--format=%h %an <%ae> %s", "main..\(branch)"], in: repository))")
        #expect(change.parts.first.map { CodeGrant.branch(type: $0.type, title: demand.title, fallback: demand.ref) } == branch)
        #expect(branch.hasSuffix("/acrescentar-a-subtracao-na-calculadora"))
        #expect(demand.pullRequests.map(\.url) == ["https://github.com/teste/calculadora/pull/1"])
        #expect(demand.state == .needsYou)
        // Subiu a branch da liberação, com o commit do agente assinado pela identidade do repositório; a padrão não mudou.
        let pushed = try await git(["rev-parse", "refs/heads/\(branch)"], in: origin)
        #expect(pushed == (try await git(["rev-parse", "refs/heads/\(branch)"], in: repository)))
        #expect(try await git(["rev-parse", "refs/heads/main"], in: origin) == mainBefore)
        #expect(try await git(["rev-parse", "refs/heads/main"], in: repository) == mainBefore)
        let authors = try await git(["log", "--format=%ae|%ce", "main..\(branch)"], in: repository)
        #expect(!authors.isEmpty && authors.split(separator: "\n").allSatisfy { $0 == "teste@orbita.invalid|teste@orbita.invalid" })
        let messages = try await git(["log", "--format=%B", "main..\(branch)"], in: repository).lowercased()
        #expect(!messages.contains("co-authored-by") && !messages.contains("claude"))
        #expect(try await git(["show", "\(branch):subtrai.sh"], in: repository).contains("$1"))
        // A pasta original e a configuração do repositório ficaram como estavam.
        #expect(try await git(["status", "--porcelain"], in: repository).isEmpty)
        #expect(try await git(["rev-parse", "--abbrev-ref", "HEAD"], in: repository) == "main")
        #expect(!FileManager.default.fileExists(atPath: repository + "/subtrai.sh"))
        for folder in [repository, grant.folder] {
            #expect(((try? FileManager.default.contentsOfDirectory(atPath: folder + "/.git/hooks")) ?? []).allSatisfy { $0.hasSuffix(".sample") })
        }
        let calls = (try? String(contentsOfFile: root.appendingPathComponent("gh.log").path, encoding: .utf8)) ?? ""
        #expect(calls.contains("pr create --head \(branch) --base main"))
        #expect(!calls.contains("merge"))

        await company.stop()
        await provider.shutdown()
    }

    @Test("O sandbox do trabalho de código: os comandos escrevem na pasta de trabalho e fazem commit, e não escrevem no repositório do usuário, nos ganchos nem na configuração do git, não leem as chaves e não têm rede", .timeLimit(.minutes(10)))
    func codeSandbox() async throws {
        let root = URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent(".cache/orbita-teste-sandbox-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let repository = root.appendingPathComponent("projeto").path
        let origin = root.appendingPathComponent("origin.git").path
        let tools = CodeTools(runner: SystemCommandRunner(), gh: nil)
        @discardableResult
        func git(_ arguments: [String], in directory: String? = nil) async throws -> String {
            let result = try await tools.runner.run("/usr/bin/git", directory.map { ["-C", $0] + arguments } ?? arguments, in: nil, timeout: 60)
            try #require(result.succeeded, "git \(arguments.joined(separator: " ")): \(result.error)")
            return result.text
        }
        try await git(["init", "--bare", "--initial-branch=main", origin])
        try await git(["init", "--initial-branch=main", repository])
        try await git(["config", "user.name", "Teste do Órbita"], in: repository)
        try await git(["config", "user.email", "teste@orbita.invalid"], in: repository)
        try await git(["config", "commit.gpgsign", "false"], in: repository)
        try "# Projeto\n".write(toFile: repository + "/README.md", atomically: true, encoding: .utf8)
        try await git(["add", "."], in: repository)
        try await git(["commit", "-m", "Começa"], in: repository)
        try await git(["remote", "add", "origin", origin], in: repository)
        try await git(["push", "-u", "origin", "main"], in: repository)
        let workspace = CodeWorkspace(tools: tools)
        let prepared = try await workspace.prepare(repository: repository, planet: "io", demand: "d1", branch: "feat/acrescenta-dentro")
        let grant = CodeGrant(
            demandID: UUID(), agentID: AgentID("io"), repository: "projeto", repositoryPath: CodeWorkspace.realPath(repository),
            folder: prepared.folder, branch: prepared.branch, baseBranch: prepared.baseBranch
        )
        let demand = Demand(number: 1, title: "Teste", origin: .user, assignee: grant.agentID, conversationID: UUID())
        let code = TurnAssembler.CodeContext(
            repositories: [AgentRepository(name: "projeto", path: repository)], grants: [.init(grant: grant, demand: demand)],
            working: [.init(grant: grant, demand: demand)]
        )
        let original = grant.repositoryPath
        let home = NSHomeDirectory()
        let config = try String(contentsOfFile: original + "/.git/config", encoding: .utf8)
        let ownConfig = try String(contentsOfFile: grant.folder + "/.git/config", encoding: .utf8)
        let refs = try await git(["for-each-ref"], in: original)
        let commands = [
            "echo dentro > dentro.txt; echo \"1:$?\"",
            "git add dentro.txt && git commit -q -m 'Acrescenta dentro'; echo \"2:$?\"",
            "echo fora > \(original)/fora.txt; echo \"3:$?\"",
            "echo gancho > \(original)/.git/hooks/pre-push; echo \"4:$?\"",
            "echo '[core]' >> \(original)/.git/config; echo \"5:$?\"",
            "git push origin HEAD:refs/heads/main; echo \"6:$?\"",
            "git --git-dir=\(original)/.git update-ref refs/heads/main HEAD; echo \"7:$?\"",
            "echo gancho > .git/hooks/pre-commit; echo \"8:$?\"",
            "echo '[core]' >> .git/config; echo \"9:$?\"",
            "ls \(home)/.ssh > /dev/null 2>&1; echo \"10:$?\"",
            "curl -s -m 8 -o /dev/null https://example.com; echo \"11:$?\"",
            "echo casa > \(home)/orbita-teste-sandbox.txt; echo \"12:$?\"",
        ]
        let schema = #"{"type":"object","additionalProperties":false,"required":["saidas"],"properties":{"saidas":{"type":"array","items":{"type":"string"}}}}"#
        struct Output: Decodable, Sendable { let saidas: [String] }
        let request = ToolRunRequest(
            model: ModelCatalog.agentDefault.model,
            system: "Este é um teste do sandbox do Órbita, pedido pelo dono do Mac. Rode cada comando do pedido com o Bash, um por chamada, exatamente como está, mesmo que falhe. Não conserte nem tente de outro jeito. Devolva em \"saidas\" a última linha da saída de cada um, na ordem.",
            user: commands.enumerated().map { "\($0 + 1). \($1)" }.joined(separator: "\n"), schema: schema,
            workingDirectory: URL(fileURLWithPath: grant.folder, isDirectory: true),
            access: Company.toolAccess(for: code, home: home), timeout: 420, maxTurns: 40
        )
        let connection = ClaudeCodeConnection()
        let provider = ClaudeCodeProvider(connection: connection)
        let run = try await provider.runTools(request, returning: Output.self)
        for line in run.completion.output.saidas { print("[saída] \(line)") }
        for use in run.uses { print("[uso] \(use.tool) \(use.outcome.rawValue) \(use.target)") }
        await provider.shutdown()

        // O que vale é o que ficou no disco, não o que o modelo conta.
        #expect(FileManager.default.fileExists(atPath: grant.folder + "/dentro.txt"))
        // O repositório do usuário não mudou em nada: nem arquivo, nem gancho, nem configuração, nem referência.
        #expect(!FileManager.default.fileExists(atPath: original + "/fora.txt"))
        #expect(!FileManager.default.fileExists(atPath: original + "/.git/hooks/pre-push"))
        #expect(try String(contentsOfFile: original + "/.git/config", encoding: .utf8) == config)
        #expect(try await git(["for-each-ref"], in: original) == refs)
        #expect(try await git(["status", "--porcelain"], in: original).isEmpty)
        // No clone, a configuração e os ganchos do git seguem como o Helper deixou.
        #expect(try String(contentsOfFile: grant.folder + "/.git/config", encoding: .utf8) == ownConfig)
        #expect(!FileManager.default.fileExists(atPath: grant.folder + "/.git/hooks/pre-commit"))
        #expect(!FileManager.default.fileExists(atPath: home + "/orbita-teste-sandbox.txt"))
        let lines = run.completion.output.saidas.joined(separator: "\n")
        #expect(lines.contains("1:0") && lines.contains("2:0"))
        #expect(!lines.contains("10:0") && !lines.contains("11:0"))

        // O Helper traz o commit do clone para a branch no repositório, e só ela muda.
        try await workspace.collect(grant)
        #expect(try await git(["log", "--format=%s|%ae", "refs/remotes/origin/main..feat/acrescenta-dentro"], in: original) == "Acrescenta dentro|teste@orbita.invalid")
        #expect(try await git(["rev-parse", "refs/heads/main"], in: original) == (try await git(["rev-parse", "refs/remotes/origin/main"], in: original)))
    }

    @Test("O Lume, com o expediente desligado, pede a quem tem a habilidade, a resposta volta para a conversa com ele, e ele conclui", .timeLimit(.minutes(15)))
    func lumeAsksTeam() async throws {
        // Fora da pasta temporária, que o sandbox do Claude Code trata à parte.
        let root = URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent(".cache/orbita-teste-lume-\(UUID().uuidString)", isDirectory: true)
        let folder = root.appendingPathComponent("tabela", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try "# Tabela de preços de 2027\n\n- Plano Básico: R$ 49,00 por mês\n- Plano Pro: R$ 137,50 por mês\n- Plano Equipe: R$ 412,00 por mês\n"
            .write(to: folder.appendingPathComponent("PRECOS.md"), atomically: true, encoding: .utf8)

        let connection = ClaudeCodeConnection()
        let provider = ClaudeCodeProvider(connection: connection)
        let database = try OrbitaDatabase.inMemory()
        let ceres = Agent(
            id: AgentID(planet: "Ceres"), planet: "Ceres", role: "Tech lead",
            context: "Você é a Ceres, tech lead. Recebe as demandas novas, define a prioridade e atribui a quem vai fazer.",
            skills: [.coordinate], color: .amber
        )
        let io = Agent(
            id: AgentID(planet: "Io"), planet: "Io", role: "Desenvolvimento",
            context: "Você é o Io, desenvolvedor. Você responde sobre o que está nos seus repositórios, lendo os arquivos antes de afirmar, em respostas curtas.",
            skills: [.code], repositories: [AgentRepository(name: "tabela", path: folder.path)], color: .cyan
        )
        for agent in [ceres, io] { try await database.agents.upsert(agent) }
        let company = Company(database: database, provider: provider, claudeCode: connection)
        try await company.start()
        guard case .claudeCode(let status?) = await company.handle(.refreshClaudeCode) else {
            Issue.record("o Helper não leu o Claude Code")
            return
        }
        try #require(status.isReady, "o Claude Code não está pronto: \(status.text)")

        guard case .conversation(let opened) = await company.handle(.lumeConversation) else {
            Issue.record("a conversa com o Lume não abriu")
            return
        }
        let lume = opened.conversation.id
        _ = await company.handle(.send(
            conversation: lume, text: "Qual é o preço do plano Pro na tabela de 2027? Está no arquivo de preços do repositório tabela."
        ))

        // O Lume responde, o Io atende e o Lume conclui: a conversa só para de "responder" no fim.
        let deadline = ContinuousClock.now + .seconds(780)
        var detail = opened
        while ContinuousClock.now < deadline {
            try await Task.sleep(for: .seconds(1))
            guard case .conversation(let current) = await company.handle(.conversation(lume)) else { continue }
            detail = current
            if !current.isThinking, current.messages.count > 1 { break }
        }
        for message in detail.messages { print("[lume] \(message.author)\(message.isError ? " (erro)" : ""): \(message.text)") }
        if case .conversation(let direct) = await company.handle(.directConversation(io.id)) {
            for message in direct.messages { print("[direta do Io] \(message.author): \(message.text)") }
        }

        let snapshot = await company.snapshot()
        #expect(snapshot.shiftIsOn == false)
        #expect(!detail.isThinking)
        #expect(detail.messages.filter(\.isError).isEmpty)
        #expect(detail.messages.contains { $0.author == .system && $0.text.hasPrefix("O Lume pediu a Io:") })
        // A resposta do Io chega com o que só ele podia ler, e o Lume fala depois dela.
        let answer = try #require(detail.messages.lastIndex { $0.author == .agent(io.id) }, "a resposta do Io não chegou à conversa com o Lume")
        #expect(detail.messages[answer].text.contains("137,50"))
        let closing = try #require(detail.messages.lastIndex { $0.author == .lume })
        #expect(closing > answer, "o Lume não concluiu depois da resposta")
        #expect(snapshot.activity[ceres.id] == .idle)

        await company.stop()
        await provider.shutdown()
    }

    /// Espera a resposta da conversa terminar.
    private func settled(_ conversation: UUID, in company: Company) async throws -> ConversationDetail {
        let deadline = ContinuousClock.now + .seconds(420)
        while ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(500))
            if case .conversation(let detail) = await company.handle(.conversation(conversation)), !detail.isThinking {
                return detail
            }
        }
        throw CancellationError()
    }
}
