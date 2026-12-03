import Foundation
import Testing
import OrbitaCore
import OrbitaProviders
import OrbitaStore
@testable import OrbitaRuntime

private let anaChat: ContactID = "5511900000001@s.whatsapp.net"
private let carlos: ContactID = "5511900000077@s.whatsapp.net"
private let now = testDate.addingTimeInterval(3600)

/// Teste no histórico de quem recebe tarefas (fase 5, decisão 18): as tarefas que os agentes
/// publicaram nos últimos dias, cada uma com a mensagem de origem se o rascunho pode ler mensagens.
@Suite("Teste no histórico com gatilho event(task)")
struct TaskHistoryTests {
    private struct Harness {
        let database: OrbitaDatabase
        let provider: FixtureProvider
        let service: RuntimeService

        init() throws {
            database = try OrbitaDatabase.inMemory()
            // Quem escreve prompt (o Copernico dos testes) devolve um prompt; os outros, uma tarefa.
            provider = FixtureProvider([], route: { request in
                request.system.contains("Copernico")
                    ? .json(galileoReply(context: [])) : .json(Outputs.task(title: "Enviar orçamento revisado"))
            })
            service = RuntimeService(
                database: database, providers: [provider], keyring: ProviderKeyring(store: InMemorySecretStore()),
                assembler: testAssembler, now: { now }
            )
        }

        /// A Proxima escuta a Ana e põe o Carlos em "Nunca ler". As tarefas dela vêm de mensagens.
        /// - Parameter others: agentes que já existem além da Proxima, com as trajetórias até eles.
        func start(others: [AgentManifest] = [], trajectories: [Trajectory] = []) async throws {
            var proxima = makeManifest("proxima")
            proxima.filters = [.chat(anaChat), .never(carlos)]
            try await service.start(seed: SeedData(manifests: [proxima] + others, trajectories: trajectories))
            let ana = UUID(), fromCarlos = UUID()
            let events = [
                message("M1", from: anaChat, "Ana", "Consegue me mandar o orçamento revisado?", ago: 7200, correlation: ana),
                task("Enviar orçamento revisado", ago: 7140, correlation: ana),
                message("M2", from: carlos, "Carlos", "segredo do Carlos", ago: 5400, correlation: fromCarlos),
                task("Ligar para o Carlos", ago: 5340, correlation: fromCarlos),
                task("Tarefa de oito dias atrás", ago: 8 * 86_400),
                task("Tarefa que você mesmo criou", ago: 3000, emitter: .user),
                task("Corrigir filtro no mobile", needsCode: true, ago: 1800),
                // Ficou num pedido em "Aguardando você": gravada com a decisão, nunca publicada.
                task("Tarefa que ficou num pedido", ago: 1200),
            ]
            try await database.events.append(events)
            for event in events where event.kind == .task {
                if case .task(let draft) = event.payload, draft.title == "Tarefa que ficou num pedido" { continue }
                try await database.events.markPublished(event.id, at: event.createdAt)
            }
        }

        func test(_ draft: AgentManifest) async throws -> [PreviewItem] {
            guard case .testResult(let items) = await service.handle(.testOnHistory(draft, days: 7)) else {
                throw ProviderError.invalidOutput("sem resultado de teste")
            }
            return items
        }

        private func message(_ id: String, from chat: ContactID, _ name: String, _ text: String, ago: TimeInterval, correlation: UUID) -> OrbitEvent {
            let at = now.addingTimeInterval(-ago)
            return OrbitEvent(
                emitter: .source(.whatsapp),
                payload: .message(IncomingMessage(
                    id: id, chat: chat, chatName: name, isGroup: false, sender: chat, senderName: name, text: text, sentAt: at
                )),
                correlationID: correlation, createdAt: at
            )
        }

        private func task(
            _ title: String, needsCode: Bool = false, ago: TimeInterval, correlation: UUID = UUID(),
            emitter: EmitterID = .agent(AgentID("proxima"))
        ) -> OrbitEvent {
            OrbitEvent(
                emitter: emitter, payload: .task(TaskDraft(title: title, projectHint: "Loja", needsCode: needsCode)),
                correlationID: correlation, createdAt: now.addingTimeInterval(-ago)
            )
        }
    }

    /// Recebe tarefas e organiza, como o Kepler, mas lançado pelo Lume.
    private func organizer(readsMessages: Bool) -> AgentManifest {
        var manifest = makeManifest(
            "vesta", trigger: .event(.task), autonomy: .act,
            permissions: readsMessages ? [.readMessages, .createTasks] : [.createTasks], isNative: false
        )
        manifest.sources = []
        manifest.filters = []
        return manifest
    }

    @Test("Reproduz as tarefas dos agentes nos 7 dias, com a origem para quem lê mensagens e sem quem está em Nunca ler")
    func replaysTasks() async throws {
        let harness = try Harness()
        try await harness.start()
        let items = try await harness.test(organizer(readsMessages: true))

        #expect(items.map(\.task?.title) == ["Enviar orçamento revisado", "Ligar para o Carlos", "Corrigir filtro no mobile"])
        #expect(items.map(\.message?.id) == ["M1", nil, nil])
        #expect(items.allSatisfy { $0.verdict == .task })
        #expect(harness.provider.requests.count == 3)
        #expect(harness.provider.requests.contains { $0.user.contains("Consegue me mandar o orçamento revisado?") })
        #expect(!harness.provider.requests.contains { $0.user.contains("segredo do Carlos") || $0.system.contains("segredo do Carlos") })

        // O teste não grava nada.
        #expect(try await harness.database.decisions.query(DecisionQuery()).isEmpty)
        #expect(try await harness.database.tasks.query(TaskQuery()).isEmpty)
    }

    @Test("Sem permissão de ler mensagens, a tarefa vai sem a mensagem de origem")
    func withoutReadMessages() async throws {
        let harness = try Harness()
        try await harness.start()
        let items = try await harness.test(organizer(readsMessages: false))
        #expect(items.count == 3)
        #expect(items.allSatisfy { $0.message == nil })
        #expect(!harness.provider.requests.contains { $0.user.contains("Consegue me mandar") })
    }

    @Test("Quem escreve prompt só reproduz tarefa que exige código")
    func codeWriter() async throws {
        let harness = try Harness()
        try await harness.start()
        var writer = makeManifest(
            "copernico", trigger: .event(.task), autonomy: .act, permissions: [.createCodePrompt],
            outputs: [.codePrompt], isNative: false
        )
        writer.sources = []
        writer.filters = []
        // A tarefa publicada está na lista, como toda tarefa de agente: é ela que receberia o prompt.
        let published = try #require(try await harness.database.events.published(
            .task, since: .distantPast, limit: 20, excluding: .agent(writer.id), onlyCode: true
        ).first)
        try await harness.database.tasks.upsert(TaskItem(
            id: published.id, title: "Corrigir filtro no mobile", needsCode: true,
            correlationID: published.correlationID, createdAt: published.createdAt
        ))

        let items = try await harness.test(writer)
        #expect(items.map(\.task?.title) == ["Corrigir filtro no mobile"])
        // O prompt que o modelo devolve vale no teste, como valeria no runtime: sem isso o rascunho
        // nunca passaria no teste e não poderia ser lançado.
        #expect(harness.provider.requests.last?.system.contains("Copernico") == true)
        #expect(items.map(\.verdict) == [.promptGenerated])
        #expect(try await harness.database.tasks.get(published.id)?.prompt == nil)
    }

    @Test("Agente que já existe: a condição pronta da trajetória é conferida em código no teste, sem chamada")
    func presetConditionInTheTest() async throws {
        let harness = try Harness()
        let vesta = organizer(readsMessages: false)
        try await harness.start(others: [vesta], trajectories: [Trajectory(
            from: .agent(AgentID("proxima")), to: vesta.id, carries: [.task],
            condition: Rule(kind: .condition, text: "Só tarefas que exigem código")
        )])
        let items = try await harness.test(vesta)
        #expect(items.map(\.task?.title) == ["Enviar orçamento revisado", "Ligar para o Carlos", "Corrigir filtro no mobile"])
        #expect(items.map(\.verdict) == [.ignored, .ignored, .task])
        #expect(items[0].detail == "A condição da trajetória não vale: tarefa que não exige código.")
        // Só a tarefa de código foi ao modelo, e sem a condição no prompt: o código já conferiu.
        #expect(harness.provider.requests.count == 1)
        #expect(harness.provider.requests[0].system.contains("condicao_da_trajetoria") == false)
        await harness.service.stop()
    }

    @Test("Sem tarefas no período, o teste conta como feito e não chama o modelo")
    func nothingToReplay() async throws {
        let harness = try Harness()
        try await harness.service.start(seed: SeedData(manifests: [makeManifest("proxima")], trajectories: []))
        #expect(try await harness.test(organizer(readsMessages: true)).isEmpty)
        #expect(harness.provider.requests.isEmpty)
    }

    @Test("PreviewItem sem mensagem e com tarefa vai e volta em JSON")
    func coding() throws {
        let item = PreviewItem(message: nil, task: TaskDraft(title: "Ligar para o Carlos"), verdict: .task, detail: "Loja · “Ligar para o Carlos”")
        let data = try JSONEncoder().encode(item)
        #expect(try JSONDecoder().decode(PreviewItem.self, from: data) == item)
    }
}
