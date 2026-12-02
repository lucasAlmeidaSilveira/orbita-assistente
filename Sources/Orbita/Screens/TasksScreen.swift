import SwiftUI
import OrbitaCore
import OrbitaDesign

/// Tarefas (`docs/design/tarefa.png`, só a lista nesta fase): à esquerda as tarefas por projeto,
/// à direita de onde a tarefa veio. O prompt para Claude Code chega com o Galileo.
struct TasksScreen: View {
    @Bindable var model: TasksModel
    /// Nome do planeta de um agente, para "criada por Proxima".
    var agentName: (AgentID) -> String = { $0.rawValue.capitalized }
    var onLog: (TaskItem) -> Void = { _ in }

    var body: some View {
        HStack(spacing: 0) {
            list
                .frame(width: Tokens.Size.taskList)
                .overlay(alignment: .trailing) { Hairline(axis: .vertical) }
            Group {
                if let task = model.selected {
                    TaskDetail(model: model, task: task, agentName: agentName, onLog: onLog)
                } else {
                    Text("Selecione uma tarefa para ver de onde ela veio.")
                        .font(Tokens.Fonts.body)
                        .foregroundStyle(Tokens.Colors.textTertiary)
                        .padding(Tokens.Space.s24)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .background(Tokens.Colors.bg)
        .task { model.start() }
    }

    private var list: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: Tokens.Space.s12) {
                HStack(alignment: .firstTextBaseline, spacing: Tokens.Space.s10) {
                    Text("Tarefas").font(Tokens.Fonts.display()).accessibilityAddTraits(.isHeader)
                    Text(model.summary).font(Tokens.Fonts.caption).foregroundStyle(Tokens.Colors.textMuted)
                }
                SegmentedControl(
                    "Filtro",
                    options: [.init(TasksModel.Tab.open, "Abertas"), .init(.code, "Com código"), .init(.done, "Feitas")],
                    selection: $model.tab
                )
                if let notice = model.notice {
                    Text(notice)
                        .font(Tokens.Fonts.caption)
                        .foregroundStyle(Tokens.Colors.danger)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .padding(.horizontal, Tokens.Space.s20)
            .padding(.top, Tokens.Space.s20)
            .padding(.bottom, Tokens.Space.s10)

            ScrollView {
                LazyVStack(alignment: .leading, spacing: Tokens.Space.s2) {
                    let groups = model.groups
                    if groups.isEmpty {
                        Text(emptyText)
                            .font(Tokens.Fonts.caption)
                            .foregroundStyle(Tokens.Colors.textMuted)
                            .fixedSize(horizontal: false, vertical: true)
                            .padding(Tokens.Space.s12)
                    }
                    ForEach(groups) { group in
                        HStack(spacing: Tokens.Space.s8) {
                            Circle()
                                .fill(group.project == nil ? Tokens.Colors.pausedLine : Tokens.Colors.orbitProjetos)
                                .frame(width: Tokens.Size.dot, height: Tokens.Size.dot)
                            HUDLabel(group.title)
                        }
                        .padding(.horizontal, Tokens.Space.s12)
                        .padding(.top, Tokens.Space.s12)
                        .padding(.bottom, Tokens.Space.s4)
                        .accessibilityElement(children: .combine)
                        .accessibilityAddTraits(.isHeader)

                        ForEach(group.tasks) { task in
                            SelectableTaskRow(model: model, task: task, agentName: agentName)
                        }
                    }
                }
                .padding(.horizontal, Tokens.Space.s8)
                .padding(.bottom, Tokens.Space.s16)
            }
        }
    }

    private var emptyText: String {
        switch model.tab {
        case .open: "Nenhuma tarefa aberta. Quando alguém pedir algo numa conversa escutada, ela aparece aqui."
        case .code: "Nenhuma tarefa de código aberta."
        case .done: "Nenhuma tarefa concluída ainda."
        }
    }
}

/// Lê a seleção no próprio corpo: dentro de uma pilha preguiçosa, a linha só se redesenha
/// quando ela mesma observa o que mudou.
private struct SelectableTaskRow: View {
    let model: TasksModel
    let task: TaskItem
    let agentName: (AgentID) -> String

    var body: some View {
        TaskRow(
            task: task, isSelected: model.selection == task.id, agentName: agentName,
            select: { model.selection = task.id },
            toggle: { Task { await model.setDone(task, task.status != .done) } }
        )
    }
}

/// Etiqueta "</> código".
struct CodeTag: View {
    var body: some View {
        Text("</> código")
            .font(Tokens.Fonts.hudLabel)
            .foregroundStyle(Tokens.Colors.codeTagText)
            .padding(.horizontal, Tokens.Space.s6)
            .frame(height: Tokens.Size.codeTag)
            .overlay(RoundedRectangle(cornerRadius: Tokens.Radius.tag).strokeBorder(Tokens.Colors.codeTagBorder, lineWidth: Tokens.Stroke.hairline))
            .accessibilityLabel("Tarefa de código")
    }
}

struct TaskRow: View {
    let task: TaskItem
    let isSelected: Bool
    var agentName: (AgentID) -> String = { $0.rawValue.capitalized }
    var now = Date()
    let select: () -> Void
    let toggle: () -> Void

    var body: some View {
        let isDone = task.status == .done
        HStack(alignment: .top, spacing: Tokens.Space.s10) {
            Button(action: toggle) {
                Checkbox(isOn: isDone)
                    .padding(.top, Tokens.Space.s2)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(isDone ? "Reabrir “\(task.title)”" : "Concluir “\(task.title)”")

            Button(action: select) {
                VStack(alignment: .leading, spacing: Tokens.Space.s6) {
                    Text(task.title)
                        .font(Tokens.Fonts.body)
                        .lineSpacing(Tokens.Space.s2)
                        .strikethrough(isDone, color: Tokens.Colors.textMuted)
                        .foregroundStyle(isDone ? Tokens.Colors.textTertiary : Tokens.Colors.textPrimary)
                        .multilineTextAlignment(.leading)
                        .fixedSize(horizontal: false, vertical: true)
                    HStack(spacing: Tokens.Space.s6) {
                        if task.needsCode { CodeTag() }
                        if task.urgency == .urgent, !isDone {
                            Text("urgente").foregroundStyle(Tokens.Colors.attention)
                        }
                        Text(meta)
                    }
                    .font(Tokens.Fonts.small)
                    .foregroundStyle(Tokens.Colors.textMuted)
                    .lineLimit(1)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityAddTraits(isSelected ? .isSelected : [])
        }
        .padding(.horizontal, Tokens.Space.s12)
        .padding(.vertical, Tokens.Space.s10)
        .background(isSelected ? Tokens.Colors.rowSelected : .clear, in: RoundedRectangle(cornerRadius: Tokens.Radius.card))
        .overlay(RoundedRectangle(cornerRadius: Tokens.Radius.card).strokeBorder(isSelected ? Tokens.Colors.accent : .clear, lineWidth: Tokens.Stroke.hairline))
    }

    /// "· Ana · hoje": quem pediu (ou o agente que criou) e o prazo.
    private var meta: String {
        var parts: [String] = []
        if let sender = task.origin.senderName {
            parts.append(sender)
        } else if let agent = task.origin.agents.first {
            parts.append(agentName(agent))
        }
        if task.status == .done, let done = task.completedAt {
            parts.append("feita \(DayLabel.text(for: done, relativeTo: now))")
        } else if let due = task.due {
            parts.append(DayLabel.text(for: due, relativeTo: now))
        }
        let text = parts.joined(separator: " · ")
        return (task.needsCode || (task.urgency == .urgent && task.status != .done)) && !text.isEmpty ? "· \(text)" : text
    }
}

private struct TaskDetail: View {
    let model: TasksModel
    let task: TaskItem
    let agentName: (AgentID) -> String
    let onLog: (TaskItem) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: Tokens.Space.s14) {
                HStack(spacing: Tokens.Space.s8) {
                    ProjectPill(model.project(of: task)?.name ?? "Caixa geral")
                    if task.needsCode { CodeTag() }
                    if !task.origin.agents.isEmpty {
                        Text("· criada por \(Text(task.origin.agents.map(agentName).joined(separator: " → ")).fontWeight(.medium).foregroundStyle(Tokens.Colors.textSecondary))")
                    }
                    Spacer(minLength: Tokens.Space.s8)
                    Button("Ver no log") { onLog(task) }
                        .buttonStyle(.plain)
                        .foregroundStyle(Tokens.Colors.accent)
                }
                .font(Tokens.Fonts.caption)
                .foregroundStyle(Tokens.Colors.textMuted)

                Text(task.title)
                    .font(Tokens.Fonts.display())
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityAddTraits(.isHeader)

                if let quote = task.origin.quote {
                    HStack(alignment: .top, spacing: Tokens.Space.s12) {
                        let sender = task.origin.senderName ?? "?"
                        ContactAvatar(name: sender, isGroup: false, seed: sender, size: Tokens.Size.lumeAvatar)
                        Text("\(Text("\(sender) · \(DayLabel.time(task.createdAt))").fontWeight(.medium).foregroundStyle(Tokens.Colors.textPrimary)) · \(quote)")
                            .font(Tokens.Fonts.body)
                            .lineSpacing(Tokens.Space.s3)
                            .foregroundStyle(Tokens.Colors.textSecondary)
                            .fixedSize(horizontal: false, vertical: true)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .padding(.horizontal, Tokens.Space.s12)
                    .padding(.vertical, Tokens.Space.s10)
                    .background(Tokens.Colors.surfaceRaised, in: RoundedRectangle(cornerRadius: Tokens.Radius.card))
                    .overlay(RoundedRectangle(cornerRadius: Tokens.Radius.card).strokeBorder(Tokens.Colors.borderSubtle, lineWidth: Tokens.Stroke.hairline))
                }

                HStack(spacing: Tokens.Space.s10) {
                    step("Tarefa criada", state: .past)
                    Rectangle().fill(Tokens.Colors.borderStrong).frame(width: Tokens.Size.stepLine, height: Tokens.Stroke.hairline)
                    step("Concluída", state: task.status == .done ? .current : .future)
                }
                .accessibilityElement(children: .combine)
                .accessibilityLabel("Andamento: \(task.status == .done ? "concluída" : "tarefa criada")")
            }
            .padding(.horizontal, Tokens.Space.s24)
            .padding(.top, Tokens.Space.s20)
            .padding(.bottom, Tokens.Space.s16)
            .overlay(alignment: .bottom) { Hairline(axis: .horizontal) }

            VStack(alignment: .leading, spacing: Tokens.Space.s12) {
                HStack(spacing: Tokens.Space.s10) {
                    if let due = task.due {
                        FieldCard("Prazo", value: DayLabel.text(for: due, relativeTo: Date(), withTime: true))
                    }
                    FieldCard("Criada", value: DayLabel.text(for: task.createdAt, relativeTo: Date(), withTime: true))
                    if let done = task.completedAt {
                        FieldCard("Concluída", value: DayLabel.text(for: done, relativeTo: Date(), withTime: true))
                    }
                }
                if task.needsCode {
                    Text("O prompt para Claude Code desta tarefa chega numa próxima fase, com o Galileo.")
                        .font(Tokens.Fonts.caption)
                        .foregroundStyle(Tokens.Colors.textMuted)
                }
                Button(task.status == .done ? "Reabrir tarefa" : "Marcar como feita") {
                    Task { await model.setDone(task, task.status != .done) }
                }
                .buttonStyle(.orbita(task.status == .done ? .secondary : .primary))
                Spacer(minLength: 0)
            }
            .padding(.horizontal, Tokens.Space.s24)
            .padding(.vertical, Tokens.Space.s18)
            .frame(maxWidth: Tokens.Size.readingColumn, maxHeight: .infinity, alignment: .topLeading)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private enum StepState { case past, current, future }

    private func step(_ title: String, state: StepState) -> some View {
        HStack(spacing: Tokens.Space.s8) {
            Circle()
                .fill(state == .past ? Tokens.Colors.accent : Tokens.Colors.bg)
                .overlay(Circle().strokeBorder(
                    state == .future ? Tokens.Colors.borderDashed : Tokens.Colors.accent,
                    lineWidth: state == .current ? Tokens.Stroke.checkbox : Tokens.Stroke.hairline
                ))
                .frame(width: Tokens.Size.statusDot, height: Tokens.Size.statusDot)
            Text(title)
                .font(Tokens.Fonts.caption)
                .foregroundStyle(state == .future ? Tokens.Colors.textMuted : Tokens.Colors.textPrimary)
        }
    }
}

#if DEBUG
struct TasksScreen_Previews: PreviewProvider {
    @MainActor
    private static func screen(_ change: (inout DemoSystem) -> Void = { _ in }, tab: TasksModel.Tab = .open) -> some View {
        var sample = DemoSystem.design
        change(&sample)
        let model = TasksModel(client: DemoRuntimeClient(sample: sample))
        model.tab = tab
        return TasksScreen(model: model)
            .frame(width: Tokens.Size.windowDefault.width - Tokens.Size.sidebar, height: Tokens.Size.windowMin.height)
            .foregroundStyle(Tokens.Colors.textPrimary)
            .preferredColorScheme(.dark)
    }

    static var previews: some View {
        screen().previewDisplayName("Tarefas · abertas")
        screen({ sample in
            for index in sample.tasks.indices.prefix(2) {
                sample.tasks[index].status = .done
                sample.tasks[index].completedAt = Date()
            }
        }, tab: .done)
        .previewDisplayName("Tarefas · feitas")
        screen { $0.tasks = [] }.previewDisplayName("Tarefas · vazio")
    }
}
#endif
