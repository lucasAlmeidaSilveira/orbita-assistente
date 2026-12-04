import Foundation
import Testing
import OrbitaCore
@testable import Orbita

private let draugr = AgentID("draugr")
private let galileo = AgentID("galileo")
private let hypatia = AgentID("hypatia")

/// O que o catálogo recebe para a carga do design (Proxima, Hypatia, Kepler e Galileo).
private func designInput(tasks: [TaskItem] = []) -> CommandCatalog.Input {
    let sample = DemoSystem.design
    return CommandCatalog.Input(
        agents: sample.agents, trajectories: sample.trajectories, approvals: sample.approvals, tasks: tasks
    )
}

private func titles(_ query: String, _ input: CommandCatalog.Input = designInput()) -> [String] {
    CommandCatalog.results(for: query, in: CommandCatalog.commands(input)).map(\.title)
}

@Suite("Comandos · catálogo e busca")
struct CommandCatalogTests {
    @Test("Sem texto: os primeiros comandos da lista, sem a linha do Lume")
    func emptyQuery() {
        let list = CommandCatalog.results(for: "  ", in: CommandCatalog.commands(designInput()))
        #expect(list.count == CommandCatalog.limit)
        #expect(list.map(\.title) == ["Sistema", "Fluxo", "Planetas", "Tarefas", "Aguardando você", "Fontes", "Modelos", "Log de decisões"])
        #expect(!list.contains { $0.kind == .lume })
        // O pedido e o Lançar (que tem o botão do cabeçalho) não cabem mais na lista vazia, mas a busca acha.
        #expect(titles("aprovar").first == "Aprovar: Mover 2 tarefas para “Loja”")
        #expect(titles("lancar").first == "Lançar agente")
    }

    @Test("Com o Claude Code conectado, o ⌘K oferece a ligação já com Só quando passar de 90%; desconectado e sem ligação, não")
    func claudeCodeConnection() throws {
        let watched = DemoSystem.design.withClaudeCodeWatch()
        let free = watched.trajectories.filter { $0.from != .source(.claudeCode) }
        let connected = CommandCatalog.commands(CommandCatalog.Input(agents: watched.agents, trajectories: free, sources: [.claudeCode]))
        let line = try #require(connected.first { $0.id == "ligar:claude-code>cassini" })
        #expect(line.title == "Claude Code → Cassini")
        #expect(line.detail == "leva métrica · Só quando passar de 90%")
        #expect(line.action == .connect(from: .source(.claudeCode), to: AgentID("cassini")))
        #expect(connected.filter { $0.id.hasPrefix("ligar:claude-code>") }.count == 1, "só o Cassini recebe métrica")
        #expect(titles("ligar claude", CommandCatalog.Input(agents: watched.agents, trajectories: free, sources: [.claudeCode])).first == "Claude Code → Cassini")

        let disconnected = CommandCatalog.commands(CommandCatalog.Input(agents: watched.agents, trajectories: free))
        #expect(!disconnected.contains { $0.id.hasPrefix("ligar:claude-code>") })
        // Já ligado, não repete.
        let linked = CommandCatalog.commands(CommandCatalog.Input(agents: watched.agents, trajectories: watched.trajectories, sources: [.claudeCode]))
        #expect(!linked.contains { $0.id == "ligar:claude-code>cassini" })
        #expect(connected.contains { $0.id == "ir:fontes" && $0.action == .go(.fontes) })
    }

    @Test("A busca não liga para acento nem para maiúsculas")
    func accentsAndCase() {
        #expect(titles("decisoes").first == "Log de decisões")
        #expect(titles("LANCAR").first == "Lançar agente")
        #expect(titles("órbitas").first == "Sistema")
        #expect(titles("orbitas").first == "Sistema")
        #expect(titles("voce").first == "Aguardando você")
    }

    @Test("Começo de palavra acha; começo de palavra vale mais que meio; todos os termos precisam casar")
    func wordStart() {
        #expect(titles("lan").first == "Lançar agente")
        #expect(titles("pau prox").first == "Pausar Proxima")
        #expect(titles("prox pau").first == "Pausar Proxima")
        #expect(titles("ir tar").first == "Tarefas")
        // "log" é palavra inteira em "Log de decisões" e meio de palavra em "catálogo".
        let task = TaskItem(title: "Atualizar catálogo da loja")
        let found = titles("log", designInput(tasks: [task]))
        let log = try? #require(found.firstIndex(of: "Log de decisões"))
        let middle = try? #require(found.firstIndex(of: "Atualizar catálogo da loja"))
        if let log, let middle { #expect(log < middle) }
        // Uma letra só acha começo de palavra, nunca meio.
        #expect(CommandCatalog.score(Command(id: "x", kind: .task, title: "Catálogo", action: .launch), terms: ["a"]) == nil)
        // "pausar" existe, "kepler" existe, mas "pausar galileu" com erro não casa com nada.
        #expect(titles("pausar galileu").map { $0.hasPrefix("Pedir ao Lume") } == [true])
    }

    @Test("Com resultado, “Pedir ao Lume” é a última linha; sem resultado, é a única")
    func lumeLine() throws {
        let commands = CommandCatalog.commands(designInput())
        let some = CommandCatalog.results(for: "kepler", in: commands)
        #expect(some.count > 1)
        #expect(some.count <= CommandCatalog.limit)
        #expect(some.last?.action == .askLume("kepler"))
        #expect(some.dropLast().allSatisfy { $0.kind != .lume })

        let text = "crie um agente que resuma as mensagens da Ana toda sexta"
        let none = CommandCatalog.results(for: "  \(text) ", in: commands)
        #expect(none.count == 1)
        let only = try #require(none.first)
        #expect(only.title == "Pedir ao Lume: “\(text)”")
        #expect(only.action == .askLume(text))
    }

    @Test("Muitos resultados: no máximo 8 linhas, contando a do Lume")
    func limit() {
        let commands = CommandCatalog.commands(CommandCatalog.Input(agents: DemoSystem.crowded.agents))
        let list = CommandCatalog.results(for: "abrir", in: commands)
        #expect(list.count == CommandCatalog.limit)
        #expect(list.last?.kind == .lume)
    }

    @Test("Por agente: abrir, pausar ou retomar, editar (todos, os predefinidos também) e ver o log")
    func agentCommands() {
        let commands = CommandCatalog.commands(designInput())
        func actions(_ id: AgentID) -> [CommandAction] {
            commands.filter { $0.id.hasPrefix("agente:\(id.rawValue):") }.map(\.action)
        }
        #expect(actions(proxima) == [.openAgent(proxima), .setEnabled(proxima, false), .configure(proxima), .log(proxima)])
        #expect(actions(kepler) == [.openAgent(kepler), .setEnabled(kepler, false), .configure(kepler), .log(kepler)])
        // A Hypatia está em eclipse: o comando é retomar.
        #expect(actions(hypatia).contains(.setEnabled(hypatia, true)))
        #expect(commands.first { $0.id == "agente:hypatia:retomar" }?.title == "Retomar Hypatia")
        #expect(commands.first { $0.id == "agente:proxima:editar" }?.title == "Editar Proxima")
        #expect(titles("configurar prox").first == "Editar Proxima")
    }

    @Test("Por pedido: aprovar e recusar; por tarefa: só as abertas")
    func approvalsAndTasks() throws {
        let open = TaskItem(title: "Enviar orçamento revisado", needsCode: true)
        let done = TaskItem(title: "Pagar boleto", status: .done)
        let commands = CommandCatalog.commands(designInput(tasks: [open, done]))
        let approval = try #require(DemoSystem.design.approvals.first)
        #expect(commands.filter { $0.kind == .approval }.map(\.action) == [.resolve(approval.id, approve: true), .resolve(approval.id, approve: false)])
        #expect(commands.first { $0.kind == .approval }?.detail == "Kepler pede")
        #expect(commands.filter { $0.kind == .task }.map(\.action) == [.openTask(open.id)])
        #expect(commands.first { $0.kind == .task }?.detail == "Abrir a tarefa · código")
        #expect(commands.first { $0.id == "ir:tarefas" }?.detail == "2 abertas")
    }

    @Test("“Ligar” só oferece pares que as regras aceitam: tipo em comum, sem repetir e sem fechar ciclo")
    func connectionsFollowTheRules() {
        let sample = DemoSystem.flow
        let rules = TrajectoryRules(agents: sample.agents)
        let commands = CommandCatalog.commands(CommandCatalog.Input(agents: sample.agents, trajectories: sample.trajectories))
        let offered = commands.compactMap { command -> (EmitterID, AgentID)? in
            if case .connect(let from, let to) = command.action { return (from, to) }
            return nil
        }
        #expect(!offered.isEmpty)

        // Tudo o que é oferecido vale pelas regras...
        for (from, to) in offered {
            let carries = rules.carries(from: from, to: to)
            #expect(!carries.isEmpty)
            let candidate = Trajectory(from: from, to: to, carries: carries)
            #expect(rules.refusal(for: sample.trajectories + [candidate], current: sample.trajectories) == nil)
        }
        // ...e tudo o que vale é oferecido.
        let origins: [EmitterID] = [.source(.whatsapp)] + sample.agents.map { .agent($0.id) }
        var valid = 0
        for origin in origins {
            for target in sample.agents {
                let carries = rules.carries(from: origin, to: target.id)
                guard !carries.isEmpty else { continue }
                let candidate = Trajectory(from: origin, to: target.id, carries: carries)
                if rules.refusal(for: sample.trajectories + [candidate], current: sample.trajectories) == nil { valid += 1 }
            }
        }
        #expect(offered.count == valid)

        func offers(_ from: AgentID, _ to: AgentID) -> Bool {
            offered.contains { $0.0 == .agent(from) && $0.1 == to }
        }
        #expect(offers(draugr, galileo))
        #expect(!offers(draugr, kepler), "o Draugr já alimenta o Kepler")
        #expect(!offers(galileo, proxima), "o Galileo produz prompt e a Proxima só recebe mensagem")
        #expect(!offered.contains { $0.0 == .agent($0.1) }, "ninguém alimenta a si mesmo")

        let line = commands.first { $0.action == .connect(from: .agent(draugr), to: galileo) }
        #expect(line?.title == "Draugr → Galileo")
        #expect(line?.detail == "leva tarefa")
        #expect(line?.spokenLabel == "Ligar Draugr → Galileo, leva tarefa")
        #expect(titles("ligar draugr", CommandCatalog.Input(agents: sample.agents, trajectories: sample.trajectories)).first == "Draugr → Galileo")
        // "ligar" sozinho acha primeiro as ligações, e só depois "Retomar" (ligar o agente).
        let ligar = CommandCatalog.results(for: "ligar", in: CommandCatalog.commands(designInput()))
        #expect(ligar.first?.kind == .connect)
        #expect(ligar.contains { $0.title == "Retomar Hypatia" })
    }

    @Test("Ligação que fecharia um ciclo não é oferecida")
    func noCycles() {
        // A produz tarefa e recebe tarefa; B também. Com A → B gravada, B → A fecharia o ciclo.
        func agent(_ id: String) -> AgentManifest {
            var manifest = DemoSystem.flow.agents.first { $0.id == kepler }!
            manifest = AgentManifest(
                id: AgentID(id), planet: id.capitalized, planetMeaning: manifest.planetMeaning, role: manifest.role,
                summary: manifest.summary, orbit: manifest.orbit, trigger: .event(.task), sources: [], filters: [],
                rules: [], sensitivity: manifest.sensitivity, model: manifest.model, autonomy: manifest.autonomy,
                permissions: manifest.permissions, outputs: [.task], isEnabled: true, isNative: false,
                createdAt: manifest.createdAt, updatedAt: manifest.updatedAt
            )
            return manifest
        }
        let (a, b) = (agent("alfa"), agent("beta"))
        let free = CommandCatalog.commands(CommandCatalog.Input(agents: [a, b]))
        #expect(free.filter { $0.kind == .connect }.map(\.title) == ["Alfa → Beta", "Beta → Alfa"])

        let linked = [Trajectory(from: .agent(a.id), to: b.id, carries: [.task])]
        let after = CommandCatalog.commands(CommandCatalog.Input(agents: [a, b], trajectories: linked))
        #expect(after.filter { $0.kind == .connect }.isEmpty)
    }
}

@MainActor
@Suite("Comandos · o que cada um faz")
struct CommandPaletteModelTests {
    private final class Trace {
        var destinations: [AppDestination] = []
        var closes = 0
    }

    private func palette(_ sample: DemoSystem = .design) async -> (CommandPaletteModel, StagedClient, Trace) {
        let client = StagedClient(DemoRuntimeClient(sample: sample))
        let system = SystemModel(client: client, retryDelay: .milliseconds(20))
        system.start()
        await eventually { system.connection == .connected }
        let store = UserDefaults(suiteName: "orbita-tests-\(UUID().uuidString)")!
        let flow = FlowModel(system: system, defaults: store)
        let trace = Trace()
        let model = CommandPaletteModel(system: system, flow: flow) { trace.destinations.append($0) }
        model.close = { trace.closes += 1 }
        await model.opened()
        return (model, client, trace)
    }

    private func command(_ model: CommandPaletteModel, _ id: String) throws -> Command {
        try #require(model.commands.first { $0.id == id })
    }

    @Test("Ir para uma tela: fecha o painel, leva a janela e não pede nada ao Helper")
    func navigation() async throws {
        let (model, client, trace) = await palette()
        let before = client.requests
        await model.run(try command(model, "ir:planetas"))
        await model.run(try command(model, "ir:tarefas"))
        await model.run(try command(model, "ir:aguardando"))
        await model.run(try command(model, "ir:fontes"))
        await model.run(try command(model, "ir:modelos"))
        await model.run(try command(model, "ir:log"))
        await model.run(try command(model, "agente:kepler:log"))
        await model.run(try command(model, "agente:proxima:editar"))
        #expect(trace.destinations == [.route(.planetas), .route(.tarefas), .route(.aguardando), .route(.fontes), .route(.modelos), .log(nil), .log(kepler), .config(proxima)])
        #expect(trace.closes == 8)
        #expect(client.requests == before)

        #expect(model.system.mode == .orbitas)
        await model.run(try command(model, "ir:fluxo"))
        #expect(model.system.mode == .fluxo)
        #expect(trace.destinations.last == .route(.sistema))

        await model.run(try command(model, "agente:kepler:abrir"))
        #expect(model.system.selection == kepler)
        #expect(trace.destinations.last == .route(.sistema))
        model.system.stop()
    }

    @Test("Abrir o painel relê as tarefas abertas, e cada uma vira um comando que abre a tarefa")
    func tasks() async throws {
        let (model, _, trace) = await palette()
        let open = model.commands.filter { $0.kind == .task }
        #expect(!open.isEmpty)
        #expect(open.count == model.tasks.filter { $0.status != .done }.count)
        let first = try #require(model.tasks.first)
        await model.run(try command(model, "tarefa:\(first.id)"))
        #expect(trace.destinations == [.task(first.id)])
        model.system.stop()
    }

    @Test("Pausar e retomar mandam `setEnabled`; o painel fecha sem trocar de tela")
    func pauseAndResume() async throws {
        let (model, client, trace) = await palette()
        await model.run(try command(model, "agente:proxima:pausar"))
        #expect(client.enabled.map(\.agent) == [proxima])
        #expect(client.enabled.map(\.isEnabled) == [false])
        await eventually { model.system.status(of: proxima) == .eclipse }
        #expect(trace.closes == 1)
        #expect(trace.destinations.isEmpty)

        // O catálogo acompanha o sistema: agora o comando é retomar.
        #expect(model.commands.contains { $0.id == "agente:proxima:retomar" })
        await model.run(try command(model, "agente:proxima:retomar"))
        #expect(client.enabled.map(\.isEnabled) == [false, true])
        model.system.stop()
    }

    @Test("Agente ainda ocupado com outro comando: o painel fica aberto, diz por quê e não manda nada")
    func busyAgent() async throws {
        let (model, client, trace) = await palette()
        // O botão de pausar da janela foi clicado e o Helper ainda não respondeu.
        client.holdsEnabled = true
        let first = Task { await model.system.setEnabled(proxima, false) }
        await eventually { model.system.busy.contains(proxima) }

        await model.run(try command(model, "agente:proxima:pausar"))
        #expect(model.problem == "Proxima ainda está terminando outro comando. Tente de novo.")
        #expect(trace.closes == 0)
        #expect(client.enabled.count == 1)

        // Um pedido do mesmo agente também espera.
        if let approval = model.system.snapshot.pendingApprovals.first(where: { $0.agent == proxima }) {
            await model.run(try command(model, "pedido:\(approval.id):aprovar"))
            #expect(model.problem == "Proxima ainda está terminando outro comando. Tente de novo.")
            #expect(client.resolved.isEmpty)
        }

        client.releaseEnabled()
        await first.value
        await eventually { model.system.status(of: proxima) == .eclipse }
        await model.run(try command(model, "agente:proxima:retomar"))
        #expect(model.problem == nil)
        #expect(trace.closes == 1)
        #expect(client.enabled.map(\.isEnabled) == [false, true])
        model.system.stop()
    }

    @Test("Aprovar e recusar mandam o mesmo `resolveApproval` do botão; pedido já resolvido deixa o painel aberto com o motivo")
    func approvals() async throws {
        let (model, client, trace) = await palette()
        let approval = try #require(model.system.snapshot.pendingApprovals.first)
        let approve = try command(model, "pedido:\(approval.id):aprovar")
        await model.run(approve)
        #expect(client.resolved.map(\.id) == [approval.id])
        #expect(client.resolved.map(\.approve) == [true])
        await eventually { model.system.snapshot.pendingApprovals.isEmpty }
        #expect(trace.closes == 1)
        #expect(!model.commands.contains { $0.kind == .approval })

        // O mesmo comando de novo (a lista ainda na tela): não manda nada e diz por quê.
        await model.run(approve)
        #expect(client.resolved.count == 1)
        #expect(model.problem == "Esse pedido já foi resolvido.")
        #expect(trace.closes == 1)
        model.system.stop()

        let (other, otherClient, _) = await palette()
        let pending = try #require(other.system.snapshot.pendingApprovals.first)
        await other.run(try command(other, "pedido:\(pending.id):recusar"))
        #expect(otherClient.resolved.map(\.approve) == [false])
        other.system.stop()
    }

    @Test("Ligar manda `setTrajectories` com a ligação nova e abre o Fluxo nela; recusa do Helper fica no painel")
    func connect() async throws {
        let (model, client, trace) = await palette(.flow)
        let before = model.system.snapshot.trajectories
        await model.run(try command(model, "ligar:draugr>galileo"))
        let sent = try #require(client.sentTrajectories.last)
        #expect(client.sentTrajectories.count == 1)
        #expect(Array(sent.prefix(before.count)) == before)
        let added = try #require(sent.last)
        #expect(added.from == .agent(draugr) && added.to == galileo && added.carries == [.task])
        #expect(model.system.mode == .fluxo)
        #expect(trace.destinations == [.route(.sistema)])
        #expect(trace.closes == 1)
        // Feita a ligação, o comando some: repetir seria duplicata.
        #expect(!model.commands.contains { $0.id == "ligar:draugr>galileo" })
        model.system.stop()

        let (refused, refusing, refusedTrace) = await palette(.flow)
        refusing.refusesTrajectories = true
        await refused.run(try command(refused, "ligar:draugr>galileo"))
        #expect(refused.problem == "Trajetórias recusadas no teste.")
        #expect(refusedTrace.closes == 0)
        #expect(refusedTrace.destinations.isEmpty)
        refused.system.stop()
    }

    @Test("Ligar o Claude Code pelo ⌘K grava a trajetória com Só quando passar de 90% e abre o Fluxo nela")
    func connectClaudeCode() async throws {
        var sample = DemoSystem.design.withClaudeCodeWatch()
        sample.trajectories.removeAll { $0.from == .source(.claudeCode) }
        let client = StagedClient(DemoRuntimeClient(sample: sample))
        let system = SystemModel(client: client, retryDelay: .milliseconds(20))
        let plan = PlanUsageModel(system: system)
        plan.start()
        system.start()
        await eventually { system.connection == .connected && plan.state.isConnected }
        let flow = FlowModel(system: system, plan: plan, defaults: UserDefaults(suiteName: "orbita-tests-\(UUID().uuidString)")!)
        let trace = Trace()
        let model = CommandPaletteModel(system: system, flow: flow) { trace.destinations.append($0) }
        await model.opened()

        await model.run(try command(model, "ligar:claude-code>cassini"))
        let added = try #require(client.sentTrajectories.last?.last)
        #expect(added.from == .source(.claudeCode) && added.to == AgentID("cassini") && added.carries == [.metric])
        #expect(added.condition?.text == ConditionPreset.above90.rawValue)
        #expect(TrajectoryRules.threshold(of: added) == .above90)
        #expect(model.problem == nil)
        #expect(system.mode == .fluxo)
        #expect(trace.destinations == [.route(.sistema)])
        system.stop()
    }

    @Test("Texto que não é comando: Enter pede ao Lume, abrindo a conversa com ele com o texto")
    func askLume() async throws {
        let (model, client, trace) = await palette()
        let before = client.requests
        model.query = "resuma as mensagens da Ana toda sexta"
        #expect(model.results.map(\.kind) == [.lume])
        await model.run()
        #expect(trace.destinations == [.lume(["resuma as mensagens da Ana toda sexta"])])
        #expect(trace.closes == 1)
        // Quem fala com o Lume é o painel dele: o painel não pediu nada.
        #expect(client.requests == before)

        await model.run(try command(model, "ir:lancar"))
        #expect(trace.destinations.last == .launch([]))
        model.system.stop()
    }

    @Test("Sem Helper: o painel ainda navega, mas não fala com o Lume")
    func offline() async throws {
        let system = SystemModel(client: DeadRuntimeClient(), retryDelay: .seconds(60))
        let trace = Trace()
        let flow = FlowModel(system: system, defaults: UserDefaults(suiteName: "orbita-tests-\(UUID().uuidString)")!)
        let model = CommandPaletteModel(system: system, flow: flow) { trace.destinations.append($0) }
        model.close = { trace.closes += 1 }
        await model.opened()
        #expect(model.results.map(\.title).prefix(3) == ["Sistema", "Fluxo", "Planetas"])

        model.query = "crie um agente"
        await model.run()
        #expect(model.problem == "O Helper precisa estar no ar para falar com o Lume.")
        #expect(trace.destinations.isEmpty)
        #expect(trace.closes == 0)

        model.query = "modelos"
        #expect(model.problem == nil)
        await model.run()
        #expect(trace.destinations == [.route(.modelos)])
    }

    @Test("↑ e ↓ andam pela lista e dão a volta; digitar volta para a primeira linha; abrir limpa o texto")
    func selection() async throws {
        let (model, _, _) = await palette()
        #expect(model.selected?.title == "Sistema")
        model.move(1)
        #expect(model.selected?.title == "Fluxo")
        model.move(-1)
        model.move(-1)
        #expect(model.selected == model.results.last)
        model.move(1)
        #expect(model.selected?.title == "Sistema")

        model.move(3)
        model.query = "kep"
        #expect(model.selected == model.results.first)
        #expect(model.selected?.title == "Abrir Kepler")
        let last = try #require(model.results.last)
        model.select(last)
        #expect(model.selected?.kind == .lume)

        let openings = model.openings
        await model.opened()
        #expect(model.query.isEmpty)
        #expect(model.selected?.title == "Sistema")
        #expect(model.openings == openings + 1)
        model.system.stop()
    }
}
