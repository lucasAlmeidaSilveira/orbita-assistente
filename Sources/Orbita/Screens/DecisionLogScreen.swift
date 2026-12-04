import SwiftUI
import OrbitaCore
import OrbitaDesign

/// Log de decisões (`docs/design/log.png`): a lista com filtros e, à direita, o detalhe da
/// decisão com o formulário de correção.
struct DecisionLogScreen: View {
    @Bindable var model: DecisionLogModel
    let agents: [AgentManifest]

    private func agent(_ id: AgentID) -> AgentManifest? {
        agents.first { $0.id == id }
    }

    var body: some View {
        HStack(spacing: 0) {
            VStack(spacing: 0) {
                header
                list
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)

            Group {
                if let detail = model.detail {
                    DecisionDetailView(model: model, detail: detail, agent: agent(detail.entry.decision.agent))
                } else {
                    Text(model.entries.isEmpty ? "Nenhuma decisão para mostrar." : "Selecione uma decisão para ver como o agente pensou.")
                        .font(Tokens.Fonts.body)
                        .foregroundStyle(Tokens.Colors.textTertiary)
                        .padding(Tokens.Space.s20)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                }
            }
            .frame(width: Tokens.Size.logAside)
            .background(Tokens.Colors.bgChrome)
            .overlay(alignment: .leading) { Hairline(axis: .vertical) }
        }
        .background(Tokens.Colors.bg)
        .task { model.start() }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: Tokens.Space.s14) {
            HStack(spacing: Tokens.Space.s14) {
                Text("Log de decisões").font(Tokens.Fonts.display()).accessibilityAddTraits(.isHeader)
                Text(model.summary).font(Tokens.Fonts.caption).foregroundStyle(Tokens.Colors.textMuted).lineLimit(1)
                Spacer(minLength: Tokens.Space.s8)
                SearchField(text: $model.search, prompt: "Buscar mensagem ou pessoa", font: Tokens.Fonts.caption)
                    .frame(width: Tokens.Size.logSearch)
            }
            FlowLayout(spacing: Tokens.Space.s8) {
                ChoiceChip("Todos os agentes", isSelected: model.agentFilter == nil) { model.agentFilter = nil }
                ForEach(agents) { agent in
                    ChoiceChip(agent.planet, isSelected: model.agentFilter == agent.id) {
                        model.agentFilter = model.agentFilter == agent.id ? nil : agent.id
                    }
                }
                Rectangle()
                    .fill(Tokens.Colors.border)
                    .frame(width: Tokens.Stroke.hairline, height: Tokens.Size.filterDivider)
                    .padding(.horizontal, Tokens.Space.s4)
                    .accessibilityHidden(true)
                quick("Ações", .actions)
                quick("Ignoradas", .ignored)
                quick("Confiança média ou baixa", .lowConfidence)
                quick("Corrigidas", .corrected)
            }
            if let notice = model.notice {
                Text(notice)
                    .font(Tokens.Fonts.caption)
                    .foregroundStyle(Tokens.Colors.danger)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.horizontal, Tokens.Space.s24)
        .padding(.top, Tokens.Space.s20)
        .padding(.bottom, Tokens.Space.s14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .overlay(alignment: .bottom) { Hairline(axis: .horizontal) }
    }

    private func quick(_ title: String, _ value: DecisionLogModel.Quick) -> some View {
        ChoiceChip(title, isSelected: model.quick == value) {
            model.quick = model.quick == value ? nil : value
        }
    }

    private var list: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: Tokens.Space.s2) {
                let sections = model.sections
                if sections.isEmpty {
                    Text(model.search.isEmpty && model.quick == nil && model.agentFilter == nil
                        ? "Nenhuma decisão registrada ainda. Elas aparecem aqui assim que um agente analisar algo."
                        : "Nenhuma decisão com esses filtros.")
                        .font(Tokens.Fonts.caption)
                        .foregroundStyle(Tokens.Colors.textMuted)
                        .padding(Tokens.Space.s12)
                }
                ForEach(sections) { section in
                    HUDLabel(section.title)
                        .padding(.horizontal, Tokens.Space.s12)
                        .padding(.top, section.id == sections.first?.id ? Tokens.Space.s4 : Tokens.Space.s12)
                        .padding(.bottom, Tokens.Space.s4)
                        .accessibilityAddTraits(.isHeader)
                    ForEach(section.entries) { entry in
                        SelectableDecisionRow(model: model, entry: entry, agent: agent(entry.decision.agent))
                    }
                }
            }
            .padding(.horizontal, Tokens.Space.s12)
            .padding(.vertical, Tokens.Space.s10)
        }
    }
}

/// Lê a seleção no próprio corpo: dentro de uma pilha preguiçosa, a linha só se redesenha
/// quando ela mesma observa o que mudou.
private struct SelectableDecisionRow: View {
    let model: DecisionLogModel
    let entry: DecisionEntry
    let agent: AgentManifest?

    var body: some View {
        DecisionLogRow(entry: entry, agent: agent, isSelected: model.selection == entry.id) { model.selection = entry.id }
    }
}

struct DecisionLogRow: View {
    let entry: DecisionEntry
    let agent: AgentManifest?
    let isSelected: Bool
    let action: () -> Void

    var body: some View {
        let decision = entry.decision
        Button(action: action) {
            HStack(spacing: Tokens.Space.s12) {
                Text(DayLabel.time(decision.createdAt))
                    .font(Tokens.Fonts.mono11)
                    .foregroundStyle(Tokens.Colors.textMuted)
                    .frame(width: Tokens.Size.logTime, alignment: .leading)
                HStack(spacing: Tokens.Space.s8) {
                    PlanetSphere(orbit: agent?.orbit ?? .comunicacao, size: Tokens.Size.planetList)
                    Text(agent?.planet ?? decision.agent.rawValue.capitalized)
                        .font(Tokens.Fonts.body)
                        .foregroundStyle(Tokens.Colors.textSecondary)
                        .lineLimit(1)
                }
                .frame(width: Tokens.Size.logAgent, alignment: .leading)
                VerdictTag(decision.verdict.tagStyle(urgency: entry.urgency, isCorrected: entry.isCorrected))
                    .frame(width: Tokens.Size.logVerdict, alignment: .leading)
                VStack(alignment: .leading, spacing: Tokens.Space.s2) {
                    Text(entry.message.map { "“\($0.text)”" } ?? decision.summary)
                        .font(Tokens.Fonts.body)
                        .foregroundStyle(Tokens.Colors.textPrimary)
                    secondLine
                        .font(Tokens.Fonts.small)
                        .foregroundStyle(Tokens.Colors.textMuted)
                }
                .lineLimit(1)
                .frame(maxWidth: .infinity, alignment: .leading)
                Text(decision.verdict == .failed ? "—" : decision.confidence.displayName)
                    .font(Tokens.Fonts.small)
                    .foregroundStyle(Tokens.Colors.textTertiary)
                    .frame(width: Tokens.Size.logConfidence, alignment: .trailing)
            }
            .padding(.horizontal, Tokens.Space.s12)
            .padding(.vertical, Tokens.Space.s6)
            .frame(minHeight: Tokens.Size.logRow)
            .background(isSelected ? Tokens.Colors.rowSelected : .clear, in: RoundedRectangle(cornerRadius: Tokens.Radius.card))
            .overlay(RoundedRectangle(cornerRadius: Tokens.Radius.card).strokeBorder(isSelected ? Tokens.Colors.accent : .clear, lineWidth: Tokens.Stroke.hairline))
            .contentShape(RoundedRectangle(cornerRadius: Tokens.Radius.card))
        }
        .buttonStyle(.plain)
        .accessibilityLabel(spokenLabel)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    /// O que vai embaixo da mensagem: o resumo, o erro ou o primeiro passo do raciocínio.
    private var secondBase: String {
        let decision = entry.decision
        if entry.message != nil { return decision.error ?? decision.summary }
        return decision.error ?? decision.steps.first.map(\.text).flatMap { $0 == decision.summary ? nil : $0 } ?? ""
    }

    private var correctionNote: String? {
        guard let correction = entry.correction, entry.isCorrected else { return nil }
        return correction.createdRule == nil ? "você corrigiu" : "você corrigiu · virou regra"
    }

    private var secondLine: Text {
        guard let note = correctionNote else { return Text(secondBase) }
        return Text(secondBase.isEmpty ? "" : "\(secondBase) · ") + Text(note).foregroundStyle(Tokens.Colors.projectChipText)
    }

    /// A linha numa frase só para o VoiceOver, na ordem em que se entende e sem os símbolos:
    /// "Proxima criou uma tarefa às 14:32. “Consegue…?”. Tarefa criada: … Confiança alta."
    var spokenLabel: String {
        let decision = entry.decision
        let planet = agent?.planet ?? decision.agent.rawValue.capitalized
        var parts = ["\(decision.verdict.headline(planet: planet)) às \(DayLabel.time(decision.createdAt))"]
        switch decision.verdict.tagStyle(urgency: entry.urgency) {
        case .urgent: parts.append("Urgente")
        case .attention: parts.append("Atenção")
        default: break
        }
        let first = entry.message.map { "“\($0.text)”" } ?? decision.summary
        parts.append(first)
        if !secondBase.isEmpty, secondBase != first { parts.append(secondBase) }
        if let correctionNote { parts.append(correctionNote.replacingOccurrences(of: " · ", with: ", ").capitalizedFirst) }
        if decision.verdict != .failed { parts.append("Confiança \(decision.confidence.displayName.lowercased())") }
        return parts.map { $0.hasSuffix(".") ? String($0.dropLast()) : $0 }.joined(separator: ". ") + "."
    }
}

private extension String {
    var capitalizedFirst: String { prefix(1).uppercased() + dropFirst() }
}

extension Verdict {
    /// "Proxima ignorou uma mensagem": o título do detalhe no log.
    func headline(planet: String) -> String {
        switch self {
        case .task: "\(planet) criou uma tarefa"
        case .ignored: "\(planet) ignorou uma mensagem"
        case .needsApproval: "\(planet) pediu sua confirmação"
        case .alert: "\(planet) emitiu um alerta"
        case .summary: "\(planet) fez um resumo"
        case .metric: "\(planet) registrou uma métrica"
        case .reclassified: "\(planet) reclassificou uma tarefa"
        case .promptGenerated: "\(planet) gerou um prompt"
        case .failed: "\(planet) não conseguiu decidir"
        case .acted: "\(planet) agiu"
        }
    }
}

/// As frases do detalhe que dependem do tipo de correção.
enum DecisionLogDetailText {
    /// O título do detalhe. Quem organiza tarefas decide sobre uma tarefa, não sobre uma mensagem.
    static func headline(of decision: Decision, planet: String, mode: CorrectionMode) -> String {
        switch (mode, decision.verdict) {
        case (.duplicate, _): "\(planet) descartou uma tarefa repetida"
        case (.project, .task): "\(planet) organizou uma tarefa"
        case (.confirmOnly, .ignored): "\(planet) ignorou uma tarefa"
        default: decision.verdict.headline(planet: planet)
        }
    }

    /// O que a correção disse, em uma frase.
    static func summary(of correction: Correction, decision: Decision, mode: CorrectionMode) -> String {
        if correction.movesProject(of: decision) {
            guard let project = correction.taskOverride?.projectHint, !project.isEmpty else {
                return "Você corrigiu: o lugar certo era a Caixa geral."
            }
            return "Você corrigiu: o projeto certo era “\(project)”."
        }
        guard correction.contradicts(decision) else { return "Você confirmou: estava certo." }
        if mode == .duplicate { return "Você corrigiu: não era duplicata." }
        return "Você corrigiu: deveria ter sido “\(correction.expected.title.lowercased())”."
    }
}

private struct DecisionDetailView: View {
    @Bindable var model: DecisionLogModel
    let detail: DecisionDetail
    let agent: AgentManifest?

    private var decision: Decision { detail.entry.decision }
    private var planet: String { agent?.planet ?? decision.agent.rawValue.capitalized }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: Tokens.Space.s12) {
                PlanetSphere(orbit: agent?.orbit ?? .comunicacao, size: Tokens.Size.planetDetail)
                VStack(alignment: .leading, spacing: Tokens.Space.s2) {
                    Text(DecisionLogDetailText.headline(of: decision, planet: planet, mode: detail.mode))
                        .font(Tokens.Fonts.title())
                        .accessibilityAddTraits(.isHeader)
                    HUDLabel(stamp, tracking: Tokens.Tracking.planet).lineLimit(1)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                VerdictTag(decision.verdict.tagStyle(urgency: detail.entry.urgency, isCorrected: detail.entry.isCorrected))
            }
            .padding(.horizontal, Tokens.Space.s20)
            .padding(.top, Tokens.Space.s18)
            .padding(.bottom, Tokens.Space.s14)
            .overlay(alignment: .bottom) { Hairline(axis: .horizontal) }

            ScrollView {
                VStack(alignment: .leading, spacing: Tokens.Space.s16) {
                    context
                    reasoning
                    if let correction = detail.entry.correction { past(correction) }
                    // Uma decisão já contrariada não é corrigida de novo: os efeitos se somariam.
                    if !detail.entry.isCorrected {
                        CorrectionForm(model: model, detail: detail, planet: planet)
                    }
                }
                .padding(.horizontal, Tokens.Space.s20)
                .padding(.vertical, Tokens.Space.s16)
                .frame(maxWidth: .infinity, alignment: .leading)
            }

            HStack(spacing: Tokens.Space.s10) {
                Text(detail.entry.isCorrected ? "Você já corrigiu esta decisão" : "A correção vira exemplo para o \(planet)")
                    .font(Tokens.Fonts.caption)
                    .foregroundStyle(Tokens.Colors.textMuted)
                Spacer(minLength: Tokens.Space.s8)
                if !detail.entry.isCorrected {
                    Button("Cancelar") { model.cancelCorrection() }
                        .buttonStyle(.orbita(.secondary))
                        .disabled(model.choice == nil)
                    Button(model.isApplying ? "Aplicando…" : "Aplicar correção") { Task { await model.applyCorrection() } }
                        .buttonStyle(.orbita(.primary))
                        .disabled(!model.canApply)
                }
            }
            .padding(.horizontal, Tokens.Space.s20)
            .padding(.vertical, Tokens.Space.s14)
            .overlay(alignment: .top) { Hairline(axis: .horizontal) }
        }
    }

    /// "HOJE 13:47 · CLAUDE SONNET · 1,2 s · 820 TOKENS"; decidida em código, "HOJE 13:47 · SEM MODELO".
    private var stamp: String {
        let usage = decision.usage
        var parts = [DayLabel.text(for: decision.createdAt, relativeTo: Date()) + " " + DayLabel.time(decision.createdAt)]
        // "Claude Sonnet" → "Sonnet": a linha tem de caber no painel.
        let name = usage.model.displayName
        parts.append(decision.isFromCode ? "sem modelo" : name.hasPrefix("Claude ") ? String(name.dropFirst("Claude ".count)) : name)
        if usage.latencyMs > 0 {
            parts.append((Double(usage.latencyMs) / 1000).formatted(.number.precision(.fractionLength(1)).locale(Locale(identifier: "pt_BR"))) + " s")
        }
        let tokens = usage.inputTokens + usage.outputTokens
        if tokens > 0 { parts.append("\(tokens) tokens") }
        return parts.joined(separator: " · ")
    }

    @ViewBuilder private var context: some View {
        if let message = detail.entry.message {
            VStack(alignment: .leading, spacing: Tokens.Space.s8) {
                HUDLabel("Contexto · \(message.chatName)").accessibilityAddTraits(.isHeader)
                VStack(alignment: .leading, spacing: Tokens.Space.s6) {
                    ForEach(detail.context, id: \.id) { previous in
                        Text("\(Text("\(previous.senderName) \(DayLabel.time(previous.sentAt))").fontWeight(.medium).foregroundStyle(Tokens.Colors.textTertiary)) · \(previous.text)")
                            .font(Tokens.Fonts.caption)
                            .lineSpacing(Tokens.Space.s2)
                            .foregroundStyle(Tokens.Colors.textMuted)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Text("\(Text("\(message.senderName) \(DayLabel.time(message.sentAt))").fontWeight(.semibold)) · \(message.text)")
                        .font(Tokens.Fonts.body)
                        .lineSpacing(Tokens.Space.s2)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.horizontal, Tokens.Space.s8)
                        .padding(.vertical, Tokens.Space.s6)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(Tokens.Colors.contextHighlight, in: RoundedRectangle(cornerRadius: Tokens.Radius.small))
                        .padding(.horizontal, -Tokens.Space.s8)
                }
                .padding(Tokens.Space.s12)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Tokens.Colors.surfaceRaised, in: RoundedRectangle(cornerRadius: Tokens.Radius.card))
                .overlay(RoundedRectangle(cornerRadius: Tokens.Radius.card).strokeBorder(Tokens.Colors.borderSubtle, lineWidth: Tokens.Stroke.hairline))
            }
        } else if decision.verdict != .failed {
            VStack(alignment: .leading, spacing: Tokens.Space.s8) {
                HUDLabel("Contexto").accessibilityAddTraits(.isHeader)
                Text("A mensagem original já saiu do Mac (retenção). A decisão continua no log.")
                    .font(Tokens.Fonts.caption)
                    .foregroundStyle(Tokens.Colors.textMuted)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var reasoning: some View {
        VStack(alignment: .leading, spacing: Tokens.Space.s8) {
            HUDLabel("Como o \(planet) pensou").accessibilityAddTraits(.isHeader)
            if decision.steps.isEmpty, detail.rules.isEmpty, decision.error == nil {
                stepRow(.info, Text(decision.summary))
            }
            ForEach(Array(decision.steps.enumerated()), id: \.offset) { _, step in
                stepRow(step.kind, Text(step.text))
            }
            ForEach(detail.rules) { rule in
                stepRow(.warning, Text("Aplicou a regra \(Text(rule.sentence).fontWeight(.medium).foregroundStyle(Tokens.Colors.textPrimary))."))
            }
            if let error = decision.error {
                stepRow(.warning, Text(error).foregroundStyle(Tokens.Colors.danger))
            } else {
                stepRow(.info, Text("Confiança: \(decision.confidence.displayName.lowercased())."))
            }
        }
    }

    private func stepRow(_ kind: ReasoningStep.Kind, _ text: Text) -> some View {
        HStack(alignment: .top, spacing: Tokens.Space.s10) {
            Group {
                switch kind {
                case .ok: Image(systemName: "checkmark").foregroundStyle(Tokens.Colors.accent)
                case .warning: Image(systemName: "exclamationmark").foregroundStyle(Tokens.Colors.attention)
                case .info: Image(systemName: "minus").foregroundStyle(Tokens.Colors.textMuted)
                }
            }
            .font(Tokens.Fonts.iconArrow)
            .frame(width: Tokens.Size.stepIcon, height: Tokens.Size.stepIcon)
            .padding(.top, Tokens.Space.s2)
            .accessibilityHidden(true)
            text
                .font(Tokens.Fonts.caption)
                .lineSpacing(Tokens.Space.s2)
                .foregroundStyle(Tokens.Colors.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func past(_ correction: Correction) -> some View {
        let what = DecisionLogDetailText.summary(of: correction, decision: decision, mode: detail.mode)
        return VStack(alignment: .leading, spacing: Tokens.Space.s4) {
            HUDLabel("Sua correção · \(DayLabel.text(for: correction.createdAt, relativeTo: Date(), withTime: true))", color: Tokens.Colors.projectChipText).accessibilityAddTraits(.isHeader)
            Text(what).font(Tokens.Fonts.caption).foregroundStyle(Tokens.Colors.textSecondary)
            if let task = correction.taskOverride, !task.title.isEmpty {
                Text("Tarefa: “\(task.title)”").font(Tokens.Fonts.caption).foregroundStyle(Tokens.Colors.textTertiary)
            }
            if let reason = correction.reason {
                Text("Motivo: \(reason)").font(Tokens.Fonts.caption).foregroundStyle(Tokens.Colors.textTertiary)
            }
            if correction.createdRule != nil {
                Text("Virou regra do \(planet).").font(Tokens.Fonts.caption).foregroundStyle(Tokens.Colors.projectChipText)
            }
        }
        .padding(Tokens.Space.s12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Tokens.Colors.tagCorrectedBg.opacity(Tokens.Opacity.disabled), in: RoundedRectangle(cornerRadius: Tokens.Radius.card))
        .overlay(RoundedRectangle(cornerRadius: Tokens.Radius.card).strokeBorder(Tokens.Colors.projectChipBorder, lineWidth: Tokens.Stroke.hairline))
    }
}

private struct CorrectionForm: View {
    @Bindable var model: DecisionLogModel
    let detail: DecisionDetail
    let planet: String

    var body: some View {
        VStack(alignment: .leading, spacing: Tokens.Space.s12) {
            HUDLabel("Corrigir · o que deveria ter acontecido?", color: Tokens.Colors.accent).accessibilityAddTraits(.isHeader)
            FlowLayout(spacing: Tokens.Space.s8) {
                ForEach(model.choices(for: detail), id: \.self) { option in
                    ChoiceChip(option.title, isSelected: model.choice == option, showsCheck: true, height: Tokens.Size.choiceChip) {
                        model.choice = model.choice == option ? nil : option
                    }
                }
            }

            if model.needsTask {
                HStack(alignment: .top, spacing: Tokens.Space.s8) {
                    LabeledField(label: "Tarefa", text: $model.taskTitle, prompt: "O que precisa ser feito")
                    VStack(alignment: .leading, spacing: Tokens.Space.s4) {
                        Text("Projeto · prazo").font(Tokens.Fonts.small).foregroundStyle(Tokens.Colors.textMuted)
                        Menu {
                            Section("Projeto") {
                                Button("Caixa geral") { model.projectName = nil }
                                ForEach(model.projects) { project in
                                    Button(project.name) { model.projectName = project.name }
                                }
                            }
                            Section("Prazo") {
                                Button("Sem prazo") { model.due = .none }
                                Button("Hoje") { model.due = .today }
                                Button("Amanhã") { model.due = .tomorrow }
                            }
                        } label: {
                            HStack {
                                Text(model.placement).font(Tokens.Fonts.caption).lineLimit(1)
                                Spacer(minLength: Tokens.Space.s6)
                                Image(systemName: "chevron.down").font(Tokens.Fonts.iconClose)
                            }
                            .foregroundStyle(Tokens.Colors.textPrimary)
                            .padding(.horizontal, Tokens.Space.s10)
                            .frame(height: Tokens.Size.buttonBar)
                            .background(Tokens.Colors.surfaceRaised, in: RoundedRectangle(cornerRadius: Tokens.Radius.small))
                            .overlay(RoundedRectangle(cornerRadius: Tokens.Radius.small).strokeBorder(Tokens.Colors.border, lineWidth: Tokens.Stroke.hairline))
                            .contentShape(Rectangle())
                        }
                        .menuStyle(.button)
                        .buttonStyle(.plain)
                        .menuIndicator(.hidden)
                        .accessibilityLabel("Projeto e prazo: \(model.placement)")
                    }
                    .frame(maxWidth: .infinity)
                }
            }

            if model.choice == .project {
                VStack(alignment: .leading, spacing: Tokens.Space.s4) {
                    Text("Projeto certo").font(Tokens.Fonts.small).foregroundStyle(Tokens.Colors.textMuted)
                    Menu {
                        ForEach(model.destinationChoices, id: \.self) { choice in
                            Button(DecisionLogModel.title(of: choice)) { model.destination = choice }
                        }
                    } label: {
                        HStack {
                            Text(model.destinationTitle).font(Tokens.Fonts.caption).lineLimit(1)
                            Spacer(minLength: Tokens.Space.s6)
                            Image(systemName: "chevron.down").font(Tokens.Fonts.iconClose)
                        }
                        .foregroundStyle(model.destination == nil ? Tokens.Colors.textSecondary : Tokens.Colors.textPrimary)
                        .padding(.horizontal, Tokens.Space.s10)
                        .frame(height: Tokens.Size.buttonBar)
                        .background(Tokens.Colors.surfaceRaised, in: RoundedRectangle(cornerRadius: Tokens.Radius.small))
                        .overlay(RoundedRectangle(cornerRadius: Tokens.Radius.small).strokeBorder(Tokens.Colors.border, lineWidth: Tokens.Stroke.hairline))
                        .contentShape(Rectangle())
                    }
                    .menuStyle(.button)
                    .buttonStyle(.plain)
                    .menuIndicator(.hidden)
                    .accessibilityLabel("Projeto certo: \(model.destinationTitle)")
                    Text("A tarefa muda de projeto assim que você aplicar.")
                        .font(Tokens.Fonts.small)
                        .foregroundStyle(Tokens.Colors.textMuted)
                }
            } else if model.choice == .notDuplicate {
                Text("A tarefa que o \(planet) apagou volta para a lista. Se ela não chegou a sair, nada muda.")
                    .font(Tokens.Fonts.caption)
                    .foregroundStyle(Tokens.Colors.textMuted)
                    .fixedSize(horizontal: false, vertical: true)
            }

            if let hint = model.confirmOnlyHint(for: detail), model.choice == nil {
                Text(hint)
                    .font(Tokens.Fonts.caption)
                    .foregroundStyle(Tokens.Colors.textMuted)
                    .fixedSize(horizontal: false, vertical: true)
            }

            if let choice = model.choice, choice != .right {
                LabeledField(label: "Por quê? (opcional)", text: $model.reason, prompt: model.reasonPrompt)
                proposal
            } else if model.choice == .right {
                Text("Nada muda. A confirmação vira um exemplo de acerto para o \(planet).")
                    .font(Tokens.Fonts.caption)
                    .foregroundStyle(Tokens.Colors.textMuted)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(Tokens.Space.s14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Tokens.Colors.correctionBg, in: RoundedRectangle(cornerRadius: Tokens.Radius.panel))
        .overlay(RoundedRectangle(cornerRadius: Tokens.Radius.panel).strokeBorder(Tokens.Colors.correctionBorder, lineWidth: Tokens.Stroke.hairline))
    }

    @ViewBuilder private var proposal: some View {
        switch model.proposalState {
        case .none:
            EmptyView()
        case .loading:
            Text("◌ Propondo uma regra…").font(Tokens.Fonts.caption).foregroundStyle(Tokens.Colors.textMuted)
        case .unavailable(let message):
            Text(message)
                .font(Tokens.Fonts.caption)
                .foregroundStyle(Tokens.Colors.textMuted)
                .fixedSize(horizontal: false, vertical: true)
            proposeAgain
        case .ready:
            readyProposal
            proposeAgain
        }
    }

    /// Escrever o motivo não chama o modelo: quem quer a regra com o motivo pede por aqui.
    @ViewBuilder private var proposeAgain: some View {
        if model.canProposeAgain {
            Button("Propor regra com o motivo") { model.proposeAgain() }
                .buttonStyle(.orbita(.secondary))
                .help("Pede a regra de novo, agora com o motivo que você escreveu. Conta no consumo do \(planet).")
        }
    }

    private var readyProposal: some View {
            HStack(alignment: .top, spacing: Tokens.Space.s10) {
                LumeStar(size: Tokens.Size.lumeBar)
                    .padding(.top, Tokens.Space.s2)
                VStack(alignment: .leading, spacing: Tokens.Space.s4) {
                    Text("Lume propõe uma regra nova")
                        .font(Tokens.Fonts.captionSemibold)
                        .foregroundStyle(Tokens.Colors.lumeTitle)
                    TextField("Regra proposta", text: $model.ruleText, axis: .vertical)
                        .textFieldStyle(.plain)
                        .font(Tokens.Fonts.caption)
                        .lineSpacing(Tokens.Space.s2)
                        .lineLimit(1...4)
                        .disabled(!model.makesRule)
                    let similar = model.proposal?.similar.count ?? 0
                    if similar > 0 {
                        Text(similar == 1 ? "Reprocessar 1 mensagem parecida de hoje" : "Reprocessar \(similar) mensagens parecidas de hoje")
                            .font(Tokens.Fonts.small)
                            .foregroundStyle(Tokens.Colors.textTertiary)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .opacity(model.makesRule ? 1 : Tokens.Opacity.disabled)
                OrbitaToggle(isOn: $model.makesRule, label: "Transformar em regra do \(planet)")
            }
            .padding(.horizontal, Tokens.Space.s12)
            .padding(.vertical, Tokens.Space.s10)
            .background(Tokens.Colors.attentionCard, in: RoundedRectangle(cornerRadius: Tokens.Radius.card))
            .overlay(
                RoundedRectangle(cornerRadius: Tokens.Radius.card)
                    .strokeBorder(Tokens.Colors.attentionBorder, style: StrokeStyle(lineWidth: Tokens.Stroke.hairline, dash: Tokens.Stroke.cardDash))
            )
    }
}

#if DEBUG
struct DecisionLogScreen_Previews: PreviewProvider {
    @MainActor
    private static func screen(
        _ change: (inout DemoSystem) -> Void = { _ in }, from base: DemoSystem = .design, row: Int = 1,
        choice: DecisionLogModel.Choice? = nil, destination: DecisionLogModel.Destination? = nil
    ) -> some View {
        var sample = base
        change(&sample)
        let model = DecisionLogModel(client: DemoRuntimeClient(sample: sample))
        return DecisionLogScreen(model: model, agents: sample.agents)
            .task {
                guard choice != nil || row != 1 else { return }
                await model.load()
                model.selection = sample.log[row].entry.id
                try? await Task.sleep(for: .milliseconds(200))
                model.choice = choice
                model.destination = destination
            }
            .frame(width: Tokens.Size.windowDefault.width - Tokens.Size.sidebar, height: Tokens.Size.windowDefault.height)
            .foregroundStyle(Tokens.Colors.textPrimary)
            .preferredColorScheme(.dark)
    }

    static var previews: some View {
        screen().previewDisplayName("Log · lista e detalhe")
        screen(choice: .task).previewDisplayName("Log · corrigindo para tarefa, com regra proposta")
        screen({ $0.proposal = nil }, choice: .ignore).previewDisplayName("Log · correção sem regra proposta")
        screen(choice: .right).previewDisplayName("Log · estava certo")
        screen(from: .organizing, row: 0, choice: .project).previewDisplayName("Log · Kepler · projeto errado, antes de escolher")
        screen(from: .organizing, row: 0, choice: .project, destination: .project("Site novo"))
            .previewDisplayName("Log · Kepler · projeto errado, com o projeto certo")
        screen(from: .organizing, row: 1, choice: .notDuplicate).previewDisplayName("Log · Kepler · não era duplicata")
        screen(row: 4).previewDisplayName("Log · Kepler · só dá para confirmar")
        screen(row: 7).previewDisplayName("Log · Kepler · projeto já corrigido")
        screen { $0.log = [] }.previewDisplayName("Log · vazio")
    }
}
#endif
