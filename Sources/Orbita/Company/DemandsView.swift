import SwiftUI
import OrbitaCore
import OrbitaDesign

/// O quadro da empresa: as demandas abertas por prioridade, as fechadas quando você pede e a
/// demanda nova. Prioridade, responsável e estado mudam na conversa da demanda, que o clique abre.
struct DemandsView: View {
    let model: CompanyModel
    /// Abre a conversa de uma demanda.
    let open: (UUID) -> Void

    @State private var isCreating = false
    @State private var draft = DemandDraft(title: "", details: "", priority: .normal, assignee: nil)
    @State private var isSaving = false
    @State private var showsClosed = false
    @FocusState private var titleIsFocused: Bool

    private var demands: [Demand] { model.snapshot.demands }
    private var coordinators: [Agent] { model.agents.filter { $0.skills.contains(.coordinate) } }

    /// Quem prioriza, dito sem artigo: de um nome de planeta o app não sabe o gênero.
    private var caption: String {
        let names = coordinators.map(\.planet)
        let who: String
        switch names.count {
        case 0: who = "Ninguém na equipe tem a habilidade Coordenar: quem prioriza e distribui é você, na conversa de cada demanda."
        case 1: who = "\(names[0]) prioriza e distribui."
        default: who = "\(names.dropLast().joined(separator: ", ")) e \(names[names.count - 1]) priorizam e distribuem."
        }
        return names.isEmpty ? who : "\(who) Cada agente pega as suas por ordem e decide o caminho na conversa da demanda."
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Tokens.Space.s16) {
                HStack(alignment: .top, spacing: Tokens.Space.s16) {
                    VStack(alignment: .leading, spacing: Tokens.Space.s6) {
                        Text("Demandas").font(Tokens.Fonts.inspectorName).accessibilityAddTraits(.isHeader)
                        Text(caption)
                            .font(Tokens.Fonts.body)
                            .foregroundStyle(Tokens.Colors.textTertiary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer(minLength: Tokens.Space.s12)
                    if !isCreating {
                        Button("Nova demanda") {
                            isCreating = true
                            titleIsFocused = true
                        }
                        .buttonStyle(.orbita(.primary, height: Tokens.Size.buttonBar))
                        .disabled(!model.isConnected)
                    }
                }
                if isCreating { form }
                if demands.isEmpty {
                    Text(model.isConnected ? "Nenhuma demanda aberta. Crie uma aqui, peça ao Lume ou deixe a equipe abrir as dela." : "As demandas aparecem quando o Helper responder.")
                        .font(Tokens.Fonts.body)
                        .foregroundStyle(Tokens.Colors.textMuted)
                        .padding(.top, Tokens.Space.s8)
                }
                ForEach(Demand.Priority.allCases, id: \.self) { priority in
                    let group = demands.filter { $0.priority == priority }
                    if !group.isEmpty {
                        VStack(alignment: .leading, spacing: Tokens.Space.s8) {
                            HUDLabel(priority.label, color: CompanyPresentation.priorityTone(priority).color)
                                .accessibilityAddTraits(.isHeader)
                            ForEach(group) { demand in row(demand) }
                        }
                    }
                }
                closed
            }
            .frame(maxWidth: Tokens.Size.boardColumn, alignment: .leading)
            .padding(.horizontal, Tokens.Space.s24)
            .padding(.vertical, Tokens.Space.s20)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        // As fechadas não vêm no retrato: relê quando o quadro muda (uma concluída sai dele).
        .task(id: Reload(demands: demands, isConnected: model.isConnected)) {
            if model.isConnected { await model.loadDemands() }
        }
    }

    private struct Reload: Hashable {
        let demands: [Demand]
        let isConnected: Bool
    }

    private func row(_ demand: Demand) -> some View {
        DemandRow(
            demand, detail: CompanyPresentation.demandLine(demand, name: { model.agent($0)?.planet }),
            origin: CompanyPresentation.origin(demand.origin) { model.agent($0)?.planet },
            agents: CompanyPresentation.demandAgents(demand, in: model.snapshot)
        ) { open(demand.conversationID) }
    }

    // MARK: Fechadas

    @ViewBuilder
    private var closed: some View {
        let closed = model.closedDemands
        if !closed.isEmpty {
            VStack(alignment: .leading, spacing: Tokens.Space.s8) {
                Button { showsClosed.toggle() } label: {
                    HUDLabel("Concluídas e descartadas (\(closed.count)) \(showsClosed ? "⌄" : "›")")
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("\(showsClosed ? "Esconder" : "Mostrar") as \(closed.count) concluídas e descartadas")
                if showsClosed {
                    ForEach(closed) { demand in row(demand) }
                }
            }
            .padding(.top, Tokens.Space.s8)
        }
    }

    // MARK: Demanda nova

    private var canSave: Bool {
        !draft.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !isSaving && model.isConnected
    }

    private var form: some View {
        FichaCard("Nova demanda", caption: "Ela ganha uma conversa. Sem responsável, entra como nova e quem coordena decide; com responsável, entra na fila dele.") {
            FichaField("Título") {
                PromptField("Título da demanda", text: $draft.title, prompt: "O que precisa ser feito, em uma linha")
                    .focused($titleIsFocused)
                    .onSubmit(save)
            }
            FichaField("Descrição") {
                PromptField(
                    "Descrição da demanda", text: $draft.details,
                    prompt: "O que você sabe: de onde veio, o que já foi tentado, como saber que acabou", lines: 2...8
                )
            }
            HStack(alignment: .top, spacing: Tokens.Space.s12) {
                VStack(alignment: .leading, spacing: Tokens.Space.s6) {
                    HUDLabel("Prioridade", tracking: Tokens.Tracking.legend)
                    SegmentedControl(
                        "Prioridade", options: Demand.Priority.allCases.map { .init($0, $0.label) },
                        selection: $draft.priority, fillsWidth: false
                    )
                }
                OrbitaMenu {
                    OrbitaMenuEntry.item("Ninguém", detail: "Quem coordena decide", isChecked: draft.assignee == nil) { draft.assignee = nil }
                    model.agents.map { agent in
                        .item(agent.planet, detail: agent.role, isChecked: draft.assignee == agent.id) { draft.assignee = agent.id }
                    }
                } label: { isOpen in
                    FieldCard(
                        "Responsável", value: draft.assignee.flatMap(model.agent)?.planet ?? "Ninguém",
                        showsMenuIndicator: true, isOpen: isOpen
                    )
                }
                .accessibilityLabel("Responsável: \(draft.assignee.flatMap(model.agent)?.planet ?? "ninguém")")
                .frame(width: Tokens.Size.fichaColumn / 4)
            }
            if let notice = model.notice {
                Text("✕ \(notice)")
                    .font(Tokens.Fonts.caption)
                    .foregroundStyle(Tokens.Colors.danger)
                    .fixedSize(horizontal: false, vertical: true)
            }
            HStack(spacing: Tokens.Space.s8) {
                Button("Criar demanda", action: save)
                    .buttonStyle(.orbita(.primary, height: Tokens.Size.buttonBar))
                    .disabled(!canSave)
                Button("Cancelar") { isCreating = false }
                    .buttonStyle(.orbita(.secondary, height: Tokens.Size.buttonBar))
                if isSaving {
                    Text("◌ gravando…").font(Tokens.Fonts.caption).foregroundStyle(Tokens.Colors.textTertiary)
                }
            }
        }
    }

    private func save() {
        guard canSave else { return }
        isSaving = true
        Task {
            let conversation = await model.createDemand(draft)
            isSaving = false
            guard let conversation else { return }
            isCreating = false
            draft = DemandDraft(title: "", details: "", priority: .normal, assignee: nil)
            open(conversation)
        }
    }
}
