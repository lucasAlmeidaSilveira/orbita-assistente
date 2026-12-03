import Foundation
import Testing
import OrbitaCore
@testable import Orbita

/// Um Helper de mentira com uma tarefa de código e o histórico do prompt dela. Anota a ordem dos pedidos.
@MainActor
private final class VersionClient: RuntimeClient {
    private(set) var task: TaskItem
    var versions: [PromptVersion]
    /// Com isto, restaurar é recusado com este motivo.
    var refusal: String?
    private(set) var sent: [String] = []

    init(current: Int, versions: [PromptVersion]) {
        task = TaskItem(
            title: "Trocar banner", needsCode: true,
            prompt: CodePrompt(version: current, markdown: "# Contexto\nTexto atual."), status: .promptReady
        )
        self.versions = versions
    }

    func send(_ request: RuntimeRequest) async throws -> RuntimeResponse {
        switch request {
        case .tasks:
            return .tasks([task])
        case .projects:
            return .projects([])
        case .promptVersions:
            sent.append("versões")
            return .promptVersions(versions)
        case .updateTask(let changed):
            sent.append("gravar: \(changed.prompt?.markdown ?? "")")
            task = changed
            task.prompt?.version += 1
            return .ok
        case .restorePrompt(_, let version, let draft):
            sent.append("restaurar v\(version)" + (draft.map { " com o rascunho: \($0)" } ?? ""))
            if let refusal { return .failure(message: refusal) }
            return .ok
        default:
            return .failure(message: "pedido fora do teste")
        }
    }

    func subscribe() async throws -> AsyncStream<RuntimeUpdate> { AsyncStream { _ in } }
}

@MainActor
@Suite("Versões do prompt")
struct PromptVersionTests {
    private let day = Date(timeIntervalSince1970: 1_796_299_200) // 2026-12-03T12:00:00Z

    private func loaded(current: Int = 3) async throws -> (TasksModel, VersionClient, TaskItem) {
        let client = VersionClient(current: current, versions: [
            PromptVersion(version: 3, savedAt: day),
            PromptVersion(version: 2, savedAt: day.addingTimeInterval(-86_400)),
            PromptVersion(version: 1, savedAt: nil),
        ])
        let model = TasksModel(client: client)
        await model.load()
        return (model, client, try #require(model.selected))
    }

    @Test("O menu lista as versões guardadas, menos a atual; antes de ler o histórico não há menu")
    func listsOlderVersions() async throws {
        let (model, client, task) = try await loaded()
        #expect(model.olderVersions(of: task).isEmpty)
        await model.loadVersions(of: task)
        #expect(model.olderVersions(of: task).map(\.version) == [2, 1])
        #expect(client.sent == ["versões"])

        // A versão subiu e a lista ainda é a de antes: a que era a atual já aparece para restaurar.
        var newer = task
        newer.prompt?.version = 4
        #expect(model.olderVersions(of: newer).map(\.version) == [3, 2, 1])

        // Tarefa sem prompt não pergunta nada ao Helper.
        await model.loadVersions(of: TaskItem(title: "Ligar para a Ana"))
        #expect(client.sent == ["versões"])
    }

    @Test("Restaurar manda o que está no editor no mesmo pedido: o Helper guarda o rascunho sem perder a versão pedida")
    func restoreKeepsTheDraft() async throws {
        let (model, client, task) = try await loaded()
        model.edit(task, text: "# Contexto\nTexto que eu estava escrevendo.")
        await model.restore(task, version: 1)
        // Um pedido só. Gravar o rascunho antes, em separado, tiraria a v1 de um histórico cheio.
        #expect(client.sent == ["restaurar v1 com o rascunho: # Contexto\nTexto que eu estava escrevendo."])
        #expect(model.confirmation == "Prompt de volta ao texto da v1")
        #expect(model.notice == nil)
        #expect(!model.hasUnsavedEdit)
        #expect(model.busy.isEmpty)
    }

    @Test("Sem nada no editor, restaurar é um pedido só; a recusa do Helper aparece na tela")
    func restoreRefused() async throws {
        let (model, client, task) = try await loaded()
        await model.restore(task, version: 2)
        #expect(client.sent == ["restaurar v2"])

        client.refusal = "A versão 1 não está mais guardada: ficam as 10 últimas."
        model.edit(task, text: "# Contexto\nRascunho que não pode sumir.")
        await model.restore(task, version: 1)
        #expect(model.notice == "A versão 1 não está mais guardada: ficam as 10 últimas.")
        #expect(model.confirmation == nil)
        // Recusado, o rascunho continua no editor.
        #expect(model.hasUnsavedEdit)
    }

    @Test("Cada linha do menu diz a versão e quando ela foi gravada; as de antes do histórico, “sem data”")
    func menuTitles() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try #require(TimeZone(identifier: "America/Sao_Paulo"))
        // Agora: 03/12/2026 09:00 em São Paulo.
        let now = day
        func title(_ version: Int, _ savedAt: Date?) -> String {
            PromptVersionMenu.title(PromptVersion(version: version, savedAt: savedAt), now: now, calendar: calendar)
        }
        #expect(title(4, now.addingTimeInterval(-1_800)) == "Restaurar v4 · hoje 08:30")
        #expect(title(3, now.addingTimeInterval(-86_400)) == "Restaurar v3 · ontem 09:00")
        #expect(title(2, now.addingTimeInterval(-5 * 86_400 - 3_600)) == "Restaurar v2 · 28/11 08:00")
        #expect(title(1, nil) == "Restaurar v1 · sem data")
    }

    @Test("Na demonstração a tarefa de código tem versões anteriores, e restaurar cria a versão seguinte")
    func demo() async throws {
        let hub = UpdateHub()
        let client = DemoRuntimeClient()
        let model = TasksModel(client: client, hub: hub)
        model.start()
        await eventually { model.selected?.prompt != nil }
        let task = try #require(model.selected)
        let current = try #require(task.prompt?.version)
        try #require(current > 1)

        await model.loadVersions(of: task)
        let older = model.olderVersions(of: task)
        #expect(older.map(\.version) == Array((1..<current).reversed()))
        #expect(older.allSatisfy { $0.savedAt != nil })

        await model.restore(task, version: 1)
        #expect(model.notice == nil)
        guard case .tasks(let list) = await client.send(.tasks(TaskQuery())) else { Issue.record("sem tarefas"); return }
        #expect(list.first { $0.id == task.id }?.prompt?.version == current + 1)
    }
}
