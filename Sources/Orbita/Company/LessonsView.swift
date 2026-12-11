import SwiftUI
import OrbitaCore
import OrbitaDesign

/// Os aprendizados da equipe: o que os agentes anotaram ao resolver pedidos, do mais novo para o
/// mais antigo. O usuário lê, corrige, apaga e ensina um novo. Nada aqui chama o modelo: a busca é
/// no texto que já está na tela. As linhas são montadas conforme aparecem: a lista pode ter milhares.
struct LessonsView: View {
    let model: CompanyModel

    /// O aprendizado no formulário; `nil` com o formulário fechado.
    @State private var form: LessonDraft?
    @State private var isBusy = false
    @State private var problem: String?
    @State private var removing: Lesson?
    /// Os que estão com o texto aberto.
    @State private var showing: Set<UUID> = []
    @State private var filter = ""
    @State private var unusedOnly = false
    @FocusState private var titleIsFocused: Bool

    private var lessons: [Lesson] { model.lessons }

    var body: some View {
        let visible = CompanyPresentation.lessons(lessons, matching: filter, unusedOnly: unusedOnly)
        return ScrollView {
            LazyVStack(alignment: .leading, spacing: Tokens.Space.s16) {
                HStack(alignment: .top, spacing: Tokens.Space.s16) {
                    VStack(alignment: .leading, spacing: Tokens.Space.s6) {
                        Text("Aprendizados").font(Tokens.Fonts.inspectorName).accessibilityAddTraits(.isHeader)
                        Text(CompanyPresentation.lessonsCaption)
                            .font(Tokens.Fonts.body)
                            .foregroundStyle(Tokens.Colors.textTertiary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer(minLength: Tokens.Space.s12)
                    if form == nil {
                        Button("Novo aprendizado") { edit(LessonDraft(title: "", text: "")) }
                            .buttonStyle(.orbita(.primary, height: Tokens.Size.buttonBar))
                            .disabled(!model.isConnected || lessons.count >= Lesson.maxLessons)
                            .orbitaTip("Ensine à equipe como se resolve um pedido que costuma chegar.")
                    }
                }
                if let draft = form, draft.id == nil { formCard }
                if lessons.isEmpty, form == nil {
                    Text(model.isConnected ? CompanyPresentation.lessonsEmpty : "Os aprendizados aparecem quando o Helper responder.")
                        .font(Tokens.Fonts.body)
                        .foregroundStyle(Tokens.Colors.textMuted)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.top, Tokens.Space.s8)
                }
                if lessons.count >= CompanyPresentation.lessonsFilterFrom {
                    PromptField("Procurar nos aprendizados", text: $filter, prompt: "Procurar por palavra: allpost, etiqueta, nota…")
                        .padding(.vertical, Tokens.Space.s8)
                        .padding(.horizontal, Tokens.Space.s12)
                        .overlay(RoundedRectangle(cornerRadius: Tokens.Radius.control).strokeBorder(Tokens.Colors.borderStrong, lineWidth: Tokens.Stroke.hairline))
                    HStack(spacing: Tokens.Space.s12) {
                        OrbitaToggle(isOn: $unusedOnly, label: CompanyPresentation.lessonsUnusedLabel)
                        Text(CompanyPresentation.lessonsUnusedLabel).font(Tokens.Fonts.caption).foregroundStyle(Tokens.Colors.textSecondary)
                        Spacer(minLength: 0)
                        if visible.count != lessons.count {
                            Text("\(visible.count) de \(lessons.count)").font(Tokens.Fonts.small).foregroundStyle(Tokens.Colors.textMuted)
                        }
                    }
                    if visible.isEmpty {
                        Text(unusedOnly && filter.trimmingCharacters(in: .whitespaces).isEmpty
                            ? "Todos já entraram em algum turno." : "Nenhum aprendizado com essas palavras.")
                            .font(Tokens.Fonts.caption)
                            .foregroundStyle(Tokens.Colors.textMuted)
                    }
                }
                ForEach(visible) { lesson in
                    if form?.id == lesson.id { formCard } else { row(lesson) }
                }
                if let problem, form == nil {
                    Text("✕ \(problem)")
                        .font(Tokens.Fonts.caption)
                        .foregroundStyle(Tokens.Colors.danger)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .frame(maxWidth: Tokens.Size.boardColumn, alignment: .leading)
            .padding(.horizontal, Tokens.Space.s24)
            .padding(.vertical, Tokens.Space.s20)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .task { await model.refreshLessons() }
        .alert("Apagar este aprendizado?", isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } })) {
            Button("Apagar", role: .destructive) {
                guard let lesson = removing else { return }
                run { await model.removeLesson(lesson.id) }
            }
            Button("Cancelar", role: .cancel) {}
        } message: {
            Text("“\(removing?.title ?? "")” sai da equipe: nenhum agente o recebe mais. Não dá para desfazer.")
        }
    }

    private func edit(_ draft: LessonDraft) {
        form = draft
        problem = nil
        titleIsFocused = true
    }

    /// Um pedido de cada vez.
    private func run(_ work: @escaping @MainActor () async -> String?) {
        guard !isBusy else { return }
        isBusy = true
        problem = nil
        Task {
            problem = await work()
            isBusy = false
        }
    }

    private func save() {
        guard let draft = form else { return }
        run {
            let problem = await model.saveLesson(draft)
            if problem == nil { form = nil }
            return problem
        }
    }

    // MARK: Lista

    private func row(_ lesson: Lesson) -> some View {
        let isShowing = showing.contains(lesson.id)
        return VStack(alignment: .leading, spacing: Tokens.Space.s6) {
            HStack(alignment: .top, spacing: Tokens.Space.s12) {
                VStack(alignment: .leading, spacing: Tokens.Space.s3) {
                    Text(lesson.title)
                        .font(Tokens.Fonts.bodyLargeMedium)
                        .foregroundStyle(Tokens.Colors.textPrimary)
                        .fixedSize(horizontal: false, vertical: true)
                    Text(CompanyPresentation.lessonLine(lesson) { model.agent($0)?.planet } + " · " + CompanyPresentation.lessonUse(lesson))
                        .font(Tokens.Fonts.small)
                        .foregroundStyle(Tokens.Colors.textMuted)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .accessibilityElement(children: .combine)
                Spacer(minLength: Tokens.Space.s8)
                Button(isShowing ? "Fechar" : "Ver") {
                    if isShowing { showing.remove(lesson.id) } else { showing.insert(lesson.id) }
                }
                .buttonStyle(.orbita(.secondary, isCompact: true))
                .accessibilityLabel("\(isShowing ? "Fechar" : "Ver") o aprendizado \(lesson.title)")
                Button("Editar") { edit(LessonDraft(id: lesson.id, title: lesson.title, text: lesson.text)) }
                    .buttonStyle(.orbita(.secondary, isCompact: true))
                    .accessibilityLabel("Editar o aprendizado \(lesson.title)")
                    .disabled(!model.isConnected || isBusy || form != nil)
                Button("Apagar") { removing = lesson }
                    .buttonStyle(.orbita(.secondary, isCompact: true))
                    .accessibilityLabel("Apagar o aprendizado \(lesson.title)")
                    .disabled(!model.isConnected || isBusy)
            }
            if isShowing {
                Text(lesson.text)
                    .font(Tokens.Fonts.caption)
                    .foregroundStyle(Tokens.Colors.textSecondary)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.top, Tokens.Space.s4)
            }
        }
        .padding(.vertical, Tokens.Space.s10)
        .padding(.horizontal, Tokens.Space.s12)
        .overlay(RoundedRectangle(cornerRadius: Tokens.Radius.control).strokeBorder(Tokens.Colors.borderStrong, lineWidth: Tokens.Stroke.hairline))
    }

    // MARK: Formulário

    private var canSave: Bool {
        guard let draft = form else { return false }
        return !isBusy && model.isConnected
            && !draft.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && !draft.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private var formCard: some View {
        let draft = Binding(get: { form ?? LessonDraft(title: "", text: "") }, set: { form = $0 })
        return FichaCard(
            draft.wrappedValue.id == nil ? "Novo aprendizado" : "Editar aprendizado",
            caption: CompanyPresentation.lessonFormCaption,
            count: (draft.wrappedValue.text.count, Lesson.maxText)
        ) {
            FichaField("O pedido") {
                PromptField("O pedido", text: draft.title, prompt: "Como ele costuma chegar: “Criar pedido como V2 na AllPost”")
                    .focused($titleIsFocused)
            }
            FichaField("Como se resolve") {
                PromptEditor(text: draft.text, label: "Como se resolve")
                    .frame(height: Tokens.Size.memoryEditor)
            }
            if let problem {
                Text("✕ \(problem)")
                    .font(Tokens.Fonts.caption)
                    .foregroundStyle(Tokens.Colors.danger)
                    .fixedSize(horizontal: false, vertical: true)
            }
            HStack(spacing: Tokens.Space.s8) {
                Button(draft.wrappedValue.id == nil ? "Guardar" : "Salvar", action: save)
                    .buttonStyle(.orbita(.primary, height: Tokens.Size.buttonBar))
                    .disabled(!canSave)
                Button("Cancelar") {
                    form = nil
                    problem = nil
                }
                .buttonStyle(.orbita(.secondary, height: Tokens.Size.buttonBar))
                .disabled(isBusy)
                if isBusy {
                    Text("◌ gravando…").font(Tokens.Fonts.caption).foregroundStyle(Tokens.Colors.textTertiary)
                }
            }
        }
    }
}
