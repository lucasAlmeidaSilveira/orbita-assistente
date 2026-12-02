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

    @ObservationIgnored private let client: any RuntimeClient
    @ObservationIgnored private let hub: UpdateHub?
    @ObservationIgnored private var listener: Task<Void, Never>?

    init(client: any RuntimeClient, hub: UpdateHub? = nil) {
        self.client = client
        self.hub = hub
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
            if case .tasks(let list) = try await client.send(.tasks(TaskQuery())) { tasks = list }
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
                tasks[index] = task
            } else {
                tasks.insert(task, at: 0)
            }
        case .taskRemoved(let id):
            tasks.removeAll { $0.id == id }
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
