import AppKit
import Foundation
import Observation
import OrbitaCore

/// Estado da tela Tarefas: a lista por projeto, o filtro e a tarefa selecionada.
@Observable
@MainActor
final class TasksModel {
    enum Tab: Hashable { case open, code, done }

    struct Group: Identifiable {
        /// `nil` = Caixa geral.
        let project: Project?
        let tasks: [TaskItem]
        var id: UUID? { project?.id }
        var title: String { project?.name ?? "Caixa geral" }
    }

    private(set) var tasks: [TaskItem] = []
    private(set) var projects: [Project] = []
    private(set) var notice: String?
    var tab = Tab.open
    var selection: TaskItem.ID?
    /// Texto do prompt sendo editado, por tarefa, até ser gravado.
    private(set) var drafts: [TaskItem.ID: String] = [:]
    /// Aviso curto depois de uma ação ("Prompt copiado").
    private(set) var confirmation: String?
    /// Pedido em andamento por tarefa (gerar de novo, abrir), para não repetir o clique.
    private(set) var busy: Set<TaskItem.ID> = []
    /// As versões guardadas do prompt das tarefas que a tela já abriu, da mais nova para a mais antiga.
    private(set) var promptVersions: [TaskItem.ID: [PromptVersion]] = [:]

    @ObservationIgnored private let client: any RuntimeClient
    @ObservationIgnored private let hub: UpdateHub?
    @ObservationIgnored private var listener: Task<Void, Never>?
    @ObservationIgnored private let copyText: @MainActor (String) -> Void

    init(client: any RuntimeClient, hub: UpdateHub? = nil, copyText: @escaping @MainActor (String) -> Void = TasksModel.pasteboard) {
        self.client = client
        self.hub = hub
        self.copyText = copyText
    }

    static func pasteboard(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }

    func start() {
        if listener == nil, let hub {
            let updates = hub.stream()
            listener = Task { [weak self] in
                for await update in updates { self?.apply(update) }
            }
        }
        Task { await load() }
    }

    func load() async {
        do {
            if case .tasks(let list) = try await client.send(.tasks(TaskQuery())) {
                // Prompt que mudou de versão no runtime vale mais que o rascunho de antes.
                let versions = Dictionary(list.map { ($0.id, $0.prompt?.version) }, uniquingKeysWith: { first, _ in first })
                for (id, _) in drafts where versions[id] != tasks.first(where: { $0.id == id })?.prompt?.version {
                    drafts[id] = nil
                }
                tasks = list
            }
            if case .projects(let list) = try await client.send(.projects) { projects = list }
            notice = nil
        } catch {
            notice = error.localizedDescription
        }
        if selection == nil || !tasks.contains(where: { $0.id == selection }) {
            selection = groups.first?.tasks.first?.id
        }
    }

    private func apply(_ update: RuntimeUpdate) {
        switch update {
        case .taskChanged(let task):
            if let index = tasks.firstIndex(where: { $0.id == task.id }) {
                // Prompt novo do runtime (gerado de novo, lacuna respondida) substitui o rascunho.
                if tasks[index].prompt?.version != task.prompt?.version { drafts[task.id] = nil }
                tasks[index] = task
            } else {
                tasks.insert(task, at: 0)
            }
        case .taskRemoved(let id):
            tasks.removeAll { $0.id == id }
            promptVersions[id] = nil
            if selection == id { selection = nil }
        case .projectsChanged(let list):
            projects = list
        default:
            break
        }
    }

    // MARK: Leitura

    var openCount: Int { tasks.filter { $0.status != .done }.count }
    var codeCount: Int { tasks.filter { $0.status != .done && $0.needsCode }.count }

    /// "7 abertas · 3 com código"
    var summary: String {
        var parts = ["\(openCount) \(openCount == 1 ? "aberta" : "abertas")"]
        if codeCount > 0 { parts.append("\(codeCount) com código") }
        return parts.joined(separator: " · ")
    }

    private var visible: [TaskItem] {
        tasks.filter { task in
            switch tab {
            case .open: task.status != .done
            case .code: task.status != .done && task.needsCode
            case .done: task.status == .done
            }
        }
    }

    /// Por projeto, na ordem dos projetos, com a Caixa geral por último. Projeto sem tarefa não aparece.
    var groups: [Group] {
        let visible = visible
        var groups = projects.compactMap { project -> Group? in
            let own = visible.filter { $0.project == project.id }
            return own.isEmpty ? nil : Group(project: project, tasks: own)
        }
        let known = Set(projects.map(\.id))
        let inbox = visible.filter { $0.project.map { !known.contains($0) } ?? true }
        if !inbox.isEmpty { groups.append(Group(project: nil, tasks: inbox)) }
        return groups
    }

    var selected: TaskItem? {
        tasks.first { $0.id == selection }
    }

    func project(of task: TaskItem) -> Project? {
        projects.first { $0.id == task.project }
    }

    // MARK: Prompt

    /// O texto mostrado no editor: o rascunho, se há, senão o do runtime.
    func promptText(of task: TaskItem) -> String {
        drafts[task.id] ?? task.prompt?.markdown ?? ""
    }

    func edit(_ task: TaskItem, text: String) {
        drafts[task.id] = text == task.prompt?.markdown ? nil : text
    }

    var hasUnsavedEdit: Bool {
        selection.map { drafts[$0] != nil } ?? false
    }

    /// Lacunas ainda sem resposta.
    func openGaps(of task: TaskItem) -> Int {
        task.prompt?.gaps.filter { $0.answer == nil }.count ?? 0
    }

    /// Lê do Helper as versões guardadas do prompt. É uma consulta ao banco: não chama o modelo.
    func loadVersions(of task: TaskItem) async {
        guard task.prompt != nil else { return }
        if case .promptVersions(let list)? = try? await client.send(.promptVersions(task: task.id)) {
            promptVersions[task.id] = list
        }
    }

    /// As versões a que dá para voltar: as guardadas, menos a atual.
    func olderVersions(of task: TaskItem) -> [PromptVersion] {
        guard let current = task.prompt?.version else { return [] }
        return (promptVersions[task.id] ?? []).filter { $0.version != current }
    }

    /// Volta ao texto de uma versão guardada, como versão nova.
    func restore(_ task: TaskItem, version: Int) async {
        guard !busy.contains(task.id) else { return }
        busy.insert(task.id)
        defer { busy.remove(task.id) }
        // O que está no editor vai junto e o Helper o guarda como versão antes de restaurar: nada do
        // que você escreveu se perde, e a versão pedida não sai do histórico por causa disso.
        if await send(.restorePrompt(task: task.id, version: version, draft: drafts[task.id])) {
            drafts[task.id] = nil
            confirmation = "Prompt de volta ao texto da v\(version)"
        }
    }

    /// Grava o texto editado (a versão sobe no runtime).
    @discardableResult
    func commitDraft(_ task: TaskItem) async -> Bool {
        guard let text = drafts[task.id], var current = tasks.first(where: { $0.id == task.id }), current.prompt != nil else { return true }
        current.prompt?.markdown = text
        guard await send(.updateTask(current)) else { return false }
        drafts[task.id] = nil
        return true
    }

    func setPlanMode(_ task: TaskItem, _ isOn: Bool) async {
        guard var current = tasks.first(where: { $0.id == task.id }), current.prompt != nil else { return }
        current.prompt?.startInPlanMode = isOn
        // O rascunho vai junto, para não ser desfeito pelo aviso que volta do Helper.
        if let text = drafts[task.id] { current.prompt?.markdown = text }
        if await send(.updateTask(current)) { drafts[task.id] = nil }
    }

    func answer(_ task: TaskItem, gap: Gap, with text: String) async {
        // Responder troca o marcador no texto do runtime: o rascunho é gravado antes.
        guard await commitDraft(task) else { return }
        _ = await send(.answerGap(task: task.id, gap: gap.id, answer: text))
    }

    func regenerate(_ task: TaskItem) async {
        guard !busy.contains(task.id) else { return }
        busy.insert(task.id)
        defer { busy.remove(task.id) }
        drafts[task.id] = nil
        _ = await send(.regeneratePrompt(task: task.id))
    }

    /// Copia o prompt inteiro, com o que está no editor.
    func copy(_ task: TaskItem) {
        copyText(promptText(of: task))
        confirmation = "Prompt copiado"
        notice = nil
    }

    func openInClaudeCode(_ task: TaskItem) async {
        guard !busy.contains(task.id) else { return }
        busy.insert(task.id)
        defer { busy.remove(task.id) }
        guard await commitDraft(task) else { return }
        if await send(.openInClaudeCode(task: task.id)) { confirmation = "Abrindo o Claude Code no Terminal…" }
    }

    /// Repositório e stack do projeto, pela folha "Configurar projeto".
    func saveProject(_ project: Project) async -> Bool {
        await send(.upsertProject(project))
    }

    /// Manda um pedido e põe o motivo da falha no aviso. `true` quando deu certo.
    private func send(_ request: RuntimeRequest) async -> Bool {
        do {
            switch try await client.send(request) {
            case .ok:
                notice = nil
                return true
            case .failure(let message):
                notice = message
                confirmation = nil
            default:
                notice = RuntimeClientError.badReply.errorDescription
            }
        } catch {
            notice = error.localizedDescription
        }
        return false
    }

    // MARK: Ações

    func setDone(_ task: TaskItem, _ done: Bool) async {
        var changed = task
        changed.status = done ? .done : .open
        do {
            switch try await client.send(.updateTask(changed)) {
            case .ok:
                notice = nil
                // O aviso do Helper traz a hora de conclusão; isto cobre a conexão sem assinatura.
                if let index = tasks.firstIndex(where: { $0.id == task.id }), tasks[index].status != changed.status {
                    tasks[index] = changed
                }
            case .failure(let message): notice = message
            default: notice = RuntimeClientError.badReply.errorDescription
            }
        } catch {
            notice = error.localizedDescription
        }
    }
}
