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
            provider = FixtureProvider([], route: { _ in .json(Outputs.task(title: "Enviar orçamento revisado")) })
            service = RuntimeService(
                database: database, providers: [provider], keyring: ProviderKeyring(store: InMemorySecretStore()),
                assembler: testAssembler, now: { now }
            )
        }

        /// A Proxima escuta a Ana e põe o Carlos em "Nunca ler". As tarefas dela vêm de mensagens.
        func start() async throws {
            var proxima = makeManifest("proxima")
            proxima.filters = [.chat(anaChat), .never(carlos)]
            try await service.start(seed: SeedData(manifests: [proxima], trajectories: []))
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
        let items = try await harness.test(writer)
        #expect(items.map(\.task?.title) == ["Corrigir filtro no mobile"])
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
