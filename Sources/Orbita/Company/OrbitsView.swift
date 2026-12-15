import SwiftUI
import OrbitaCore
import OrbitaDesign

/// A tela Órbitas: um cartão por órbita, com o sistema dela desenhado com a equipe de verdade.
/// Clicar abre; editar e apagar ficam no pé do cartão.
struct OrbitsView: View {
    let orbits: OrbitsModel

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Tokens.Space.s20) {
                header
                if let notice = orbits.notice {
                    Text("✕ \(notice)")
                        .font(Tokens.Fonts.body)
                        .foregroundStyle(Tokens.Colors.danger)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if orbits.orbits.isEmpty {
                    Text("As órbitas aparecem quando o Helper responder.")
                        .font(Tokens.Fonts.body)
                        .foregroundStyle(Tokens.Colors.textMuted)
                } else {
                    LazyVGrid(
                        columns: [GridItem(.adaptive(minimum: Tokens.Size.orbitCard), spacing: Tokens.Space.s16, alignment: .top)],
                        alignment: .leading, spacing: Tokens.Space.s16
                    ) {
                        ForEach(orbits.orbits) { orbit in OrbitCard(orbits: orbits, orbit: orbit) }
                        if orbits.canCreate { NewOrbitCard { orbits.editor = .create } }
                    }
                }
            }
            .frame(maxWidth: Tokens.Size.orbitColumn, alignment: .leading)
            .padding(.horizontal, Tokens.Space.s24)
            .padding(.vertical, Tokens.Space.s20)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private var header: some View {
        HStack(alignment: .top, spacing: Tokens.Space.s24) {
            VStack(alignment: .leading, spacing: Tokens.Space.s6) {
                Text("Órbitas").font(Tokens.Fonts.inspectorName).accessibilityAddTraits(.isHeader)
                Text("Cada órbita é um ambiente separado, com a equipe, as conversas e as demandas dela. As que não estão na tela continuam trabalhando.")
                    .font(Tokens.Fonts.body)
                    .foregroundStyle(Tokens.Colors.textTertiary)
                    .fixedSize(horizontal: false, vertical: true)
                if !orbits.orbits.isEmpty, !orbits.canCreate {
                    Text("São \(Orbit.maxCount) órbitas no máximo. Apague uma para criar outra.")
                        .font(Tokens.Fonts.caption)
                        .foregroundStyle(Tokens.Colors.textMuted)
                }
            }
            Spacer(minLength: 0)
            Button("Nova órbita") { orbits.editor = .create }
                .buttonStyle(.orbita(.primary))
                .disabled(!orbits.canCreate)
        }
    }
}

private struct OrbitCard: View {
    let orbits: OrbitsModel
    let orbit: Orbit
    @State private var isHovered = false

    private var isCurrent: Bool { orbits.currentID == orbit.id }
    private var isLeaving: Bool { orbits.leaving == orbit.id }

    var body: some View {
        let facts = orbits.facts(of: orbit.id)
        let shape = RoundedRectangle(cornerRadius: Tokens.Radius.panel)
        VStack(alignment: .leading, spacing: 0) {
            Button(action: open) {
                VStack(alignment: .leading, spacing: 0) {
                    OrbitSystem(color: orbit.color, symbol: orbit.symbol, planets: orbits.planets(of: orbit.id))
                        .frame(maxWidth: .infinity)
                        .frame(height: Tokens.Size.orbitMiniature)
                        .clipped()
                    VStack(alignment: .leading, spacing: Tokens.Space.s6) {
                        Text(orbit.name).font(Tokens.Fonts.bodyLargeSemibold).lineLimit(1)
                        // Duas linhas sempre: os cartões da mesma fileira ficam da mesma altura.
                        Text(orbit.purpose.isEmpty ? "Sem descrição. Em Editar, diga do que ela cuida." : orbit.purpose)
                            .font(Tokens.Fonts.body)
                            .foregroundStyle(orbit.purpose.isEmpty ? Tokens.Colors.textMuted : Tokens.Colors.textTertiary)
                            .lineLimit(2, reservesSpace: true)
                            .multilineTextAlignment(.leading)
                        state(facts)
                    }
                    .padding(.horizontal, Tokens.Space.s16)
                    .padding(.bottom, Tokens.Space.s14)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(OrbitPresentation.spoken(orbit.name, facts, isCurrent: isCurrent))
            .accessibilityHint("Abre esta órbita")
            Hairline(axis: .horizontal)
            footer
        }
        .background(Tokens.Colors.surfaceRaised, in: shape)
        .overlay(shape.strokeBorder(border, lineWidth: Tokens.Stroke.hairline))
        .clipShape(shape)
        .opacity(isLeaving ? Tokens.Opacity.disabled : 1)
        .disabled(isLeaving)
        .onHover { isHovered = $0 }
    }

    private var border: Color {
        if isCurrent { return orbit.color.tint.opacity(Tokens.Opacity.orbitBorder) }
        return isHovered ? Tokens.Colors.borderStrong : Tokens.Colors.cardBorder
    }

    /// Os números, e embaixo o que pede você ou o motivo de ela não abrir.
    private func state(_ facts: OrbitPresentation.Facts) -> some View {
        VStack(alignment: .leading, spacing: Tokens.Space.s4) {
            if let problem = facts.problem {
                Text("✕ \(problem)").foregroundStyle(Tokens.Colors.danger).fixedSize(horizontal: false, vertical: true)
            } else {
                Text(OrbitPresentation.summary(facts)).foregroundStyle(Tokens.Colors.textMuted).lineLimit(1)
                HStack(spacing: Tokens.Space.s8) {
                    Text(OrbitPresentation.asking(facts.asking).map { "◐ \($0)" } ?? "Nada espera você")
                        .foregroundStyle(facts.asking > 0 ? Tokens.Colors.attention : Tokens.Colors.textMuted)
                    Spacer(minLength: 0)
                    if !facts.isLoading { Text(OrbitPresentation.shift(facts)).foregroundStyle(Tokens.Colors.textMuted) }
                }
            }
        }
        .font(Tokens.Fonts.caption)
    }

    private var footer: some View {
        HStack(spacing: Tokens.Space.s8) {
            if isLeaving {
                Text("Apagando…").font(Tokens.Fonts.captionSemibold).foregroundStyle(Tokens.Colors.textTertiary)
            } else if isCurrent {
                Text("● Aberta agora").font(Tokens.Fonts.captionSemibold).foregroundStyle(orbit.color.tint)
            } else {
                Button("Abrir", action: open).buttonStyle(.orbita(.secondary, height: Tokens.Size.chip, isCompact: true))
            }
            Spacer(minLength: 0)
            Button("Editar") { orbits.editor = .edit(orbit.id) }
                .buttonStyle(.orbita(.secondary, height: Tokens.Size.chip, isCompact: true))
                .accessibilityLabel("Editar \(orbit.name)")
            // A original guarda o que vale para todas: não sai, e o cartão nem oferece.
            if !orbit.isOrigin {
                Button("Apagar") { orbits.deleting = orbit.id }
                    .buttonStyle(.orbita(.danger, height: Tokens.Size.chip, isCompact: true))
                    .accessibilityLabel("Apagar \(orbit.name)")
            }
        }
        .padding(.horizontal, Tokens.Space.s16)
        .padding(.vertical, Tokens.Space.s12)
    }

    private func open() {
        if isCurrent { orbits.current.memory.route = .lume } else { orbits.select(orbit.id) }
    }
}

/// O lugar vazio no fim da grade: uma órbita que ainda não existe.
private struct NewOrbitCard: View {
    let action: () -> Void
    @State private var isHovered = false

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: Tokens.Radius.panel)
        Button(action: action) {
            VStack(spacing: Tokens.Space.s10) {
                Image(systemName: "plus").font(Tokens.Fonts.inspectorName).foregroundStyle(Tokens.Colors.accent)
                Text("Nova órbita").font(Tokens.Fonts.bodyLargeSemibold)
                Text("Para outra empresa, um projeto pessoal ou um estudo, com uma equipe só dela.")
                    .font(Tokens.Fonts.body)
                    .foregroundStyle(Tokens.Colors.textTertiary)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(Tokens.Space.s24)
            .frame(maxWidth: .infinity, minHeight: Tokens.Size.orbitMiniature * 2)
            .background(isHovered ? Tokens.Colors.surfaceRaised : .clear, in: shape)
            .overlay(shape.strokeBorder(
                isHovered ? Tokens.Colors.borderStrong : Tokens.Colors.borderDashed,
                style: StrokeStyle(lineWidth: Tokens.Stroke.hairline, dash: [Tokens.Space.s6, Tokens.Space.s4])
            ))
            .contentShape(shape)
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
    }
}

/// A folha de criar e de editar: a prévia à esquerda muda enquanto você escolhe.
struct OrbitEditorSheet: View {
    let orbits: OrbitsModel
    let editor: OrbitsModel.Editor
    @Environment(\.dismiss) private var dismiss
    @State private var draft: OrbitDraft
    /// O erro de um campo só aparece depois da primeira tentativa de gravar.
    @State private var hasTried = false
    @State private var isBusy = false
    @State private var refusal: String?
    @FocusState private var nameIsFocused: Bool

    init(orbits: OrbitsModel, editor: OrbitsModel.Editor) {
        self.orbits = orbits
        self.editor = editor
        let draft: OrbitDraft = switch editor {
        case .create: orbits.suggestion
        case .edit(let id): orbits.orbit(id)?.draft ?? OrbitDraft()
        }
        _draft = State(initialValue: draft)
    }

    private var editing: OrbitID? {
        if case .edit(let id) = editor { id } else { nil }
    }

    private var problem: (field: OrbitDraft.Field, message: String)? {
        hasTried ? draft.problem(among: orbits.orbits, editing: editing) : nil
    }

    var body: some View {
        HStack(spacing: 0) {
            preview
            Hairline(axis: .vertical)
            VStack(alignment: .leading, spacing: 0) {
                form.padding(Tokens.Space.s24)
                Spacer(minLength: 0)
                Hairline(axis: .horizontal)
                footer
            }
        }
        .frame(width: Tokens.Size.orbitSheet.width, height: Tokens.Size.orbitSheet.height)
        .background(Tokens.Colors.bg)
        .foregroundStyle(Tokens.Colors.textPrimary)
        .preferredColorScheme(.dark)
        .onAppear { nameIsFocused = true }
        // A lista chega depois de a folha abrir, quando ela é a primeira coisa da janela.
        .onChange(of: orbits.orbits.isEmpty) {
            if let id = editing {
                if let saved = orbits.orbit(id)?.draft { draft = saved }
            } else if draft.name.isEmpty {
                draft = orbits.suggestion
            }
        }
    }

    private var preview: some View {
        VStack(spacing: Tokens.Space.s12) {
            Spacer(minLength: 0)
            OrbitSystem(color: draft.color, symbol: draft.symbol, planets: editing.map { orbits.planets(of: $0) } ?? [])
                .frame(height: Tokens.Size.orbitMiniature)
            VStack(spacing: Tokens.Space.s6) {
                Text(draft.name.isEmpty ? "Sua órbita" : draft.name)
                    .font(Tokens.Fonts.inspectorName)
                    .foregroundStyle(draft.name.isEmpty ? Tokens.Colors.textMuted : Tokens.Colors.textPrimary)
                    .lineLimit(2)
                Text(editing == nil ? "Começa só com o Lume. Peça a ele os agentes de que precisar." : "A equipe e as conversas não mudam.")
                    .font(Tokens.Fonts.caption)
                    .foregroundStyle(Tokens.Colors.textTertiary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .multilineTextAlignment(.center)
            .padding(.horizontal, Tokens.Space.s20)
            Spacer(minLength: 0)
        }
        .frame(width: Tokens.Size.orbitPreview)
        .frame(maxHeight: .infinity)
        .background(Tokens.Colors.bgChrome)
        .accessibilityHidden(true)
    }

    private var form: some View {
        VStack(alignment: .leading, spacing: Tokens.Space.s16) {
            Text(editing == nil ? "Nova órbita" : "Editar órbita").font(Tokens.Fonts.inspectorName).accessibilityAddTraits(.isHeader)
            VStack(alignment: .leading, spacing: Tokens.Space.s6) {
                FichaField("Nome") {
                    PromptField("Nome", text: $draft.name, prompt: "Projetos pessoais").focused($nameIsFocused).onSubmit(save)
                }
                error(.name)
            }
            VStack(alignment: .leading, spacing: Tokens.Space.s6) {
                FichaField("Descrição") {
                    PromptField("Descrição", text: $draft.purpose, prompt: "O site da família, as finanças da casa e os estudos.", lines: 1...3)
                        .frame(height: Tokens.Size.orbitPurposeField, alignment: .topLeading)
                }
                if problem?.field == .purpose {
                    error(.purpose)
                } else {
                    Text("Opcional. O Lume e a equipe leem isto para saber do que a órbita cuida.")
                        .font(Tokens.Fonts.caption)
                        .foregroundStyle(Tokens.Colors.textMuted)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            choice("Cor", value: draft.color.label) {
                ForEach(PlanetColor.allCases, id: \.self) { color in
                    let isChosen = draft.color == color
                    Button { draft.color = color } label: {
                        PlanetSphere(color: color, size: Tokens.Size.colorSwatch, isSelected: isChosen)
                            .padding(Tokens.Space.s3)
                            .overlay(Circle().strokeBorder(isChosen ? Tokens.Colors.textPrimary : .clear, lineWidth: Tokens.Stroke.hairline))
                            .contentShape(Circle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Cor \(color.label)")
                    .accessibilityAddTraits(isChosen ? .isSelected : [])
                }
            }
            choice("Símbolo", value: draft.symbol.label) {
                FlowLayout(spacing: Tokens.Space.s6) {
                    ForEach(OrbitSymbol.allCases, id: \.self) { symbol in symbolButton(symbol) }
                }
                // Duas fileiras de seis.
                .frame(width: Tokens.Size.orbitChoice * 6 + Tokens.Space.s6 * 5)
            }
        }
    }

    /// Um grupo de escolhas, com o nome da escolhida ao lado do rótulo: a cor nunca é a única pista.
    private func choice<Content: View>(_ label: String, value: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: Tokens.Space.s8) {
            HStack(spacing: Tokens.Space.s8) {
                HUDLabel(label, tracking: Tokens.Tracking.legend)
                Text(value).font(Tokens.Fonts.caption).foregroundStyle(Tokens.Colors.textTertiary)
            }
            HStack(spacing: Tokens.Space.s10) { content() }
        }
    }

    private func symbolButton(_ symbol: OrbitSymbol) -> some View {
        let isChosen = draft.symbol == symbol
        let shape = RoundedRectangle(cornerRadius: Tokens.Radius.control)
        return Button { draft.symbol = symbol } label: {
            Image(systemName: symbol.systemName)
                .font(Tokens.Fonts.iconNav)
                .foregroundStyle(isChosen ? draft.color.tint : Tokens.Colors.textTertiary)
                .frame(width: Tokens.Size.orbitChoice, height: Tokens.Size.orbitChoice)
                .background(isChosen ? Tokens.Colors.surfaceSelected : .clear, in: shape)
                .overlay(shape.strokeBorder(isChosen ? draft.color.tint : Tokens.Colors.border, lineWidth: Tokens.Stroke.hairline))
                .contentShape(shape)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Símbolo \(symbol.label)")
        .accessibilityAddTraits(isChosen ? .isSelected : [])
    }

    @ViewBuilder
    private func error(_ field: OrbitDraft.Field) -> some View {
        if let problem, problem.field == field {
            Text("✕ \(problem.message)").font(Tokens.Fonts.caption).foregroundStyle(Tokens.Colors.danger)
        }
    }

    private var footer: some View {
        HStack(spacing: Tokens.Space.s10) {
            if let refusal {
                Text("✕ \(refusal)")
                    .font(Tokens.Fonts.caption)
                    .foregroundStyle(Tokens.Colors.danger)
                    .lineLimit(2)
            }
            Spacer(minLength: 0)
            Button("Cancelar") { dismiss() }
                .buttonStyle(.orbita(.secondary))
                .keyboardShortcut(.cancelAction)
                .disabled(isBusy)
            Button(editing == nil ? (isBusy ? "Criando…" : "Criar órbita") : (isBusy ? "Salvando…" : "Salvar"), action: save)
                .buttonStyle(.orbita(.primary))
                .keyboardShortcut("s", modifiers: .command)
                .disabled(isBusy)
        }
        .padding(.horizontal, Tokens.Space.s24)
        .padding(.vertical, Tokens.Space.s16)
    }

    private func save() {
        guard !isBusy else { return }
        hasTried = true
        refusal = nil
        guard problem == nil else {
            nameIsFocused = problem?.field == .name
            return
        }
        isBusy = true
        Task {
            refusal = if let id = editing { await orbits.update(id, with: draft) } else { await orbits.create(draft) }
            isBusy = false
            if refusal == nil { dismiss() }
        }
    }
}

#if DEBUG
struct OrbitsView_Previews: PreviewProvider {
    @MainActor
    private static func screen<Content: View>(
        _ helper: any HelperClient = DemoHelperClient(), @ViewBuilder _ content: (OrbitsModel) -> Content
    ) -> some View {
        let orbits = OrbitsModel(helper: helper, retryDelay: .seconds(60))
        return content(orbits)
            .task { orbits.start() }
            .background(Tokens.Colors.bg)
            .foregroundStyle(Tokens.Colors.textPrimary)
            .preferredColorScheme(.dark)
    }

    static var previews: some View {
        screen { OrbitsView(orbits: $0) }
            .frame(width: Tokens.Size.orbitColumn, height: Tokens.Size.windowMin.height).previewDisplayName("Órbitas")
        screen(DemoHelperClient(sample: .empty)) { OrbitsView(orbits: $0) }
            .frame(width: Tokens.Size.orbitColumn, height: Tokens.Size.windowMin.height).previewDisplayName("Órbitas · só a original")
        screen(DeadHelperClient()) { OrbitsView(orbits: $0) }
            .frame(width: Tokens.Size.orbitColumn, height: Tokens.Size.windowMin.height).previewDisplayName("Órbitas · sem o Helper")
        screen { OrbitEditorSheet(orbits: $0, editor: .create) }.previewDisplayName("Órbitas · criar")
        screen { OrbitEditorSheet(orbits: $0, editor: .edit(.origin)) }.previewDisplayName("Órbitas · editar")
    }
}
#endif
