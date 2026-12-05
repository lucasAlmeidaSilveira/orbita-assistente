import AppKit
import SwiftUI
import OrbitaCore
import OrbitaDesign

/// Tarefas (`docs/design/tarefa.png`): à esquerda as tarefas por projeto; à direita de onde a
/// tarefa veio e, nas de código, o prompt para Claude Code com as lacunas e o contexto usado.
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

/// "● prompt pronto" ou "◌ gerando prompt…" (pulsando) na linha de uma tarefa de código.
struct PromptState: View {
    let status: TaskStatus

    var body: some View {
        switch status {
        case .generatingPrompt:
            // O conteúdo do Shimmer não herda fonte do SwiftUI: vai explícita.
            Shimmer { Text("◌ gerando prompt…").font(Tokens.Fonts.small).foregroundStyle(Tokens.Colors.textTertiary) }
        case .promptReady:
            Text("● prompt pronto").foregroundStyle(Tokens.Colors.accent)
        case .inProgress:
            Text("● em implementação").foregroundStyle(Tokens.Colors.textTertiary)
        case .open, .done:
            EmptyView()
        }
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
                        if !isDone { PromptState(status: task.status) }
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
            .accessibilityLabel(spokenLabel)
            .accessibilityAddTraits(isSelected ? .isSelected : [])
        }
        .padding(.horizontal, Tokens.Space.s12)
        .padding(.vertical, Tokens.Space.s10)
        .background(isSelected ? Tokens.Colors.rowSelected : .clear, in: RoundedRectangle(cornerRadius: Tokens.Radius.card))
        .overlay(RoundedRectangle(cornerRadius: Tokens.Radius.card).strokeBorder(isSelected ? Tokens.Colors.accent : .clear, lineWidth: Tokens.Stroke.hairline))
    }

    /// Quem pediu (ou o agente que criou) e o prazo.
    private var metaParts: [String] {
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
        return parts
    }

    /// "· Ana · hoje".
    private var meta: String {
        let text = metaParts.joined(separator: " · ")
        return (task.needsCode || (task.urgency == .urgent && task.status != .done)) && !text.isEmpty ? "· \(text)" : text
    }

    /// A linha numa frase só para o VoiceOver, sem os símbolos:
    /// "Enviar orçamento revisado, tarefa de código, prompt pronto, urgente, Ana, amanhã".
    var spokenLabel: String {
        var parts = [task.title]
        if task.needsCode { parts.append("tarefa de código") }
        switch task.status {
        case .generatingPrompt: parts.append("gerando prompt")
        case .promptReady: parts.append("prompt pronto")
        case .inProgress: parts.append("em implementação")
        case .open, .done: break
        }
        if task.urgency == .urgent, task.status != .done { parts.append("urgente") }
        return (parts + metaParts).joined(separator: ", ")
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
                    if !task.origin.agents.isEmpty { originText }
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

                TaskProgress(task: task)
            }
            .padding(.horizontal, Tokens.Space.s24)
            .padding(.top, Tokens.Space.s20)
            .padding(.bottom, Tokens.Space.s16)
            .overlay(alignment: .bottom) { Hairline(axis: .horizontal) }

            if task.needsCode {
                CodeTaskBody(model: model, task: task)
            } else {
                plainBody
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    /// "· criada por Proxima → Kepler → prompt por Galileo": quem escreveu o prompt é o último
    /// agente da origem, porque o runtime o acrescenta ao anexar o prompt.
    private var originText: Text {
        var creators = task.origin.agents
        var writer: AgentID?
        if task.prompt != nil, creators.count > 1 { writer = creators.removeLast() }
        func name(_ id: AgentID) -> Text {
            Text(agentName(id)).fontWeight(.medium).foregroundStyle(Tokens.Colors.textSecondary)
        }
        var text = Text("· criada por ")
        for (index, id) in creators.enumerated() {
            text = text + (index > 0 ? Text(" → ") : Text("")) + name(id)
        }
        if let writer { text = text + Text(" → prompt por ") + name(writer) }
        return text
    }

    private var plainBody: some View {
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
}

/// Andamento: tarefa de código passa por Tarefa criada → Prompt pronto → Em implementação →
/// Concluída; as outras, só pelo primeiro e pelo último.
struct TaskProgress: View {
    let task: TaskItem

    private var steps: [String] {
        task.needsCode ? ["Tarefa criada", "Prompt pronto", "Em implementação", "Concluída"] : ["Tarefa criada", "Concluída"]
    }

    /// O passo em que a tarefa está agora.
    var current: Int {
        let last = steps.count - 1
        switch task.status {
        case .open, .generatingPrompt: return 0
        case .promptReady: return min(1, last)
        case .inProgress: return min(2, last)
        case .done: return last
        }
    }

    var body: some View {
        HStack(spacing: Tokens.Space.s10) {
            ForEach(Array(steps.enumerated()), id: \.offset) { index, title in
                if index > 0 {
                    Rectangle().fill(Tokens.Colors.borderStrong).frame(width: Tokens.Size.stepLine, height: Tokens.Stroke.hairline)
                }
                step(title, index: index)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Andamento: \(steps[current]), passo \(current + 1) de \(steps.count)")
    }

    private func step(_ title: String, index: Int) -> some View {
        let isPast = index < current
        let isCurrent = index == current
        return HStack(spacing: Tokens.Space.s8) {
            Circle()
                .fill(isPast ? Tokens.Colors.accent : Tokens.Colors.bg)
                .overlay(Circle().strokeBorder(
                    isPast || isCurrent ? Tokens.Colors.accent : Tokens.Colors.borderDashed,
                    lineWidth: isCurrent ? Tokens.Stroke.stepCurrent : Tokens.Stroke.hairline
                ))
                .frame(width: Tokens.Size.statusDot, height: Tokens.Size.statusDot)
                .shadow(color: isCurrent ? Tokens.Colors.accent.opacity(Tokens.Glow.step.opacity) : .clear, radius: Tokens.Glow.step.radius)
            Text(title)
                .font(Tokens.Fonts.caption)
                .foregroundStyle(index <= current ? Tokens.Colors.textPrimary : Tokens.Colors.textMuted)
        }
    }
}

private struct PromptVersionKey: Hashable {
    let task: UUID
    let version: Int
}

/// "editável · v3" como menu: as versões guardadas do prompt, cada uma com a data e "Restaurar".
/// Restaurar cria uma versão nova com o texto antigo; a atual continua guardada.
struct PromptVersionMenu: View {
    let current: Int
    /// As versões a que dá para voltar, da mais nova para a mais antiga.
    let older: [PromptVersion]
    var now = Date()
    let restore: (Int) -> Void

    var body: some View {
        OrbitaMenu {
            OrbitaMenuEntry.header("Versão atual: v\(current)")
            for version in older {
                OrbitaMenuEntry.item("Restaurar v\(version.version)", trailing: Self.date(version, now: now)) { restore(version.version) }
            }
        } label: { isOpen in
            HStack(spacing: Tokens.Space.s4) {
                Text("editável · v\(current)").font(Tokens.Fonts.small)
                Image(systemName: "chevron.down")
                    .font(Tokens.Fonts.iconClose)
                    .foregroundStyle(isOpen ? Tokens.Colors.accent : Tokens.Colors.textMuted)
            }
            .foregroundStyle(isOpen ? Tokens.Colors.textSecondary : Tokens.Colors.textMuted)
            .contentShape(Rectangle())
        }
        .fixedSize()
        .orbitaTip("As \(PromptVersion.kept) últimas versões ficam guardadas. Restaurar cria uma versão nova com o texto antigo.")
        .accessibilityLabel("Versões do prompt")
        .accessibilityValue("versão \(current), editável; \(older.count == 1 ? "1 anterior guardada" : "\(older.count) anteriores guardadas")")
    }

    /// "Restaurar v2 · ontem 18:40". As versões de antes de o histórico existir não têm data.
    static func title(_ version: PromptVersion, now: Date, calendar: Calendar = .current) -> String {
        "Restaurar v\(version.version) · \(date(version, now: now, calendar: calendar))"
    }

    /// A data à direita da linha no menu: "ontem 18:40", ou "sem data".
    static func date(_ version: PromptVersion, now: Date, calendar: Calendar = .current) -> String {
        guard let savedAt = version.savedAt else { return "sem data" }
        return DayLabel.text(for: savedAt, relativeTo: now, calendar: calendar, withTime: true)
    }
}

struct PromptVersionMenu_Previews: PreviewProvider {
    static var previews: some View {
        let now = Date()
        return VStack(alignment: .leading, spacing: Tokens.Space.s12) {
            PromptVersionMenu(current: 2, older: [PromptVersion(version: 1, savedAt: nil)], now: now) { _ in }
            PromptVersionMenu(
                current: 12,
                older: (2...11).reversed().map { PromptVersion(version: $0, savedAt: now.addingTimeInterval(Double($0 - 12) * 30_000)) },
                now: now
            ) { _ in }
            // O menu aberto, como a lista desenha.
            OrbitaMenuList(entries: [
                .header("Versão atual: v4"),
                .item("Restaurar v3", trailing: PromptVersionMenu.date(PromptVersion(version: 3, savedAt: now.addingTimeInterval(-3_600)), now: now)) {},
                .item("Restaurar v1", trailing: "sem data") {},
            ], highlighted: 1)
            .frame(width: Tokens.Size.menuMinWidth)
            .background(Tokens.Colors.correctionBg, in: RoundedRectangle(cornerRadius: Tokens.Radius.control))
        }
        .padding(Tokens.Space.s24)
        .background(Tokens.Colors.bg)
        .previewDisplayName("Versões do prompt · uma anterior sem data, dez anteriores e os textos do menu")
    }
}

/// O prompt para Claude Code, as lacunas e o contexto usado (`Tarefa.dc.html`).
private struct CodeTaskBody: View {
    let model: TasksModel
    let task: TaskItem
    @State private var configuring: Project?

    private var isGenerating: Bool { task.status == .generatingPrompt }
    private var project: Project? { model.project(of: task) }

    var body: some View {
        HStack(alignment: .top, spacing: Tokens.Space.s20) {
            VStack(alignment: .leading, spacing: Tokens.Space.s10) {
                header
                if task.prompt != nil {
                    PromptEditor(
                        text: Binding(get: { model.promptText(of: task) }, set: { model.edit(task, text: $0) }),
                        project: project?.name,
                        isEditable: !isGenerating && task.status != .done,
                        onCommit: { Task { await model.commitDraft(task) } }
                    )
                    .opacity(isGenerating ? Tokens.Opacity.disabled : 1)
                    messages
                    footer
                } else {
                    emptyPrompt
                    messages
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)

            VStack(alignment: .leading, spacing: Tokens.Space.s14) {
                if let gaps = task.prompt?.gaps, !gaps.isEmpty {
                    GapCard(gaps: gaps, isEnabled: !isGenerating && task.status != .done) { gap, answer in
                        Task { await model.answer(task, gap: gap, with: answer) }
                    }
                }
                contextCard
            }
            .frame(width: Tokens.Size.gapAside)
        }
        .padding(.horizontal, Tokens.Space.s24)
        .padding(.vertical, Tokens.Space.s18)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .sheet(item: $configuring) { project in
            ProjectRepositorySheet(model: model, project: project) { configuring = nil }
        }
    }

    private var header: some View {
        HStack(spacing: Tokens.Space.s10) {
            HUDLabel("Prompt para Claude Code", color: Tokens.Colors.accent).accessibilityAddTraits(.isHeader)
            if isGenerating {
                Shimmer { Text("◌ gerando prompt…").font(Tokens.Fonts.small).foregroundStyle(Tokens.Colors.textTertiary) }
            } else if let prompt = task.prompt {
                let older = model.olderVersions(of: task)
                Group {
                    if task.status == .done || older.isEmpty {
                        Text(task.status == .done ? "v\(prompt.version)" : "editável · v\(prompt.version)")
                            .font(Tokens.Fonts.small)
                            .foregroundStyle(Tokens.Colors.textMuted)
                    } else {
                        PromptVersionMenu(current: prompt.version, older: older) { version in
                            Task { await model.restore(task, version: version) }
                        }
                        .disabled(model.busy.contains(task.id))
                    }
                }
                // A lista é lida de novo quando a tarefa ou a versão muda.
                .task(id: PromptVersionKey(task: task.id, version: prompt.version)) { await model.loadVersions(of: task) }
            }
            Spacer(minLength: Tokens.Space.s8)
            if task.status != .done {
                Button(task.prompt == nil ? "Gerar prompt" : "Gerar de novo") { Task { await model.regenerate(task) } }
                    .buttonStyle(.orbita(.secondary, height: Tokens.Size.iconButton))
                    .disabled(isGenerating || model.busy.contains(task.id))
                    .orbitaTip("Pede ao Galileo um prompt novo, com as respostas das lacunas")
            }
        }
    }

    private var emptyPrompt: some View {
        Group {
            if isGenerating {
                Shimmer { Text("◌ O Galileo está escrevendo o prompt…").font(Tokens.Fonts.mono12).foregroundStyle(Tokens.Colors.textTertiary) }
            } else {
                Text("Esta tarefa ainda não tem prompt. Use “Gerar prompt” para pedir um ao Galileo.")
                    .font(Tokens.Fonts.caption)
                    .foregroundStyle(Tokens.Colors.textMuted)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.horizontal, Tokens.Space.s18)
        .padding(.vertical, Tokens.Space.s16)
        .frame(maxWidth: .infinity, alignment: .topLeading)
        .background(Tokens.Colors.promptBg, in: RoundedRectangle(cornerRadius: Tokens.Radius.panel))
        .overlay(RoundedRectangle(cornerRadius: Tokens.Radius.panel).strokeBorder(Tokens.Colors.promptBorder, lineWidth: Tokens.Stroke.hairline))
    }

    /// Falha do último pedido, confirmação ou o que falta para abrir no Claude Code.
    @ViewBuilder private var messages: some View {
        if let notice = model.notice {
            note(notice, color: Tokens.Colors.danger)
        } else if let confirmation = model.confirmation {
            note(confirmation, color: Tokens.Colors.accent)
        }
        if task.prompt != nil, task.status != .done {
            let open = model.openGaps(of: task)
            if open > 0 {
                note(
                    open == 1
                        ? "Falta responder 1 lacuna: o Claude Code recebe o marcador ⟨…⟩ como está."
                        : "Faltam responder \(open) lacunas: o Claude Code recebe os marcadores ⟨…⟩ como estão.",
                    color: Tokens.Colors.attention
                )
            }
            if let blocker = openBlocker { note(blocker, color: Tokens.Colors.textMuted) }
        }
    }

    private func note(_ text: String, color: Color) -> some View {
        Text(text)
            .font(Tokens.Fonts.caption)
            .foregroundStyle(color)
            .fixedSize(horizontal: false, vertical: true)
    }

    /// Por que "Abrir no Claude Code" não funciona, se não funciona.
    private var openBlocker: String? {
        guard let project else { return "A tarefa está na Caixa geral: mova para um projeto com repositório para abrir no Claude Code." }
        guard project.repositoryPath != nil else { return "Configure o repositório do projeto “\(project.name)” para abrir no Claude Code." }
        return nil
    }

    private var footer: some View {
        HStack(spacing: Tokens.Space.s10) {
            PlanModeButton(isOn: task.prompt?.startInPlanMode ?? true) {
                Task { await model.setPlanMode(task, !(task.prompt?.startInPlanMode ?? true)) }
            }
            .disabled(isGenerating || task.status == .done)
            Spacer(minLength: Tokens.Space.s8)
            Button { Task { await model.openInClaudeCode(task) } } label: {
                Label("Abrir no Claude Code", systemImage: "terminal")
            }
            .buttonStyle(.orbita(.secondary, height: Tokens.Size.buttonFinal))
            .disabled(isGenerating || openBlocker != nil || model.busy.contains(task.id))
            .orbitaTip("Abre o Terminal na pasta do repositório e roda claude com este prompt")
            Button(action: copyCommand) {
                HStack(spacing: Tokens.Space.s8) {
                    Image(systemName: "doc.on.doc")
                    Text("Copiar prompt")
                    Text("⌘C").font(Tokens.Fonts.mono11)
                }
            }
            .buttonStyle(.orbita(.primary, height: Tokens.Size.buttonFinal))
            .keyboardShortcut("c", modifiers: .command)
            .accessibilityLabel("Copiar prompt")
        }
    }

    /// ⌘C: com texto selecionado em qualquer campo, copia a seleção, como sempre; sem seleção,
    /// copia o prompt inteiro.
    private func copyCommand() {
        if let field = NSApp.keyWindow?.firstResponder as? NSTextView, field.selectedRange().length > 0 {
            field.copy(nil)
        } else {
            model.copy(task)
        }
    }

    private var contextCard: some View {
        VStack(alignment: .leading, spacing: Tokens.Space.s10) {
            HUDLabel("Contexto usado").accessibilityAddTraits(.isHeader)
            let context = task.prompt?.context ?? []
            if context.isEmpty {
                Text(task.prompt == nil ? "Aparece quando o prompt chegar." : "Só o pedido: nenhum repositório nem conversa.")
                    .font(Tokens.Fonts.caption)
                    .foregroundStyle(Tokens.Colors.textMuted)
                    .fixedSize(horizontal: false, vertical: true)
            }
            ForEach(context, id: \.self) { reference in
                HStack(spacing: Tokens.Space.s8) {
                    Image(systemName: "checkmark")
                        .font(Tokens.Fonts.iconClose)
                        .foregroundStyle(Tokens.Colors.accent)
                        .frame(width: Tokens.Size.contextCheck)
                        .accessibilityHidden(true)
                    Text(label(reference))
                        .font(Tokens.Fonts.caption)
                        .foregroundStyle(Tokens.Colors.textSecondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
            }
            if let project {
                Button("Configurar projeto \(project.name)") { configuring = project }
                    .buttonStyle(.plain)
                    .font(Tokens.Fonts.caption)
                    .foregroundStyle(Tokens.Colors.accent)
            }
        }
        .padding(Tokens.Space.s14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Tokens.Colors.surface, in: RoundedRectangle(cornerRadius: Tokens.Radius.panel))
        .overlay(RoundedRectangle(cornerRadius: Tokens.Radius.panel).strokeBorder(Tokens.Colors.borderSubtle, lineWidth: Tokens.Stroke.hairline))
    }

    private func label(_ reference: ContextRef) -> String {
        switch reference {
        case .repository(let path): "Repositório \(path)"
        case .claudeMD: "CLAUDE.md do projeto"
        case .stack(let stack): "Stack: \(stack)"
        case .conversation: task.origin.senderName.map { "Conversa com \($0)" } ?? "Conversa de origem"
        }
    }
}

/// "Começar em modo plano": botão com um interruptor pequeno dentro.
private struct PlanModeButton: View {
    let isOn: Bool
    let toggle: () -> Void

    var body: some View {
        Button(action: toggle) {
            HStack(spacing: Tokens.Space.s8) {
                Capsule()
                    .fill(isOn ? Tokens.Colors.accent : Tokens.Colors.borderStrong)
                    .frame(width: Tokens.Size.miniToggle.width, height: Tokens.Size.miniToggle.height)
                    .overlay(alignment: isOn ? .trailing : .leading) {
                        Circle()
                            .fill(Tokens.Colors.bg)
                            .frame(width: Tokens.Size.miniToggleKnob, height: Tokens.Size.miniToggleKnob)
                            .padding(Tokens.Space.s2)
                    }
                Text("Começar em modo plano")
                    .font(Tokens.Fonts.caption)
                    .foregroundStyle(Tokens.Colors.textSecondary)
            }
            .padding(.horizontal, Tokens.Space.s12)
            .frame(height: Tokens.Size.button)
            .background(Tokens.Colors.surfaceRaised, in: RoundedRectangle(cornerRadius: Tokens.Radius.control))
            .overlay(RoundedRectangle(cornerRadius: Tokens.Radius.control).strokeBorder(Tokens.Colors.border, lineWidth: Tokens.Stroke.hairline))
            .contentShape(RoundedRectangle(cornerRadius: Tokens.Radius.control))
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Começar em modo plano")
        .accessibilityValue(isOn ? "ligado" : "desligado")
        .accessibilityAddTraits(.isToggle)
        .orbitaTip("Abre o Claude Code com --permission-mode plan: ele propõe um plano antes de editar")
    }
}

#if DEBUG
struct TasksScreen_Previews: PreviewProvider {
    @MainActor
    private static func screen(
        _ change: (inout DemoSystem) -> Void = { _ in }, tab: TasksModel.Tab = .open, select index: Int? = nil
    ) -> some View {
        var sample = DemoSystem.design
        change(&sample)
        let model = TasksModel(client: DemoRuntimeClient(sample: sample))
        model.tab = tab
        model.selection = index.map { sample.tasks[$0].id }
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
        screen(select: 0).previewDisplayName("Código · prompt pronto com lacuna")
        screen({ $0.tasks[0].status = .generatingPrompt }, select: 0).previewDisplayName("Código · gerando de novo")
        screen(select: 6).previewDisplayName("Código · gerando o primeiro prompt")
        screen({ $0.projects[0].repositoryPath = nil }, select: 0).previewDisplayName("Código · sem repositório")
        screen({ $0.tasks[0].status = .inProgress }, select: 0).previewDisplayName("Código · em implementação")
        screen(select: 1).previewDisplayName("Sem código")
    }
}
#endif
